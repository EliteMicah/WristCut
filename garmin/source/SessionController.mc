import Toybox.Activity;
import Toybox.ActivityRecording;
import Toybox.Application;
import Toybox.Attention;
import Toybox.Communications;
import Toybox.Lang;
import Toybox.Math;
import Toybox.Position;
import Toybox.System;
import Toybox.Time;
import Toybox.WatchUi;

//! Owns the whole surf-session state machine. Every ActivityRecording call lives here.
//!
//! Storage model: a wave is a FIT lap, and the FIT file carries the lap timestamps, the GPS
//! track and HR to Garmin Connect on its own. The wave times are *also* kept as a small
//! pending-sessions list so they can be pushed straight to the Tidal Labs iPhone app —
//! see sync().
//!
//! Out-of-view alert: the iPhone's calibration step sends where the camera is and the wedge
//! it sees. While recording, every GPS fix is tested against that wedge here on the watch —
//! the phone is out of Bluetooth range in the lineup, so nothing else can do it.
class SessionController {

    //! Application.Storage key holding the camera calibration for the next session.
    private const CAL_KEY = "calibration";

    //! Out-of-view tunables, kept equal to the Apple Watch app's (OutOfView.swift).
    //! Continuously outside the wedge this long before alerting.
    private const OUT_DWELL_S = 10;
    //! Minimum gap between alerts, and the reminder cadence while still out.
    private const OUT_REPEAT_S = 60;
    //! Alerts per excursion, so staying out on purpose isn't buzzed all session.
    private const OUT_MAX_ALERTS = 3;
    //! How long "Out of View" stays on screen.
    private const OUT_BANNER_S = 5;
    //! Closer than this the bearing is all GPS noise.
    private const OUT_MIN_M = 15.0d;
    //! Farther than this the calibration is for some other beach.
    private const OUT_MAX_M = 1000.0d;
    //! A calibration older than this when the session starts is ignored.
    private const CAL_MAX_AGE_S = 4 * 3600;
    private const METERS_PER_DEGREE = 111320.0d;

    //! Application.Storage key holding the list of finished sessions not yet synced.
    private const PENDING_KEY = "pendingSessions";

    private var _session as ActivityRecording.Session?;
    private var _waveTimes as Array<Number> = [] as Array<Number>;
    private var _startTime as Number = 0;
    private var _syncing as Boolean = false;
    private var _syncStatus as String? = null;

    //! Camera calibration in force for this session: lat, lon, heading, halfAngle in degrees.
    private var _cal as Dictionary? = null;
    private var _outSince as Number? = null;
    private var _lastAlert as Number = 0;
    private var _alertCount as Number = 0;
    private var _bannerUntil as Number = 0;

    public function initialize() {
    }

    public function isRecording() as Boolean {
        var session = _session;
        return (session != null) && session.isRecording();
    }

    public function getWaveCount() as Number {
        return _waveTimes.size();
    }

    //! Elapsed session time in seconds, straight off the recording timer.
    public function getElapsedSeconds() as Number {
        var timerTime = Activity.getActivityInfo().timerTime;
        if (timerTime == null) {
            return 0;
        }
        return timerTime / 1000;
    }

    public function start() as Void {
        if (isRecording()) {
            return;
        }
        var session = ActivityRecording.createSession({
            :sport => Activity.SPORT_SURFING,
            :name => "Tidal Labs"
        });
        session.start();
        _session = session;
        _waveTimes = [] as Array<Number>;
        _startTime = Time.now().value();
        _syncStatus = null;
        loadCalibration();
        Position.enableLocationEvents(Position.LOCATION_CONTINUOUS, method(:onPosition));
        setTouchEnabled(false);
        buzz(60);
        WatchUi.requestUpdate();
    }

    public function logWave() as Void {
        var session = _session;
        if ((session == null) || !session.isRecording()) {
            return;
        }
        session.addLap();
        _waveTimes.add(Time.now().value());
        buzz(60);
        WatchUi.requestUpdate();
    }

