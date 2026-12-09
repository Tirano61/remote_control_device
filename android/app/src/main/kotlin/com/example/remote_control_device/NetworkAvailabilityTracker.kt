package com.example.remote_control_device

/**
 * What Dart is told about Android's default network: a hint that a reconnection attempt may now
 * succeed, never more. See [NetworkAvailabilityChannel].
 */
enum class NetworkAvailabilityChange(val wireName: String) {
    /** A default network appeared: Wi-Fi associated and configured, or another one took over. */
    AVAILABLE("available"),

    /** The default network passed Android's own internet check (`NET_CAPABILITY_VALIDATED`). */
    VALIDATED("validated"),

    /** There is no default network any more. */
    LOST("lost"),
}

/**
 * Decides which `ConnectivityManager.NetworkCallback` calls are news for Dart.
 *
 * Plain Kotlin, no Android types, so it runs on the JVM: networks are identified by their
 * `Network.getNetworkHandle()`, and every call is made on one thread (the channel posts them to
 * the main looper).
 *
 * The callbacks are noisy. A capability change arrives for every signal-strength step, and
 * registering a default-network callback replays the current network straight away. Only three
 * things are reported:
 *
 * ```text
 * a default network that was not the current one     AVAILABLE
 * the current one becoming validated                  VALIDATED   (once per network)
 * the current one going, with nothing replacing it     LOST
 * ```
 *
 * Each watch has a number ([watch]). The channel stamps every callback with the watch it was
 * registered under, and a callback of an earlier watch — Android may still deliver one after
 * `unregisterNetworkCallback` — is dropped here.
 */
class NetworkAvailabilityTracker {

    /** The current watch; `0` while nothing is watched. */
    var watch: Int = 0
        private set

    private var lastWatch = 0
    private var current: Long? = null
    private var validated = false

    /**
     * Starts a new watch from what is known right now, so the replay Android makes on
     * registration is recognised as old news. Returns the watch number to stamp callbacks with.
     */
    fun start(activeNetwork: Long?, activeValidated: Boolean): Int {
        watch = ++lastWatch
        current = activeNetwork
        validated = activeNetwork != null && activeValidated
        return watch
    }

    /** Ends the watch: whatever arrives for it from now on is dropped. */
    fun stop() {
        watch = 0
        current = null
        validated = false
    }

    fun onAvailable(watch: Int, network: Long): NetworkAvailabilityChange? {
        if (!isCurrent(watch) || current == network) return null
        current = network
        validated = false
        return NetworkAvailabilityChange.AVAILABLE
    }

    fun onCapabilitiesChanged(watch: Int, network: Long, nowValidated: Boolean): NetworkAvailabilityChange? {
        if (!isCurrent(watch)) return null
        if (current != network) {
            // Capabilities of a default network whose onAvailable never reached us: it is new.
            current = network
            validated = nowValidated
            return if (nowValidated) NetworkAvailabilityChange.VALIDATED else NetworkAvailabilityChange.AVAILABLE
        }
        if (nowValidated == validated) return null
        validated = nowValidated
        // Losing validation is not a reason to try anything; gaining it is.
        return if (nowValidated) NetworkAvailabilityChange.VALIDATED else null
    }

    fun onLost(watch: Int, network: Long): NetworkAvailabilityChange? {
        if (!isCurrent(watch) || current != network) return null
        current = null
        validated = false
        return NetworkAvailabilityChange.LOST
    }

    private fun isCurrent(watch: Int) = watch != 0 && watch == this.watch
}
