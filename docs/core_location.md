# Core Location off Apple's platforms

`import CoreLocation` builds on Android, the web, Linux and Windows against
Isomer's CoreLocation (`frameworks/core_location`): Apple's API, a strict subset
of its interface, reading a location provider that IsomerCoreLocation
(`shared/isomer_core_location`) holds. On Apple's platforms the same source
builds against Apple's CoreLocation.

    swift_library(
        name = "feature",
        srcs = ["Feature.swift"],
        deps = ["@isomer//:core_location"],   # Apple's on Apple's platforms
    )

On Android and the web, where the app's Swift toolchains register Isomer's
implicit frameworks (from 0.72), a library imports CoreLocation with no
dependency named, as against Apple's SDK; naming `@isomer//:core_location`
still works. Every Android and web app links it. Its values
(`CLLocationCoordinate2D`, `CLLocation` and its distances) need no
permission, so a map can show coordinates without the app declaring a
location, as on iOS. An app that uses `CLLocationManager` declares the
permission it needs on Android: `isomer_android_app(location = "fine")` (or
`"coarse"`), or, in an app that embeds Isomer, the entries in its own
manifest with `isomer_android_library(location = True)` ("On Android",
below), which `isomer_android_permissions_test` checks in the built APK. An
app whose libraries use the manager without it stops before linking, naming
the attribute (docs/hermetic_toolchains.md, "CoreLocation and AVFoundation:
declared by permission"). On the web there is nothing to declare: the
browser asks the user.

## What's there

- **`CLLocationManager`** and its delegate:
  - authorization: `authorizationStatus`, `accuracyAuthorization`,
    `requestWhenInUseAuthorization()`, `requestAlwaysAuthorization()`,
    `locationManagerDidChangeAuthorization(_:)`;
  - one fix: `requestLocation()`;
  - continuous updates: `startUpdatingLocation()`, `stopUpdatingLocation()`,
    `desiredAccuracy`, `distanceFilter`;
  - `location`, the last fix in the process, and `locationServicesEnabled()`.
    `location` is gone once access is denied or restricted, and a precise one
    is gone once only an approximate location is allowed.
- **`CLLocation`:** coordinate, altitudes, accuracies, course, speed, timestamp,
  `distance(from:)`.
- **The rest:** `CLLocationCoordinate2D`, `CLAuthorizationStatus`,
  `CLAccuracyAuthorization`, `CLError` (`locationUnknown`, `denied`, `network`),
  and the `kCLLocationAccuracy…` and `kCLDistanceFilterNone` constants.

What isn't listed is absent, not stubbed: a call to it doesn't compile. Nothing
logs a location, at any level.

Not yet:
- heading;
- region monitoring, beacons and visits;
- significant-change updates;
- geocoding;
- `CLLocationUpdate.liveUpdates` and `CLServiceSession`;
- background updates.

**How it differs from Apple's:**
- A manager may be made and used from any thread, and calls its delegate on the
  main thread. Apple's calls it on the run loop of the thread that made the
  manager, which in practice is the main thread too.
  `locationServicesEnabled()`, `authorizationStatus`, `accuracyAuthorization`
  and `location` read the state as of its last change, from any thread; a
  request reaches the provider on the main actor's next turn, from any thread,
  and what it brings comes through the delegate, as with Apple's. Nothing traps
  on a thread.
- The delegate's methods have default implementations in a protocol extension
  where Apple's are `@objc optional`. A delegate implements the ones it wants,
  as on Apple's platforms.
- `distance(from:)` is the haversine distance on a sphere of the WGS 84
  ellipsoid's mean radius, within 0.5% of the distance on the ellipsoid.

## Providers

Every `CLLocationManager` in a process reads one provider (an
`IsomerLocationProvider`). It runs at the finest `desiredAccuracy` any manager
wants, and each manager hands its delegate the fixes its own `distanceFilter`
lets through.

- **The platform's:** a platform's runtime sets `IsomerCoreLocation.platformProvider`
  as it starts, and the provider is made then, unless the app installed its own
  first. Each platform's goes through IsomerLocationHost (added with Android's provider),
  the interface its Kotlin or JavaScript implements.
  - Android: `LocationManager`: its fused provider where Android has one
    (`LocationManager.FUSED_PROVIDER`, API 31, no Play services), else GPS or
    the network's. The permission request goes through the hosting activity. An app's
    manifest gets `ACCESS_FINE_LOCATION` and/or `ACCESS_COARSE_LOCATION` as the
    accuracy it asks for needs, never background location unless the app asks
    for it explicitly. (N17, phase 2.)
  - The web: the Geolocation API, which browsers allow only in a secure context
    (HTTPS, or localhost). On an insecure origin the provider reports denied at
    once, rather than leave a request waiting. (N17, phase 3.)
