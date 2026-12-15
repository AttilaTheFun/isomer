# The contacts app in Kotlin Multiplatform

Compose Multiplatform: the app is common Kotlin (`shared/`), with
navigation-compose and androidx.sqlite's bundled SQLite for the canned
database, shown by a small Android app (`androidApp/`, Compose on Android)
and a small iPhone app (`iosApp/`, Compose drawing with Skia), each of which
installs the bench host every framework's app links (../../README.md).

//tools/bench builds it:

- Android: `./gradlew :androidApp:assembleRelease` (R8, arm64-v8a).
- iOS: `xcodegen generate` in `iosApp/` (from `project.yml`), then an
  Xcode Release archive; its first build phase has Gradle build the shared
  framework (`:shared:embedAndSignAppleFrameworkForXcode`).
