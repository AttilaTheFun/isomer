package dev.isomer.runtime

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Paint
import android.graphics.Typeface
import android.net.Uri
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.asAndroidPath
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.drawscope.CanvasDrawScope
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.graphics.vector.VectorPath
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.sp
import java.util.concurrent.ConcurrentHashMap

/**
 * The Kotlin side of the Swift <-> Android bridge, carried by swift_ffi.
 *
 * Downward calls (Kotlin -> Swift) go through the generated `SwiftUIBridge`
 * facade; upward calls (Swift -> Kotlin) arrive on the [AndroidHost]
 * implementation passed to `nativeStart` (Swift holds it through a JNI
 * global ref in the generated foreign proxy). This object keeps the old
 * Float-based surface so the view/renderer call sites are unchanged.
 */
object NativeBridge {
    /**
     * Run `work` on the runtime's thread (the main thread, under either
     * renderer), then render a frame (the GL surface's next one under the
     * MetalRenderer) —
     * the delivery shape for any async host completion (e.g. an injected
     * dependency's callback). Generic: no service knowledge lives here.
     */
    fun deliverToRuntime(work: () -> Unit) {
        val view = surface
        if (view != null) {
            view.queueEvent {
                work()
                view.requestRender()
            }
        } else {
            android.os.Handler(android.os.Looper.getMainLooper()).post {
                work()
                NativeBridge.render()
                pumpFramesIfNeeded()
            }
        }
    }

    /** The Swift-facing host: measurement, chrome, and services. */
    internal val host = object : AndroidHost {
        override fun measureText(text: String, fontSize: Double, weight: Int, family: String, design: String, wrapWidth: Double): TextMetrics {
            val wh = HostServices.measureText(text, fontSize, weight, wrapWidth, family, design)
            return TextMetrics(wh[0], wh[1])
        }

        override fun caretPositions(text: String, fontSize: Double, weight: Int, family: String,
                                    design: String, offsets: List<Int>): List<Double> =
            HostServices.caretPositions(text, fontSize, weight, family, design, offsets)

        override fun imageInfo(source: String, isRemote: Boolean): ImageInfoValue {
            if (surface == null) {
                // JetpackComposeRenderer: the component system owns
                // image loading — report "ready" so the runtime always emits
                // the image node; IsoImage loads the bitmap and recomposes.
                return ImageInfoValue(1, 0.0, 0.0)
            }
            val (state, w, h) = HostServices.imageInfo(source, isRemote)
            return ImageInfoValue(state, w, h)
        }

        override fun openURL(url: String) = openUrl(url)

        override fun registerImage(source: String, bytes: ByteArray) =
            HostServices.registerImageBytes(source, bytes)

        override fun decodeImage(source: String, bytes: ByteArray, maxPixelSize: Int, transform: Boolean): ImageInfoValue {
            val bitmap = HostServices.decodeNow(source, bytes, maxPixelSize, transform)
                ?: return ImageInfoValue(2, 0.0, 0.0)
            return ImageInfoValue(1, bitmap.width.toDouble(), bitmap.height.toDouble())
        }

        override fun displayScale(): Double = density.toDouble()

        override suspend fun captureScreen(): ByteArray = ScreenCapture.capture(activity?.get())

        // A value the host can't give is "", never an exception: one would
        // cross JNI into the Swift side's call and end the process.
        override fun hostValue(key: String): String = try {
            when {
                key == "symbolWindowPhase" -> {
                    val xy = IntArray(2)
                    surface?.getLocationInWindow(xy)
                    // Keep the window column and three bits for the dither row.
                    ((xy[0] shl 3) or (xy[1] and 7)).toString()
                }
                key == "pasteboard" -> appContext?.getSystemService(android.content.ClipboardManager::class.java)
                    ?.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.text?.toString() ?: ""
                // Match LocalDensity, including AndroidX's nonlinear sp
                // conversion. Return layout units, before the display scale.
                key == "materialHeadlineSize" -> (surface?.context ?: activity?.get() ?: appContext)?.let {
                    with(Density(it)) { 28.sp.toDp().value.toString() }
                } ?: ""
                key == "reduceMotion" -> HostServices.reduceMotion()
                key.startsWith("package.") -> AppPackages.value(key)
                else -> ""
            }
        } catch (e: RuntimeException) {
            android.util.Log.w("Isomer", "hostValue($key) failed", e)
            ""
        }

        override suspend fun hostRequest(key: String, value: String): String = when {
            key.startsWith("package.") -> AppPackages.request(key, value)
            else -> ""
        }

        override fun platformCommand(key: String, value: String) {
            platformCommandHandler?.invoke(key, value)
        }

        // Main-actor jobs queued from any thread: run them on the main
        // thread, where the runtime lives, then render what they changed.
        override fun scheduleMainJobs() {
            runMainJobs()
        }

        override fun scheduleMainJobsAfter(milliseconds: Int) {
            android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(
                { runMainJobs(timed = true) },
                milliseconds.toLong(),
            )
        }

        override fun beginTextInput(
            text: String, x: Double, y: Double, width: Double, height: Double, fontSize: Double,
            secure: Boolean, multiline: Boolean, monospaced: Boolean, drawn: Boolean,
        ) {
            textInput?.begin(
                text, x.toFloat(), y.toFloat(), width.toFloat(), height.toFloat(),
                fontSize.toFloat(), secure, multiline, monospaced, drawn)
        }

        override fun setTextSelection(text: String, start: Int, end: Int) {
            textInput?.select(text, start, end)
        }

        override fun endTextInput() {
            textInput?.end()
        }

        override fun syncHostViews(viewsJSON: String) {
            hostViews?.sync(viewsJSON)
        }

        override fun renderTree(tree: ByteArray) {
            // The render tree (tree.proto), reconciled into the retained
            // UNode tree so unchanged subtrees keep identity and only the changed
            // views update. Default consumer = the Compose interpreter; a host
            // may install another sink.
            treeSink?.invoke(tree) ?: ComposeTreeState.applyPatch(tree)
        }

        override fun rasterize(spec: String): ByteArray = rasterizeSpec(spec)    }

