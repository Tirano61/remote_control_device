package com.example.remote_control_device

import android.os.BatteryManager
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Test

/**
 * Prompt 48: what `ACTION_BATTERY_CHANGED` becomes on its way to Dart. The percentage and what
 * counts as charging are decided in Dart (diagnostics tests); here, only the status names and
 * which broadcasts are news.
 */
class BatterySnapshotTest {

    @Test
    fun `every documented status has its own name`() {
        assertEquals("charging", BatterySnapshot.statusName(BatteryManager.BATTERY_STATUS_CHARGING))
        assertEquals("discharging", BatterySnapshot.statusName(BatteryManager.BATTERY_STATUS_DISCHARGING))
        assertEquals("notCharging", BatterySnapshot.statusName(BatteryManager.BATTERY_STATUS_NOT_CHARGING))
        assertEquals("full", BatterySnapshot.statusName(BatteryManager.BATTERY_STATUS_FULL))
        assertEquals("unknown", BatterySnapshot.statusName(BatteryManager.BATTERY_STATUS_UNKNOWN))
    }

    @Test
    fun `an undocumented or missing status is unknown`() {
        assertEquals("unknown", BatterySnapshot.statusName(0))
        assertEquals("unknown", BatterySnapshot.statusName(-1))
        assertEquals("unknown", BatterySnapshot.statusName(42))
    }

    @Test
    fun `the event carries the raw reading`() {
        val snapshot = BatterySnapshot.from(
            present = true,
            level = 78,
            scale = 100,
            statusCode = BatteryManager.BATTERY_STATUS_CHARGING,
        )
        assertEquals(
            mapOf("present" to true, "level" to 78, "scale" to 100, "status" to "charging"),
            snapshot.toEvent(),
        )
    }

    @Test
    fun `the first snapshot is always news`() {
        val deduplicator = BatterySnapshotDeduplicator()
        val first = snapshot(level = 50)
        assertSame(first, deduplicator.next(first))
    }

    @Test
    fun `a broadcast that only changed temperature or voltage is not news`() {
        val deduplicator = BatterySnapshotDeduplicator()
        deduplicator.next(snapshot(level = 50))
        // Same four values: what Android sends when something else in the broadcast moved.
        repeat(10) { assertNull(deduplicator.next(snapshot(level = 50))) }
    }

    @Test
    fun `a new level or a new status is news`() {
        val deduplicator = BatterySnapshotDeduplicator()
        deduplicator.next(snapshot(level = 50))

        val lower = snapshot(level = 49)
        assertSame(lower, deduplicator.next(lower))
        val plugged = snapshot(level = 49, status = BatteryManager.BATTERY_STATUS_CHARGING)
        assertSame(plugged, deduplicator.next(plugged))
        val full = snapshot(level = 100, status = BatteryManager.BATTERY_STATUS_FULL)
        assertSame(full, deduplicator.next(full))
        val removed = BatterySnapshot.from(false, 0, 100, BatteryManager.BATTERY_STATUS_UNKNOWN)
        assertSame(removed, deduplicator.next(removed))
    }

    @Test
    fun `after a reset the current state is news again`() {
        val deduplicator = BatterySnapshotDeduplicator()
        deduplicator.next(snapshot(level = 50))
        deduplicator.reset()
        val again = snapshot(level = 50)
        assertSame(again, deduplicator.next(again))
    }

    private fun snapshot(
        level: Int,
        status: Int = BatteryManager.BATTERY_STATUS_DISCHARGING,
    ) = BatterySnapshot.from(present = true, level = level, scale = 100, statusCode = status)
}
