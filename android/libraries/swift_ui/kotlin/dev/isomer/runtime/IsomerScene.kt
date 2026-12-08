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
//   holds its activity, and must never outlive it.

import android.app.Activity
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
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.LifecycleOwner

internal object IsomerScene {
    /** The key the scene's state goes under in the host's saved state. */
    const val SAVED_KEY = "dev.isomer.scene"

    /** The default scene's saved Compose state between compositions. */
    var saved: Map<String, List<Any?>>? = null

    /** Kept host views, by their activity and key. */
    private val views = java.util.WeakHashMap<Activity, MutableMap<String, View>>()
    private val watched = java.util.WeakHashMap<Activity, Boolean>()

    /** Forgets what is kept for [activity] when it is destroyed: its views
     *  always, the scene's state when it finishes for good. */
    fun watch(activity: Activity) {
        if (watched.put(activity, true) != null) return
        val owner = activity as? LifecycleOwner ?: return
        owner.lifecycle.addObserver(object : LifecycleEventObserver {
            override fun onStateChanged(source: LifecycleOwner, event: Lifecycle.Event) {
                if (event != Lifecycle.Event.ON_DESTROY) return
                source.lifecycle.removeObserver(this)
                views.remove(activity)
                watched.remove(activity)
                if (activity.isFinishing && !activity.isChangingConfigurations) saved = null
            }
        })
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

internal fun Context.findActivity(): Activity? {
    var context: Context? = this
    while (context is ContextWrapper) {
        if (context is Activity) return context
        context = context.baseContext
    }
    return null
}

/** The scene's saved-state registry: restored from what the last composition
 *  left (or the host's savedInstanceState), saved back when this one goes. */
@Composable
internal fun IsomerSceneState(content: @Composable () -> Unit) {
    val parent = LocalSaveableStateRegistry.current
    val activity = LocalContext.current.findActivity()
    val registry = remember {
        activity?.let(IsomerScene::watch)
        @Suppress("UNCHECKED_CAST")
        val restored = IsomerScene.saved ?: (parent?.consumeRestored(IsomerScene.SAVED_KEY) as? Map<String, List<Any?>>)
        SaveableStateRegistry(restored) { parent?.canBeSaved(it) ?: true }
    }
    androidx.compose.runtime.CompositionLocalProvider(LocalSaveableStateRegistry provides registry) { content() }
    // After the content: effects are forgotten in reverse order, so this
    // saves while the content's rememberSaveables are still registered (as
    // Compose's own SaveableStateProvider does).
    DisposableEffect(registry, parent) {
        // Into the host's savedInstanceState too, where it can be saved there.
        val entry = parent?.registerProvider(IsomerScene.SAVED_KEY) { registry.performSave() }
        onDispose {
            // A composition goes after its activity's ON_DESTROY: one finishing
            // for good keeps nothing (IsomerScene.watch has cleared it).
            val finished = activity != null && activity.isFinishing && !activity.isChangingConfigurations
            IsomerScene.saved = if (finished) null else registry.performSave()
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
