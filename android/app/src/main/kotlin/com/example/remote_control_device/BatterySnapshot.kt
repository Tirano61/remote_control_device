package com.example.remote_control_device

import android.content.Intent
import android.os.BatteryManager

/**
 * One `ACTION_BATTERY_CHANGED`, reduced to what diagnostics reads: whether there is a battery,
 * its raw level and scale, and the charging status Android reports.
 *
 * The raw level and scale travel as they are; Dart turns them into a percentage (and decides
 * what an impossible pair means), so that rule lives in one place and is tested there.
 * Temperature, voltage, health and the plug type are left out on purpose: they change far more
 * often than anything diagnostics publishes, and leaving them out is what lets
 * [BatterySnapshotDeduplicator] drop the broadcasts that only carry them.
 *
 * ```text
 * { "present": true, "level": 78, "scale": 100, "status": "charging" }
 * ```
 *
 * `status` is one of `charging`, `discharging`, `notCharging`, `full`, `unknown`.
 */
data class BatterySnapshot(
    val present: Boolean,
    val level: Int,
    val scale: Int,
    val status: String,
) {
    fun toEvent(): Map<String, Any> = mapOf(
        "present" to present,
        "level" to level,
        "scale" to scale,
        "status" to status,
    )

    companion object {
        /** `-1`: what `getIntExtra` answers for an extra the broadcast does not carry. */
        const val MISSING = -1

        fun from(present: Boolean, level: Int, scale: Int, statusCode: Int): BatterySnapshot =
            BatterySnapshot(present, level, scale, statusName(statusCode))

        /**
         * Android's `BATTERY_STATUS_*` constants by name. Anything else — `UNKNOWN`, a value a
         * future release adds, a missing extra — is `unknown`, which Dart never publishes.
         */
        fun statusName(statusCode: Int): String = when (statusCode) {
            BatteryManager.BATTERY_STATUS_CHARGING -> "charging"
            BatteryManager.BATTERY_STATUS_DISCHARGING -> "discharging"
            BatteryManager.BATTERY_STATUS_NOT_CHARGING -> "notCharging"
            BatteryManager.BATTERY_STATUS_FULL -> "full"
            else -> "unknown"
        }

        /**
         * Reads the extras of an `ACTION_BATTERY_CHANGED`. A broadcast without `present` is taken
         * as having a battery: every device that has one sends it, and one that lacks it would
         * otherwise never report a level at all.
         */
        fun fromIntent(intent: Intent): BatterySnapshot = from(
            present = intent.getBooleanExtra(BatteryManager.EXTRA_PRESENT, true),
            level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, MISSING),
            scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, MISSING),
            statusCode = intent.getIntExtra(
                BatteryManager.EXTRA_STATUS,
                BatteryManager.BATTERY_STATUS_UNKNOWN,
            ),
        )
    }
}

/**
 * Lets a snapshot through only when it differs from the last one that went through.
 *
 * `ACTION_BATTERY_CHANGED` fires for every change of any of its extras — a tenth of a degree, a
 * few millivolts — which on some devices is every few seconds. Dart only hears about the ones
 * where something it reads changed.
 */
class BatterySnapshotDeduplicator {
    private var last: BatterySnapshot? = null

    /** [snapshot] if it is news, `null` if it repeats the previous one. */
    fun next(snapshot: BatterySnapshot): BatterySnapshot? {
        if (snapshot == last) return null
        last = snapshot
        return snapshot
    }

    /** Forget the previous snapshot: the next listener must hear the current state. */
    fun reset() {
        last = null
    }
}
