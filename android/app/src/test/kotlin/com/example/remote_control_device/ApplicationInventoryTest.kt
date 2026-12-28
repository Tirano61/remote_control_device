package com.example.remote_control_device

import android.content.Intent
import android.content.pm.PackageManager
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element

class ApplicationInventoryTest {

    @Test
    fun `installed, not detected and failed are three different answers`() {
        val checks = ApplicationCheck.all(listOf("a.installed", "a.missing", "a.broken", "a.last")) {
            when (it) {
                "a.missing" -> throw PackageManager.NameNotFoundException()
                "a.broken" -> throw SecurityException()
                else -> InstalledVersion("3.4.1", 18)
            }
        }

        assertEquals(
            listOf(
                ApplicationCheck.Installed("a.installed", InstalledVersion("3.4.1", 18)),
                ApplicationCheck.NotDetected("a.missing"),
                ApplicationCheck.Failed("a.broken"),
                // A failure does not stop the others from being asked.
                ApplicationCheck.Installed("a.last", InstalledVersion("3.4.1", 18)),
            ),
            checks,
        )
    }

    @Test
    fun `what crosses to Dart`() {
        assertEquals(
            mapOf(
                "packageId" to "a.b",
                "status" to "installed",
                "versionName" to null,
                "versionCode" to "9223372036854775807",
            ),
            ApplicationCheck.Installed("a.b", InstalledVersion(null, Long.MAX_VALUE)).toMap(),
        )
        assertEquals(
            mapOf("packageId" to "a.b", "status" to "notDetected"),
            ApplicationCheck.NotDetected("a.b").toMap(),
        )
        assertEquals(
            mapOf("packageId" to "a.b", "status" to "failed"),
            ApplicationCheck.Failed("a.b").toMap(),
        )
    }

    @Test
    fun `only changes of our packages count, and an update is not a removal`() {
        val ours = "com.dramirez.jaguar2"
        fun relevant(action: String, packageId: String?, replacing: Boolean = false) =
            ApplicationInventoryChannel.isRelevantChange(action, packageId, replacing)

        assertTrue(relevant(Intent.ACTION_PACKAGE_ADDED, ours))
        assertTrue(relevant(Intent.ACTION_PACKAGE_REMOVED, ours))
        assertTrue(relevant(Intent.ACTION_PACKAGE_REPLACED, ours))
        assertTrue(relevant(Intent.ACTION_PACKAGE_ADDED, ours, replacing = true))
        assertFalse(relevant(Intent.ACTION_PACKAGE_REMOVED, ours, replacing = true))
        assertFalse(relevant(Intent.ACTION_PACKAGE_ADDED, "com.example.other"))
        assertFalse(relevant(Intent.ACTION_PACKAGE_ADDED, null))
    }

    @Test
    fun `the manifest declares exactly the packages that are checked, and no broad access`() {
        val manifest = DocumentBuilderFactory.newInstance().newDocumentBuilder()
            .parse(File("src/main/AndroidManifest.xml"))
        fun names(tag: String, parent: String): List<String> {
            val nodes = manifest.getElementsByTagName(tag)
            return (0 until nodes.length).map { nodes.item(it) as Element }
                .filter { it.parentNode.nodeName == parent }
                .map { it.getAttribute("android:name") }
        }

        assertEquals(HookApplicationPackages.ids, names("package", "queries"))
        assertEquals(HookApplicationPackages.ids.toSet().size, HookApplicationPackages.ids.size)
        assertFalse(
            names("uses-permission", "manifest").any { it.endsWith("QUERY_ALL_PACKAGES") },
        )
    }
}
