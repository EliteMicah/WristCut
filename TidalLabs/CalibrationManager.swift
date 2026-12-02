import Foundation
import CoreLocation
import CoreMotion
internal import Combine

// MARK: - Tunables

// Fraction of the lens's half field of view that counts as "in view" on the watch. Under 1 so the alert
// fires a little early: the native Camera crops video for stabilisation, and watch GPS is ±5–20m.
let CALIBRATION_FOV_MARGIN = 0.9
let CALIBRATION_MIN_SECONDS = 3.0        // let the compass fusion settle before trusting it
let CALIBRATION_TIMEOUT_SECONDS = 12.0
let CALIBRATION_GOOD_FIX_METERS = 15.0   // stop early once the phone fix is this tight
let CALIBRATION_MAX_FIX_METERS = 50.0    // at the timeout, accept nothing worse than this
let CALIBRATION_HEADING_SAMPLES = 10     // most recent samples averaged into the heading (~2s)

// MARK: - Pure geometry (unit-testable)

/// Horizontal field of view at a zoom factor relative to the 1x lens (0.5, 1, 2).
/// ASSUMPTION: derived from HORIZONTAL_FOV_DEGREES by focal-length ratio, not measured per lens.
func lensFOVDegrees(zoom: Double) -> Double {
    2 * atan(tan(HORIZONTAL_FOV_DEGREES / 2 * .pi / 180) / zoom) * 180 / .pi
}

/// Compass bearing the back camera points along, from an attitude in the xTrueNorthZVertical frame
/// (X north, Z up, so Y is west). The matrix maps reference to device, which makes its third row the
/// device's Z axis in world coordinates; the back camera looks down −Z. Unlike CLHeading this holds for a
/// phone standing upright in landscape. Returns nil when the lens points too near straight up or down
/// for a bearing to mean anything.
nonisolated func cameraAzimuth(_ r: CMRotationMatrix) -> Double? {
    let north = -r.m31, east = r.m32
    guard (north * north + east * east).squareRoot() >= 0.5 else { return nil }
    return (atan2(east, north) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
}

// MARK: - Calibration

/// What the watch needs for its out-of-view alert. `heading` and `halfAngle` are degrees.
struct CameraCalibration: Equatable {
    let lat: Double
    let lon: Double
    let heading: Double
    let halfAngle: Double
    let accuracy: Double   // phone GPS error in metres, for the UI only
    let compassAccuracy: Double?   // degrees, for the UI only; nil when iOS reported none in time
    let t: Double

    /// The contract with both watch apps: `CameraCalibration(payload:)` on Apple Watch,
    /// `SessionController.onPhoneMessage` on Garmin.
    var payload: [String: Any] {
        ["lat": lat, "lon": lon, "heading": heading, "halfAngle": halfAngle, "t": t]
    }
}

/// Measures where the planted phone is and which way its back camera faces.
@MainActor
final class CalibrationManager: NSObject, ObservableObject {
    enum State: Equatable {
        case idle
        case measuring
        case done(CameraCalibration)
        case failed(String)
    }

    @Published private(set) var state: State = .idle

    private let location = CLLocationManager()
    private let motion = CMMotionManager()
    private var bestFix: CLLocation?
    /// Latest CLHeading.headingAccuracy in degrees. Negative means iOS itself calls the compass invalid.
    private var compassAccuracy: Double?

    /// Call with the phone already standing where it will film. Takes CALIBRATION_MIN_SECONDS at best.
    func calibrate(zoom: Double) async -> CameraCalibration? {
        guard state != .measuring else { return nil }
        let status = location.authorizationStatus
        guard status != .denied, status != .restricted else {
            return fail("Location is off for Tidal Labs. Turn it on in Settings.")
        }
        guard motion.isDeviceMotionAvailable,
              CMMotionManager.availableAttitudeReferenceFrames().contains(.xTrueNorthZVertical) else {
            return fail("This iPhone has no compass.")
        }

        state = .measuring
        bestFix = nil
        compassAccuracy = nil
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyBest
        if status == .notDetermined { location.requestWhenInUseAuthorization() }
        location.startUpdatingLocation()
        // Heading updates are only here for headingAccuracy, iOS's own verdict on the compass. The
        // bearing comes from the attitude below, because CLHeading assumes a phone lying flat.
        location.startUpdatingHeading()
        motion.deviceMotionUpdateInterval = 0.1
        motion.startDeviceMotionUpdates(using: .xTrueNorthZVertical)
        defer {
            location.stopUpdatingLocation()
            location.stopUpdatingHeading()
            motion.stopDeviceMotionUpdates()
        }

        var headings: [Double] = []
        var tilted = false
        var started = Date()
        while true {
            try? await Task.sleep(nanoseconds: 200_000_000)
            // First run: the permission prompt is up, and true north needs a location. Hold the clock
            // until it is answered rather than time out behind the alert.
            let auth = location.authorizationStatus
            if auth == .notDetermined { started = Date(); continue }
            if auth == .denied || auth == .restricted {
                return fail("Location is off for Tidal Labs. Turn it on in Settings.")
            }
            // Not gated on m.magneticField.accuracy: that flag only leaves .uncalibrated after the phone
            // has been moved around, which a phone planted in the sand never is.
            if let m = motion.deviceMotion {
                if let az = cameraAzimuth(m.attitude.rotationMatrix) {
                    headings.append(az)
                } else {
                    tilted = true
                }
            }
            let elapsed = Date().timeIntervalSince(started)
            let goodFix = (bestFix?.horizontalAccuracy ?? .infinity) <= CALIBRATION_GOOD_FIX_METERS
            if elapsed >= CALIBRATION_MIN_SECONDS && headings.count >= CALIBRATION_HEADING_SAMPLES && goodFix { break }
            if elapsed >= CALIBRATION_TIMEOUT_SECONDS { break }
        }

        guard headings.count >= CALIBRATION_HEADING_SAMPLES else {
            return fail(tilted ? "Stand the phone upright with the back camera facing the break."
                               : "No compass reading. Check Settings > Privacy & Security > Location Services > System Services > Compass Calibration is on.")
        }
        if let compassAccuracy, compassAccuracy < 0 {
            return fail("Compass needs calibrating. Wave the phone in a figure 8, set it down and try again.")
        }
        guard let fix = bestFix, fix.horizontalAccuracy <= CALIBRATION_MAX_FIX_METERS else {
            return fail("No GPS fix. Try again with a clear view of the sky.")
        }

        // Circular mean, so samples straddling north (359°, 1°) do not average to south.
        var sx = 0.0, sy = 0.0
        for h in headings.suffix(CALIBRATION_HEADING_SAMPLES) {
            sx += cos(h * .pi / 180)
            sy += sin(h * .pi / 180)
        }
        let heading = (atan2(sy, sx) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)

        let result = CameraCalibration(
            lat: fix.coordinate.latitude, lon: fix.coordinate.longitude,
            heading: heading,
            halfAngle: lensFOVDegrees(zoom: zoom) / 2 * CALIBRATION_FOV_MARGIN,
            accuracy: fix.horizontalAccuracy,
            compassAccuracy: compassAccuracy,
            t: Date().timeIntervalSince1970
        )
        print("[Calibration] heading=\(Int(heading)) halfAngle=\(Int(result.halfAngle)) fix=±\(Int(fix.horizontalAccuracy))m")
        state = .done(result)
        return result
    }

    private func fail(_ message: String) -> CameraCalibration? {
        state = .failed(message)
        return nil
    }

    private func keep(_ fix: CLLocation) {
        // The first fix delivered is often a cached one from before the phone was put down.
        guard fix.horizontalAccuracy >= 0, abs(fix.timestamp.timeIntervalSinceNow) < 10 else { return }
        if fix.horizontalAccuracy <= (bestFix?.horizontalAccuracy ?? .infinity) { bestFix = fix }
    }
}

extension CalibrationManager: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in locations.forEach { self.keep($0) } }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let accuracy = newHeading.headingAccuracy
        Task { @MainActor in self.compassAccuracy = accuracy }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