- **An app's own:** an app with a location stack of its own (its own policies,
  a test route) installs it before its first manager asks, in place of the
  platform's:

  ```swift
  import IsomerCoreLocation

  IsomerCoreLocation.install(MyLocationProvider())
  ```

  A provider reports on the main thread through
  `IsomerCoreLocation.providerUpdated(_:from:)`, `providerFailed(_:message:from:)`
  and `providerAuthorizationChanged(from:)`, naming itself: what a replaced
  provider says is ignored. A fix asked of a provider that is replaced, or whose
  access is revoked before it answers, fails with `CLError.denied`.
- **None** (Linux and Windows today, or a test that installs none): location
  services are off. `locationServicesEnabled()` is false, the status is
  `.restricted`, and a request fails with `CLError.denied`. Nothing makes up a
  location.

## On Android

The runtime installs its provider as it starts (`AndroidLocationHost`, over
`LocationManager`):
- **Which provider:** the fused provider where Android has it
  (`LocationManager.FUSED_PROVIDER`: Android 12, API 31, and later; not Play
  services' `FusedLocationProviderClient`, so none are needed). Below that, GPS for an accuracy of 100 meters or finer
  when the fine permission is granted, else the network's.
- **The permission:** declared in the app's manifest, and asked for through the
  hosting activity (a `ComponentActivity`) when the app calls
  `requestWhenInUseAuthorization()`. Only what the manifest declares is asked
  for, and background location never.
- **An app built by `isomer_android_app`** declares it with `location`:

  ```starlark
  isomer_android_app(
      name = "app",
      swift_library = ":app_lib",   # depends on @isomer//:core_location
      package = "com.example.app",
      location = "fine",            # or "coarse"
  )
  ```

  `"fine"` declares `ACCESS_FINE_LOCATION` and `ACCESS_COARSE_LOCATION` (Android
  12 lets the user choose an approximate location, so both are declared).
  `"coarse"` declares `ACCESS_COARSE_LOCATION` alone, enough for a
  `desiredAccuracy` of a kilometer or more. `location_background = True` adds
  `ACCESS_BACKGROUND_LOCATION`, and nothing adds it otherwise.
- **An existing app that embeds Isomer** declares the same in its own manifest,
  or, embedding an `isomer_android_aar`, gives the AAR the same `location`
  (and `location_background`): they go into the library's manifest, which a
  Gradle host's build merges into its own.
- **An app that embeds `isomer_android_library` in a Bazel `android_binary`**
  declares them in the binary's own manifest. rules_android (0.7.3) leaves a
  library's `<uses-permission/>` out of the APK: it merges a library's
  manifest only when the library sets `exports_manifest = 1`, and its
  permissions only when the whole build also passes
  `--merge_android_manifest_permissions`, so `isomer_android_library` has no
  `location`. A test checks the APK for them instead:

  ```starlark
  load("@isomer_android//:defs.bzl", "isomer_android_permissions_test")

  isomer_android_permissions_test(
      name = "app_permissions_test",
      apk = ":app",          # the android_binary, or its .apk
      location = "fine",     # or "coarse"; location_background = True too
  )
  ```

  It reads the manifest from the built APK with aapt2 and fails, naming what's
  missing, unless the APK declares what `location` would have
  `isomer_android_app` declare; it also fails if ACCESS_BACKGROUND_LOCATION is
  there without `location_background = True`. `permissions` and
  `forbidden_permissions` add others to look for or rule out.
- **With neither permission declared,** location is `.restricted`, and the log
  says once what to add.
- **Authorization** maps to Apple's:
  - either permission granted is `.authorizedWhenInUse` (`.authorizedAlways`
    with background location too);
  - coarse alone is also `accuracyAuthorization == .reducedAccuracy`;
  - refused once asked is `.denied`;
  - never asked is `.notDetermined`.
- **A provider of the app's own, in Kotlin** (its own location policies, a
  fused client of its own, a test route): a class implementing the generated
  `LocationHost` interface (`dev.isomer.runtime`, as `AndroidLocationHost`
  does; shared/isomer_location_host/LocationHost.swift says what each method
  answers), handed over before the runtime starts. With `isomer_android_app`,
  in the `services_installer`; in an app that embeds Isomer, after
  `IsomerRuntime.prepare`:

  ```kotlin
  class MyLocationHost(private val context: Context) : LocationHost {
      override fun servicesEnabled(): Boolean = …
      override fun authorization(): Int = …          // a CLAuthorizationStatus raw value
      override fun reducedAccuracy(): Boolean = …
      override suspend fun requestAuthorization(always: Boolean): Int = …
      override suspend fun requestLocation(desiredAccuracy: Double): LocationHostFix = …
      override fun startUpdates(desiredAccuracy: Double, distanceFilter: Double) { … }
      override fun stopUpdates() { … }
  }

  SwiftUIBridge.installIsomerAppLocationHost(host = MyLocationHost(context))
  ```

  It reports continuous fixes with `SwiftUIBridge.isomerLocationUpdated(fix)`
  and a change of permission made outside the app with
  `SwiftUIBridge.isomerLocationAuthorizationChanged()`, on the main thread. It
  is the app's own provider, so it takes the runtime's place whichever is
  handed over first (as `IsomerCoreLocation.install(_:)` in Swift), and the
  runtime's `AndroidLocationHost` is asked nothing more. A host injected
  under `LocationHostKey.isomerLocation` is taken the same way. (Before 0.69,
  a host handed to `installIsomerLocationHost` after the runtime's own was
  ignored: that name is the runtime's.)

## On the web

The page's runtime injects its provider (`location.js`, over `navigator.geolocation`):
- **A secure context only:** browsers give a page Geolocation only over HTTPS or on
  localhost. Elsewhere location is `.denied` at once: a request fails with
  `CLError.denied` rather than waiting on a prompt that never comes, and
  `locationServicesEnabled()` is false.
- **The authorization** is the Permissions API's (`geolocation`):
  - granted is `.authorizedWhenInUse`;
  - denied is `.denied`;
  - prompt is `.notDetermined`;
  - a change in the browser's settings is told to the delegate.
- **`requestWhenInUseAuthorization()`** asks for a position, which is when a browser
  asks the user, and answers with the new status.
- **Accuracy:** `desiredAccuracy` of 100 meters or finer asks for high accuracy
  (`enableHighAccuracy`).

## Checked

`//frameworks/core_location/tests:core_location_test`, on Linux, with a provider
the test installs:
- one fix, after the user's answer;
- two managers sharing the provider at the finer accuracy, each with its own
  distance filter, and the provider stopped when neither wants fixes;
- the delegate told of the authorization once the manager is made;
- a denied provider, a user who says no, no provider at all;
- an app's own provider in the platform's place, installed before or after;
- a fix asked for when access is revoked (to denied, or back to not
  determined), or when the provider is replaced: it fails with `CLError.denied`,
  and the next request reaches the provider;
- a replaced provider's fixes, failures and authorization changes, ignored;
- the last location gone on denied and restricted, and a precise one gone on
  reduced accuracy;
- a manager made and used on a thread of its own: its reads, and its requests
  reaching the provider on the main thread;
- `distance(from:)`.

On the web:
- `//tests/web_location:location_test`, location.js in Node over a Geolocation and
  Permissions API the test plays: an insecure origin, no Geolocation, granted, denied,
  revoked in the settings, continuous updates.
- `examples/isomer/web/location_probe_web_application` in headless Chrome (by hand,
  `browser_check --geolocation`, until the page says it is done): with the location
  allowed and set, the fix is it; without, Chrome's prompt is dismissed and the
  request is denied.
