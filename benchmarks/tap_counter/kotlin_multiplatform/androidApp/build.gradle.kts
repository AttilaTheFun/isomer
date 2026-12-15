// The Android app: an activity that installs the bench host
// (../../../host/android/BenchHost.kt, the file every framework's app links)
// and shows the shared app. Release: R8, arm64 only.
plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.compose.compiler)
}

android {
    namespace = "dev.isomer.bench.tapcounter.kotlinmultiplatform"
    compileSdk {
        version = release(37) { minorApiLevel = 2 }
    }

    defaultConfig {
        applicationId = "dev.isomer.bench.tapcounter.kotlinmultiplatform"
        minSdk = 24
        targetSdk = 36
        versionCode = 1
        versionName = "1.0"
        ndk { abiFilters += "arm64-v8a" }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"))
            // Installable on the lab's phone as the other frameworks' are.
            signingConfig = signingConfigs.getByName("debug")
        }
    }

    // AGP 9 compiles Kotlin itself: the bench host goes in as a Kotlin source.
    sourceSets["main"].kotlin.srcDir("../../../host/android")
}

dependencies {
    implementation(project(":shared"))
    implementation(libs.activity.compose)
}
