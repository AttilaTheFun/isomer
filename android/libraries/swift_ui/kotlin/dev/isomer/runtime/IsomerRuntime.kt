package dev.isomer.runtime

import android.app.Activity
import android.app.ActivityManager
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.net.Uri
import android.os.Build
import android.view.HapticFeedbackConstants
import android.view.WindowInsetsController
import android.view.WindowManager

/**
 * The app-facing runtime facade. Embedding surfaces (`Isomer()`
 * composable, `IsomerFragment`, `IsomerView`) and generated
 * `MainActivity`s route through here: starting the Swift runtime, forwarding
 * the Activity lifecycle to `@Environment(\.scenePhase)`, delivering VIEW
 * intents to `.onOpenURL`, and applying `platformCommand`s (window title,
 * status-bar style, keep-screen-on) to the current Activity.
 */
object IsomerRuntime {
    private var started = false
    private const val rendererKey = "dev.isomer.graphics.nextRenderer"
    private var processRenderer: String? = null

    // The Swift runtime and renderer binding survive Activity recreation.
    // Read the preference only for the first full-app launch in this process.
    fun launchRenderer(activity: Activity, defaultRenderer: String): String {
        processRenderer?.let { return it }
        val preferences = activity.getSharedPreferences("isomer", Context.MODE_PRIVATE)
        fun valid(name: String?) = name?.takeIf { it == "openGL" || it == "jetpackCompose" }
        val saved = valid(preferences.getString(rendererKey, null))
            ?: valid(preferences.getString("renderer", null)) ?: defaultRenderer
        val active = valid(activity.intent.getStringExtra("renderer")) ?: saved
        fun label(name: String) = if (name == "openGL") "MetalRenderer" else "Jetpack Compose"
        android.system.Os.setenv("ISOMER_COMPONENT_RENDERER", "Jetpack Compose", true)
        android.system.Os.setenv("ISOMER_RENDERER_ACTIVE", label(active), true)
        android.system.Os.setenv("ISOMER_RENDERER_NEXT", label(saved), true)
        processRenderer = active
        return active
    }
    private val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())

    /** Runs `block` now on the main thread, or posts it there. */
    private fun onMain(block: () -> Unit) {
        if (android.os.Looper.myLooper() == android.os.Looper.getMainLooper()) block() else mainHandler.post(block)
    }

    /**
     * What the app's Swift needs before any of it runs: its directories in
     * the environment, where Foundation's FileManager finds them
     * (AppDirectories), Foundation's networking (NetworkHosts) and the
     * Isomer module's SecureStore (AndroidSecureStoreHost), CoreLocation's
     * and AVFoundation's hosts. Each embedding
     * surface calls it as it is made, on the main thread, and the generated
     * MainActivity first of all; once is enough.
     */
    fun prepare(context: Context) {
        AppDirectories.prepare(context)
        NetworkHosts.install()
        AndroidSecureStoreHost.install(context)
        AndroidLocationHost.install(context)
        AndroidAudioInputHost.install(context)
    }

    /**
     * Boot the Swift runtime under the JetpackComposeRenderer.
     * Idempotent — the first embedding surface wires everything up. The GL
     * (SwiftGPU-drawn) path boots via `IsomerView` instead, on surface
     * creation.
     */
    fun startCompose(activity: Activity, embedded: Boolean = true) {
        prepare(activity)
        attach(activity, embedded)
        if (started) return
        started = true
        // The interpreter's event sink defaults to a no-op (Swift-free); the
        // native compiled-Swift path opts into the SwiftUIBridge-backed sink.
        installNativeEventSink()
        NativeBridge.appContext = activity.applicationContext
        NativeBridge.density = activity.resources.displayMetrics.density
        // Process-wide, so it holds no activity: the first one to host
        // Isomer would otherwise be kept for the life of the process.
        NativeBridge.onImageLoaded = {
            mainHandler.post { ComposeTreeState.imageTick.value++ }
        }
        val metrics = activity.resources.displayMetrics
        NativeBridge.nativeStart(
            metrics.widthPixels / NativeBridge.density,
            metrics.heightPixels / NativeBridge.density,
            renderer = "jetpackCompose",
        )
    }

    /** Point platform commands (title, status bar, …) at this Activity.
     * Embedded surfaces (`embedded = true`, the default for the composable /
     * fragment) don't reconfigure the host's window title. */
    fun attach(activity: Activity, embedded: Boolean = true) {
        val weak = java.lang.ref.WeakReference(activity)
        NativeBridge.activity = weak
        // Process-wide: it reaches the activity through the weak reference,
        // and drops a command once that activity is gone.
        NativeBridge.platformCommandHandler = { key, value ->
            if (!(embedded && (key == "windowTitle" || key == "nextRenderer"))) {
                onMain {
                    val current = weak.get()
                    if (current != null && !current.isDestroyed) apply(current, key, value)
                }
            }
        }
        // Initial system appearance. The Isomer() composable follows changes
        // itself; a host drawing through IsomerView calls [setColorScheme]
        // from onConfigurationChanged.
        setColorScheme(activity.resources.configuration)
        // The activity the system's screens start from (an app opened, an
        // install's confirmation).
        AppPackages.activity = java.lang.ref.WeakReference(activity)
    }

    /** Forward the system appearance (initially via [attach]; on change from
     * the Activity's onConfigurationChanged). Maps `uiMode` night mode to the
     * runtime's adaptive semantic palette. */
    fun setColorScheme(configuration: android.content.res.Configuration) {
        setColorScheme(
            (configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK) ==
                android.content.res.Configuration.UI_MODE_NIGHT_YES,
        )
    }

    /** Dark or light, as the `Isomer()` composable sees it (isSystemInDarkTheme). */
    fun setColorScheme(dark: Boolean) {
        NativeBridge.dispatchToRuntime { SwiftUIBridge.nativeSetColorScheme(dark) }
    }

    /**
     * Forward the Activity lifecycle: call with "active" from onResume,
     * "inactive" from onPause, "background" from onStop.
     */
    fun setScenePhase(phase: String) {
        NativeBridge.dispatchToRuntime { SwiftUIBridge.nativeSetScenePhase(phase) }
    }

    /** Deliver a VIEW intent's data URL to `.onOpenURL` handlers. */
    fun openURL(url: Uri?) {
        val value = url?.toString() ?: return
        NativeBridge.dispatchToRuntime { SwiftUIBridge.nativeOpenURL(value) }
    }

    /** The system's haptic nearest a SwiftUI feedback ("success",
     * "impact:heavy:1.0"…); the newer constants where the system has them. */
    private fun hapticConstant(name: String): Int {
        val parts = name.split(":")
        val api30 = Build.VERSION.SDK_INT >= 30
        val api34 = Build.VERSION.SDK_INT >= 34
        return when (parts[0]) {
            "success", "pathComplete" ->
                if (api30) HapticFeedbackConstants.CONFIRM else HapticFeedbackConstants.VIRTUAL_KEY
            "error" -> if (api30) HapticFeedbackConstants.REJECT else HapticFeedbackConstants.LONG_PRESS
            "warning" -> HapticFeedbackConstants.LONG_PRESS
            "selection" -> HapticFeedbackConstants.CLOCK_TICK
            "increase", "decrease" ->
                if (api34) HapticFeedbackConstants.SEGMENT_TICK else HapticFeedbackConstants.CLOCK_TICK
            "alignment" ->
                if (api34) HapticFeedbackConstants.SEGMENT_FREQUENT_TICK else HapticFeedbackConstants.CLOCK_TICK
            "start" -> if (api30) HapticFeedbackConstants.GESTURE_START else HapticFeedbackConstants.VIRTUAL_KEY
            "stop" -> if (api30) HapticFeedbackConstants.GESTURE_END else HapticFeedbackConstants.VIRTUAL_KEY
            "levelChange" -> HapticFeedbackConstants.CONTEXT_CLICK
            "impact" -> when (parts.getOrNull(1)) {
                "light", "soft" -> HapticFeedbackConstants.KEYBOARD_TAP
                "heavy", "rigid" -> HapticFeedbackConstants.LONG_PRESS
                else -> HapticFeedbackConstants.VIRTUAL_KEY
            }
            else -> HapticFeedbackConstants.VIRTUAL_KEY
        }
    }

    private fun apply(activity: Activity, key: String, value: String) {
        when (key) {
            "nextRenderer" -> {
                val name = when (value) {
                    "metal" -> "openGL"
                    "component" -> "jetpackCompose"
                    else -> return
                }
                activity.getSharedPreferences("isomer", Context.MODE_PRIVATE)
                    .edit().putString(rendererKey, name).apply()
            }
            // `ShareLink`: the system's share sheet.
            "share" -> {
                val send = android.content.Intent(android.content.Intent.ACTION_SEND)
                    .setType("text/plain")
                    .putExtra(android.content.Intent.EXTRA_TEXT, value)
                activity.startActivity(android.content.Intent.createChooser(send, null))
            }
            "windowTitle" -> {
                activity.title = value
                @Suppress("DEPRECATION")
                activity.setTaskDescription(ActivityManager.TaskDescription(value))
            }
            "statusBarStyle" -> if (Build.VERSION.SDK_INT >= 30) {
                activity.window.insetsController?.setSystemBarsAppearance(
                    if (value != "dark") WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS else 0,
                    WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS,
                )
            }
            "keepScreenOn" -> {
                if (value == "1") {
                    activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                } else {
                    activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                }
            }
            // `UIPasteboard.general.string = …`: the system clipboard.
            "copy" -> {
                val clipboard = activity.getSystemService(ClipboardManager::class.java)
                clipboard?.setPrimaryClip(ClipData.newPlainText("", value))
            }
            // `.sensoryFeedback`: the view's haptic, as the system's
            // settings allow.
            "haptic" -> activity.window.decorView.performHapticFeedback(hapticConstant(value))
            // The Isomer module's `.onShake`: the accelerometer watched while
            // a view has one ("1"), let go when none has ("0").
            "shake" -> ShakeDetector.listen(activity, value == "1") {
                NativeBridge.dispatchToRuntime { SwiftUIBridge.nativeShake() }
            }
            // Unknown keys are ignored by design (forward-compatible channel).
        }
    }
}