    // Downward calls, keeping the pre-swift_ffi Float surface the view code uses.
    fun nativeStart(width: Float, height: Float, renderer: String = "openGL") {
        // The embedding surfaces prepared already; a host driving this
        // bridge itself may not have.
        appContext?.let { IsomerRuntime.prepare(it) }
        SwiftUIBridge.nativeStart(host, renderer, width.toDouble(), height.toDouble())
        watchDispatchMainQueue()
    }

    /** libdispatch's main queue (`DispatchQueue.main`, the Swift SDK's own
     *  Dispatch): nothing in an Android process drains it, so its wake
     *  handle (an eventfd) is watched and the queue drained on the main
     *  thread when it fires (MainThreadWake: the looper's file-descriptor
     *  events, or a watcher thread where the looper has none), as
     *  CoreFoundation's run loop does on Linux. Set up once, from the main
     *  thread: the queue belongs to it. */
    private var mainQueueWatch: android.os.ParcelFileDescriptor? = null
    private var mainQueueWake: MainThreadWake? = null

    private fun watchDispatchMainQueue() {
        if (mainQueueWatch != null || android.os.Looper.myLooper() != android.os.Looper.getMainLooper()) return
        val handle = SwiftUIBridge.nativeMainQueueHandle()
        if (handle < 0) return
        val watch = android.os.ParcelFileDescriptor.fromFd(handle)
        mainQueueWatch = watch
        mainQueueWake = MainThreadWake(
            name = "isomer-main-queue",
            descriptor = watch.fileDescriptor,
            probe = SwiftUIBridge::nativeProbeMainQueue,
            await = SwiftUIBridge::nativeAwaitMainQueue,
            drain = {
                SwiftUIBridge.nativeDrainMainQueue()
                if (SwiftUIBridge.nativeWantsRender()) {
                    // Compose: the next vsync frame renders what the drain
                    // asked for, so a burst of main-actor work renders once
                    // a frame, not once a drain. The GL path renders on its
                    // own loop.
                    if (surface == null) pumpFramesIfNeeded() else NativeBridge.render()
                }
            },
            chosen = SwiftUIBridge::nativeMainThreadWakeChosen,
        )
    }

    fun nativeRender(): ByteArray = SwiftUIBridge.nativeRender()

    /** A Swift render (build, diff, patch) as a trace section, so a system
     *  trace shows how long each takes and what asked for it. */
    fun render() {
        android.os.Trace.beginSection("iso:render")
        try { SwiftUIBridge.nativeRender() } finally { android.os.Trace.endSection() }
    }

