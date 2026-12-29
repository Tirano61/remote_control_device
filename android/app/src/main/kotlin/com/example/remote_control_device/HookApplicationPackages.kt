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
        "com.balanzashook.feedmanga",
        "com.darioramirez.st456_administrador",
        "com.dramirez.agropen_hook",
        "com.dramirez.balanzagarra",
        "com.dramirez.certificaciones",
        "com.dramirez.cuatroplatosejes",
        "com.dramirez.g1.ble",
        "com.dramirez.h1_elite",
        "com.dramirez.haciendawifi",
        "com.dramirez.hookgpsscan",
        "com.dramirez.jaguar2",
        "com.dramirez.jaguarakron",
        "com.dramirez.jaguarbleombu",
        "com.dramirez.jaguarblewifi",
        "com.dramirez.nueveplatoscestari",
        "com.dramirez.st.remoto",
        "com.dramirez.st407administrador",
        "com.dramirez.st457_wifi",
        "com.dramirez.st7mixer",
        "com.dramirez.st_hacienda_palermo",
        "com.dramirez.stonemixer",
        "com.dramirez.tg30arg",
        "com.dramirez.yaguar",
        "com.example.dramirez.garrraspuertoserie",
        "com.example.garra_ble_flutter_apk",
        "com.example.rotoenfardadora_ble_wifi",
        "st455.wifi_celdainalambricaysmarttv",
    )
}
