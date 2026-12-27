package dev.isomer.runtime

import android.app.Activity
import android.app.DatePickerDialog
import android.content.Context
import android.view.View
import android.widget.AdapterView
import android.widget.ArrayAdapter
import android.widget.FrameLayout
import android.widget.Spinner
import android.widget.TextView
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.ui.platform.compositionContext
import androidx.lifecycle.findViewTreeLifecycleOwner
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import androidx.lifecycle.setViewTreeLifecycleOwner
import androidx.savedstate.setViewTreeSavedStateRegistryOwner
import org.json.JSONArray
import java.util.Calendar

/**
 * Reconciles native host-view widgets (Picker -> Spinner, DatePicker -> a
 * field that opens a DatePickerDialog) over the GL surface, keyed by id —
 * the Android analogue of the web DOM overlay in boot.js. Changes are sent
 * back to the runtime via NativeBridge.nativeHostEvent on the main thread.
 *
 * An app's own host views (a `PlatformViewRepresentable` whose kind the app
 * registers in [AppHostViews]) are the same composables the Compose host
 * draws, each in a ComposeView here. A SurfaceView among them (a map's, a
 * video's) is ordered above the GL surface (a media overlay): two plain
 * SurfaceViews in one window have no order, and the GL surface could cover it.
 */