// MARK: - Self-check

#if DEBUG
func calibrationSelfCheck() {
    assert(abs(lensFOVDegrees(zoom: 1) - HORIZONTAL_FOV_DEGREES) < 1e-9, "1x is the base lens")
    assert(lensFOVDegrees(zoom: 0.5) > 100 && lensFOVDegrees(zoom: 0.5) < 115, "0.5x ≈ 107°")
    assert(lensFOVDegrees(zoom: 2) > 35 && lensFOVDegrees(zoom: 2) < 40, "2x ≈ 37°")

    // Rows are the device's X, Y, Z axes in world coordinates (north, west, up).
    func matrix(_ x: [Double], _ y: [Double], _ z: [Double]) -> CMRotationMatrix {
        CMRotationMatrix(m11: x[0], m12: x[1], m13: x[2], m21: y[0], m22: y[1], m23: y[2], m31: z[0], m32: z[1], m33: z[2])
    }
    // Upright portrait, back camera north: screen faces south, top is up, right edge is east.
    let north = cameraAzimuth(matrix([0, -1, 0], [0, 0, 1], [-1, 0, 0]))
    assert(north != nil && abs(north!) < 1e-6, "back camera north → 0°")
    // Upright landscape (top edge to the south), back camera east: screen faces west.
    let east = cameraAzimuth(matrix([0, 0, -1], [-1, 0, 0], [0, 1, 0]))
    assert(east != nil && abs(east! - 90) < 1e-6, "back camera east → 90°")
    // Flat on its back the lens points at the sand: no bearing.
    assert(cameraAzimuth(matrix([1, 0, 0], [0, 1, 0], [0, 0, 1])) == nil, "flat → nil")
}
#endif
