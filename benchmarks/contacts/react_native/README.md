# The contacts app in React Native

`App.tsx` is the app (op-sqlite over the canned database, copied into the
Android assets by //tools/bench and bundled on iOS by the BenchHost pod's
ContactsData subspec). It reaches the bench host every framework's app links
(../../README.md) through the Bench native module: `BenchModule.kt` on
Android (with `../../../host/android/BenchHost.kt` as a source set), the
BenchHost pod's ReactNative subspec on iOS (`../../BenchHost.podspec`).

//tools/bench builds it, Hermes and the new architecture on:

- Android: `npm ci`, then `./gradlew assembleRelease -PreactNativeArchitectures=arm64-v8a` in `android/` (R8 on).
- iOS: `npm ci`, `pod install` in `ios/`, then an Xcode Release archive.