class HostViewManager(
    private val activity: Activity,
    private val root: FrameLayout,
    private val surface: MainThreadGLSurface,
) : NativeBridge.HostViews {

    private class Entry(val kind: String, val view: View) {
        /** An app host view's node, which its composable reads. */
        var node: androidx.compose.runtime.MutableState<org.json.JSONObject>? = null
    }

    private val entries = HashMap<String, Entry>()

    /** SurfaceViews already ordered above the GL surface. */
    private val raised = java.util.Collections.newSetFromMap(java.util.WeakHashMap<View, Boolean>())

    private companion object {
        const val ACCENT = 0xFF0091FF.toInt()
        const val BAR_BG_LIGHT = 0xFAF9F9F9.toInt()
        const val BAR_BG_DARK = 0xF21C1C1E.toInt()
        const val TITLE_LIGHT = 0xD9000000.toInt()
        const val TITLE_DARK = 0xF2FFFFFF.toInt()
        const val TAB_INACTIVE_LIGHT = 0x8C000000.toInt()
        const val TAB_INACTIVE_DARK = 0x8CFFFFFF.toInt()
    }

    override fun sync(json: String) {
        activity.runOnUiThread { reconcile(json) }
    }

    /** A borderless native ripple for tappable bar buttons. */
    private fun rippleBackground(ctx: Context): android.graphics.drawable.Drawable? {
        val outValue = android.util.TypedValue()
        ctx.theme.resolveAttribute(android.R.attr.selectableItemBackgroundBorderless, outValue, true)
        return if (outValue.resourceId != 0) ctx.getDrawable(outValue.resourceId) else null
    }

    private fun sendEvent(id: String, value: String) {
        surface.queueEvent {
            if (NativeBridge.nativeHostEvent(id, value)) {
                surface.requestRender()
            }
        }
    }

    private fun reconcile(json: String) {
        val density = NativeBridge.density
        val specs = JSONArray(json)
        val seen = HashSet<String>()
        for (i in 0 until specs.length()) {
            val spec = specs.getJSONObject(i)
            val id = spec.getString("id")
            val kind = spec.getString("kind")
            seen.add(id)

            var entry = entries[id]
            if (entry == null || entry.kind != kind || otherStorage(entry, spec)) {
                entry?.let(::remove)
                val factory = AppHostViews.factories[kind]
                entry = factory?.let { appHostViewOrPlaceholder(id, kind, spec, it) } ?: Entry(kind, makeView(id, kind, spec))
                entries[id] = entry
                root.addView(entry.view)
            }

            val params = FrameLayout.LayoutParams(
                (spec.getDouble("w") * density).toInt(),
                (spec.getDouble("h") * density).toInt(),
            )
            params.leftMargin = (spec.getDouble("x") * density).toInt()
            params.topMargin = (spec.getDouble("y") * density).toInt()
            entry.view.layoutParams = params
            val node = entry.node
            if (node != null) {
                val next = appNode(id, kind, spec)
                if (next.toString() != node.value.toString()) node.value = next
            } else {
                updateView(id, entry.view, kind, spec)
            }
        }
        val iterator = entries.entries.iterator()
        while (iterator.hasNext()) {
            val e = iterator.next()
            if (!seen.contains(e.key)) {
                remove(e.value)
                iterator.remove()
            }
        }
    }

    /** Whether a web view was made to keep what its page stores and is now
     *  not to, or the other way round: settled when it is made. */
    private fun otherStorage(entry: Entry, spec: org.json.JSONObject): Boolean {
        val page = entry.view.tag as? IsomerPageWebView ?: return false
        return page.ephemeral != isEphemeral(spec)
    }

    private fun isEphemeral(spec: org.json.JSONObject) = spec.optJSONObject("params")?.optString("ephemeral") == "1"

    private fun remove(entry: Entry) {
        root.removeView(entry.view)
        (entry.view.tag as? IsomerPageWebView)?.close()
    }

    /** The node an app host view's composable reads, as the Compose host's
     *  (`v` its value, `params`, `options`, `edit` its event id). */
    private fun appNode(id: String, kind: String, spec: org.json.JSONObject) = org.json.JSONObject()
        .put("k", "hostView")
        .put("view", kind)
        .put("edit", id)
        .put("v", spec.optString("value"))
        .put("options", spec.optJSONArray("options") ?: JSONArray())
        .put("params", spec.optJSONObject("params") ?: org.json.JSONObject())

    /** The app's host view, or (should it fail to be made) an empty view
     *  and a log line, rather than the app stopped. */
    private fun appHostViewOrPlaceholder(
        id: String,
        kind: String,
        spec: org.json.JSONObject,
        factory: @androidx.compose.runtime.Composable (org.json.JSONObject, androidx.compose.ui.Modifier, String) -> Unit,
    ): Entry = try {
        appHostView(id, kind, spec, factory)
    } catch (error: Throwable) {
        android.util.Log.w("Isomer", "host view '$kind' couldn't be made: $error")
        Entry(kind, View(activity))
    }

    /** What a ComposeView needs of the views around it (a lifecycle and a
     *  saved-state registry), where the host gives none: an activity that
     *  isn't a ComponentActivity. It follows IsomerView: resumed while it is
     *  attached and resumed, started while paused, and destroyed when it is
     *  detached, which disposes the compositions and the views they made. */
    private class OverlayOwner : androidx.lifecycle.LifecycleOwner, androidx.savedstate.SavedStateRegistryOwner {
        private val registry = androidx.lifecycle.LifecycleRegistry(this)
        private val controller = androidx.savedstate.SavedStateRegistryController.create(this)
        override val lifecycle: androidx.lifecycle.Lifecycle get() = registry
        override val savedStateRegistry: androidx.savedstate.SavedStateRegistry get() = controller.savedStateRegistry

        init {
            controller.performRestore(null)
            registry.currentState = androidx.lifecycle.Lifecycle.State.CREATED
        }

        fun moveTo(state: androidx.lifecycle.Lifecycle.State) {
            if (registry.currentState != androidx.lifecycle.Lifecycle.State.DESTROYED) registry.currentState = state
        }
    }

    /** Ours, where the host gave the views no owner; null otherwise. */
    private var overlayOwner: OverlayOwner? = null
    private var paused = false

    private fun ownerState() =
        if (paused) androidx.lifecycle.Lifecycle.State.STARTED else androidx.lifecycle.Lifecycle.State.RESUMED

    private fun ensureOwners() {
        if (overlayOwner != null || root.findViewTreeLifecycleOwner() != null) return
        installOwner()
        // Destroyed with IsomerView's attachment; a new one if it is attached
        // again (a lifecycle doesn't come back from destroyed).
        root.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
            override fun onViewAttachedToWindow(view: View) {
                if (overlayOwner == null) installOwner()
            }

            override fun onViewDetachedFromWindow(view: View) {
                overlayOwner?.moveTo(androidx.lifecycle.Lifecycle.State.DESTROYED)
                overlayOwner = null
            }
        })
    }

    private fun installOwner() {
        val owner = OverlayOwner()
        overlayOwner = owner
        root.setViewTreeLifecycleOwner(owner)
        root.setViewTreeSavedStateRegistryOwner(owner)
        // The overlays' compositions run here, on a recomposer of IsomerView's
        // own: Compose would otherwise make the window's, at the view under
        // the window's content, which looks for an owner from there and finds
        // none where IsomerView sits inside the host's own layout. It ends
        // with the owner.
        val dispatcher = androidx.compose.ui.platform.AndroidUiDispatcher.CurrentThread
        val recomposer = androidx.compose.runtime.Recomposer(dispatcher)
        val scope = kotlinx.coroutines.CoroutineScope(dispatcher)
        scope.launch { recomposer.runRecomposeAndApplyChanges() }
        owner.lifecycle.addObserver(androidx.lifecycle.LifecycleEventObserver { _, event ->
            if (event == androidx.lifecycle.Lifecycle.Event.ON_DESTROY) {
                recomposer.cancel()
                scope.cancel()
                if (root.compositionContext === recomposer) root.compositionContext = null
            }
        })
        root.compositionContext = recomposer
        if (root.isAttachedToWindow) owner.moveTo(ownerState())
    }

    /** IsomerView's onPause and onResume. */
    fun setPaused(paused: Boolean) {
        this.paused = paused
        overlayOwner?.moveTo(ownerState())
    }

    private fun appHostView(
        id: String,
        kind: String,
        spec: org.json.JSONObject,
        factory: @androidx.compose.runtime.Composable (org.json.JSONObject, androidx.compose.ui.Modifier, String) -> Unit,
    ): Entry {
        ensureOwners()
        val node = androidx.compose.runtime.mutableStateOf(appNode(id, kind, spec))
        // What the composable reports goes to the runtime as the GL host's
        // own controls' changes do.
        val events = IsoEvents().apply { sink = { edit, value -> sendEvent(edit, value) } }
        val view = androidx.compose.ui.platform.ComposeView(activity).apply {
            setContent {
                androidx.compose.runtime.CompositionLocalProvider(LocalIsoEvents provides events) {
                    factory(node.value, androidx.compose.ui.Modifier.fillMaxSize(), id)
                }
            }
        }
        raiseSurfaceViews(view)
        return Entry(kind, view).also { it.node = node }
    }

    /** Orders every SurfaceView `host` comes to hold above the GL surface,
     *  as it appears (a composable makes its views as it composes). */
    private fun raiseSurfaceViews(host: View) {
        host.viewTreeObserver.addOnGlobalLayoutListener {
            fun visit(view: View) {
                if (view is android.view.SurfaceView && view !== surface && raised.add(view)) {
                    view.setZOrderMediaOverlay(true)
                    if (android.os.Build.VERSION.SDK_INT < 30 && view.visibility == View.VISIBLE) {
                        // Before Android 11 the order is taken as the surface
                        // is made: made again.
                        view.visibility = View.INVISIBLE
                        view.visibility = View.VISIBLE
                    }
                }
                if (view is android.view.ViewGroup) for (i in 0 until view.childCount) visit(view.getChildAt(i))
            }
            visit(host)
        }
    }

    private fun makeView(id: String, kind: String, spec: org.json.JSONObject): View = when (kind) {
        "picker" -> Spinner(activity).also { spinner ->
            spinner.onItemSelectedListener = object : AdapterView.OnItemSelectedListener {
                override fun onItemSelected(p: AdapterView<*>?, v: View?, pos: Int, lid: Long) {
                    if (spinner.isEnabled) sendEvent(id, pos.toString())
                }

                override fun onNothingSelected(p: AdapterView<*>?) {}
            }
        }
        "menu" -> Spinner(activity).also { spinner ->
            // First entry is the label; selecting an action (pos > 0) fires it
            // and snaps the selection back to the label, matching the web.
            spinner.onItemSelectedListener = object : AdapterView.OnItemSelectedListener {
                override fun onItemSelected(p: AdapterView<*>?, v: View?, pos: Int, lid: Long) {
                    if (pos > 0) {
                        sendEvent(id, pos.toString())
                        spinner.setSelection(0)
                    }
                }

                override fun onNothingSelected(p: AdapterView<*>?) {}
            }
        }
        "webview" -> IsomerPageWebView(activity, isEphemeral(spec)) { sendEvent(id, it) }.let { page ->
            page.webView.also { it.tag = page }
        }
        "video" -> android.widget.VideoView(activity).also { video ->
            val controller = android.widget.MediaController(activity)
            controller.setAnchorView(video)
            video.setMediaController(controller)
        }
        "image" -> android.widget.ImageView(activity).also { iv ->
            iv.scaleType = android.widget.ImageView.ScaleType.FIT_CENTER
        }
        "tabbar" -> android.widget.LinearLayout(activity).also { bar ->
            bar.orientation = android.widget.LinearLayout.HORIZONTAL
            bar.setBackgroundColor(0xFAF9F9F9.toInt())
        }
        "navbar" -> android.widget.LinearLayout(activity).also { bar ->
            bar.orientation = android.widget.LinearLayout.HORIZONTAL
            bar.gravity = android.view.Gravity.CENTER_VERTICAL
            bar.setBackgroundColor(0xFAF9F9F9.toInt())
            val side = (48 * NativeBridge.density).toInt()
            // A bare, bold back chevron (no "Back" label), like other Android apps.
            val back = TextView(activity).apply {
                text = "‹"
                setTextColor(TITLE_LIGHT)
                textSize = 30f
                setTypeface(typeface, android.graphics.Typeface.BOLD)
                gravity = android.view.Gravity.CENTER
                isClickable = true
                background = rippleBackground(activity)
                setOnClickListener { sendEvent(id, "back") }
            }
            val title = TextView(activity).apply {
                textSize = 16f
                setTextColor(0xD9000000.toInt())
                gravity = android.view.Gravity.CENTER
                setTypeface(typeface, android.graphics.Typeface.BOLD)
            }
            // Trailing item (a `.toolbar { Button … }`); also balances the back
            // button (min width = side) so the title stays centered when empty.
            val pad = (12 * NativeBridge.density).toInt()
            val trailing = TextView(activity).apply {
                textSize = 16f
                setTextColor(ACCENT)
                gravity = android.view.Gravity.CENTER
                minWidth = side
                setPadding(pad, 0, pad, 0)
                isClickable = true
                background = rippleBackground(activity)
                setOnClickListener { sendEvent(id, "trailing") }
            }
            bar.addView(back, android.widget.LinearLayout.LayoutParams(side, side))
            bar.addView(title, android.widget.LinearLayout.LayoutParams(0, -2, 1f))
            bar.addView(trailing, android.widget.LinearLayout.LayoutParams(-2, side))
            bar.tag = arrayOf(back, title, trailing)
        }
        "datepicker" -> TextView(activity).also { field ->
            field.setPadding(16, 12, 16, 12)
            field.setBackgroundColor(0x11000000)
            field.setOnClickListener { showDatePicker(id, field.text.toString()) }
        }
        else -> TextView(activity)
    }

    private fun updateView(id: String, view: View, kind: String, spec: org.json.JSONObject) {
        when (kind) {
            "picker" -> {
                val spinner = view as Spinner
                spinner.isEnabled = spec.optJSONObject("params")?.optString("disabled") != "1"
                val options = spec.getJSONArray("options")
                val labels = ArrayList<String>(options.length())
                for (i in 0 until options.length()) labels.add(options.getString(i))
                val current = (spinner.adapter as? ArrayAdapter<*>)
                val needsAdapter = current == null || current.count != labels.size ||
                    (0 until labels.size).any { current.getItem(it) != labels[it] }
                if (needsAdapter) {
                    val adapter = ArrayAdapter(
                        activity, android.R.layout.simple_spinner_dropdown_item, labels
                    )
                    spinner.adapter = adapter
                }
                val index = spec.getString("value").toIntOrNull() ?: 0
                if (spinner.selectedItemPosition != index) spinner.setSelection(index)
            }
            "menu" -> {
                val spinner = view as Spinner
                val options = spec.getJSONArray("options")
                val labels = ArrayList<String>(options.length())
                for (i in 0 until options.length()) labels.add(options.getString(i))
                val current = (spinner.adapter as? ArrayAdapter<*>)
                val needsAdapter = current == null || current.count != labels.size ||
                    (0 until labels.size).any { current.getItem(it) != labels[it] }
                if (needsAdapter) {
                    val adapter = ArrayAdapter(
                        activity, android.R.layout.simple_spinner_dropdown_item, labels
                    )
                    spinner.adapter = adapter
                }
                if (spinner.selectedItemPosition != 0) spinner.setSelection(0)
            }
            "webview" -> (view.tag as? IsomerPageWebView)?.update(spec.getString("value"), spec.optJSONObject("params"))
            "video" -> {
                val video = view as android.widget.VideoView
                val url = spec.getString("value")
                if (video.tag != url && url.isNotEmpty()) {
                    video.tag = url
                    video.setVideoURI(android.net.Uri.parse(url))
                }
            }
            "image" -> {
                // Raster formats decode here; animated GIF / SVG would need a
                // dedicated loader (Glide/Coil) — a follow-up.
                val iv = view as android.widget.ImageView
                val url = spec.getString("value")
                if (iv.tag != url && url.isNotEmpty()) {
                    iv.tag = url
                    kotlin.concurrent.thread {
                        try {
                            val stream = if (url.startsWith("http")) java.net.URL(url).openStream()
                            else activity.assets.open(url)
                            val bmp = stream.use { android.graphics.BitmapFactory.decodeStream(it) }
                            if (bmp != null) activity.runOnUiThread { iv.setImageBitmap(bmp) }
                        } catch (_: Exception) {}
                    }
                }
            }
            "navbar" -> {
                @Suppress("UNCHECKED_CAST")
                val views = view.tag as Array<TextView>
                val params = spec.getJSONObject("params")
                val dark = params.optString("dark", "0") == "1"
                view.setBackgroundColor(if (dark) BAR_BG_DARK else BAR_BG_LIGHT)
                views[1].text = params.optString("title", "")
                views[1].setTextColor(if (dark) TITLE_DARK else TITLE_LIGHT)
                views[0].setTextColor(if (dark) TITLE_DARK else TITLE_LIGHT)
                // Large-title mode: the inline bar title crossfades in only as
                // the big title scrolls under the bar.
                val large = params.optString("large", "0") == "1"
                views[1].alpha = if (large) (params.optString("inlineAlpha", "1").toFloatOrNull() ?: 1f) else 1f
                views[0].visibility = if (params.optString("back", "0") == "1") View.VISIBLE else View.INVISIBLE
                val trailing = params.optString("trailing", "")
                views[2].text = trailing
                views[2].visibility = if (trailing.isEmpty()) View.INVISIBLE else View.VISIBLE
            }
            "tabbar" -> {
                val bar = view as android.widget.LinearLayout
                val params = spec.getJSONObject("params")
                val count = params.optString("count", "0").toIntOrNull() ?: 0
                val selected = params.optString("selected", "0").toIntOrNull() ?: 0
                if (bar.childCount != count) {
                    bar.removeAllViews()
                    for (i in 0 until count) {
                        val cell = android.widget.LinearLayout(activity).apply {
                            orientation = android.widget.LinearLayout.VERTICAL
                            gravity = android.view.Gravity.CENTER
                            setOnClickListener { sendEvent(id, i.toString()) }
                        }
                        cell.addView(android.widget.ImageView(activity), android.widget.LinearLayout.LayoutParams(60, 60))
                        cell.addView(TextView(activity).apply {
                            textSize = 11f
                            gravity = android.view.Gravity.CENTER
                        })
                        bar.addView(cell, android.widget.LinearLayout.LayoutParams(0, -1, 1f))
                    }
                }
                val dark = params.optString("dark", "0") == "1"
                bar.setBackgroundColor(if (dark) BAR_BG_DARK else BAR_BG_LIGHT)
                for (i in 0 until count) {
                    val cell = bar.getChildAt(i) as android.widget.LinearLayout
                    val img = cell.getChildAt(0) as android.widget.ImageView
                    val lbl = cell.getChildAt(1) as TextView
                    val icon = params.optString("icon$i", "")
                    lbl.text = params.optString("label$i", "")
                    if (img.tag != icon) {
                        img.tag = icon
                        try {
                            activity.assets.open("$icon.png").use {
                                img.setImageBitmap(android.graphics.BitmapFactory.decodeStream(it))
                            }
                        } catch (_: Exception) {}
                    }
                    val active = i == selected
                    // Tint the (template) icon so it reads on either background.
                    img.setColorFilter(
                        if (active) ACCENT
                        else if (dark) TAB_INACTIVE_DARK else TAB_INACTIVE_LIGHT)
                    cell.alpha = 1f
                    lbl.setTextColor(
                        if (active) ACCENT
                        else if (dark) TAB_INACTIVE_DARK else TAB_INACTIVE_LIGHT)
                }
            }
            "datepicker" -> {
                (view as TextView).text = spec.getString("value")
            }
        }
    }

    private fun showDatePicker(id: String, iso: String) {
        val calendar = Calendar.getInstance()
        val parts = iso.split("-")
        if (parts.size == 3) {
            calendar.set(parts[0].toInt(), parts[1].toInt() - 1, parts[2].toInt())
        }
        DatePickerDialog(
            activity,
            { _, year, month, day ->
                val value = "%04d-%02d-%02d".format(year, month + 1, day)
                sendEvent(id, value)
            },
            calendar.get(Calendar.YEAR),
            calendar.get(Calendar.MONTH),
            calendar.get(Calendar.DAY_OF_MONTH),
        ).show()
    }
}
