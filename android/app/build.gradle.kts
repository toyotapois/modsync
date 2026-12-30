import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.application")
    // Kotlin is not applied here: with android.builtInKotlin=false (see
    // gradle.properties) Flutter's Gradle plugin applies the Kotlin Android
    // plugin, declared in settings.gradle.kts, to this module automatically.
    // The Flutter Gradle Plugin must be applied after the Android Gradle plugin.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.modsync.app"
    // Modern Android: compile and target API 36 (Android 16).
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.modsync.app"
        // Android 7.0+. SAF folder grants need no runtime storage permissions,
        // so the same code path serves API 33/34+ and older devices.
        minSdk = 24
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // Signed with the debug keys for now, so `flutter build apk` and
            // `flutter run --release` work out of the box. Replace with a real
            // signing config before distributing.
            signingConfig = signingConfigs.getByName("debug")

            // Phase 3 release optimization: R8 code shrinking + resource
            // shrinking. Keep rules for the Flutter embedding, Android SAF,
            // url_launcher, device_info_plus, package_info_plus and the other
            // plugins live in proguard-rules.pro.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
