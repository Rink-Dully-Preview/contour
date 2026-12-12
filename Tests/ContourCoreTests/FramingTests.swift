import XCTest
@testable import ContourCore

final class FramingTests: XCTestCase {
    /// Public landmarks of a demo city day (Shibuya, Shinjuku, Yoyogi Park, Roppongi Hills).
    private let day = [
        GeoPoint(35.6580, 139.7016), GeoPoint(35.6896, 139.6917), GeoPoint(35.6717, 139.6949),
        GeoPoint(35.6852, 139.7101), GeoPoint(35.6605, 139.7292),
    ]
    private let window = CameraFraming.Window.screen(width: 402, height: 874, sheetHeight: 437, topInset: 112,
                                                     padding: 22)

    func testEveryPointLandsInsideTheWindow() throws {
        for (pitch, heading) in [(0.0, 0.0), (35, 0), (45, 0), (62, 147), (62, 300)] {
            let cam = try XCTUnwrap(CameraFraming.fit(day, window: window, aspect: 402.0 / 874, pitch: pitch,
                                                      heading: heading))
            var top = -2.0, bottom = 2.0
            for p in day {
                let s = cam.screenPosition(of: p, aspect: 402.0 / 874)
                XCTAssertLessThanOrEqual(abs(s.u), window.halfWidth + 2e-3, "pitch \(pitch) heading \(heading)")
                XCTAssertLessThanOrEqual(s.v, window.top + 2e-3)
                XCTAssertGreaterThanOrEqual(s.v, window.bottom - 2e-3)
                top = max(top, s.v)
                bottom = min(bottom, s.v)
            }
            // Centred: equal margins above and below (or the width is what limits it).
            XCTAssertEqual(window.top - top, bottom - window.bottom, accuracy: 0.02, "pitch \(pitch)")
        }
    }

    func testFitIsTight() throws {
        let cam = try XCTUnwrap(CameraFraming.fit(day, window: window, aspect: 402.0 / 874, pitch: 35, heading: 0))
        let closer = CameraFraming(center: cam.center, distance: cam.distance * 0.9, heading: 0, pitch: 35)
        let outside = day.contains { p in
            let s = closer.screenPosition(of: p, aspect: 402.0 / 874)
            return abs(s.u) > window.halfWidth || s.v > window.top || s.v < window.bottom
        }
        XCTAssertTrue(outside, "10 % closer should push a point out of the window")
    }

    /// The scale the model predicts matched the simulator: Shibuya–Harajuku (1.36 km) spanned about 160 pt
    /// at 35° pitch from 9.58 km with the centre 2.38 km south of the day's middle.
    func testModelMatchesSimulatorScale() {
        let middle = GeoPoint(35.6738, 139.7105)
        let center = Geo.destination(from: middle, distance: 2_375, bearing: 180)
        let cam = CameraFraming(center: center, distance: 9_580, heading: 0, pitch: 35)
        let shibuya = cam.screenPosition(of: GeoPoint(35.6580, 139.7016), aspect: 402.0 / 874)
        let harajuku = cam.screenPosition(of: GeoPoint(35.6702, 139.7027), aspect: 402.0 / 874)
        let points = (harajuku.v - shibuya.v) / 2 * 874
        XCTAssertEqual(points, 160, accuracy: 12)
    }

    func testSinglePointUsesTheMinimumSpan() throws {
        let cam = try XCTUnwrap(CameraFraming.fit([GeoPoint(35.6717, 139.6949)], window: window,
                                                  aspect: 402.0 / 874, pitch: 55, heading: 0,
                                                  minimumWidth: 200, minimumHeight: 240))
        XCTAssertGreaterThan(cam.distance, 300)
        XCTAssertLessThan(cam.distance, 3_000)
    }

    func testSmoothingRemovesSpikesAndKeepsTrends() {
        let n = 200
        let cumulative = (0..<n).map { Double($0) * 10 }
        var rng = SeededRandom(seed: 42)
        var values = cumulative.map { 1_700 - $0 * 0.3 + rng.uniform(-1.5, 1.5) }
        values[n - 1] += 9   // a spike on the last fix
        values[60] -= 12
        let smooth = ProfileSmoothing.smooth(values, cumulative: cumulative,
                                             halfWindow: ProfileSmoothing.halfWindow(forLength: cumulative.last!))
        // Within one fix's worth of slope (3 m here) of the true line, even right next to the spike.
        for i in 0..<n {
            XCTAssertEqual(smooth[i], 1_700 - cumulative[i] * 0.3, accuracy: 3.2, "index \(i)")
        }
        XCTAssertEqual(smooth[0], values[0], accuracy: 3.2)
    }
}
