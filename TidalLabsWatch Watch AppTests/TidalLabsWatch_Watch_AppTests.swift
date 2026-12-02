//
//  TidalLabsWatch_Watch_AppTests.swift
//  TidalLabsWatch Watch AppTests
//
//  Created by Micah Woodring on 4/11/26.
//

import Testing
@testable import TidalLabsWatch_Watch_App

struct TidalLabsWatch_Watch_AppTests {

    // Camera at the origin of a small patch, looking due west with a 60° wedge.
    private let cal = CameraCalibration(lat: 33.0, lon: -117.0, heading: 270, halfAngle: 30, t: 0)
    private let m = 1.0 / 111_320   // one metre of latitude, in degrees

    @Test func wedgeGeometry() {
        #expect(!isOutOfView(cal, lat: 33.0, lon: -117.0 - 120 * m))           // 100m west: dead centre
        #expect(isOutOfView(cal, lat: 33.0 + 100 * m, lon: -117.0))            // 100m north: 90° off axis
        #expect(isOutOfView(cal, lat: 33.0, lon: -117.0 + 120 * m))            // behind the camera
        #expect(!isOutOfView(cal, lat: 33.0 + 5 * m, lon: -117.0))             // too close to judge
        #expect(!isOutOfView(cal, lat: 34.0, lon: -117.0))                     // another beach entirely
        // Wrap: heading 350 with the surfer at bearing 10 is 20° off, inside a 30° half angle.
        let north = CameraCalibration(lat: 33.0, lon: -117.0, heading: 350, halfAngle: 30, t: 0)
        #expect(!isOutOfView(north, lat: 33.0 + 100 * m, lon: -117.0 + 21 * m))
    }

    @Test func alertNeedsDwellRespectsRepeatGapAndCaps() {
        var tracker = OutOfViewTracker()
        let steps: [(out: Bool, t: Double, alert: Bool)] = [
            (true, 0, false),
            (true, 9, false),
            (true, 10, true),     // dwell met
            (true, 30, false),    // still out, inside the repeat gap
            (true, 70, true),     // reminder
            (true, 130, true),    // third and last
            (true, 190, false),   // capped while still out
            (true, 400, false),
            (false, 410, false),  // back in frame resets the dwell and the cap
            (true, 465, false),   // out again, dwell restarts
            (true, 475, true),
        ]
        for step in steps {
            let alert = tracker.shouldAlert(out: step.out, at: step.t)
            #expect(alert == step.alert, "t=\(step.t)")
        }
    }

    @Test func calibrationPayloadRoundTrip() {
        let payload: [String: Any] = ["lat": 33.0, "lon": -117.0, "heading": 270.0, "halfAngle": 30.0, "t": 5.0]
        #expect(CameraCalibration(payload: payload) == CameraCalibration(lat: 33.0, lon: -117.0, heading: 270, halfAngle: 30, t: 5))
        #expect(CameraCalibration(payload: ["lat": 33.0]) == nil)
    }
}