    fun nativeWantsRender(): Boolean = SwiftUIBridge.nativeWantsRender()

    fun nativeOverscroll(path: String, amount: Float) =
        SwiftUIBridge.nativeOverscroll(path, amount.toDouble())

    fun nativeBack(): Boolean = SwiftUIBridge.nativeBack()

    fun nativePointer(kind: Int, x: Float, y: Float): Boolean =
        SwiftUIBridge.nativePointer(kind, x.toDouble(), y.toDouble())

    fun nativeWantsDocumentMenu(): Boolean = SwiftUIBridge.nativeWantsDocumentMenu()

    fun nativeWheel(x: Float, y: Float, deltaX: Float, deltaY: Float): Boolean =
        SwiftUIBridge.nativeWheel(x.toDouble(), y.toDouble(), deltaX.toDouble(), deltaY.toDouble())

    fun nativeResize(width: Float, height: Float) =
        SwiftUIBridge.nativeResize(width.toDouble(), height.toDouble())

    fun nativeTextSelectionChanged(start: Int, end: Int): Boolean =
        SwiftUIBridge.nativeTextSelectionChanged(start, end)

    fun nativeTextChanged(text: String): Boolean = SwiftUIBridge.nativeTextChanged(text)

    fun nativeTextSubmitted(): Boolean = SwiftUIBridge.nativeTextSubmitted()

    fun nativeHostEvent(id: String, value: String): Boolean =
        SwiftUIBridge.nativeHostEvent(id, value)

    /** Logical-points-per-pixel scale — shared with the interpreter's pure
     * host services (the image cache / measurement read it). Forwarded so the
     * native call sites (`NativeBridge.density = …`) stay unchanged. */
    var density: Float
        get() = HostServices.density
        set(value) { HostServices.density = value }
    var appContext: Context?
        get() = HostServices.appContext
        set(value) { HostServices.appContext = value }
    var surface: MainThreadGLSurface? = null

    /// Compose mode: bumps recomposition when an async image lands.
    var onImageLoaded: (() -> Unit)?
        get() = HostServices.onImageLoaded
        set(value) { HostServices.onImageLoaded = value }

    /** Applies runtime platform commands (window title, status bar, …) to the
     * current Activity; installed by [IsomerRuntime.attach]. */
    var platformCommandHandler: ((String, String) -> Unit)? = null

    /** The activity the runtime is attached to (IsomerRuntime.attach), for
     *  what needs its window: a screenshot. */
    var activity: java.lang.ref.WeakReference<android.app.Activity>? = null

    /** Where serialized trees go under a component-system renderer. Null =
     * the Compose interpreter (ComposeTreeState). */
    var treeSink: ((ByteArray) -> Unit)? = null

    /** Run a runtime entry point on the main thread, which owns the Swift
     * runtime, and render the result (a GL frame under the MetalRenderer). */
    /** Runs the queued main-actor jobs and renders only if they changed
     * state: most jobs (a socket read, a sleep ending) change nothing on
     * screen, and a render per job kept a long transcript's main thread
     * busy without pause. */
    /** [timed]: the timed wake (scheduleMainJobsAfter) came, which
     *  nativeRunTimedMainJobs notes before it runs them. */
    private fun runMainJobs(timed: Boolean = false) {
        val run = { if (timed) SwiftUIBridge.nativeRunTimedMainJobs() else SwiftUIBridge.nativeRunMainJobs() }
        val view = surface
        if (view != null) {
            view.queueEvent {
                run()
                if (SwiftUIBridge.nativeWantsRender()) view.requestRender()
            }
        } else {
            android.os.Handler(android.os.Looper.getMainLooper()).post {
                run()
                if (SwiftUIBridge.nativeWantsRender()) {
                    NativeBridge.render()
                    pumpFramesIfNeeded()
                }
            }
        }
    }

    fun dispatchToRuntime(block: () -> Unit) {
        val view = surface
        if (view != null) {
            view.queueEvent {
                block()
                view.requestRender()
            }
        } else {
            android.os.Handler(android.os.Looper.getMainLooper()).post {
                block()
                NativeBridge.render()
                pumpFramesIfNeeded()
            }
        }
    }

