// The app itself, in common Kotlin: Compose Multiplatform's UI, navigation
// and the canned database through androidx.sqlite's bundled SQLite. An Android library
// for androidApp, a static framework (Shared) for iosApp.
plugins {
    alias(libs.plugins.kotlin.multiplatform)
    alias(libs.plugins.android.kmp.library)
    alias(libs.plugins.compose.multiplatform)
    alias(libs.plugins.compose.compiler)
}

kotlin {
    android {
        namespace = "dev.isomer.bench.contacts.shared"
        compileSdk {
            version = release(37) { minorApiLevel = 2 }
        }
        minSdk = 24
    }

    listOf(iosArm64(), iosSimulatorArm64()).forEach { target ->
        target.binaries.framework {
            baseName = "Shared"
            isStatic = true
        }
    }

    sourceSets {
        commonMain.dependencies {
            implementation(libs.compose.runtime)
            implementation(libs.compose.foundation)
            implementation(libs.compose.ui)
            implementation(libs.compose.material3)
            implementation(libs.navigation.compose)
            implementation(libs.sqlite.bundled)
        }
    }
}
