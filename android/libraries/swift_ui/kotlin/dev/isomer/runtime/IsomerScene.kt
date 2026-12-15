package dev.isomer.runtime

// What an embedded SwiftUI scene keeps when the view showing it is destroyed
// and made again (a tab switched with Fragment replace, a pager page
// recycled, an activity recreated): its Compose state and its app host views
// (docs/adoption_levels.md, "On Android: what an embedded scene keeps").
// Swift's own state needs nothing: the runtime and its scene live for the
// process.
//
// - The scene's saved Compose state (every rememberSaveable under Isomer():
//   scroll positions, lazy lists, fields) is kept here between compositions,
//   and joins the host's savedInstanceState where it can be saved there. It
//   is forgotten when the activity hosting the scene finishes for good, not
//   on a configuration change.
// - App host views made with [AppHostViews.KeptAndroidView] are kept between
//   compositions within one activity and dropped when that activity is
//   destroyed for any reason (a recreated activity makes them again): a View
//   holds its activity, and must never outlive it. Any activity, a
//   LifecycleOwner or not: its destruction is heard through the
//   application's activity callbacks.
// - A saved value no composition asks for again (its view gone for good) is
//   dropped after three saves without it, so the saved state doesn't grow
//   with every screen the scene has shown; one merely not composed for a
//   while (a tab not shown) keeps it that long.
// - A scene by key (IsomerScenes.kt) keeps its saved state under its key,
//   until the host forgets it: not dropped when an activity finishes.

import android.app.Activity
import android.app.Application
import android.os.Bundle
import android.content.Context
import android.content.ContextWrapper
import android.view.View
import android.view.ViewGroup
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.LocalSaveableStateRegistry
import androidx.compose.runtime.saveable.SaveableStateRegistry
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner

internal object IsomerScene {
    /** The key the scene's state goes under in the host's saved state. */
    const val SAVED_KEY = "dev.isomer.scene"

    /** The default scene's saved Compose state between compositions. */
    var saved: Map<String, List<Any?>>? = null

    /** Each scene by key's saved Compose state, until it is forgotten. */
    val keyedSaved = mutableMapOf<String, Map<String, List<Any?>>>()

    /** How many saves in a row each saved key has gone unused, by scene
     *  ("" the default). */
    private val unusedSaves = mutableMapOf<String, MutableMap<String, Int>>()

    /** The scenes by key alive (IsomerScenes.kt, which is native-only:
     *  this file is the interpreter's too). */
    val liveScenes = mutableSetOf<String>()

    /** Forgets what is kept for the scene [key] (IsomerScenes.forget). */
    fun forgetScene(key: String) {
        liveScenes.remove(key)
        keyedSaved.remove(key)
        unusedSaves.remove(key)
    }

    /** Kept host views, by their activity and key. */
    private val views = java.util.WeakHashMap<Activity, MutableMap<String, View>>()
    private var callbacks: Application.ActivityLifecycleCallbacks? = null

    /** Forgets what is kept for an activity when it is destroyed: its views
     *  always, the scene's state when it finishes for good. Through the
     *  application's activity callbacks, so any activity is heard (a
     *  LifecycleOwner or not); registered once. */
    fun watch(activity: Activity) {
        if (callbacks != null) return
        val made = object : Application.ActivityLifecycleCallbacks {
            override fun onActivityDestroyed(destroyed: Activity) {
                views.remove(destroyed)
                if (destroyed.isFinishing && !destroyed.isChangingConfigurations) saved = null
            }
            override fun onActivityCreated(activity: Activity, state: Bundle?) {}
            override fun onActivityStarted(activity: Activity) {}
            override fun onActivityResumed(activity: Activity) {}
            override fun onActivityPaused(activity: Activity) {}
            override fun onActivityStopped(activity: Activity) {}
            override fun onActivitySaveInstanceState(activity: Activity, state: Bundle) {}
        }
        activity.application.registerActivityLifecycleCallbacks(made)
        callbacks = made
    }

    /** What [registry] saves, less what has gone unused three saves in a row. */
    fun save(registry: TrackingSaveableStateRegistry, scene: String = ""): Map<String, List<Any?>> {
        val unusedSaves = unusedSaves.getOrPut(scene) { mutableMapOf() }
        val all = registry.performSave()
        val kept = mutableMapOf<String, List<Any?>>()
        for ((key, value) in all) {
            val unused = if (key in registry.used) 0 else (unusedSaves[key] ?: 0) + 1
            if (unused >= 3) {
                unusedSaves.remove(key)
                continue
            }
            unusedSaves[key] = unused
            kept[key] = value
        }
        unusedSaves.keys.retainAll(kept.keys)
        return kept
    }

