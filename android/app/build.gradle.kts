plugins { id("com.android.application"); id("dev.flutter.flutter-gradle-plugin") }
android {
    namespace = "studio.folio.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    defaultConfig {
        applicationId = "studio.folio.app"
        minSdk = 28
        targetSdk = flutter.targetSdkVersion
        versionCode = 1
        versionName = "1.0.0-beta.1"
    }
    buildTypes {
        getByName("release") {
            // Local installable package. Replace with your release keystore for distribution.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}
flutter { source = "../.." }
