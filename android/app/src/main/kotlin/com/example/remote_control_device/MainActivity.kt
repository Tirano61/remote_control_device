package com.example.remote_control_device

import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

/**
 * The Flutter activity, and a place to register channels — nothing more.
 *
 * It registers the bridges for screen capture, for the accessibility service, for the default
 * network's comings and goings ([NetworkAvailabilityChannel]), for the battery the diagnostics
 * report ([BatteryStatusChannel]) and for the Balanzas Hook applications that are installed
 * ([ApplicationInventoryChannel]). They are wired here because this is where a `BinaryMessenger` first exists, and they are unwired again when
 * the engine goes, so a handler never outlives the engine it answers on.
 *
 * Two contexts, on purpose. The consent dialog needs *this* activity — it is shown with
 * `startActivityForResult`, and its answer comes back through [onActivityResult]. Everything
 * else gets `applicationContext`: the service and the capture outlive any single activity —
 * the user is expected to leave the app while their screen is shared — and tying them to one
 * that may be gone by the time they are stopped would be a leak at best.
 */
class MainActivity : FlutterActivity() {

    private var mediaProjectionChannel: MediaProjectionChannel? = null
    private var remoteControlChannel: RemoteControlAccessibilityChannel? = null
    private var networkAvailabilityChannel: NetworkAvailabilityChannel? = null
    private var batteryStatusChannel: BatteryStatusChannel? = null
    private var applicationInventoryChannel: ApplicationInventoryChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        mediaProjectionChannel = MediaProjectionChannel(
            applicationContext,
            ScreenCaptureConsentRequester(this),
        ).also {
            it.attachTo(flutterEngine.dartExecutor.binaryMessenger)
        }
        remoteControlChannel = RemoteControlAccessibilityChannel(
            applicationContext,
            RemoteControlAccessibilityService.availability,
        ).also {
            it.attachTo(flutterEngine.dartExecutor.binaryMessenger)
        }
        networkAvailabilityChannel = NetworkAvailabilityChannel(applicationContext).also {
            it.attachTo(flutterEngine.dartExecutor.binaryMessenger)
        }
        batteryStatusChannel = BatteryStatusChannel(applicationContext).also {
            it.attachTo(flutterEngine.dartExecutor.binaryMessenger)
        }
        applicationInventoryChannel = ApplicationInventoryChannel(applicationContext).also {
            it.attachTo(flutterEngine.dartExecutor.binaryMessenger)
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        applicationInventoryChannel?.detach()
        applicationInventoryChannel = null
        batteryStatusChannel?.detach()
        batteryStatusChannel = null
        networkAvailabilityChannel?.detach()
        networkAvailabilityChannel = null
        remoteControlChannel?.detach()
        remoteControlChannel = null
        mediaProjectionChannel?.detach()
        mediaProjectionChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    /**
     * Back with nothing left to go back to: to the background, like Home, never the end of the
     * activity. The engine goes with the activity, and with it the socket, the capture and the
     * assistance: one Back, the user's or the technician's, would end the session.
     *
     * It is what Android itself does since Android 12 with an application opened from its icon.
     * The two ways in which it did not happen here:
     *
     * - this one, Flutter's (Android 15 and earlier, where Back goes through Flutter): its
     *   default is `finish()`;
     * - [finishAfterTransition], Android's (16, where this activity's Back no longer goes through
     *   Flutter): what it calls when the application was opened by something else than the icon.
     *
     * A screen or a dialog above the first one is closed by Flutter and never gets here. If the
     * task cannot be moved, the default stays. See docs/remote_session/LIFECYCLE.md.
     */
    override fun popSystemNavigator(): Boolean = moveTaskToBack(true)

    /** Back again, through Android's own route: see [popSystemNavigator]. */
    override fun finishAfterTransition() {
        if (!moveTaskToBack(true)) super.finishAfterTransition()
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        // The consent dialog's answer is ours; everything else is the plugins'.
        if (mediaProjectionChannel?.onActivityResult(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }
}
