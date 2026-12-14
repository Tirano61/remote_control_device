package com.example.remote_control_device

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel

/**
 * Tells Dart the battery level and charging status, for the diagnostics the tablet publishes
 * (`POST /device/diagnostics`, Prompt 48). Informative only: nothing here authorises, starts or
 * stops anything.
 *
 * Event-driven: a receiver for `ACTION_BATTERY_CHANGED` registered while Dart listens and
 * unregistered when it stops. No polling, no timer, no wake-up of its own, no permission — the
 * broadcast is sticky and protected, so registering hands back the current state at once and
 * only the system can send it. It lives as long as the process does: when Android stops the
 * process nothing is watched, and nothing here asks to be woken.
 *
 * Every event is a [BatterySnapshot] map, sent only when it differs from the previous one
 * ([BatterySnapshotDeduplicator]); the first after each listen is always sent.
 */
class BatteryStatusChannel(private val context: Context) : EventChannel.StreamHandler {

    private var channel: EventChannel? = null
    private var sink: EventChannel.EventSink? = null
    private var receiver: BroadcastReceiver? = null
    private val deduplicator = BatterySnapshotDeduplicator()

    fun attachTo(messenger: BinaryMessenger) {
        detach()
        channel = EventChannel(messenger, CHANNEL_NAME).also { it.setStreamHandler(this) }
    }

    fun detach() {
        stopWatching()
        sink = null
        channel?.setStreamHandler(null)
        channel = null
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        sink = events
        startWatching()
    }

    override fun onCancel(arguments: Any?) {
        stopWatching()
        sink = null
    }

    private fun startWatching() {
        stopWatching()
        deduplicator.reset()
        // Delivered on the main thread, where the sink lives.
        val batteryReceiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                report(BatterySnapshot.fromIntent(intent))
            }
        }
        val filter = IntentFilter(Intent.ACTION_BATTERY_CHANGED)
        val current = try {
            // A protected system broadcast: NOT_EXPORTED still receives it, and nothing but the
            // system can send it anyway.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                context.registerReceiver(batteryReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                context.registerReceiver(batteryReceiver, filter)
            }
        } catch (error: RuntimeException) {
            // Dart simply never hears anything and publishes without the battery.
            Log.w(TAG, "cannot watch the battery: ${error.javaClass.simpleName}")
            return
        }
        receiver = batteryReceiver
        // The sticky broadcast: the state right now. The receiver gets it too; the deduplicator
        // makes that a single event.
        current?.let { report(BatterySnapshot.fromIntent(it)) }
    }

    private fun stopWatching() {
        val registered = receiver ?: return
        receiver = null
        try {
            context.unregisterReceiver(registered)
        } catch (error: IllegalArgumentException) {
            // Already unregistered.
        }
    }

    private fun report(snapshot: BatterySnapshot) {
        val news = deduplicator.next(snapshot) ?: return
        Log.i(
            TAG,
            "battery ${news.level}/${news.scale} ${news.status}" +
                if (news.present) "" else " (no battery)",
        )
        sink?.success(news.toEvent())
    }

    companion object {
        const val CHANNEL_NAME = "remote_control_device/battery"
        private const val TAG = "RemoteControlBattery"
    }
}