    //! Stop, save and release. Safe to call when idle — that is what makes it usable
    //! straight from AppBase.onStop(), so a system-level kill saves instead of losing.
    public function end() as Void {
        var session = _session;
        if (session == null) {
            return;
        }
        if (session.isRecording()) {
            session.stop();
        }
        session.save();
        _session = null;
        // A calibration belongs to the session it was made for; the phone will have moved.
        Application.Storage.deleteValue(CAL_KEY);
        _cal = null;
        _bannerUntil = 0;
        queueForSync();
        Position.enableLocationEvents(Position.LOCATION_DISABLE, method(:onPosition));
        setTouchEnabled(true);
        buzz(600);
        WatchUi.requestUpdate();
    }

    //! Number of finished sessions waiting to be pushed to the phone.
    public function getPendingCount() as Number {
        return pending().size();
    }

    public function getSyncStatus() as String? {
        return _syncStatus;
    }

    //! Push every pending session to the Tidal Labs iPhone app.
    //! ponytail: fire-and-forget, all sessions in one transmit. Nothing here retries — the
    //! payload stays in Storage until the phone acknowledges, so the fix for a failure is to
    //! press the button again.
    public function sync() as Void {
        if (_syncing || (getPendingCount() == 0)) {
            return;
        }
        _syncing = true;
        _syncStatus = "Syncing...";
        WatchUi.requestUpdate();
        Communications.transmit({"sessions" => pending()}, null, new $.SyncListener(self));
    }

    public function onSyncComplete() as Void {
        Application.Storage.deleteValue(PENDING_KEY);
        _syncing = false;
        _syncStatus = "Synced!";
        buzz(60);
        WatchUi.requestUpdate();
    }

    public function onSyncError() as Void {
        _syncing = false;
        _syncStatus = "Phone not connected";
        WatchUi.requestUpdate();
    }

    //! The FIT file takes its track from the session recording itself; the fix is only read
    //! here to test it against the camera's view wedge.
    public function onPosition(info as Position.Info) as Void {
        var cal = _cal;
        var position = info.position;
        var quality = info.accuracy;
        if ((cal == null) || (position == null) || (quality == null)
            || (quality < Position.QUALITY_USABLE) || !isRecording()) {
            return;
        }
        var here = position.toDegrees();
        var out = isOutside(cal["lat"] as Double, cal["lon"] as Double,
                            cal["heading"] as Double, cal["halfAngle"] as Double,
                            here[0], here[1]);
        if (noteFix(out, Time.now().value())) {
            alertOutOfView();
        }
    }

    //! True while the "Out of View" banner should replace the recording screen.
    public function isOutOfView() as Boolean {
        return Time.now().value() < _bannerUntil;
    }

    //! Calibration pushed from the iPhone: {"calibration" => {lat, lon, heading, halfAngle, t}}.
    //! Anything else, or a calibration missing a field, is dropped.
    public function onPhoneMessage(msg as Communications.PhoneAppMessage) as Void {
        var data = msg.data;
        if (!(data instanceof Lang.Dictionary)) {
            return;
        }
        var raw = data["calibration"];
        if (!(raw instanceof Lang.Dictionary)) {
            return;
        }
        var keys = ["lat", "lon", "heading", "halfAngle", "t"] as Array<String>;
        var cal = {} as Dictionary<String, Double>;
        for (var i = 0; i < keys.size(); i++) {
            var value = raw[keys[i]];
            if (!((value instanceof Lang.Number) || (value instanceof Lang.Long)
                  || (value instanceof Lang.Float) || (value instanceof Lang.Double))) {
                return;
            }
            cal[keys[i]] = value.toDouble();
        }
        Application.Storage.setValue(CAL_KEY, cal as Dictionary<Application.PropertyKeyType, Application.PropertyValueType>);
        _outSince = null;
        if (isRecording()) {
            _cal = cal;
        } else {
            _syncStatus = "Calibrated";
        }
        buzz(60);
        WatchUi.requestUpdate();
    }

