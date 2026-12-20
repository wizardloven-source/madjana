import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// ---------------------------------------------------------------------------
// Release signing
// ---------------------------------------------------------------------------
// Secrets are NEVER hardcoded here. They are read at configuration time from
// `android/key.properties`, which is git-ignored (see android/.gitignore).
// Copy `android/key.properties.example` to `android/key.properties` and fill it.
//
// If the file is absent, the release build type falls back to the debug signing
// config so local debug/`flutter run --release` flows keep working. Such an APK
// is NOT distributable.
val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties()
val releaseSigningKeys = listOf("storeFile", "storePassword", "keyAlias", "keyPassword")

if (keystorePropertiesFile.exists()) {
    // Read as UTF-8 (Properties defaults to ISO-8859-1, which mangles non-ASCII paths).
    keystorePropertiesFile.inputStream().use { stream ->
        keystoreProperties.load(stream.reader(Charsets.UTF_8))
    }
}

val hasReleaseSigning =
    keystorePropertiesFile.exists() &&
        releaseSigningKeys.all { !keystoreProperties.getProperty(it).isNullOrBlank() }

android {
    namespace = "com.madjana.poultry_mobile"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // Unique application id for this product; must stay stable after the first
        // Play Store upload, otherwise updates cannot be installed over the old app.
        applicationId = "com.madjana.poultry_mobile"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            // `storeFile` is resolved relative to this module (android/app/) first,
            // then relative to android/. An absolute path is also accepted.
            val rawStoreFile = keystoreProperties.getProperty("storeFile")
            if (!rawStoreFile.isNullOrBlank()) {
                val candidates = listOf(project.file(rawStoreFile), rootProject.file(rawStoreFile))
                val resolved = candidates.firstOrNull { it.exists() } ?: candidates.first()
                storeFile = resolved
            }
            storePassword = keystoreProperties.getProperty("storePassword")
            keyAlias = keystoreProperties.getProperty("keyAlias")
            keyPassword = keystoreProperties.getProperty("keyPassword")
        }
    }

    buildTypes {
        release {
            signingConfig =
                if (hasReleaseSigning) {
                    signingConfigs.getByName("release")
                } else {
                    logger.warn(
                        "[madjana] WARNING: android/key.properties is missing or incomplete. " +
                            "The release build is signed with the DEBUG key and is NOT suitable for " +
                            "distribution. Copy android/key.properties.example to android/key.properties " +
                            "and provide storeFile/storePassword/keyAlias/keyPassword.",
                    )
                    signingConfigs.getByName("debug")
                }

            // Deliberately deferred: code shrinking/obfuscation (minifyEnabled /
            // shrinkResources + ProGuard rules) is intentionally NOT enabled and is
            // left at its default (off). It cannot be verified in this environment
            // because no Android SDK is installed, and enabling it unverified risks
            // breaking reflection-based code at runtime.
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
