import java.security.KeyFactory
import java.security.MessageDigest
import java.security.spec.X509EncodedKeySpec
import java.security.interfaces.RSAPublicKey
import java.util.Properties
import java.io.FileInputStream
import java.util.Base64

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

// Explicitly separate local/debug QA from signing the public APK.
val debugSigningOnly = System.getenv("MANGO_LOCAL_DEBUG_SIGNING") == "true"
val requireReleaseSigning = System.getenv("MANGO_REQUIRE_RELEASE_SIGNING") == "true"
// Public update-manifest trust anchor (never a private key). Production is
// pinned to the reviewed repository PEM, not caller-provided metadata.
val updateAnchor = rootProject.file("../assets/update/publisher-public.pem")
val configuredUpdateSpki = System.getenv("MANGO_UPDATE_PUBLIC_KEY_SPKI")?.trim().orEmpty()
val configuredUpdateKeyId = System.getenv("MANGO_UPDATE_KEY_ID")?.trim().orEmpty()
val updatePublicSpki = if (updateAnchor.exists()) {
    val pem = updateAnchor.readText().trim()
    require(pem.startsWith("-----BEGIN PUBLIC KEY-----") && pem.endsWith("-----END PUBLIC KEY-----"))
    pem.removePrefix("-----BEGIN PUBLIC KEY-----").removeSuffix("-----END PUBLIC KEY-----")
        .replace(Regex("\\s+"), "")
} else if (debugSigningOnly) configuredUpdateSpki else ""
val updateKeyId = if (updatePublicSpki.isNotEmpty()) {
    val der = Base64.getDecoder().decode(updatePublicSpki)
    val key = KeyFactory.getInstance("RSA").generatePublic(
        X509EncodedKeySpec(der)) as RSAPublicKey
    require(key.modulus.bitLength() == 3072) { "Update verification key must be RSA3072." }
    require(Base64.getEncoder().encodeToString(der) == updatePublicSpki)
    "rsa3072-" + MessageDigest.getInstance("SHA-256").digest(der)
        .joinToString("") { "%02x".format(it) }.take(16)
} else ""
if (configuredUpdateSpki.isNotEmpty() || configuredUpdateKeyId.isNotEmpty()) {
    require(configuredUpdateSpki == updatePublicSpki && configuredUpdateKeyId == updateKeyId) {
        "Configured public update key does not match the reviewed anchor."
    }
}
if (debugSigningOnly && requireReleaseSigning) {
    throw GradleException("Release signing and local-only debug signing cannot be combined.")
}
val keystoreProps = Properties()
val keystorePropsFile = rootProject.file("key.properties")
if (!debugSigningOnly && keystorePropsFile.exists()) {
    keystoreProps.load(FileInputStream(keystorePropsFile))
}

fun signingProp(propKey: String, envKey: String): String? =
    if (debugSigningOnly) null else (keystoreProps.getProperty(propKey) ?: System.getenv(envKey))?.trim()?.takeIf { it.isNotEmpty() }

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

// Production release jobs set this guard and cannot fall back to debug signing.
if (requireReleaseSigning && !hasReleaseSigning) {
    throw GradleException("A public Android release requires the permanent signing key.")
}

// Gradle otherwise packages every prebuilt JNI source, even when Flutter
// AOT was compiled for one ABI. Restrict JNI to the same explicit targets.
val androidTargets = (project.findProperty("target-platform") as? String)
    ?.split(",")?.filter { it.isNotBlank() } ?: listOf("android-arm64", "android-x64")
val androidAbis = androidTargets.map {
    when (it) {
        "android-arm64" -> "arm64-v8a"
        "android-x64" -> "x86_64"
        else -> throw GradleException("Unsupported Android TinyASR target: $it")
    }
}.toSet()
android {
    namespace = "studio.folio.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    defaultConfig {
        applicationId = "studio.folio.app"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        minSdk = 28
        targetSdk = flutter.targetSdkVersion
        versionCode = 55
        versionName = "1.12.7"
        resValue("string", "mango_update_key_id", updateKeyId)
        resValue("string", "mango_update_public_spki", updatePublicSpki)
        ndk { abiFilters.addAll(androidAbis) }
    }
    flavorDimensions += "edition"
    productFlavors {
        create("speech") {
            dimension = "edition"
            manifestPlaceholders["mangoAppLabel"] = "Mango"
            // Dart opens a filesystem path; APK installer must extract the library.
            // Configured globally below for the same package and both editions.
        }
    }
    sourceSets.getByName("speech").assets.srcDir(layout.buildDirectory.dir("generated/mangoVoiceNotices"))
    sourceSets.getByName("speech").jniLibs.srcDir(layout.buildDirectory.dir("generated/mangoAsrJni"))
    sourceSets.getByName("androidTest").assets.srcDir(rootProject.file("../test/fixtures"))
    sourceSets.getByName("androidTest").assets.srcDir(layout.buildDirectory.dir("generated/androidUpdateFixtures"))
    packaging.jniLibs.useLegacyPackaging = true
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
    implementation("androidx.core:core:1.13.1")
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
}

flutter { source = "../.." }

// Android always links TinyASR and excludes archived Google Drive transport.
// Keep the internal speech flavor ID for existing tooling and require the capabilities.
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
val prepareAsrJni = tasks.register<Sync>("prepareMangoAsrJni") {
    into(layout.buildDirectory.dir("generated/mangoAsrJni"))
    inputs.property("abis", androidAbis.sorted().joinToString(","))
    for (abi in androidAbis) {
        from(rootProject.file("../build/tinyasr-android/jniLibs/$abi")) {
            include("libtinyasr.so")
            into(abi)
        }
    }
}
androidComponents.onVariants(androidComponents.selector().all()) { variant ->
    val variantSuffix = variant.name.replaceFirstChar { it.uppercase() }
    val taskName = "pre" + variantSuffix + "Build"
    tasks.configureEach {
        if (name == taskName) dependsOn(speechNotices, prepareAsrJni)
        if (name == "merge${variantSuffix}JniLibFolders") dependsOn(prepareAsrJni)
        if (name == "merge" + variantSuffix + "Assets") dependsOn(speechNotices)
        // Avoid stale Flutter AOT objects in an incremental Android build.
        if (name in setOf("merge${variantSuffix}JniLibFolders", "merge${variantSuffix}NativeLibs",
            "strip${variantSuffix}DebugSymbols", "package${variantSuffix}")) {
            outputs.upToDateWhen { false }
            outputs.cacheIf { false }
        }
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
            if (!voiceEntrypoint || !enabled("MANGO_ANDROID_SPEECH_FLAVOR") ||
                !enabled("MANGO_TINYASR_ENABLED") || enabled("MANGO_GOOGLE_ANDROID_ENABLED") ||
                enabled("MANGO_GOOGLE_DRIVE_QA") || enabled("MANGO_EDITOR_QA")) {
                throw GradleException("Android must use the unified, TinyASR-enabled Mango entry point.")
            }
            for (abi in androidAbis) {
                val lib = rootProject.file("../build/tinyasr-android/jniLibs/$abi/libtinyasr.so")
                require(lib.isFile) { "Missing required TinyASR library for $abi" }
            }
        }
    }
}
