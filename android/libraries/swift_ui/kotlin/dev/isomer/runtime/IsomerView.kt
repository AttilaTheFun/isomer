package dev.isomer.runtime

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.graphics.Rect
import android.graphics.Typeface
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.util.TypedValue
import android.view.ActionMode
import android.view.Gravity
import android.view.Menu
import android.view.MenuItem
import android.view.MotionEvent
import android.view.View
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import android.widget.FrameLayout

/**
 * An embeddable Isomer surface — the Android analogue of a
 * `UIHostingController`'s view. Drop it into any layout to host the Isomer
 * app (its Swift `@main`) inside an existing Android screen, for incremental
 * adoption. It owns the GL surface, renderer, touch routing, the IME-backed
 * text input, and the host-view overlay for app-authored representables.
 * All chrome (bars, lists, scrolling, press feedback) is drawn by the Swift
 * runtime into the GL surface — drawn entirely by the MetalRenderer.
 *
 * Backed by the global runtime: two at once each draw the one app (its one
 * root, at the size the last one laid out) into their own window, on the
 * process's one GL context; the last one made takes the app's text input
 * and host views. Forward `onResume()`/`onPause()` from the hosting
 * Activity/Fragment lifecycle.
 */
@SuppressLint("ClickableViewAccessibility")
class IsomerView(context: Context) : FrameLayout(context) {
    // GL current on the main thread, where the main-actor runtime runs.
    private val renderer = UIRenderer()
    private val surface = MainThreadGLSurface(context, renderer).also { renderer.surfaceID = it.surfaceID }
    private val textInput = object : EditText(context) {
        override fun onSelectionChanged(start: Int, end: Int) {
            super.onSelectionChanged(start, end)
            if (suppressWatcher || !hasFocus() || start < 0 || end < 0) return
            // Let TextWatcher send the edited string before its UTF-16 offsets.
            post {
                if (hasFocus() && selectionStart == start && selectionEnd == end) {
                    surface.queueEvent {
                        if (NativeBridge.nativeTextSelectionChanged(start, end)) surface.requestRender()
                    }
                }
            }
        }
    }
    private var suppressWatcher = false
    private var editMenu: ActionMode? = null
    /** Isomer's controls and the app's host views over the GL surface. */
    private val hostViews: HostViewManager

    /** The bridge's text input, over [textInput]. */
    private val textBridge: NativeBridge.TextInput by lazy { textInputBridge() }

