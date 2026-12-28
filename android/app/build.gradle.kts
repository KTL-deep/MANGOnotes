import java.util.Properties
import java.io.FileInputStream
import java.util.Base64

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProps = Properties()
val keystorePropsFile = rootProject.file("key.properties")
if (keystorePropsFile.exists()) {
    keystoreProps.load(FileInputStream(keystorePropsFile))
}

fun signingProp(propKey: String, envKey: String): String? =
    (keystoreProps.getProperty(propKey) ?: System.getenv(envKey))?.trim()?.takeIf { it.isNotEmpty() }

val releaseStoreFilePath = signingProp("storeFile", "ANDROID_KEYSTORE_PATH")
val releaseStorePassword = signingProp("storePassword", "ANDROID_KEYSTORE_PASSWORD")
val releaseKeyAlias = signingProp("keyAlias", "ANDROID_KEY_ALIAS")
val releaseKeyPassword = signingProp("keyPassword", "ANDROID_KEY_PASSWORD")
val hasReleaseSigning =
    releaseStoreFilePath != null &&
    releaseStorePassword != null &&
    releaseKeyAlias != null &&
    releaseKeyPassword != null &&
    file(releaseStoreFilePath).exists()

// Only the explicitly requested signed QA artifact gets a separate package.
// The ordinary build retains studio.folio.app and never uses the QA manifest.
val driveQa = System.getenv("MANGO_GOOGLE_DRIVE_QA") == "true"
if (driveQa && !hasReleaseSigning) {
    throw GradleException("The isolated Google Drive QA APK requires the verified release signing key.")
}

android {
    namespace = "studio.folio.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    defaultConfig {
        applicationId = if (driveQa) "studio.folio.app.qa" else "studio.folio.app"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        minSdk = 28
        targetSdk = flutter.targetSdkVersion
        versionCode = if (driveQa) 48 else 47
        versionName = "1.11.0"
    }
    flavorDimensions += "edition"
    productFlavors {
        create("standard") {
            dimension = "edition"
            manifestPlaceholders["mangoAppLabel"] = if (driveQa) "MANGOnotes Test" else "Mango"
        }
        create("speech") {
            dimension = "edition"
            manifestPlaceholders["mangoAppLabel"] = if (driveQa) "Mango Voice Test" else "Mango Voice"
            // Dart opens a filesystem path; APK installer must extract the library.
            // Configured globally below for the same package and both editions.
        }
    }
    sourceSets.getByName("speech").assets.srcDir(layout.buildDirectory.dir("generated/mangoVoiceNotices"))
    sourceSets.getByName("speech").jniLibs.srcDir(rootProject.file("../build/tinyasr-android/jniLibs"))
    sourceSets.getByName("androidTest").assets.srcDir(rootProject.file("../test/fixtures"))
    packaging.jniLibs.useLegacyPackaging = true
    if (driveQa) {
        sourceSets.getByName("main").manifest.srcFile("src/driveQa/AndroidManifest.xml")
    }
    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = file(releaseStoreFilePath!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }
    buildTypes {
        getByName("release") {
            signingConfig = if (hasReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                // Local dev fallback only; CI tagged releases require permanent release keystore secrets.
                signingConfigs.getByName("debug")
            }
        }
    }
}

dependencies {
    add("standardImplementation", "com.google.android.gms:play-services-auth:22.0.0")
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
}

flutter { source = "../.." }

// The edition is selected at build time, never an in-app toggle. Flutter
// supplies these base64-encoded dart defines to Gradle; refuse mixed flavors.
val speechNotices = tasks.register<Sync>("prepareMangoVoiceNotices") {
    into(layout.buildDirectory.dir("generated/mangoVoiceNotices").map { it.dir("mango-voice-notices") })
    val repository = rootProject.file("..")
    val notices = mapOf(
        "LICENSE" to "Mango-MIT.txt",
        "native/tinyasr/LICENSE" to "TinyASR-GPLv3.txt",
        "native/tinyasr/SILERO-LICENSE.txt" to "Silero-MIT.txt",
        "native/tinyasr/notices/Rust-LICENSE-MIT" to "Rust-LICENSE-MIT",
        "native/tinyasr/notices/Rust-LICENSE-APACHE" to "Rust-LICENSE-APACHE",
        "native/tinyasr/notices/Rust-COPYRIGHT" to "Rust-COPYRIGHT",
        "native/tinyasr/ORIGIN.md" to "TinyASR-Origin.md",
        "docs/tinyasr.md" to "Corresponding-Source.md"
    )
    notices.forEach { (source, destination) ->
        from(repository.resolve(source)) { rename { destination } }
    }
    doFirst {
        notices.keys.forEach { require(repository.resolve(it).isFile) { "Missing required Voice notice: $it" } }
    }
}
androidComponents.onVariants(androidComponents.selector().all()) { variant ->
    val speech = variant.productFlavors.any { it.second == "speech" }
    val variantSuffix = variant.name.replaceFirstChar { it.uppercase() }
    val taskName = "pre" + variantSuffix + "Build"
    tasks.configureEach {
        if (speech && name == taskName) dependsOn(speechNotices)
        if (speech && name == "merge" + variant.name.replaceFirstChar { it.uppercase() } + "Assets") dependsOn(speechNotices)
        // Flutter requests some unrelated variants' preBuild tasks as part
        // of shared asset/plugin preparation. Validate only the variant
        // whose APK or bundle is being packaged.
        if (name == "package" + variantSuffix || name == "bundle" + variantSuffix ||
            name == "package" + variantSuffix + "Bundle") doFirst {
            val defines = (project.findProperty("dart-defines") as? String).orEmpty()
                .split(",").filter { it.isNotBlank() }.map {
                    String(Base64.getDecoder().decode(it), Charsets.UTF_8)
                }
            fun enabled(key: String) = defines.contains(key + "=true")
            val entrypoint = (project.findProperty("target") as? String).orEmpty().replace('\\', '/')
            val voiceEntrypoint = entrypoint == "lib/main_voice.dart" || entrypoint.endsWith("/lib/main_voice.dart")
            val standardEntrypoint = entrypoint.isEmpty() || entrypoint == "lib/main.dart" || entrypoint.endsWith("/lib/main.dart")
            if ((!speech && !standardEntrypoint) || speech != voiceEntrypoint ||
                speech != enabled("MANGO_ANDROID_SPEECH_FLAVOR") ||
                speech != enabled("MANGO_TINYASR_ENABLED") ||
                (speech && enabled("MANGO_GOOGLE_ANDROID_ENABLED"))) {
                throw GradleException("Mango edition and Dart capabilities do not match.")
            }
        }
    }
}
