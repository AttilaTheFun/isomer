package dev.isomer.runtime

// Isomer's CoreLocation on Android: the swift_ffi interface IsomerLocationHost
// declares (`LocationHost`, generated into SwiftUIBridge), over
// LocationManager, handed to Swift through `installIsomerLocationHost` before
// the runtime starts (IsomerRuntime.prepare). The fused provider where the
// platform has it (Android 12 and later; no Play services needed), else GPS
// or the network's, as the accuracy asked for and the permission allow.
//
// - The permission is the app manifest's: ACCESS_FINE_LOCATION and/or
//   ACCESS_COARSE_LOCATION (isomer_android_application's `location`). With
//   neither declared, location is restricted and the log says what to add.
// - The request goes through the hosting activity's activity-result registry
//   (a ComponentActivity) under one key. An activity recreated while the
//   system's dialog is up (a rotation) registers it again as it is created,
//   so the answer reaches the request still waiting.
// - A change made outside the app (a grant in Settings, location services
//   turned off) is reported as the app comes back to the front.
// - With location services off, a request fails as denied, as on iOS.
// - Nothing here logs a location.

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.Application
import android.content.Context
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import kotlin.coroutines.Continuation
import kotlin.coroutines.resume
import kotlin.coroutines.suspendCoroutine

class AndroidLocationHost(context: Context) : LocationHost {
    private val context = context.applicationContext
    private val manager = this.context.getSystemService(Context.LOCATION_SERVICE) as LocationManager
    private val preferences = this.context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
    private val main = Handler(Looper.getMainLooper())
    private var listener: LocationListener? = null

    // The permission request (main thread only): those waiting for its
    // answer, and its launcher in the activity that has it now.
    private val waiting = mutableListOf<Continuation<Int>>()
    private var launcher: ActivityResultLauncher<Array<String>>? = null
    private var launcherActivity: Activity? = null

    /** What was last reported to Swift: the authorization, reduced accuracy, services on. */
    private var reported: Triple<Int, Boolean, Boolean>? = null

    init {
        (context.applicationContext as? Application)?.registerActivityLifecycleCallbacks(ActivityWatch())
    }

    // MARK: Authorization

    private fun declared(permission: String): Boolean = try {
        val info = context.packageManager.getPackageInfo(context.packageName, PackageManager.GET_PERMISSIONS)
        info.requestedPermissions?.contains(permission) == true
    } catch (e: Exception) {
        false
    }

    private fun granted(permission: String) =
        context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    private val fineDeclared by lazy { declared(Manifest.permission.ACCESS_FINE_LOCATION) }
    private val coarseDeclared by lazy { declared(Manifest.permission.ACCESS_COARSE_LOCATION) }
    private var warnedUndeclared = false

    override fun servicesEnabled(): Boolean =
        if (Build.VERSION.SDK_INT >= 28) manager.isLocationEnabled
        else manager.isProviderEnabled(LocationManager.GPS_PROVIDER) || manager.isProviderEnabled(LocationManager.NETWORK_PROVIDER)

    /** Said once, when the app first asks for the location or the permission
     *  (not when the provider reads its state, which every app does as it
     *  starts, CoreLocation being linked into each). */
    private fun warnIfUndeclared() {
        if (fineDeclared || coarseDeclared || warnedUndeclared) return
        warnedUndeclared = true
        android.util.Log.w(
            "Isomer",
            "CoreLocation: the app's manifest declares neither ACCESS_FINE_LOCATION nor ACCESS_COARSE_LOCATION, " +
                "so location is restricted (isomer_android_application's `location`, or the app's own manifest)",
        )
    }

    override fun authorization(): Int {
        if (!fineDeclared && !coarseDeclared) return RESTRICTED
        val fine = granted(Manifest.permission.ACCESS_FINE_LOCATION)
        val coarse = granted(Manifest.permission.ACCESS_COARSE_LOCATION)
        if (fine || coarse) {
            val background = Build.VERSION.SDK_INT >= 29 && granted(Manifest.permission.ACCESS_BACKGROUND_LOCATION)
            return if (background) AUTHORIZED_ALWAYS else AUTHORIZED_WHEN_IN_USE
        }
        return if (preferences.getBoolean(ASKED, false)) DENIED else NOT_DETERMINED
    }

    override fun reducedAccuracy(): Boolean =
        !granted(Manifest.permission.ACCESS_FINE_LOCATION) && granted(Manifest.permission.ACCESS_COARSE_LOCATION)