    //! Whether (lat, lon) is outside the camera's wedge. Degrees throughout. Too close or
    //! implausibly far reads as in view, so neither walking past the phone nor a calibration
    //! from another beach can raise an alert.
    //! ponytail: flat-earth metres, exact enough inside OUT_MAX_M.
    public function isOutside(camLat as Double, camLon as Double, heading as Double,
                              halfAngle as Double, lat as Double, lon as Double) as Boolean {
        var north = (lat - camLat) * METERS_PER_DEGREE;
        var east = (lon - camLon) * METERS_PER_DEGREE * Math.cos(camLat * Math.PI / 180.0d);
        var dist = Math.sqrt((north * north) + (east * east));
        if ((dist < OUT_MIN_M) || (dist > OUT_MAX_M)) {
            return false;
        }
        var dev = (Math.atan2(east, north) * 180.0d / Math.PI) - heading;
        while (dev > 180.0d) {
            dev -= 360.0d;
        }
        while (dev < -180.0d) {
            dev += 360.0d;
        }
        return dev.abs() > halfAngle;
    }

    //! Turns the per-fix verdict into alerts: out for the whole dwell, and never more often
    //! than the repeat gap. That one rule covers edge flapping and the reminder while the
    //! surfer stays out, capped at OUT_MAX_ALERTS until back in frame. Returns true when an
    //! alert is due at `now` (epoch seconds).
    public function noteFix(out as Boolean, now as Number) as Boolean {
        if (!out) {
            _outSince = null;
            _alertCount = 0;
            return false;
        }
        var since = _outSince;
        if (since == null) {
            since = now;
            _outSince = now;
        }
        if (((now - since) < OUT_DWELL_S) || ((now - _lastAlert) < OUT_REPEAT_S) || (_alertCount >= OUT_MAX_ALERTS)) {
            return false;
        }
        _lastAlert = now;
        _alertCount += 1;
        return true;
    }

    private function loadCalibration() as Void {
        _cal = null;
        _outSince = null;
        _lastAlert = 0;
        _alertCount = 0;
        _bannerUntil = 0;
        var stored = Application.Storage.getValue(CAL_KEY);
        if (!(stored instanceof Lang.Dictionary)) {
            return;
        }
        var t = stored["t"];
        if ((t instanceof Lang.Double) && ((_startTime - t) < CAL_MAX_AGE_S)) {
            _cal = stored;
        }
    }

    //! Two long pulses: unlike the short tick of a logged wave and the single long one that
    //! ends a session.
    private function alertOutOfView() as Void {
        _bannerUntil = Time.now().value() + OUT_BANNER_S;
        if ((Attention has :vibrate) && System.getDeviceSettings().vibrateOn) {
            Attention.vibrate([
                new Attention.VibeProfile(100, 400),
                new Attention.VibeProfile(0, 200),
                new Attention.VibeProfile(100, 400)
            ]);
        }
        WatchUi.requestUpdate();
    }

    private function pending() as Array {
        var stored = Application.Storage.getValue(PENDING_KEY);
        if (stored == null) {
            return [] as Array;
        }
        return stored as Array;
    }

    //! A session with no waves is not worth sending — the FIT file already has the track.
    private function queueForSync() as Void {
        if (_waveTimes.size() == 0) {
            return;
        }
        var sessions = pending();
        sessions.add({
            "start" => _startTime,
            "end" => Time.now().value(),
            "waves" => _waveTimes
        });
        Application.Storage.setValue(PENDING_KEY, sessions);
        _waveTimes = [] as Array<Number>;
    }

    //! The Water Lock equivalent: stop delivering touch events to the app so a wet screen
    //! cannot fire a phantom swipe-right and quit mid-session.
    //! ponytail: no device-level "Lock Device" — there is no API for it, so the physical
    //! buttons stay live by design (that is how you log a wave).
    private function setTouchEnabled(enabled as Boolean) as Void {
        if (!(WatchUi has :configureTouchEvents)) {
            return;
        }
        try {
            WatchUi.configureTouchEvents({:enabled => enabled});
        } catch (ex) {
            // Throws unless we are a foreground watch app. Buttons still work; carry on.
        }
    }

    private function buzz(durationMs as Number) as Void {
        if ((Attention has :vibrate) && System.getDeviceSettings().vibrateOn) {
            Attention.vibrate([new Attention.VibeProfile(75, durationMs)]);
        }
    }
}

class SyncListener extends Communications.ConnectionListener {

    private var _controller as SessionController;

    public function initialize(controller as SessionController) {
        ConnectionListener.initialize();
        _controller = controller;
    }

    public function onComplete() as Void {
        _controller.onSyncComplete();
    }

    public function onError() as Void {
        _controller.onSyncError();
    }
}
