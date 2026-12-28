import java.security.KeyStore
import java.security.cert.X509Certificate
import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Production signing. The keystore and its passwords belong to whoever publishes the
// application: android/key.properties is never versioned, and neither is anything read from it
// ever printed. Absent on a development machine, which is fine: only production needs it.
// See docs/ANDROID_PRODUCTION_BUILD.md.
val keyPropertiesFile: File = rootProject.file("key.properties")
val keyProperties = Properties().apply {
    if (keyPropertiesFile.isFile) keyPropertiesFile.inputStream().use { load(it) }
}

fun keyProperty(name: String): String? = keyProperties.getProperty(name)?.takeIf { it.isNotBlank() }

android {
    // The package of the Kotlin classes and of R, the same in every flavor. It is not the
    // application id: that one is below, and is what Android tells installations apart by.
    namespace = "com.example.remote_control_device"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        // Left incomplete when key.properties is, and never filled with anything else: the
        // checks at the end of this file stop the build.
        create("production") {
            storeFile = keyProperty("storeFile")?.let { file(it) }
            storePassword = keyProperty("storePassword")
            keyAlias = keyProperty("keyAlias")
            keyPassword = keyProperty("keyPassword")
        }
    }

    // Three applications that can live on the same tablet, each with its own storage, Keystore
    // keys and enrollment.
    flavorDimensions += "environment"
    productFlavors {
        // Also the flavor Flutter uses when none is given (default-flavor in pubspec.yaml).
        create("development") {
            dimension = "environment"
            isDefault = true
            // Unchanged since before the flavors existed, like its signature: an installed
            // development application is updated in place and keeps its enrollment.
            applicationId = "com.example.remote_control_device"
            signingConfig = signingConfigs.getByName("debug")
        }
        // The copy installed to try something on a tablet without touching the other two. A
        // flavor and not an edited applicationId: Gradle writes it to directories of its own
        // (labDebug), so it never replaces the development outputs that the tests read.
        create("lab") {
            dimension = "environment"
            applicationId = "com.example.remote_control_device.lab"
            signingConfig = signingConfigs.getByName("debug")
        }
        create("production") {
            dimension = "environment"
            applicationId = "ar.com.balanzashook.remotecontrol"
            signingConfig = signingConfigs.getByName("production")
        }
    }

    buildTypes {
        release {
            // No signingConfig on purpose: it would win over the flavor's. The flavor decides.
        }
    }

    testOptions {
        // Log and ContextWrapper are stubs on the JVM, and the channel bridge touches both.
        unitTests.isReturnDefaultValues = true
    }
}

androidComponents {
    // Production exists in release only. The debug and profile build types are signed with the
    // debug key and are debuggable or profileable, and none of that may carry its id.
    beforeVariants(selector().withFlavor("environment" to "production")) { variant ->
        variant.enable = variant.buildType == "release"
    }
}

flutter {
    source = "../.."
}

dependencies {
    // The screen capturer (ScreenCapturer.kt) is an org.webrtc.VideoCapturer. flutter_webrtc
    // ships libwebrtc as an `implementation` dependency, so it is in the APK but not on this
    // module's compile classpath. compileOnly, and the plugin's exact version: the classes that
    // run are the plugin's own copy, and the two must be the same library.
    compileOnly("io.github.webrtc-sdk:android:150.7871.01")

    // JVM unit tests for the capture geometry (src/test).
    testImplementation("junit:junit:4.13.2")
}

// ---------------------------------------------------------------------------------------------
// What may be packaged. Checked once the task graph is known and before any task runs, so a
// wrong build says why in seconds and leaves no APK behind.
//
// The messages are plain ASCII: Gradle's output goes through the flutter tool, which does not
// always agree with Windows on the encoding.
// ---------------------------------------------------------------------------------------------

/**
 * The only backend a production APK may talk to. An exact value, because "any https:// URL"
 * would let a development tunnel through. The same as config/production.json and as
 * AppConfig.productionBackendBaseUrl; production_build_files_test.dart keeps the three equal.
 */