    override suspend fun requestAuthorization(always: Boolean): Int = suspendCoroutine { continuation ->
        main.post {
            warnIfUndeclared()
            val current = authorization()
            val activity = NativeBridge.activity?.get() as? ComponentActivity
            if (current != NOT_DETERMINED || (activity == null && waiting.isEmpty())) {
                if (activity == null && current == NOT_DETERMINED) {
                    android.util.Log.w("Isomer", "CoreLocation: no ComponentActivity hosts the app, so the permission can't be asked for")
                }
                continuation.resume(current)
                return@post
            }
            waiting.add(continuation)
            // Asked already: this one waits for the same answer.
            if (waiting.size > 1 || activity == null) return@post
            // Only what the manifest declares is asked for. Background
            // location is never asked for here: Android asks for it apart,
            // and only where the app declares it.
            val permissions = buildList {
                if (fineDeclared) add(Manifest.permission.ACCESS_FINE_LOCATION)
                if (coarseDeclared) add(Manifest.permission.ACCESS_COARSE_LOCATION)
            }.toTypedArray()
            register(activity).launch(permissions)
        }
    }

    /** The permission request's launcher in `activity`, under the one key the
     *  registry keeps across the activity's recreation. */
    private fun register(activity: ComponentActivity): ActivityResultLauncher<Array<String>> {
        launcher?.unregister()
        val registered = activity.activityResultRegistry.register(
            PERMISSION_KEY, ActivityResultContracts.RequestMultiplePermissions(),
        ) { answered() }
        launcher = registered
        launcherActivity = activity
        return registered
    }

    private fun answered() {
        preferences.edit().putBoolean(ASKED, true).apply()
        launcher?.unregister()
        launcher = null
        launcherActivity = null
        val status = authorization()
        // The answer goes back with the request; not reported again on resume.
        reported = state()
        val resumed = waiting.toList()
        waiting.clear()
        for (continuation in resumed) continuation.resume(status)
    }

    private fun state() = Triple(authorization(), reducedAccuracy(), servicesEnabled())

    /** Tells Swift of a change made while the app was away (Settings). */
    private fun reportIfChanged() {
        val now = state()
        val before = reported
        reported = now
        if (before != null && before != now) SwiftUIBridge.isomerLocationAuthorizationChanged()
    }

    private inner class ActivityWatch : Application.ActivityLifecycleCallbacks {
        override fun onActivityCreated(activity: Activity, savedInstanceState: android.os.Bundle?) {
            // Recreated while the dialog is up: its registry, restored, holds
            // the request; the answer comes to the launcher registered here.
            if (waiting.isNotEmpty() && savedInstanceState != null && activity is ComponentActivity) register(activity)
        }
        override fun onActivityResumed(activity: Activity) {
            reportIfChanged()
        }
        override fun onActivityDestroyed(activity: Activity) {
            if (activity === launcherActivity) {
                // Its state was saved with the request in it; the new one
                // registers again.
                launcher?.unregister()
                launcher = null
                launcherActivity = null
            }
        }
        override fun onActivityStarted(activity: Activity) {}
        override fun onActivityPaused(activity: Activity) {}
        override fun onActivityStopped(activity: Activity) {}
        override fun onActivitySaveInstanceState(activity: Activity, outState: android.os.Bundle) {}
    }

    // MARK: Locations

    /** The provider for `desiredAccuracy` meters among those allowed and on. */
    private fun provider(desiredAccuracy: Double): String? {
        val fine = granted(Manifest.permission.ACCESS_FINE_LOCATION)
        val candidates = buildList {
            if (Build.VERSION.SDK_INT >= 31) add(LocationManager.FUSED_PROVIDER)
            if (fine && desiredAccuracy <= 100) add(LocationManager.GPS_PROVIDER)
            add(LocationManager.NETWORK_PROVIDER)
            if (fine) add(LocationManager.GPS_PROVIDER)
        }
        return candidates.firstOrNull { manager.allProviders.contains(it) && manager.isProviderEnabled(it) }
    }

    @SuppressLint("MissingPermission")
    override suspend fun requestLocation(desiredAccuracy: Double): LocationHostFix = suspendCoroutine { continuation ->
        main.post {
            warnIfUndeclared()
            if (authorization() !in listOf(AUTHORIZED_WHEN_IN_USE, AUTHORIZED_ALWAYS)) {
                continuation.resume(failure(DENIED_FAILURE))
                return@post
            }
            // Location services off: denied, as iOS's kCLErrorDenied.
            if (!servicesEnabled()) {
                continuation.resume(failure(DENIED_FAILURE))
                return@post
            }
            val provider = provider(desiredAccuracy)
            if (provider == null) {
                continuation.resume(failure(UNKNOWN_FAILURE))
                return@post
            }
            var answered = false
            fun answer(location: Location?) {
                if (answered) return
                answered = true
                continuation.resume(location?.let(::fix) ?: failure(UNKNOWN_FAILURE))
            }
            val single = object : LocationListener {
                override fun onLocationChanged(location: Location) {
                    manager.removeUpdates(this)
                    answer(location)
                }
                @Deprecated("Deprecated in Java")
                override fun onStatusChanged(provider: String?, status: Int, extras: android.os.Bundle?) {}
                override fun onProviderEnabled(provider: String) {}
                override fun onProviderDisabled(provider: String) {}
            }
            try {
                manager.requestLocationUpdates(provider, 0L, 0f, single, Looper.getMainLooper())
            } catch (e: SecurityException) {
                answer(null)
                return@post
            }
            // The best had in a few seconds: a recent last-known fix, else none.
            main.postDelayed({
                manager.removeUpdates(single)
                val last = try { manager.getLastKnownLocation(provider) } catch (e: SecurityException) { null }
                val recent = last?.takeIf { System.currentTimeMillis() - it.time < STALE_MILLIS }
                answer(recent)
            }, SINGLE_TIMEOUT_MILLIS)
        }
    }

