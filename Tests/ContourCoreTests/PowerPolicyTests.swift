import XCTest
@testable import ContourCore

/// Issue #2: the power engine sleeps when still, wakes at once when moving, and is not fooled by indoor drift,
/// a train held at a station, or a phone whose distance filter holds fixes back.
final class PowerPolicyTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let home = GeoPoint(35.6716, 139.6949)

    private func fix(_ p: GeoPoint, _ t: TimeInterval, accuracy: Double = 10, speed: Double = 0,
                     motion: MotionHint = .stationary, confidence: Double = 0.9) -> GeoSample {
        GeoSample(timestamp: t0.addingTimeInterval(t), latitude: p.latitude, longitude: p.longitude,
                  horizontalAccuracy: accuracy, speed: speed, motion: motion, motionConfidence: confidence)
    }

    func testSleepsWhenStillAndWakesWhenMoving() {
        var policy = PowerPolicy()
        var states: [PowerState] = []
        for i in 0..<40 {
            if let st = policy.observe(fix(home, Double(i) * 15)) { states.append(st) }
        }
        XCTAssertEqual(states, [.idle, .sleeping])
        let away = Geo.destination(from: home, distance: 150, bearing: 90)
        XCTAssertEqual(policy.observe(fix(away, 700, speed: 1.4, motion: .walking)), .active)
    }

    func testPrecisionWhenFast() {
        var policy = PowerPolicy()
        for i in 0..<40 {
            let p = Geo.destination(from: GeoPoint(35.0, 139.0), distance: Double(i) * 15, bearing: 0)
            _ = policy.observe(fix(p, Double(i), accuracy: 5, speed: 15, motion: .automotive))
        }
        XCTAssertEqual(policy.state, .precision)
    }

    func testSleepKeepsCoarseUpdatesRunning() {
        // Standard updates never stop (the engine starts them in every state), so the app is not suspended and
        // can wake itself without iOS's help: sleep only makes them coarse.
        for lowPower in [false, true] {
            let sleeping = PowerPolicy.config(for: .sleeping, lowPower: lowPower)
            XCTAssertEqual(sleeping.accuracy, .threeKilometers)
            XCTAssertEqual(sleeping.distanceFilter, 1_000)
            XCTAssertEqual(sleeping.wakeRegionRadius, 120)
        }
    }

    func testVagueIndoorFixesDoNotWakeIt() {
        var policy = PowerPolicy()
        _ = policy.observe(fix(home, 0, accuracy: 20))
        var woke = false
        for i in 1..<60 {
            // Indoor fixes 70–90 m off with 65 m accuracy, phone still on the desk.
            let p = Geo.destination(from: home, distance: 70 + Double(i % 3) * 10, bearing: Double(i * 37 % 360))
            if policy.observe(fix(p, Double(i) * 20, accuracy: 65)) == .active { woke = true }
        }
        XCTAssertFalse(woke)
        XCTAssertEqual(policy.state, .sleeping)
    }

    func testNeverSleepsInAVehicle() {
        var policy = PowerPolicy()
        var states: [PowerState] = []
        // A train held at a station for ten minutes: no speed, CoreMotion still says automotive.
        for i in 0..<60 {
            if let s = policy.observe(fix(home, Double(i) * 10, speed: 0, motion: .automotive, confidence: 0.8)) {
                states.append(s)
            }
        }
        XCTAssertFalse(states.contains(.sleeping))
        XCTAssertEqual(policy.state, .idle)
    }

    func testWaitsLongerBeforeSleepingNearAStation() {
        var policy = PowerPolicy()
        for i in 0..<60 { _ = policy.observe(fix(home, Double(i) * 10), nearTransit: true) }
        // Ten minutes on a platform: idle, not asleep (sleep would lose the start of the ride).
        XCTAssertEqual(policy.state, .idle)
        for i in 60..<100 { _ = policy.observe(fix(home, Double(i) * 10), nearTransit: true) }
        XCTAssertEqual(policy.state, .sleeping)
    }

    func testTickSleepsWithoutFixes() {
        var policy = PowerPolicy()
        _ = policy.observe(fix(home, 0))
        _ = policy.observe(fix(home, 130))
        XCTAssertEqual(policy.state, .idle)
        // The 40 m distance filter holds fixes back; the clock alone moves it to sleep.
        XCTAssertNil(policy.tick(now: t0.addingTimeInterval(200)))
        XCTAssertEqual(policy.tick(now: t0.addingTimeInterval(400)), .sleeping)
    }

    func testMotionWakesItAtOnce() {
        var policy = PowerPolicy()
        for i in 0..<40 { _ = policy.observe(fix(home, Double(i) * 15)) }
        XCTAssertEqual(policy.state, .sleeping)
        XCTAssertNil(policy.motion(.walking, confidence: 0.4, at: t0.addingTimeInterval(700)))
        XCTAssertEqual(policy.motion(.walking, confidence: 0.95, at: t0.addingTimeInterval(710)), .active)
        // Still again afterwards: it goes back to sleep in the usual time.
        for i in 0..<40 { _ = policy.observe(fix(home, 720 + Double(i) * 15)) }
        XCTAssertEqual(policy.state, .sleeping)
    }

    // MARK: Audit A11 (EP-12)

    /// A minute on a train at 20 m/s, ending at `home`.
    private func ride(_ policy: inout PowerPolicy) {
        for i in 0...60 {
            let p = Geo.destination(from: home, distance: Double(60 - i) * 20, bearing: 270)
            _ = policy.observe(fix(p, Double(i), accuracy: 6, speed: 20, motion: .automotive, confidence: 0.8))
        }
        XCTAssertEqual(policy.state, .precision)
    }

    func testAHeldTrainReportedAsStationaryDoesNotSleepForTheStationDelay() {
        var policy = PowerPolicy()
        ride(&policy)
        // The train is held: no speed, and CoreMotion says "stationary" (it slept 359 s into the hold before).
        var states: [PowerState] = []
        for i in 1...84 {
            if let s = policy.observe(fix(home, 60 + Double(i) * 10, speed: 0, motion: .stationary)) { states.append(s) }
        }
        XCTAssertEqual(states, [.active, .idle], "14 minutes into the hold")
        // The clock alone does not put it to sleep either.
        XCTAssertNil(policy.tick(now: t0.addingTimeInterval(60 + 890)))
        // After the delay that also applies on a platform it may sleep, and it wakes as usual.
        XCTAssertEqual(policy.tick(now: t0.addingTimeInterval(60 + 905)), .sleeping)
        XCTAssertEqual(policy.motion(.automotive, confidence: 0.9, at: t0.addingTimeInterval(1_000)), .active)
    }

    func testWalkingOffTheVehicleRestoresTheNormalDelay() {
        var policy = PowerPolicy()
        ride(&policy)
        // Got off and walked 30 m into the house, then sat down.
        let door = Geo.destination(from: home, distance: 30, bearing: 90)
        _ = policy.observe(fix(door, 90, speed: 1.3, motion: .walking, confidence: 0.8))
        for i in 1...40 { _ = policy.observe(fix(door, 90 + Double(i) * 10)) }
        XCTAssertEqual(policy.state, .sleeping, "six minutes after sitting down")
    }

    func testARideSeenOnlyByCoreMotionCountsToo() {
        var policy = PowerPolicy()
        _ = policy.observe(fix(home, 0))
        // A bus in traffic: slow fixes, but CoreMotion reported automotive a moment ago.
        _ = policy.motion(.automotive, confidence: 0.8, at: t0.addingTimeInterval(5))
        _ = policy.motion(.stationary, confidence: 0.9, at: t0.addingTimeInterval(20))
        for i in 1...60 { _ = policy.observe(fix(home, 20 + Double(i) * 10)) }
        XCTAssertEqual(policy.state, .idle, "ten minutes still after a ride")
        for i in 61...100 { _ = policy.observe(fix(home, 20 + Double(i) * 10)) }
        XCTAssertEqual(policy.state, .sleeping)
    }
}
