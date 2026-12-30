import java.io.FileInputStream
import java.util.Properties
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.application")
    // Kotlin is not applied here: with android.builtInKotlin=false (see
    // gradle.properties) Flutter's Gradle plugin applies the Kotlin Android
    // plugin, declared in settings.gradle.kts, to this module automatically.
    // The Flutter Gradle Plugin must be applied after the Android Gradle plugin.
    id("dev.flutter.flutter-gradle-plugin")
}

// --- Release signing ---------------------------------------------------------
// Credentials are read from environment variables (CI) or android/key.properties
// (local machine). Never commit the keystore or key.properties (see .gitignore).
// When no signing values are present at all, release builds fall back to the
// debug signing config so `flutter run --release` / local builds keep working.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}

fun signingValue(envName: String, propertyName: String): String? {
    val fromEnv = System.getenv(envName)?.trim()
    if (!fromEnv.isNullOrEmpty()) return fromEnv
    val fromFile = keystoreProperties.getProperty(propertyName)?.trim()
    return fromFile?.takeIf { it.isNotEmpty() }
}

val releaseKeystorePath = signingValue("ANDROID_KEYSTORE_PATH", "storeFile")
val releaseKeystorePassword = signingValue("ANDROID_KEYSTORE_PASSWORD", "storePassword")
val releaseKeyAlias = signingValue("ANDROID_KEY_ALIAS", "keyAlias")
val releaseKeyPassword = signingValue("ANDROID_KEY_PASSWORD", "keyPassword")
val releaseSigningValues = listOf(
    releaseKeystorePath,
    releaseKeystorePassword,
    releaseKeyAlias,
    releaseKeyPassword,
)
val hasReleaseKeystore = releaseSigningValues.all { !it.isNullOrEmpty() }
if (!hasReleaseKeystore && releaseSigningValues.any { !it.isNullOrEmpty() }) {
    throw GradleException(
        "Incomplete Android release signing configuration. Set all of " +
            "ANDROID_KEYSTORE_PATH, ANDROID_KEYSTORE_PASSWORD, ANDROID_KEY_ALIAS " +
            "and ANDROID_KEY_PASSWORD (or storeFile, storePassword, keyAlias and " +
            "keyPassword in android/key.properties), or leave all of them unset " +
            "to fall back to debug signing."
    )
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

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                val store = file(releaseKeystorePath!!)
                if (!store.exists()) {
                    throw GradleException(
                        "Release keystore not found at \"${store.absolutePath}\". " +
                            "Check ANDROID_KEYSTORE_PATH / key.properties storeFile."
                    )
                }
                storeFile = store
                storePassword = releaseKeystorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            // Real release keystore when configured, otherwise the debug key so
            // local release builds still work out of the box.
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }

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