val productionBackendBaseUrl = "https://api-soporte.balanzashook.com.ar"

/** The defines of `--dart-define` and `--dart-define-from-file`, as the flutter tool hands them over. */
fun dartDefines(): Map<String, String> =
    (findProperty("dart-defines") as String?).orEmpty()
        .split(",")
        .filter { it.isNotEmpty() }
        .map { String(Base64.getDecoder().decode(it), Charsets.UTF_8) }
        .associate { it.substringBefore("=") to it.substringAfter("=", "") }

fun productionDefineProblems(defines: Map<String, String>): List<String> {
    val problems = mutableListOf<String>()

    val environment = defines["APP_ENVIRONMENT"]
    if (environment != "production") {
        problems += "APP_ENVIRONMENT tiene que ser production" +
            if (environment == null) " y no se indico ninguno." else ", no \"$environment\"."
    }

    val backend = defines["BACKEND_BASE_URL"]
    if (backend != productionBackendBaseUrl) {
        problems += "BACKEND_BASE_URL tiene que ser $productionBackendBaseUrl" +
            if (backend == null) " y no se indico ninguna." else ", no \"$backend\"."
    }

    // Whatever is compiled in can be read out of the APK. The ICE servers and their temporary
    // credentials come from the backend for each session. Names only: a value might be a secret.
    val unknown = defines.keys.filter {
        it != "APP_ENVIRONMENT" && it != "BACKEND_BASE_URL" && !it.startsWith("FLUTTER_")
    }
    if (unknown.isNotEmpty()) {
        problems += "Defines que produccion no admite: ${unknown.sorted().joinToString()}."
    }
    return problems
}

fun productionSigningProblems(): List<String> {
    if (!keyPropertiesFile.isFile) {
        return listOf("Falta android/key.properties (plantilla: android/key.properties.example).")
    }
    val missing = listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
        .filter { keyProperty(it) == null }
    if (missing.isNotEmpty()) {
        return listOf("En android/key.properties falta: ${missing.joinToString()}.")
    }

    val storeFile = file(keyProperty("storeFile")!!)
    if (!storeFile.isFile) return listOf("El storeFile de android/key.properties no existe: $storeFile")

    // Only the kind of failure is reported, never the exception's text.
    val keyStore = try {
        KeyStore.getInstance(storeFile, keyProperty("storePassword")!!.toCharArray())
    } catch (error: Exception) {
        return listOf(
            "No se pudo abrir el keystore (${error.javaClass.simpleName}): " +
                "storePassword incorrecta o archivo invalido.",
        )
    }
    val alias = keyProperty("keyAlias")!!
    if (!keyStore.isKeyEntry(alias)) {
        return listOf("El keyAlias de android/key.properties no es una clave de ese keystore.")
    }
    try {
        keyStore.getKey(alias, keyProperty("keyPassword")!!.toCharArray())
    } catch (error: Exception) {
        return listOf("keyPassword no abre la clave (${error.javaClass.simpleName}).")
    }

    val certificate = keyStore.getCertificate(alias) as X509Certificate
    return buildList {
        if (certificate.subjectX500Principal.name.contains("CN=Android Debug")) {
            add("El keystore configurado es el de debug de Android, que no sirve para produccion.")
        }
        try {
            certificate.checkValidity()
        } catch (error: Exception) {
            add("El certificado de firma no esta vigente (${error.javaClass.simpleName}).")
        }
    }
}

/** Any other application built with the production configuration is a mistake, not a choice. */
fun developmentDefineProblems(defines: Map<String, String>, flavor: String): List<String> {
    val environment = defines["APP_ENVIRONMENT"].orEmpty()
    if (environment.isEmpty() || environment == "development") return emptyList()
    return listOf(
        "APP_ENVIRONMENT=$environment no corresponde al flavor $flavor. " +
            "Para produccion falta --flavor production.",
    )
}