    /** Compose mode has no GL frame loop: while the runtime wants further
     * frames (a nav transition, an implicit animation, a spinner), pump
     * Choreographer frames so time-driven state keeps advancing. The GL
     * path drives its own continuation via requestRender. */
    private var framePumpScheduled = false
    fun pumpFramesIfNeeded() {
        if (surface != null || framePumpScheduled) return
        if (!SwiftUIBridge.nativeWantsRender()) return
        framePumpScheduled = true
        android.view.Choreographer.getInstance().postFrameCallback {
            framePumpScheduled = false
            NativeBridge.render()
            pumpFramesIfNeeded()
        }
    }

    /** Set by MainActivity; manages the EditText overlay used by TextField. */
    interface TextInput {
        fun begin(text: String, x: Float, y: Float, w: Float, h: Float, fontSize: Float,
                  secure: Boolean, multiline: Boolean, monospaced: Boolean, drawn: Boolean)
        fun select(text: String, start: Int, end: Int)
        fun end()
    }

    var textInput: TextInput? = null

    /** Set by MainActivity; reconciles native host-view widgets. */
    interface HostViews {
        fun sync(json: String)
    }

    var hostViews: HostViews? = null

    const val LINE_HEIGHT = HostServices.LINE_HEIGHT

    // Text measurement + MetalRenderer rasterization moved to HostServices (pure
    // Kotlin) so the wasm GPU cell — which carries no compiled Swift, hence no
    // SwiftUIBridge — shares them. These forward for existing call sites.

    fun rasterizeSpec(spec: String): ByteArray = HostServices.rasterizeSpec(spec, SymbolRasterizer)

    private object SymbolRasterizer : HostServices.SymbolRasterizer {
        // Reuse the portable vector data and its units. Only paths go into
        // the raster texture. No component views or Compose layout here.
        override fun drawPath(name: String, canvas: android.graphics.Canvas): Boolean {
            if (name == "material.check") {
                val root = Icons.Filled.Check.root
                if (root.size == 0) return false
                val mark = root[0] as? VectorPath ?: return false
                val path = PathParser().addPathNodes(mark.pathData).toPath()
                canvas.drawPath(path.asAndroidPath(), Paint(Paint.ANTI_ALIAS_FLAG).apply {
                    color = android.graphics.Color.WHITE
                })
                return true
            }
            val symbol = Symbols.named(name) ?: return false
            if (symbol.inner.isNotEmpty()) return false
            val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = android.graphics.Color.WHITE
                strokeCap = Paint.Cap.ROUND
                strokeJoin = Paint.Join.ROUND
                strokeWidth = if (symbol.filled) 1.5f else 2f
                style = if (symbol.filled) Paint.Style.FILL_AND_STROKE else Paint.Style.STROKE
            }
            val path = PathParser().parsePathString(symbol.d).toPath()
            canvas.drawPath(path.asAndroidPath(), paint)
            return true
        }

        override fun drawTinted(target: android.graphics.Canvas, bitmap: Bitmap, tint: Int, alpha: Float, scale: Float) {
            val width = bitmap.width
            val height = bitmap.height
            CanvasDrawScope().draw(
                Density(scale), LayoutDirection.Ltr, androidx.compose.ui.graphics.Canvas(target),
                Size(width.toFloat(), height.toFloat())
            ) {
                drawImage(bitmap.asImageBitmap(), srcSize = IntSize(width, height),
                    alpha = alpha, colorFilter = ColorFilter.tint(Color(tint)))
            }
        }
    }

    fun configurePaint(paint: Paint, sizePoints: Float, weight: Int) =
        HostServices.configurePaint(paint, sizePoints, weight)

    /** Greedy word wrap, mirroring the web renderer's layoutLines(). */
    fun wrapLines(paint: Paint, text: String, wrapWidthPx: Float?): List<String> =
        HostServices.wrapLines(paint, text, wrapWidthPx)

    /** Called from HostViewManager (openURL host views) and the Swift bridge. */
    fun openUrl(url: String) = HostServices.openUrl(url)

    // MARK: Images — the cache lives in HostServices (shared with the
    // interpreter's Swift-free wasm path). These forward for the native GL /
    // MetalRenderer raster call sites.

    fun bitmapFor(source: String): Bitmap? = HostServices.bitmapFor(source)

    fun imageBitmap(source: String, isRemote: Boolean): Bitmap? =
        HostServices.imageBitmap(source, isRemote)
}
