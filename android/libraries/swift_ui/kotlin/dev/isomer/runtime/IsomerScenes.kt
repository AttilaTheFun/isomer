package dev.isomer.runtime

// Scenes by key (N18): an app shown more than once in one process, each
// showing a scene of its own with its own state. A host keeps one per tab,
// pager page or screen of its own:
//
//     val profile = rememberIsomerScene("profile")
//     Isomer(scene = profile, modifier = Modifier.fillMaxSize())
//
// The key names the app's window group with that id (`WindowGroup(id:
// "profile") { … }` in its Swift), else its first: the same app again.
// Each scene is a root of its own in the Swift runtime: its own @State,
// navigation, scroll positions and fields, kept while the composable showing
// it comes and goes (a tab switched, a page recycled, an activity
// recreated), until the host forgets it (IsomerScenes.forget). The default
// `Isomer()` is unchanged, and the two may be shown side by side.
//
// - A scene's events find its root by their ids (Swift gives each scene's
//   handlers a prefix of its own), so app host views report as they always
//   have (AppHostViews.report).
// - Its frames come with the process's: one frame loop renders every root
//   that asked for one (nativeRender).
// - Its scenePhase is "active" while it is shown in a resumed activity,
//   "inactive" while the activity is paused, and "background" while it is
//   not shown or the activity is stopped. Its tasks keep running in the
//   background (timers, network), as an app's do there.
// - Its saved Compose state (rememberSaveable under it) is kept under its
//   key, and joins the host's savedInstanceState where it can be saved
//   there (IsomerScene.kt). Kept app host views follow the default scene's
//   rule: within one activity only, made again for a new one.
// - Back goes to the scene's navigation first; what it doesn't take goes on
//   to the host's own back handling.

import android.app.Activity
import androidx.activity.OnBackPressedCallback
import androidx.activity.compose.LocalOnBackPressedDispatcherOwner
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver

/** A scene shown by its key: [rememberIsomerScene], shown with
 *  `Isomer(scene = …)`. */
class IsomerSceneHandle internal constructor(val key: String) {
    /** Its tree, its events through the process's router (its handler ids
     *  carry its prefix, which Swift routes by). */
    internal val tree = IsoTreeState(IsoEventRouter)

    /** Whether Swift has made its root (nativeSceneStart). */
    internal var started = false

    /** The host Swift sends its frames to: the process's, but for its tree. */
    internal val host: AndroidHost = object : AndroidHost by NativeBridge.host {
        override fun renderTree(tree: ByteArray) {
            this@IsomerSceneHandle.tree.applyPatch(tree)
        }
    }
}

/** The scenes by key alive in the process. */
object IsomerScenes {
    private val scenes = mutableMapOf<String, IsomerSceneHandle>()

    /** The scene [key], made the first time it is asked for. */
    fun scene(key: String): IsomerSceneHandle {
        require(key.isNotEmpty()) { "a scene's key is not empty (Isomer() shows the default scene)" }
        return scenes.getOrPut(key) {
            IsomerScene.liveScenes += key
            IsomerSceneHandle(key)
        }
    }

    /** Whether the scene [key] is alive (asked for, not forgotten). */
    fun isAlive(key: String): Boolean = key in scenes

    /** Ends the scene [key]: its root in Swift, with its state, and its saved
     *  Compose state. Shown again, it starts anew. */
    fun forget(key: String) {
        val scene = scenes.remove(key) ?: return
        IsomerScene.forgetScene(key)
        if (scene.started) NativeBridge.dispatchToRuntime { SwiftUIBridge.nativeSceneForget(key) }
    }
}

/** The scene [key], kept by the process until [IsomerScenes.forget]. */
@Composable
fun rememberIsomerScene(key: String): IsomerSceneHandle = remember(key) { IsomerScenes.scene(key) }

/** Shows [scene] here, at this composable's size. */
@Composable
fun Isomer(scene: IsomerSceneHandle, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val activity = context.findActivity()
    remember {
        // The process's runtime and services first (the default root
        // installs the app, which the scene shows a window group of).
        activity?.let { IsomerRuntime.startCompose(it) }
        true
    }
    val key = scene.key
    val density = LocalDensity.current.density
    // Shown: active as its activity is; not shown: background.
    val lifecycleOwner = LocalLifecycleOwner.current
    DisposableEffect(lifecycleOwner, key) {
        fun phase(phase: String) {
            if (scene.started) NativeBridge.dispatchToRuntime { SwiftUIBridge.nativeSceneSetScenePhase(key, phase) }
        }
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_RESUME -> phase("active")
                Lifecycle.Event.ON_PAUSE -> phase("inactive")
                Lifecycle.Event.ON_STOP -> phase("background")
                else -> {}
            }
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose {
            lifecycleOwner.lifecycle.removeObserver(observer)
            phase("background")
        }
    }
    Box(
        modifier.fillMaxSize().onSizeChanged { size ->
            val width = size.width / density
            val height = size.height / density
            if (width > 0f && height > 0f) {
                NativeBridge.dispatchToRuntime {
                    // Made the first time (resized after): the scene comes
                    // up active, as the activity showing it is.
                    SwiftUIBridge.nativeSceneStart(key, scene.host, width.toDouble(), height.toDouble())
                    if (!scene.started) {
                        scene.started = true
                        val resumed = lifecycleOwner.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)
                        SwiftUIBridge.nativeSceneSetScenePhase(key, if (resumed) "active" else "inactive")
                    }
                }
            }
        },
    ) {
        IsomerSceneState(scene = key) { SceneTree(scene, activity) }
    }
}

/** A scene's tree, with its back handling. */
@Composable
private fun SceneTree(scene: IsomerSceneHandle, activity: Activity?) {
    // Back: the scene's navigation first, else on to the host's own.
    val dispatcher = LocalOnBackPressedDispatcherOwner.current?.onBackPressedDispatcher
    val callback = remember(scene.key, dispatcher) {
        object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                if (SwiftUIBridge.nativeSceneBack(scene.key)) {
                    NativeBridge.render()
                    NativeBridge.pumpFramesIfNeeded()
                } else {
                    isEnabled = false
                    if (dispatcher != null) dispatcher.onBackPressed() else activity?.finish()
                    isEnabled = true
                }
            }
        }
    }
    DisposableEffect(callback, dispatcher) {
        dispatcher?.addCallback(callback)
        onDispose { callback.remove() }
    }
    // Depend on imageTick so async image loads recompose.
    @Suppress("UNUSED_VARIABLE") val tick = ComposeTreeState.imageTick.value
    val root = scene.tree.tree.value ?: return
    val dark = isSystemInDarkTheme()
    LaunchedEffect(dark) { IsomerRuntime.setColorScheme(dark) }
    val colors = isoColorScheme(dark)
    MaterialGrounds.scheme = colors
    MaterialGrounds.dark = dark
    MaterialTheme(colorScheme = colors) {
        Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
            IsoRoot(root, scene.tree.events)
        }
    }
}