/**
 * The Balanzas Hook applications are written in three files, and a difference would be silent on
 * the tablet: a package checked but not declared in <queries> looks not installed, and one the
 * backend does not know makes it refuse the whole inventory. The catalog may have more packages
 * than this version checks. See docs/applications/APPLICATION_INVENTORY.md.
 */
fun applicationPackageProblems(): List<String> {
    fun read(path: String): String = rootProject.file(path).readText()

    val declared = Regex("""<package\s+android:name="([^"]+)"""")
        .findAll(read("app/src/main/AndroidManifest.xml")).map { it.groupValues[1] }.toSet()
    val checked = Regex("""^\s*"([\w.]+)",\s*$""", RegexOption.MULTILINE)
        .findAll(
            read(
                "app/src/main/kotlin/com/example/remote_control_device/HookApplicationPackages.kt",
            ),
        ).map { it.groupValues[1] }.toSet()
    val catalog = Regex("""^\| `(\w+(?:\.\w+)+)` \|""", RegexOption.MULTILINE)
        .findAll(
            read("../docs/backend/APPLICATION_CATALOG.md")
                .substringAfter("## Current entries").substringBefore("### Evidence"),
        ).map { it.groupValues[1] }.toSet()

    val problems = mutableListOf<String>()
    if (checked.isEmpty()) problems += "No se encontro ningun paquete en HookApplicationPackages.kt."
    (checked - declared).forEach { problems += "$it se consulta y no esta en <queries>." }
    (declared - checked).forEach { problems += "$it esta en <queries> y no se consulta." }
    (checked - catalog).forEach { problems += "$it no esta en el catalogo del backend." }
    return problems
}

/** A test copy is for disposable backends: production has its own application. */
fun labBackendProblems(defines: Map<String, String>): List<String> =
    if (defines["BACKEND_BASE_URL"]?.trim()?.trimEnd('/') == productionBackendBaseUrl) {
        listOf("El flavor lab no se compila contra el backend de produccion.")
    } else {
        emptyList()
    }

/**
 * Changing the id of development by hand to get a test copy leaves its manifest in the outputs
 * of development, where the tests take it for the real one. That id is the namespace.
 */
fun developmentIdProblems(): List<String> {
    val id = android.productFlavors.getByName("development").applicationId
    if (id == android.namespace) return emptyList()
    return listOf(
        "El applicationId de development es $id y tiene que ser ${android.namespace}. " +
            "Para una copia de prueba usa --flavor lab.",
    )
}

fun stopIfAny(problems: List<String>, flavor: String) {
    if (problems.isEmpty()) return
    throw GradleException(
        "No se puede compilar el flavor $flavor:\n" +
            problems.joinToString("\n") { "  - $it" } +
            "\nVer docs/ANDROID_PRODUCTION_BUILD.md.",
    )
}

afterEvaluate {
    // Every APK and every bundle goes through one of these. named() fails if a future Android
    // plugin calls them something else: the checks break the build instead of being skipped.
    fun packagingTasks(vararg variants: String): List<String> = variants
        .flatMap { listOf("package$it", "package${it}Bundle") }
        .onEach { tasks.named(it) }
        .map { "${project.path}:$it" }

    val production = packagingTasks("ProductionRelease")
    val development =
        packagingTasks("DevelopmentDebug", "DevelopmentProfile", "DevelopmentRelease")
    val lab = packagingTasks("LabDebug", "LabProfile", "LabRelease")

    gradle.taskGraph.whenReady {
        if (production.any { hasTask(it) }) {
            stopIfAny(
                productionDefineProblems(dartDefines()) + productionSigningProblems() +
                    applicationPackageProblems(),
                "production",
            )
        }
        if (development.any { hasTask(it) }) {
            stopIfAny(
                developmentIdProblems() + developmentDefineProblems(dartDefines(), "development") +
                    applicationPackageProblems(),
                "development",
            )
        }
        if (lab.any { hasTask(it) }) {
            stopIfAny(
                developmentDefineProblems(dartDefines(), "lab") + labBackendProblems(dartDefines()) +
                    applicationPackageProblems(),
                "lab",
            )
        }
    }
}
