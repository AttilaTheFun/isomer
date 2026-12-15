// The tap_counter app in Kotlin Multiplatform (Compose Multiplatform): shared/ is
// the app (common Kotlin: its UI, and for contacts its SQLite), androidApp/
// its Android app, iosApp/ its iPhone app (an XcodeGen spec). See README.md.
rootProject.name = "BenchTapCounter"

pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositories {
        google()
        mavenCentral()
    }
}

include(":shared", ":androidApp")
