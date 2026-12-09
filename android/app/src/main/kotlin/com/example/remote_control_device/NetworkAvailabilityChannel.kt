package com.example.remote_control_device

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel

/**
 * Tells Dart when Android's default network comes and goes, so the `/devices` socket can try
 * again as soon as there is a network to try on instead of waiting out its reconnection backoff
 * (R1 of the Prompt 44 audit).
 *
 * A hint and nothing else. A network that is available — or even validated by Android's own
 * check — says nothing about whether the backend can be reached, and nothing at all about the
 * remote session: Dart only uses it to start a connection attempt earlier, and the attempt, the
 * handshake and the REST read that follows decide everything they decided before.
 *
 * Event-driven: `registerDefaultNetworkCallback` while Dart listens, unregistered when it stops.
 * No polling, no wake-ups of its own. Every event is a map:
 *
 * ```text
 * { "change": "available" | "validated" | "lost", "elapsedRealtimeMs": <CLOCK_BOOTTIME ms> }
 * ```
 *
 * Which callbacks become events is [NetworkAvailabilityTracker]'s decision. Below Android 7.0
 * (no default-network callback) nothing is ever sent, and Dart keeps its old behaviour.
 */
class NetworkAvailabilityChannel(private val context: Context) : EventChannel.StreamHandler {

    private var channel: EventChannel? = null
    private var sink: EventChannel.EventSink? = null
    private var callback: ConnectivityManager.NetworkCallback? = null
    private val tracker = NetworkAvailabilityTracker()
    private val mainThread = Handler(Looper.getMainLooper())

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
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return
        val connectivity = context.getSystemService(ConnectivityManager::class.java) ?: return
        val active = connectivity.activeNetwork
        val activeValidated = active != null &&
            connectivity.getNetworkCapabilities(active)
                ?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true
        val watch = tracker.start(active?.networkHandle, activeValidated)

        // Android calls these on a thread of its own; the tracker and the sink live on main.
        val networkCallback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                val handle = network.networkHandle
                mainThread.post { report(tracker.onAvailable(watch, handle)) }
            }

            override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
                val handle = network.networkHandle
                val validated = capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
                mainThread.post { report(tracker.onCapabilitiesChanged(watch, handle, validated)) }
            }

            override fun onLost(network: Network) {
                val handle = network.networkHandle
                mainThread.post { report(tracker.onLost(watch, handle)) }
            }
        }
        try {
            connectivity.registerDefaultNetworkCallback(networkCallback)
            callback = networkCallback
            Log.i(TAG, "watching the default network (active: ${active != null}, validated: $activeValidated)")
        } catch (error: RuntimeException) {
            // Too many callbacks registered by this app, or a missing permission. Dart simply
            // never hears anything and keeps the transport's own backoff.
            tracker.stop()
            Log.w(TAG, "cannot watch the default network: ${error.javaClass.simpleName}")
        }
    }

    private fun stopWatching() {
        val registered = callback ?: return
        callback = null
        tracker.stop()
        try {
            context.getSystemService(ConnectivityManager::class.java)?.unregisterNetworkCallback(registered)
        } catch (error: IllegalArgumentException) {
            // Already unregistered.
        }
    }

    private fun report(change: NetworkAvailabilityChange?) {
        if (change == null) return
        val at = SystemClock.elapsedRealtime()
        Log.i(TAG, "default network ${change.wireName} (elapsedRealtime $at ms)")
        sink?.success(mapOf("change" to change.wireName, "elapsedRealtimeMs" to at))
    }

    companion object {
        const val CHANNEL_NAME = "remote_control_device/network_availability"
        private const val TAG = "RemoteControlNetwork"
    }
}
