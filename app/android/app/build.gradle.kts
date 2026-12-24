import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing uses a local keystore that is never committed. Without it the
// build falls back to the debug key so day-to-day development still works.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}

// Release ships arm64 only: bundling TTS for several ABIs would add ~40 MB.
// Emulator builds can set WORDSPROUT_ABIS=arm64-v8a,x86_64 and pass
// --target-platform android-arm64,android-x64 to flutter build.
val targetAbis = (System.getenv("WORDSPROUT_ABIS") ?: "arm64-v8a")
    .split(",")
    .map { it.trim() }
    .filter { it.isNotEmpty() }

android {
    namespace = "com.wordsprout.android"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = "28.2.13676358"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.wordsprout.android"
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        ndk {
            abiFilters += targetAbis
        }
    }

    signingConfigs {
        if (keystorePropertiesFile.exists()) {
            create("release") {
                storeFile = rootProject.file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            // R8 removes members that only JNI references; keep the TTS and
            // native entry points (see proguard-rules.pro).
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }

    androidResources {
        // The 32 MB dictionary is copied with AssetFileDescriptor; keep it
        // stored so the APK length is exact and copying stays fast.
        // ONNX models larger than 1 MB cannot be read through AssetManager when
        // deflated, so the TTS model must stay uncompressed too.
        noCompress += listOf("sqlite", "onnx")
    }

    packaging {
        jniLibs {
            // AAR dependencies (sherpa-onnx) carry every ABI; drop the ones we
            // are not shipping so the APK stays close to its arm64 size.
            excludes += listOf("armeabi-v7a", "arm64-v8a", "x86", "x86_64")
                .filter { it !in targetAbis }
                .map { "lib/$it/**" }
            // The core is pre-stripped by scripts/build/android_core.sh; keeping
            // the symbols out of the APK keeps the download small.
            keepDebugSymbols += listOf()
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // FileProvider, NotificationCompat and permission helpers. The version is
    // pinned to what the local Gradle cache already contains for offline builds.
    implementation("androidx.core:core-ktx:1.13.1")
    // Bundled offline TTS runtime (Apache-2.0), fetched by fetch_tts.sh.
    implementation(files(rootProject.file("../../.tooling/sherpa/sherpa-onnx.aar")))
}

flutter {
    source = "../.."
}