    init {
        IsomerRuntime.prepare(context)
        NativeBridge.appContext = context.applicationContext
        NativeBridge.density = resources.displayMetrics.density

        NativeBridge.surface = surface
        // Async image loads live in HostServices now; refresh the GL surface
        // when one lands (the pre-split loadBitmap did this via surface.requestRender).
        // Process-wide: it reaches the view through NativeBridge.surface,
        // which only an attached IsomerView holds (onDetachedFromWindow).
        NativeBridge.onImageLoaded = { NativeBridge.surface?.requestRender() }
        HostServices.systemDrawsBitmaps = false
        surface.setOnTouchListener { _, event ->
            val kind = when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> if (event.getToolType(0) == MotionEvent.TOOL_TYPE_MOUSE) 4 else 0
                MotionEvent.ACTION_UP -> 1
                MotionEvent.ACTION_MOVE -> 2
                // The system took the touch (a parent intercepting it, the
                // window losing focus): the runtime ends the gesture without
                // a tap or a fling (Runtime.pointerEvent's kind 3).
                MotionEvent.ACTION_CANCEL -> 3
                else -> -1
            }
            if (kind >= 0) {
                if (kind == 0 || kind == 4 || kind == 3) editMenu?.finish()
                // Anchor at UP (kind 1): the action-triggering event (see WasmGpuView).
                UIRenderer.lastInputAt = if (kind == 1) System.nanoTime() else 0L
                val density = NativeBridge.density
                val x = event.x / density
                val y = event.y / density
                surface.queueEvent {
                    if (NativeBridge.nativePointer(kind, x, y)) surface.requestRender()
                    if (kind == 1 && NativeBridge.nativeWantsDocumentMenu()) {
                        // begin() and select() post to this same view.
                        post { showEditMenu((x * density).toInt(), (y * density).toInt()) }
                    }
                }
            }
            true
        }
        addView(surface, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))

        configureTextInput()
        addView(textInput, LayoutParams(dp(200), dp(40)))

        NativeBridge.textInput = textBridge
        hostViews = HostViewManager(context as Activity, this, surface)
        NativeBridge.hostViews = hostViews
    }

    // NativeBridge's surface, text input and host views are process-wide: they
    // point at this view only while it is in a window, so a view (and its
    // activity) gone from the screen isn't kept by them.
    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        NativeBridge.surface = surface
        NativeBridge.textInput = textBridge
        NativeBridge.hostViews = hostViews
    }

    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        if (NativeBridge.surface === surface) NativeBridge.surface = null
        if (NativeBridge.textInput === textBridge) NativeBridge.textInput = null
        if (NativeBridge.hostViews === hostViews) NativeBridge.hostViews = null
    }

    fun onResume() {
        surface.onResume()
        hostViews.setPaused(false)
    }

    fun onPause() {
        hostViews.setPaused(true)
        surface.onPause()
    }

    /** Route a system back press to the runtime (pop nav / dismiss sheet); calls
     * `onUnhandled` on the UI thread when there's nothing to pop. */
    fun handleBack(onUnhandled: () -> Unit) {
        // Dismiss the keyboard (e.g. an open list search) when navigating back.
        findFocus()?.clearFocus()
        imm().hideSoftInputFromWindow(windowToken, 0)
        surface.queueEvent {
            if (NativeBridge.nativeBack()) {
                surface.requestRender()
            } else {
                post { onUnhandled() }
            }
        }
    }

    // The drawn editor's EditText is a 1 px IME target. Anchor its
    // floating toolbar to the touch on the surface instead of that field.
    private fun showEditMenu(x: Int, y: Int) {
        if (!textInput.hasFocus() || textInput.alpha != 0f ||
            BaseInputConnection.getComposingSpanStart(textInput.text) >= 0) return
        editMenu?.finish()
        editMenu = startActionMode(object : ActionMode.Callback2() {
            override fun onCreateActionMode(mode: ActionMode, menu: Menu): Boolean {
                if (textInput.hasSelection()) {
                    menu.add(0, android.R.id.cut, 0, android.R.string.cut)
                    menu.add(0, android.R.id.copy, 1, android.R.string.copy)
                }
                val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager
                if (clipboard.hasPrimaryClip()) menu.add(0, android.R.id.paste, 2, android.R.string.paste)
                if (textInput.length() > 0 && kotlin.math.abs(textInput.selectionEnd - textInput.selectionStart) < textInput.length()) {
                    menu.add(0, android.R.id.selectAll, 3, android.R.string.selectAll)
                }
                return menu.hasVisibleItems()
            }

            override fun onPrepareActionMode(mode: ActionMode, menu: Menu): Boolean = false

            override fun onGetContentRect(mode: ActionMode, view: View, rect: Rect) {
                val pad = dp(12)
                rect.set(x - pad, y - pad, x + pad, y + pad)
            }

            override fun onActionItemClicked(mode: ActionMode, item: MenuItem): Boolean {
                mode.finish()
                if (!textInput.hasFocus() || BaseInputConnection.getComposingSpanStart(textInput.text) >= 0) return false
                val handled = textInput.onTextContextMenuItem(item.itemId)
                if (handled && item.itemId == android.R.id.selectAll) {
                    post { if (textInput.hasSelection()) showEditMenu(x, y) }
                }
                return handled
            }

            override fun onDestroyActionMode(mode: ActionMode) {
                if (editMenu === mode) editMenu = null
            }
        }, ActionMode.TYPE_FLOATING)
    }

    private fun configureTextInput() {
        textInput.visibility = View.GONE
        textInput.isSaveEnabled = false
        textInput.background = null
        textInput.setTextColor(0xDD000000.toInt())
        textInput.addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
            override fun onTextChanged(s: CharSequence?, a: Int, b: Int, c: Int) {}
            override fun afterTextChanged(editable: Editable?) {
                editMenu?.finish()
                if (suppressWatcher) return
                val text = editable?.toString() ?: ""
                surface.queueEvent {
                    if (NativeBridge.nativeTextChanged(text)) surface.requestRender()
                }
            }
        })
        textInput.setOnEditorActionListener { _, actionId, _ ->
            if (actionId == EditorInfo.IME_ACTION_DONE) {
                surface.queueEvent {
                    if (NativeBridge.nativeTextSubmitted()) surface.requestRender()
                }
                true
            } else {
                false
            }
        }
    }

    private fun textInputBridge() = object : NativeBridge.TextInput {
        override fun begin(text: String, x: Float, y: Float, w: Float, h: Float, fontSize: Float,
                           secure: Boolean, multiline: Boolean, monospaced: Boolean, drawn: Boolean) {
            post {
                val density = NativeBridge.density
                val params = LayoutParams((w * density).toInt(), (h * density).toInt())
                params.leftMargin = (x * density).toInt()
                params.topMargin = (y * density).toInt()
                textInput.alpha = if (drawn) 0f else 1f
                textInput.layoutParams = if (drawn) LayoutParams(1, 1) else params
                textInput.setTextSize(TypedValue.COMPLEX_UNIT_PX, fontSize * density)
                suppressWatcher = true
                // Clear the previous value before changing the password transformation.
                textInput.text.clear()
                val editor = multiline && !secure
                textInput.setSingleLine(!editor)
                textInput.inputType = InputType.TYPE_CLASS_TEXT or when {
                    secure -> InputType.TYPE_TEXT_VARIATION_PASSWORD
                    editor -> InputType.TYPE_TEXT_FLAG_MULTI_LINE
                    else -> InputType.TYPE_TEXT_VARIATION_NORMAL
                }
                textInput.imeOptions = when {
                    secure -> EditorInfo.IME_ACTION_DONE or EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
                    editor -> EditorInfo.IME_ACTION_NONE
                    else -> EditorInfo.IME_ACTION_DONE
                }
                textInput.typeface = if (monospaced) Typeface.MONOSPACE else Typeface.DEFAULT
                textInput.gravity = Gravity.START or (if (editor) Gravity.TOP else Gravity.CENTER_VERTICAL)
                val inset = if (editor) dp(8) else 0
                textInput.setPadding(dp(8), inset, dp(8), inset)
                textInput.setText(text)
                textInput.setSelection(text.length)
                suppressWatcher = false
                textInput.visibility = View.VISIBLE
                textInput.requestFocus()
                imm().showSoftInput(textInput, InputMethodManager.SHOW_IMPLICIT)
            }
        }

        override fun select(text: String, start: Int, end: Int) {
            post {
                if (textInput.visibility != View.VISIBLE) return@post
                // Never replace the IME's marked text with a pending render.
                if (BaseInputConnection.getComposingSpanStart(textInput.text) >= 0) return@post
                suppressWatcher = true
                try {
                    if (textInput.text.toString() != text) textInput.setText(text)
                    textInput.setSelection(start, end)
                } finally {
                    suppressWatcher = false
                }
            }
        }

        override fun end() {
            post {
                editMenu?.finish()
                imm().hideSoftInputFromWindow(textInput.windowToken, 0)
                textInput.visibility = View.GONE
                suppressWatcher = true
                textInput.text.clear()
                suppressWatcher = false
                surface.requestFocus()
            }
        }
    }

    private fun imm(): InputMethodManager =
        context.getSystemService(Context.INPUT_METHOD_SERVICE) as InputMethodManager

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()
}
