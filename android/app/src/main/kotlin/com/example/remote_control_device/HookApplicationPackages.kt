package com.example.remote_control_device

/**
 * The Balanzas Hook applications this version of Asistencia remota checks: the ones it reports
 * with `PUT /device/applications`, and the only ones it ever asks Android about.
 *
 * Each one must also be declared in `<queries>` in AndroidManifest.xml. From Android 11, asking
 * about a package that is not declared answers "not found" even when it is installed, and that
 * would be reported as a missing application. And each one must be in the backend's catalog, or
 * the backend refuses the whole inventory. Gradle stops the build and
 * `application_catalog_files_test.dart` fails when the three differ.
 *
 * Commercial names are the backend's; there is none here. How to add a package:
 * docs/applications/APPLICATION_INVENTORY.md.
 */
object HookApplicationPackages {
    val ids: List<String> = listOf(
        "com.dramirez.agropen_hook",
        "com.dramirez.haciendawifi",
        "com.dramirez.jaguar2",
        "com.dramirez.jaguarblewifi",
        "com.dramirez.nueveplatoscestari",
        "com.dramirez.st.remoto",
        "com.dramirez.st7mixer",
        "com.dramirez.st_hacienda_palermo",
        "com.dramirez.yaguar",
    )
}
