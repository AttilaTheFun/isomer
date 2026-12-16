package dev.isomer.runtime

// Incremental adoption (Level 3) for Compose host apps: the `Isomer()`
// composable drops a SwiftUI surface into an existing Compose hierarchy —
// the Compose analogue of `UIHostingController`. The Swift side decides what
// renders (its `@main` App, or whatever a `IsomerHostingController`
// installed); this composable boots the runtime on first composition and
// forwards the host lifecycle to `@Environment(\.scenePhase)`.

import android.app.Activity
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.activity.OnBackPressedCallback
import androidx.activity.compose.LocalOnBackPressedDispatcherOwner
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver

/** Install the native compiled-Swift event sink: node events feed the in-process
 * Swift runtime through SwiftUIBridge, then the tree re-renders and Choreographer
 * frames keep coming while a transition runs. The interpreter's default sink is a
 * no-op (it must not reference SwiftUIBridge — that keeps it Swift-free for the
 * wasm cell); the native path opts in here. */
internal fun installNativeEventSink() {
    IsoEventRouter.sink = { id, value ->
        android.os.Trace.beginSection("iso:event")
        try { SwiftUIBridge.nativeHostEvent(id, value) } finally { android.os.Trace.endSection() }
        // Render only what the event changed (a scrolled list's row report
        // usually changes nothing).
        if (SwiftUIBridge.nativeWantsRender()) {
            NativeBridge.render()
            NativeBridge.pumpFramesIfNeeded()
        }
    }
    IsoEventRouter.keySink = { id, value ->
        val handled = SwiftUIBridge.nativeKeyEvent(id, value)
        if (SwiftUIBridge.nativeWantsRender()) {
            NativeBridge.render()
            NativeBridge.pumpFramesIfNeeded()
        }
        handled
    }
}

/** The native compiled-Swift Compose entry: renders the shared tree and wires
 * system back into the runtime. (The wasm path renders `IsoNode` directly with
 * its own theming; see //android/libraries/wasm_view WasmView.)
 *
 * A back SwiftUI doesn't take (nothing to pop or dismiss) runs
 * [onBackUnhandled] when there is one, and otherwise goes on to the host's own
 * back handling (its `OnBackPressedDispatcher`'s other callbacks: a fragment's
 * pop, and with none, the activity's finish). [background] is drawn behind the
 * tree, the theme's background when null; `Color.Transparent` shows what the
 * host draws behind it. */
@Composable
fun IsoTree(onBackUnhandled: (() -> Unit)? = null, background: Color? = null) {
    val activity = LocalContext.current as? Activity
    // The window's size, told to the runtime whenever it changes. The runtime
    // starts once, with the size it had then; turned, the phone makes the
    // Activity again but the runtime runs on, and it built for the old width
    // (its size class too) while the columns here were laid out for the new:
    // a regular split view around a compact sidebar.
    val configuration = LocalConfiguration.current
    LaunchedEffect(configuration.screenWidthDp, configuration.screenHeightDp) {
        val metrics = (activity ?: return@LaunchedEffect).resources.displayMetrics
        val width = metrics.widthPixels / metrics.density
        val height = metrics.heightPixels / metrics.density
        NativeBridge.dispatchToRuntime { NativeBridge.nativeResize(width, height) }
    }
    // Depend on imageTick so async image loads recompose.
    @Suppress("UNUSED_VARIABLE") val tick = ComposeTreeState.imageTick.value
    val root = ComposeTreeState.tree.value ?: return
    val dark = isSystemInDarkTheme()
    // SwiftUI's colorScheme follows what the composition sees, with no host
    // code: an activity that handles `uiMode` itself
    // (android:configChanges="uiMode") isn't recreated on a theme change,
    // but its configuration (and this) changes all the same.
    LaunchedEffect(dark) { IsomerRuntime.setColorScheme(dark) }
    val scheme = isoColorScheme(dark)
    MaterialGrounds.scheme = scheme
    MaterialGrounds.dark = dark
    IsoBackHandler(activity, onBackUnhandled) { NativeBridge.nativeBack() }
    MaterialTheme(colorScheme = scheme) {
        Surface(Modifier.fillMaxSize(), color = background ?: MaterialTheme.colorScheme.background) {
            IsoRoot(root)
        }
    }
}

/** System back: SwiftUI's first ([back] pops or dismisses, answering whether
 * it did), then [onBackUnhandled], or the host's own callbacks after this one
 * (the activity's finish when it has none). */
@Composable
internal fun IsoBackHandler(activity: Activity?, onBackUnhandled: (() -> Unit)?, back: () -> Boolean) {
    val dispatcher = LocalOnBackPressedDispatcherOwner.current?.onBackPressedDispatcher
    val unhandled = rememberUpdatedState(onBackUnhandled)
    val swiftUI = rememberUpdatedState(back)
    val callback = remember(dispatcher) {
        object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                if (swiftUI.value()) {
                    NativeBridge.render()
                    NativeBridge.pumpFramesIfNeeded()
                    return
                }
                val own = unhandled.value
                if (own != null) return own()
                // On to the callbacks registered before this one.
                isEnabled = false
                if (dispatcher != null) dispatcher.onBackPressed() else activity?.finish()
                isEnabled = true
            }
        }
    }
    DisposableEffect(callback, dispatcher) {
        dispatcher?.addCallback(callback)
        onDispose { callback.remove() }
    }
}

/** The app's SwiftUI here. [onBackUnhandled] and [background] as [IsoTree]'s:
 * an app that shows Isomer in one of its own screens pops that screen on a
 * back SwiftUI doesn't take, and can show its own background through it. */
@Composable
fun Isomer(modifier: Modifier = Modifier, onBackUnhandled: (() -> Unit)? = null, background: Color? = null) {
    val context = LocalContext.current
    remember {
        (context as? Activity)?.let { IsomerRuntime.startCompose(it) }
        true
    }
    // Host lifecycle -> @Environment(\.scenePhase).
    val lifecycleOwner = LocalLifecycleOwner.current
    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_RESUME -> IsomerRuntime.setScenePhase("active")
                Lifecycle.Event.ON_PAUSE -> IsomerRuntime.setScenePhase("inactive")
                Lifecycle.Event.ON_STOP -> IsomerRuntime.setScenePhase("background")
                else -> {}
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }
    // The scene's Compose state (scroll positions, fields) kept across this
    // composition being made again (IsomerScene.kt).
    Box(modifier.fillMaxSize()) { IsomerSceneState { IsoTree(onBackUnhandled, background) } }
}