    fun takeView(activity: Activity?, key: String): View? {
        val view = activity?.let { views[it]?.remove(key) } ?: return null
        (view.parent as? ViewGroup)?.removeView(view)
        return view
    }

    fun keepView(activity: Activity?, key: String, view: View) {
        activity ?: return
        // An activity on its way out (finishing, recreated for a
        // configuration change, already past ON_DESTROY: a composition is
        // released as its window goes) keeps nothing. A view kept for it
        // would hold it, the map's value holding the map's weak key.
        val lifecycle = (activity as? LifecycleOwner)?.lifecycle
        if (activity.isDestroyed || activity.isFinishing || activity.isChangingConfigurations ||
            lifecycle?.currentState == Lifecycle.State.DESTROYED
        ) return
        views.getOrPut(activity) { mutableMapOf() }[key] = view
    }
}

/** A saveable-state registry that notes which keys this composition used
 *  (asked for, or saved), for [IsomerScene.save] to drop the rest in time. */
internal class TrackingSaveableStateRegistry(private val inner: SaveableStateRegistry) : SaveableStateRegistry by inner {
    val used = mutableSetOf<String>()

    override fun consumeRestored(key: String): Any? {
        used += key
        return inner.consumeRestored(key)
    }

    override fun registerProvider(key: String, valueProvider: () -> Any?): SaveableStateRegistry.Entry {
        used += key
        return inner.registerProvider(key, valueProvider)
    }
}

internal fun Context.findActivity(): Activity? {
    var context: Context? = this
    while (context is ContextWrapper) {
        if (context is Activity) return context
        context = context.baseContext
    }
    return null
}

/** The scene's saved-state registry: restored from what the last composition
 *  left (or the host's savedInstanceState), saved back when this one goes.
 *  [scene]: a scene by key's, "" the default scene's. */
@Composable
internal fun IsomerSceneState(scene: String = "", content: @Composable () -> Unit) {
    val parent = LocalSaveableStateRegistry.current
    val activity = LocalContext.current.findActivity()
    val savedKey = if (scene.isEmpty()) IsomerScene.SAVED_KEY else IsomerScene.SAVED_KEY + ":" + scene
    val registry = remember(scene) {
        activity?.let(IsomerScene::watch)
        val kept = if (scene.isEmpty()) IsomerScene.saved else IsomerScene.keyedSaved[scene]
        @Suppress("UNCHECKED_CAST")
        val restored = kept ?: (parent?.consumeRestored(savedKey) as? Map<String, List<Any?>>)
        TrackingSaveableStateRegistry(SaveableStateRegistry(restored) { parent?.canBeSaved(it) ?: true })
    }
    androidx.compose.runtime.CompositionLocalProvider(LocalSaveableStateRegistry provides registry) { content() }
    // After the content: effects are forgotten in reverse order, so this
    // saves while the content's rememberSaveables are still registered (as
    // Compose's own SaveableStateProvider does).
    DisposableEffect(registry, parent) {
        // Into the host's savedInstanceState too, where it can be saved there.
        val entry = parent?.registerProvider(savedKey) { IsomerScene.save(registry, scene) }
        onDispose {
            if (scene.isNotEmpty()) {
                // A scene by key keeps its state until it is forgotten.
                if (scene in IsomerScene.liveScenes) IsomerScene.keyedSaved[scene] = IsomerScene.save(registry, scene)
            } else {
                // A composition goes after its activity's ON_DESTROY: one
                // finishing for good keeps nothing (IsomerScene.watch has
                // cleared it).
                val finished = activity != null && activity.isFinishing && !activity.isChangingConfigurations
                IsomerScene.saved = if (finished) null else IsomerScene.save(registry)
            }
            entry?.unregister()
        }
    }
}

/** An Android View for an app host view (a map's SurfaceView, a player),
 *  kept while its activity lives: when the composition showing it is made
 *  again (a tab switched back, a pop), the same View comes back, its state
 *  with it, rather than a new one. [key] names it in the scene (the host
 *  view's `edit`, which the factory is given). A recreated activity makes it
 *  again. A SurfaceView's surface is still destroyed and made again as it
 *  leaves the window and comes back, as Android does: a GL view binds its
 *  new surface. */
@Composable
fun AppHostViews.KeptAndroidView(
    key: String,
    modifier: Modifier,
    factory: (Context) -> View,
    update: (View) -> Unit = {},
) {
    val activity = LocalContext.current.findActivity()
    AndroidView(
        factory = { context ->
            activity?.let(IsomerScene::watch)
            IsomerScene.takeView(activity, key) ?: factory(context)
        },
        modifier = modifier,
        update = update,
        onRelease = { view -> IsomerScene.keepView(activity, key, view) },
    )
}
