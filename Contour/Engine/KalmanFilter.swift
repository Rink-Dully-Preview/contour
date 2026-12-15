import Foundation

/// A tiny dense matrix, enough for the 4-state filter. Row-major.
struct Matrix: Equatable {
    let rows: Int
    let cols: Int
    var values: [Double]

    init(rows: Int, cols: Int, values: [Double]? = nil) {
        self.rows = rows
        self.cols = cols
        self.values = values ?? [Double](repeating: 0, count: rows * cols)
    }

    static func identity(_ n: Int, scale: Double = 1) -> Matrix {
        var m = Matrix(rows: n, cols: n)
        for i in 0..<n { m[i, i] = scale }
        return m
    }

    static func diagonal(_ d: [Double]) -> Matrix {
        var m = Matrix(rows: d.count, cols: d.count)
        for (i, v) in d.enumerated() { m[i, i] = v }
        return m
    }

    subscript(r: Int, c: Int) -> Double {
        get { values[r * cols + c] }
        set { values[r * cols + c] = newValue }
    }

    var transposed: Matrix {
        var t = Matrix(rows: cols, cols: rows)
        for r in 0..<rows { for c in 0..<cols { t[c, r] = self[r, c] } }
        return t
    }

    static func * (a: Matrix, b: Matrix) -> Matrix {
        precondition(a.cols == b.rows, "matrix size mismatch")
        var out = Matrix(rows: a.rows, cols: b.cols)
        for i in 0..<a.rows {
            for k in 0..<a.cols {
                let aik = a[i, k]
                if aik == 0 { continue }
                for j in 0..<b.cols { out.values[i * b.cols + j] += aik * b[k, j] }
            }
        }
        return out
    }

    static func + (a: Matrix, b: Matrix) -> Matrix {
        Matrix(rows: a.rows, cols: a.cols, values: zip(a.values, b.values).map { $0 + $1 })
    }

    static func - (a: Matrix, b: Matrix) -> Matrix {
        Matrix(rows: a.rows, cols: a.cols, values: zip(a.values, b.values).map { $0 - $1 })
    }

    static func * (a: Matrix, s: Double) -> Matrix {
        Matrix(rows: a.rows, cols: a.cols, values: a.values.map { $0 * s })
    }

    /// Gauss-Jordan inverse with partial pivoting. Nil when singular.
    var inverse: Matrix? {
        precondition(rows == cols, "inverse needs a square matrix")
        let n = rows
        var a = self
        var inv = Matrix.identity(n)
        for col in 0..<n {
            var pivot = col
            for r in (col + 1)..<max(col + 1, n) where abs(a[r, col]) > abs(a[pivot, col]) { pivot = r }
            if abs(a[pivot, col]) < 1e-12 { return nil }
            if pivot != col {
                for c in 0..<n {
                    a.values.swapAt(col * n + c, pivot * n + c)
                    inv.values.swapAt(col * n + c, pivot * n + c)
                }
            }
            let d = a[col, col]
            for c in 0..<n { a[col, c] /= d; inv[col, c] /= d }
            for r in 0..<n where r != col {
                let f = a[r, col]
                if f == 0 { continue }
                for c in 0..<n {
                    a[r, c] -= f * a[col, c]
                    inv[r, c] -= f * inv[col, c]
                }
            }
        }
        return inv
    }
}

/// Constant-velocity Kalman filter in local east/north metres. State: [x, y, vx, vy].
///
/// Position comes from the fix (noise = its horizontal accuracy); when the fix carries a Doppler speed and course
/// those are fused as a velocity measurement too, which is what keeps fast trips (trains, ski runs) smooth without
/// lag. Fixes that land implausibly far from the prediction are rejected with a Mahalanobis gate.
struct KalmanFilter2D {
    struct Config {
        var minimumPositionNoise = 3.0
        var gateChiSquare = 16.0
        /// Beyond this a constant-velocity prediction is meaningless (fixes are sparse while idle), so the filter
        /// restarts from the fix instead of extrapolating a stale velocity.
        var maximumPredictionInterval: TimeInterval = 20
        var reoriginDistance = 20_000.0
        var rejectionsBeforeReset = 4
    }

    var config = Config()
    private(set) var isInitialized = false
    private(set) var rejectedCount = 0
    private var projection = LocalProjection(origin: GeoPoint(0, 0))
    private var state = Matrix(rows: 4, cols: 1)
    private var covariance = Matrix.identity(4, scale: 1000)
    private var lastTime: Date?
    private var consecutiveRejects = 0
    /// False from a restart until the state's velocity means something: the fix brought one, or a second fix
    /// has shown how the phone moves. Until then the state's zero velocity is a placeholder.
    private var velocityKnown = false

    init(config: Config = Config()) {
        self.config = config
    }

    mutating func reset() {
        isInitialized = false
        lastTime = nil
        consecutiveRejects = 0
    }

    /// Typical acceleration variance (m²/s⁴) for a way of moving. Larger means the filter trusts fixes more.
    static func accelerationVariance(for motion: MotionHint, speed: Double) -> Double {
        switch motion {
        case .stationary: return 0.05
        case .walking: return 0.6
        case .running: return 1.5
        case .cycling: return 1.8
        case .automotive: return speed > 40 ? 6 : 3.5
        case .unknown: return speed > 8 ? 5 : 1.5
        }
    }

