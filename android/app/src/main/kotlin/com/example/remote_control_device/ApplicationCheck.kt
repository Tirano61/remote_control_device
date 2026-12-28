package com.example.remote_control_device

import android.content.pm.PackageManager

/** The version Android reports for an installed package. */
data class InstalledVersion(val name: String?, val code: Long)

/**
 * What asking Android about one package told us. Three answers, never two: a query that failed
 * says nothing about whether the application is there, and must not be mistaken for its absence.
 *
 * ```text
 * { "packageId": "…", "status": "installed", "versionName": "3.4.1", "versionCode": "18" }
 * { "packageId": "…", "status": "notDetected" }
 * { "packageId": "…", "status": "failed" }
 * ```
 */
sealed interface ApplicationCheck {
    val packageId: String

    fun toMap(): Map<String, Any?>

    data class Installed(override val packageId: String, val version: InstalledVersion) :
        ApplicationCheck {
        override fun toMap(): Map<String, Any?> = mapOf(
            "packageId" to packageId,
            "status" to "installed",
            "versionName" to version.name,
            // Text, as the contract asks: a long does not always fit in a JSON number.
            "versionCode" to version.code.toString(),
        )
    }

    data class NotDetected(override val packageId: String) : ApplicationCheck {
        override fun toMap(): Map<String, Any?> =
            mapOf("packageId" to packageId, "status" to "notDetected")
    }

    data class Failed(override val packageId: String) : ApplicationCheck {
        override fun toMap(): Map<String, Any?> =
            mapOf("packageId" to packageId, "status" to "failed")
    }

    companion object {
        /**
         * Asks [query] about each of [packageIds]. Only `NameNotFoundException` means "not
         * there"; anything else it throws is a failed query, and the others are still asked.
         */
        fun all(
            packageIds: List<String>,
            query: (String) -> InstalledVersion,
        ): List<ApplicationCheck> = packageIds.map { packageId ->
            try {
                Installed(packageId, query(packageId))
            } catch (_: PackageManager.NameNotFoundException) {
                NotDetected(packageId)
            } catch (_: RuntimeException) {
                Failed(packageId)
            }
        }
    }
}
