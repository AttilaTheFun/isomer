# The contacts app in Flutter

`lib/main.dart` is the app (sqflite over the canned database, copied into
`assets/` by //tools/bench). It reaches the bench host every framework's app
links (../../README.md) over the `bench` method channel: Android's
MainActivity installs `../../../host/android/BenchHost.kt` (a source set of the
app), iOS's AppDelegate the BenchHost pod (`../../BenchHost.podspec`).

//tools/bench builds it:

- Android: `flutter build apk --release --split-per-abi --target-platform android-arm64`.
- iOS: `flutter pub get`, `pod install` in `ios/` (the bench host is a pod, so
  the app's plugins come through CocoaPods too: `pubspec.yaml` opts out of
  Swift Package Manager), then `flutter build ipa --release`.
