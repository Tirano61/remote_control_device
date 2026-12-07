package com.example.remote_control_device

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * Prompt 46: which default-network callbacks reach Dart. Android's own callback order is the
 * one `ConnectivityManager` documents (onAvailable, then onCapabilitiesChanged, possibly many
 * times, then onLost); what the T10A actually sends is checked on the tablet, not here.
 */
class NetworkAvailabilityTrackerTest {

    private val wifi = 100L
    private val otherWifi = 101L

    @Test
    fun `the replay Android makes on registration is not news`() {
        val tracker = NetworkAvailabilityTracker()
        val watch = tracker.start(activeNetwork = wifi, activeValidated = true)

        assertNull(tracker.onAvailable(watch, wifi))
        assertNull(tracker.onCapabilitiesChanged(watch, wifi, nowValidated = true))
    }

    @Test
    fun `Wi-Fi going and coming back is lost, available, validated`() {
        val tracker = NetworkAvailabilityTracker()
        val watch = tracker.start(activeNetwork = wifi, activeValidated = true)

        assertEquals(NetworkAvailabilityChange.LOST, tracker.onLost(watch, wifi))
        assertEquals(NetworkAvailabilityChange.AVAILABLE, tracker.onAvailable(watch, otherWifi))
        assertNull(tracker.onCapabilitiesChanged(watch, otherWifi, nowValidated = false))
        assertEquals(
            NetworkAvailabilityChange.VALIDATED,
            tracker.onCapabilitiesChanged(watch, otherWifi, nowValidated = true),
        )
    }

    @Test
    fun `signal-strength updates of a validated network say nothing`() {
        val tracker = NetworkAvailabilityTracker()
        val watch = tracker.start(activeNetwork = null, activeValidated = false)
        assertEquals(NetworkAvailabilityChange.AVAILABLE, tracker.onAvailable(watch, wifi))
        assertEquals(
            NetworkAvailabilityChange.VALIDATED,
            tracker.onCapabilitiesChanged(watch, wifi, nowValidated = true),
        )

        repeat(20) { assertNull(tracker.onCapabilitiesChanged(watch, wifi, nowValidated = true)) }
    }

    @Test
    fun `losing validation is not reported, and gaining it again is`() {
        val tracker = NetworkAvailabilityTracker()
        val watch = tracker.start(activeNetwork = wifi, activeValidated = true)

        assertNull(tracker.onCapabilitiesChanged(watch, wifi, nowValidated = false))
        assertEquals(
            NetworkAvailabilityChange.VALIDATED,
            tracker.onCapabilitiesChanged(watch, wifi, nowValidated = true),
        )
    }

    @Test
    fun `capabilities of a network never announced count as its arrival`() {
        val tracker = NetworkAvailabilityTracker()
        val watch = tracker.start(activeNetwork = null, activeValidated = false)

        assertEquals(
            NetworkAvailabilityChange.VALIDATED,
            tracker.onCapabilitiesChanged(watch, wifi, nowValidated = true),
        )
        assertNull(tracker.onAvailable(watch, wifi))
    }

    @Test
    fun `a network taking over from another is available without a lost`() {
        val tracker = NetworkAvailabilityTracker()
        val watch = tracker.start(activeNetwork = wifi, activeValidated = true)

        assertEquals(NetworkAvailabilityChange.AVAILABLE, tracker.onAvailable(watch, otherWifi))
        // The old one going afterwards is not the default any more.
        assertNull(tracker.onLost(watch, wifi))
    }

    @Test
    fun `a lost repeated, or for a network that is not current, is dropped`() {
        val tracker = NetworkAvailabilityTracker()
        val watch = tracker.start(activeNetwork = wifi, activeValidated = true)

        assertNull(tracker.onLost(watch, otherWifi))
        assertEquals(NetworkAvailabilityChange.LOST, tracker.onLost(watch, wifi))
        assertNull(tracker.onLost(watch, wifi))
    }

    @Test
    fun `callbacks of an ended watch are dropped`() {
        val tracker = NetworkAvailabilityTracker()
        val first = tracker.start(activeNetwork = wifi, activeValidated = true)
        tracker.stop()

        assertNull(tracker.onLost(first, wifi))
        assertNull(tracker.onAvailable(first, otherWifi))

        val second = tracker.start(activeNetwork = null, activeValidated = false)
        assertNull(tracker.onAvailable(first, otherWifi))
        assertEquals(NetworkAvailabilityChange.AVAILABLE, tracker.onAvailable(second, otherWifi))
    }

    @Test
    fun `nothing is reported while nothing is watched`() {
        val tracker = NetworkAvailabilityTracker()

        assertNull(tracker.onAvailable(0, wifi))
        assertNull(tracker.onCapabilitiesChanged(0, wifi, nowValidated = true))
        assertNull(tracker.onLost(0, wifi))
    }
}
