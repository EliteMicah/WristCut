import Toybox.Application;
import Toybox.Lang;
import Toybox.Test;

//! The one runnable check on the session state machine: idle -> recording -> laps -> idle,
//! and the queue the sync button drains.
//! Build and run it with:
//!   monkeyc -f monkey.jungle -o bin/test.prg -y developer_key.der -d fenix847mm -t
//!   monkeydo bin/test.prg fenix847mm -t
(:test)
function sessionStateMachine(logger as Test.Logger) as Boolean {
    Application.Storage.clearValues();
    var controller = new $.SessionController();

    Test.assertEqualMessage(controller.isRecording(), false, "should start idle");
    Test.assertEqualMessage(controller.getWaveCount(), 0, "idle wave count should be 0");
    Test.assertEqualMessage(controller.getPendingCount(), 0, "nothing to sync yet");

    // A wave logged while idle must not be counted — DOWN only fires during a session.
    controller.logWave();
    Test.assertEqualMessage(controller.getWaveCount(), 0, "idle logWave must be a no-op");

    controller.start();
    Test.assertEqualMessage(controller.isRecording(), true, "start() should be recording");

    controller.logWave();
    controller.logWave();
    controller.logWave();
    Test.assertEqualMessage(controller.getWaveCount(), 3, "three DOWN presses = three laps");

    // A second start() while already recording must not reset the count.
    controller.start();
    Test.assertEqualMessage(controller.getWaveCount(), 3, "re-start must not clear waves");

    controller.end();
    Test.assertEqualMessage(controller.isRecording(), false, "end() should return to idle");
    Test.assertEqualMessage(controller.getPendingCount(), 1, "finished session queued for sync");

    // end() is called unconditionally from AppBase.onStop(), so it has to be safe when idle.
    controller.end();
    Test.assertEqualMessage(controller.isRecording(), false, "end() when idle is a no-op");
    Test.assertEqualMessage(controller.getPendingCount(), 1, "idle end() must not queue again");

    // A second session queues alongside the first instead of clobbering it.
    controller.start();
    controller.logWave();
    controller.end();
    Test.assertEqualMessage(controller.getPendingCount(), 2, "sessions accumulate until synced");

    // A session with no waves has nothing to send — the FIT file already holds the track.
    controller.start();
    controller.end();
    Test.assertEqualMessage(controller.getPendingCount(), 2, "empty session is not queued");

    Application.Storage.clearValues();
    return true;
}

//! The out-of-view alert: the wedge geometry and the dwell / repeat / cap rule around it. The GPS
//! fixes themselves only exist on hardware, so this is the half that can be checked here.
(:test)
function outOfViewAlert(logger as Test.Logger) as Boolean {
    var controller = new $.SessionController();
    // Camera looking due west with a 60 degree wedge. One metre of latitude, in degrees.
    var m = 1.0d / 111320.0d;
    var lat = 33.0d;
    var lon = -117.0d;

    Test.assertEqualMessage(controller.isOutside(lat, lon, 270.0d, 30.0d, lat, lon - (120 * m)),
                            false, "100m west is dead centre");
    Test.assertEqualMessage(controller.isOutside(lat, lon, 270.0d, 30.0d, lat + (100 * m), lon),
                            true, "100m north is 90 degrees off axis");
    Test.assertEqualMessage(controller.isOutside(lat, lon, 270.0d, 30.0d, lat, lon + (120 * m)),
                            true, "behind the camera");
    Test.assertEqualMessage(controller.isOutside(lat, lon, 270.0d, 30.0d, lat + (5 * m), lon),
                            false, "too close to judge");
    Test.assertEqualMessage(controller.isOutside(lat, lon, 270.0d, 30.0d, lat + 1.0d, lon),
                            false, "another beach entirely");
    // Heading 350 with the surfer at bearing 10 is 20 degrees off, inside the wedge.
    Test.assertEqualMessage(controller.isOutside(lat, lon, 350.0d, 30.0d, lat + (100 * m), lon + (21 * m)),
                            false, "wedge wraps across north");

    var t = 1000000;
    Test.assertEqualMessage(controller.noteFix(true, t), false, "no alert on the first fix out");
    Test.assertEqualMessage(controller.noteFix(true, t + 9), false, "dwell not met");
    Test.assertEqualMessage(controller.noteFix(true, t + 10), true, "dwell met");
    Test.assertEqualMessage(controller.noteFix(true, t + 30), false, "inside the repeat gap");
    Test.assertEqualMessage(controller.noteFix(true, t + 70), true, "reminder while still out");
    Test.assertEqualMessage(controller.noteFix(true, t + 130), true, "third and last");
    Test.assertEqualMessage(controller.noteFix(true, t + 190), false, "capped while still out");
    Test.assertEqualMessage(controller.noteFix(true, t + 400), false, "still capped");
    Test.assertEqualMessage(controller.noteFix(false, t + 410), false, "back in frame resets the cap");
    Test.assertEqualMessage(controller.noteFix(true, t + 465), false, "dwell restarts");
    Test.assertEqualMessage(controller.noteFix(true, t + 475), true, "second excursion alerts");
    return true;
}