    /// Filters one fix. Returns the smoothed fix, or nil when the fix was rejected as an outlier.
    mutating func process(_ sample: GeoSample, accelerationVariance q: Double) -> GeoSample? {
        guard sample.horizontalAccuracy >= 0, sample.hasValidPosition else { return nil }
        guard isInitialized, let last = lastTime else {
            initialize(with: sample)
            return output(for: sample)
        }
        let dt = sample.timestamp.timeIntervalSince(last)
        if dt < 0 { return nil }
        if dt > config.maximumPredictionInterval {
            initialize(with: sample)
            return output(for: sample)
        }
        reoriginIfNeeded()
        if dt > 0 { predict(dt: dt, q: q) }

        let (px, py) = projection.project(sample.point)
        let sigma = max(config.minimumPositionNoise, sample.horizontalAccuracy)
        // A known speed with a course is a velocity; a known speed near zero without a course means "not moving".
        let hasVelocity = sample.speed >= 0 && (sample.course >= 0 || sample.speed < 0.5)
        let measured: Matrix
        let h: Matrix
        let r: Matrix
        if hasVelocity {
            let course = max(0, sample.course) * .pi / 180
            let sv = sample.course >= 0 ? max(0.4, sample.horizontalAccuracy / 20) : 0.35
            measured = Matrix(rows: 4, cols: 1, values: [px, py, sample.speed * sin(course), sample.speed * cos(course)])
            h = Matrix.identity(4)
            r = Matrix.diagonal([sigma * sigma, sigma * sigma, sv * sv, sv * sv])
        } else {
            measured = Matrix(rows: 2, cols: 1, values: [px, py])
            h = Matrix(rows: 2, cols: 4, values: [1, 0, 0, 0, 0, 1, 0, 0])
            r = Matrix.diagonal([sigma * sigma, sigma * sigma])
        }

        let innovation = measured - h * state
        let s = h * covariance * h.transposed + r
        // Gate on position only: a velocity jump is not an outlier, a teleport is.
        let sPos = Matrix(rows: 2, cols: 2, values: [s[0, 0], s[0, 1], s[1, 0], s[1, 1]])
        if let sPosInv = sPos.inverse, dt < 30 {
            let y = Matrix(rows: 2, cols: 1, values: [innovation[0, 0], innovation[1, 0]])
            let d2 = (y.transposed * sPosInv * y)[0, 0]
            if d2 > config.gateChiSquare && sample.horizontalAccuracy > 0 {
                consecutiveRejects += 1
                rejectedCount += 1
                lastTime = sample.timestamp
                if consecutiveRejects >= config.rejectionsBeforeReset {
                    initialize(with: sample)
                    return output(for: sample)
                }
                return nil
            }
        }
        guard let sInv = s.inverse else {
            initialize(with: sample)
            return output(for: sample)
        }
        let k = covariance * h.transposed * sInv
        state = state + k * innovation
        // Joseph form keeps the covariance symmetric and positive.
        let ikh = Matrix.identity(4) - k * h
        covariance = ikh * covariance * ikh.transposed + k * r * k.transposed
        consecutiveRejects = 0
        lastTime = sample.timestamp
        velocityKnown = true
        return output(for: sample)
    }

    private mutating func initialize(with sample: GeoSample) {
        projection = LocalProjection(origin: sample.point)
        var vx = 0.0, vy = 0.0, velocityVariance = 9.0
        velocityKnown = false
        if sample.speed >= 0 && sample.speed < 0.5 && sample.course < 0 {
            velocityVariance = 0.25
            velocityKnown = true
        } else if sample.speed >= 0 && sample.course >= 0 {
            let c = sample.course * .pi / 180
            vx = sample.speed * sin(c)
            vy = sample.speed * cos(c)
            velocityVariance = 1
            velocityKnown = true
        }
        state = Matrix(rows: 4, cols: 1, values: [0, 0, vx, vy])
        let sigma = max(config.minimumPositionNoise, sample.horizontalAccuracy)
        covariance = Matrix.diagonal([sigma * sigma, sigma * sigma, velocityVariance, velocityVariance])
        lastTime = sample.timestamp
        consecutiveRejects = 0
        isInitialized = true
    }

    private mutating func predict(dt: Double, q: Double) {
        var f = Matrix.identity(4)
        f[0, 2] = dt
        f[1, 3] = dt
        let dt2 = dt * dt
        let dt3 = dt2 * dt / 2
        let dt4 = dt2 * dt2 / 4
        let processNoise = Matrix(rows: 4, cols: 4, values: [
            dt4, 0, dt3, 0,
            0, dt4, 0, dt3,
            dt3, 0, dt2, 0,
            0, dt3, 0, dt2,
        ]) * q
        state = f * state
        covariance = f * covariance * f.transposed + processNoise
    }

    private mutating func reoriginIfNeeded() {
        let x = state[0, 0], y = state[1, 0]
        guard hypot(x, y) > config.reoriginDistance else { return }
        let here = projection.unproject(x: x, y: y)
        projection = LocalProjection(origin: here)
        state[0, 0] = 0
        state[1, 0] = 0
    }

    private func output(for raw: GeoSample) -> GeoSample {
        let p = projection.unproject(x: state[0, 0], y: state[1, 0])
        let vx = state[2, 0], vy = state[3, 0]
        let speed = hypot(vx, vy)
        var course = atan2(vx, vy) * 180 / .pi
        if course < 0 { course += 360 }
        let positionSigma = sqrt(max(covariance[0, 0], covariance[1, 1]))
        var out = raw
        out.latitude = p.latitude
        out.longitude = p.longitude
        out.horizontalAccuracy = min(raw.horizontalAccuracy, max(1, positionSigma))
        // Right after a restart nothing is known about the velocity: the fix keeps its own speed and course
        // (-1 when it had none). Writing 0 would say "known to be still", and everything after reads it so.
        guard velocityKnown else {
            out.speed = raw.speed.isFinite ? raw.speed : -1
            return out
        }
        out.speed = speed
        out.course = speed > 0.3 ? course : -1
        return out
    }
}