    @SuppressLint("MissingPermission")
    override fun startUpdates(desiredAccuracy: Double, distanceFilter: Double) {
        main.post {
            warnIfUndeclared()
            stopListening()
            val provider = provider(desiredAccuracy)
            // Not allowed, or location services off (as iOS's kCLErrorDenied):
            // denied. On, but no provider yet: unknown, and updates go on.
            if (!servicesEnabled() || authorization() !in listOf(AUTHORIZED_WHEN_IN_USE, AUTHORIZED_ALWAYS)) {
                SwiftUIBridge.isomerLocationUpdated(failure(DENIED_FAILURE))
                return@post
            }
            if (provider == null) {
                SwiftUIBridge.isomerLocationUpdated(failure(UNKNOWN_FAILURE))
                return@post
            }
            val updates = object : LocationListener {
                override fun onLocationChanged(location: Location) {
                    SwiftUIBridge.isomerLocationUpdated(fix(location))
                }
                @Deprecated("Deprecated in Java")
                override fun onStatusChanged(provider: String?, status: Int, extras: android.os.Bundle?) {}
                override fun onProviderEnabled(provider: String) {}
                override fun onProviderDisabled(provider: String) {}
            }
            try {
                manager.requestLocationUpdates(
                    provider, UPDATE_MILLIS, maxOf(0.0, distanceFilter).toFloat(), updates, Looper.getMainLooper(),
                )
                listener = updates
            } catch (e: SecurityException) {
                SwiftUIBridge.isomerLocationUpdated(failure(DENIED_FAILURE))
            }
        }
    }

    override fun stopUpdates() {
        main.post { stopListening() }
    }

    private fun stopListening() {
        listener?.let { manager.removeUpdates(it) }
        listener = null
    }

    private fun failure(code: Int) = LocationHostFix(
        failure = code, latitude = 0.0, longitude = 0.0, altitude = 0.0, horizontalAccuracy = -1.0,
        verticalAccuracy = -1.0, course = -1.0, courseAccuracy = -1.0, speed = -1.0, speedAccuracy = -1.0, timestamp = 0.0,
    )

    private fun fix(location: Location): LocationHostFix {
        val modern = Build.VERSION.SDK_INT >= 26
        return LocationHostFix(
            failure = -1,
            latitude = location.latitude,
            longitude = location.longitude,
            altitude = if (location.hasAltitude()) location.altitude else 0.0,
            horizontalAccuracy = if (location.hasAccuracy()) location.accuracy.toDouble() else -1.0,
            verticalAccuracy = if (modern && location.hasAltitude() && location.hasVerticalAccuracy()) location.verticalAccuracyMeters.toDouble() else -1.0,
            course = if (location.hasBearing()) location.bearing.toDouble() else -1.0,
            courseAccuracy = if (modern && location.hasBearingAccuracy()) location.bearingAccuracyDegrees.toDouble() else -1.0,
            speed = if (location.hasSpeed()) location.speed.toDouble() else -1.0,
            speedAccuracy = if (modern && location.hasSpeedAccuracy()) location.speedAccuracyMetersPerSecond.toDouble() else -1.0,
            timestamp = location.time / 1000.0,
        )
    }

    companion object {
        // IsomerLocationAuthorization's (CLAuthorizationStatus') values.
        const val NOT_DETERMINED = 0
        const val RESTRICTED = 1
        const val DENIED = 2
        const val AUTHORIZED_ALWAYS = 3
        const val AUTHORIZED_WHEN_IN_USE = 4
        // IsomerLocationFailure's.
        private const val UNKNOWN_FAILURE = 0
        private const val DENIED_FAILURE = 1

        private const val PREFERENCES = "dev.isomer.location"
        private const val ASKED = "asked"
        private const val PERMISSION_KEY = "dev.isomer.location.permission"
        private const val SINGLE_TIMEOUT_MILLIS = 10_000L
        private const val STALE_MILLIS = 120_000L
        private const val UPDATE_MILLIS = 1_000L
        private var installed = false

        /** Installs the host as CoreLocation's platform provider; once. */
        @Synchronized
        fun install(context: Context) {
            if (installed) return
            installed = true
            SwiftUIBridge.installIsomerLocationHost(host = AndroidLocationHost(context))
        }
    }
}
