plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.eylexander.lllearner"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.eylexander.lllearner"
        // Android 8.0+: the launcher icon is an adaptive vector only (no PNG mipmaps).
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["appName"] = "LLLearner"
    }

    // Release key: .secrets/release.p12 + .secrets/password.txt (git-ignored, on the dev PC), or the
    // RELEASE_KEYSTORE / RELEASE_KEYSTORE_PASS env vars in CI. Every published APK must use this key,
    // or phones refuse the update. Without it, release builds fall back to the debug key.
    val secrets = rootProject.file("../.secrets")
    val releaseKeystore = System.getenv("RELEASE_KEYSTORE")?.let(::file) ?: secrets.resolve("release.p12")
    val releasePassword = System.getenv("RELEASE_KEYSTORE_PASS")
        ?: secrets.resolve("password.txt").takeIf { it.exists() }?.readText()?.trim()

    signingConfigs {
        if (releaseKeystore.exists() && releasePassword != null) {
            create("release") {
                storeFile = releaseKeystore
                storeType = "PKCS12"
                storePassword = releasePassword
                keyAlias = "release"
                keyPassword = releasePassword
            }
        }
    }

    // Native libraries compressed in the APK: a smaller download, unpacked at install.
    packaging {
        jniLibs {
            useLegacyPackaging = true
            // The assistant runs on the CPU (lib/local.dart): its engine opens this one for the GPU only.
            excludes += "**/libwebgpu_dawn.so"
        }
    }

    buildTypes {
        // Debug builds are signed with the local debug key, so they get their own package: installing one
        // over the published app (release key) would make flutter run uninstall it, with its progress.
        debug {
            applicationIdSuffix = ".debug"
            manifestPlaceholders["appName"] = "LLLearner (dev)"
        }
        release {
            signingConfig = signingConfigs.findByName("release") ?: signingConfigs.getByName("debug")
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
