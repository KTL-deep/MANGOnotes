pluginManagement {
    val flutterSdkPath = run {
        val properties = java.util.Properties()
        val local = file("local.properties")
        if (local.exists()) local.inputStream().use { properties.load(it) }
        properties.getProperty("flutter.sdk") ?: System.getenv("FLUTTER_ROOT") ?: error("Set FLUTTER_ROOT or flutter.sdk in local.properties")
    }
    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")
    repositories { google(); mavenCentral(); gradlePluginPortal() }
}
plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "8.11.1" apply false
}
include(":app")
