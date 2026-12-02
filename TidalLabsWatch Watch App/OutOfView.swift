import Foundation

// MARK: - Tunables
//
// Retune on real water. GPS on a wet wrist is ±5–20m and drops out whenever the arm is under, so the
// alert leans on dwell time rather than on any single fix.

let OUT_OF_VIEW_DWELL_SECONDS = 10.0        // continuously outside the wedge this long before alerting
let OUT_OF_VIEW_REPEAT_SECONDS = 60.0       // minimum gap between alerts; also the reminder cadence while still out
let OUT_OF_VIEW_MAX_ALERTS = 3              // per excursion, so staying out on purpose isn't buzzed all session
let OUT_OF_VIEW_BANNER_SECONDS = 5.0        // how long "Out of View" stays on screen
let OUT_OF_VIEW_MIN_METERS = 15.0           // closer than this the bearing is all GPS noise (walking past the phone)
let OUT_OF_VIEW_MAX_METERS = 1000.0         // farther than this the calibration is for some other beach
let OUT_OF_VIEW_MAX_FIX_ERROR_METERS = 30.0 // fixes worse than this are ignored
let CALIBRATION_MAX_AGE_SECONDS = 4.0 * 3600 // calibration older than this at session start is ignored

// MARK: - Calibration

/// Where the phone's camera sits and the wedge it sees, as sent by the iPhone's calibration step.
/// `heading` is the compass bearing of the lens axis; `halfAngle` is half the horizontal field of view,
/// already shrunk by the phone's safety margin. Degrees throughout, `t` is epoch seconds.
nonisolated struct CameraCalibration: Codable, Equatable, Sendable {
    let lat: Double
    let lon: Double
    let heading: Double
    let halfAngle: Double
    let t: Double

    init(lat: Double, lon: Double, heading: Double, halfAngle: Double, t: Double) {
        self.lat = lat; self.lon = lon; self.heading = heading; self.halfAngle = halfAngle; self.t = t
    }

    init?(payload: [String: Any]) {
        guard let lat = payload["lat"] as? Double,
              let lon = payload["lon"] as? Double,
              let heading = payload["heading"] as? Double,
              let halfAngle = payload["halfAngle"] as? Double,
              let t = payload["t"] as? Double else { return nil }
        self.init(lat: lat, lon: lon, heading: heading, halfAngle: halfAngle, t: t)
    }
}

// MARK: - Pure geometry (unit-testable)

/// True when (lat, lon) sits outside the camera's wedge. Too close or implausibly far reads as in view,
/// so neither a stroll past the phone nor a stale calibration can raise an alert.
/// ponytail: flat-earth metres, exact enough inside OUT_OF_VIEW_MAX_METERS. Same formula as the Garmin app.
nonisolated func isOutOfView(_ c: CameraCalibration, lat: Double, lon: Double) -> Bool {
    let north = (lat - c.lat) * 111_320
    let east = (lon - c.lon) * 111_320 * cos(c.lat * .pi / 180)
    let dist = (north * north + east * east).squareRoot()
    guard dist >= OUT_OF_VIEW_MIN_METERS, dist <= OUT_OF_VIEW_MAX_METERS else { return false }
    var dev = (atan2(east, north) * 180 / .pi - c.heading).truncatingRemainder(dividingBy: 360)
    if dev > 180 { dev -= 360 }
    if dev < -180 { dev += 360 }
    return abs(dev) > c.halfAngle
}

/// Turns the per-fix verdict into alerts: out for the whole dwell, and not more often than the repeat gap.
/// The one rule covers both edge flapping and the reminder while the surfer stays out. Reminders stop after
/// OUT_OF_VIEW_MAX_ALERTS until the surfer is back in frame.
nonisolated struct OutOfViewTracker {
    private var outSince: Double?
    private var lastAlert = -Double.infinity
    private var alertCount = 0

    mutating func shouldAlert(out: Bool, at t: Double) -> Bool {
        guard out else { outSince = nil; alertCount = 0; return false }
        let since = outSince ?? t
        outSince = since
        guard t - since >= OUT_OF_VIEW_DWELL_SECONDS, t - lastAlert >= OUT_OF_VIEW_REPEAT_SECONDS,
              alertCount < OUT_OF_VIEW_MAX_ALERTS else { return false }
        lastAlert = t
        alertCount += 1
        return true
    }
}
