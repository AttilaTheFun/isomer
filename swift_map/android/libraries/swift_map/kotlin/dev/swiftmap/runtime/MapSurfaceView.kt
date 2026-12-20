package dev.swiftmap.runtime

import android.content.Context
import android.opengl.GLSurfaceView
import android.util.Log
import android.view.GestureDetector
import android.view.MotionEvent
import android.view.ScaleGestureDetector
import javax.microedition.khronos.egl.EGL10
import javax.microedition.khronos.egl.EGLConfig
import javax.microedition.khronos.egl.EGLContext
import javax.microedition.khronos.egl.EGLDisplay
import javax.microedition.khronos.opengles.GL10
import kotlin.math.log2

/**
 * The imperative SwiftMap entry point on Android: a GLSurfaceView driving
 * the Swift engine over the swift_ffi bridge. Event-driven
 * (RENDERMODE_WHEN_DIRTY): the engine invalidates via `scheduleRender`.
 *
 * Threading: the Swift engine is single-threaded on the GL thread — touch
 * input marshals through `queueEvent`, frames render inside `onDrawFrame`,
 * and decoded tiles are uploaded + reported on the GL thread too.
 */
class MapSurfaceView(
    context: Context,
    private val initialLatitude: Double = 37.7749,
    private val initialLongitude: Double = -122.4194,
    private val initialZoom: Double = 12.0,
    private val initialBearing: Double = 0.0,
    private val initialTilt: Double = 0.0,
) : GLSurfaceView(context) {
    private val density = context.resources.displayMetrics.density
    private val fetcher = TileFetcher()
    private var started = false
    private var annotationsSpec: String = ""
    private var polygonsSpec: String = ""
    private var polylinesSpec: String = ""
    private var selectedAnnotationId: String? = null

    /** The selected annotation's callout state, posted on the main thread
     * every frame: (title, x, y) in dp, or null when nothing is selected. */
    var onCalloutChanged: ((String, Double, Double) -> Unit)? = null
    var onCalloutHidden: (() -> Unit)? = null

    /** Replace the annotation set (spec grammar in MapOverlaySpec.swift):
     * `id|lat|lon|red|green|blue|alpha|radius` records joined by ";". */
    fun setAnnotations(spec: String) {
        annotationsSpec = spec
        if (started) {
            queueEvent { SwiftMapBridge.smSetAnnotations(spec) }
        }
    }

    /** Replace the polygon set:
     * `id|fillR,G,B,A|strokeR,G,B,A,width|lat,lon;…` records joined by
     * newlines (empty stroke field = no stroke). */
    fun setPolygons(spec: String) {
        polygonsSpec = spec
        if (started) {
            queueEvent { SwiftMapBridge.smSetPolygons(spec) }
        }
    }

    /** Replace the polyline set: `id|red,green,blue,alpha|width|lat,lon;…`
     * records joined by newlines. */
    fun setPolylines(spec: String) {
        polylinesSpec = spec
        if (started) {
            queueEvent { SwiftMapBridge.smSetPolylines(spec) }
        }
    }

    private val host = object : MapAndroidHost {
        override fun presentFrame(infoJSON: String) {
            // Drawing already happened in Swift (MetalRenderer/GLES); this is
            // the slim per-frame info. Reposition the selected annotation's
            // callout from its projected anchor (main-thread UI).
            val info = FrameInfo.parse(infoJSON)
            val anchor = selectedAnnotationId?.let { id -> info.annotationAnchors.find { it.id == id } }
            post {
                if (anchor != null && anchor.title.isNotEmpty()) {
                    onCalloutChanged?.invoke(anchor.title, anchor.x, anchor.y)
                } else {
                    onCalloutHidden?.invoke()
                }
            }
        }

        override fun annotationTapped(id: String, title: String, x: Double, y: Double) {
            // GL thread (during smTap); toggle and redraw to reposition.
            selectedAnnotationId = if (selectedAnnotationId == id) null else id
            requestRender()
        }

        override fun requestTile(key: String, url: String) {
            fetcher.fetch(key, url) { bitmap ->
                // RGBA extraction happens on the fetcher's worker; the GL
                // thread only uploads.
                val rgba = bitmap?.let { TileFetcher.rgbaBytes(it) }
                val width = bitmap?.width ?: 0
                val height = bitmap?.height ?: 0
                bitmap?.recycle()
                queueEvent {
                    if (rgba != null) {
                        SwiftMapBridge.smTileLoaded(key, width, height, rgba)
                    } else {
                        SwiftMapBridge.smTileFailed(key)
                    }
                }
            }
        }

        override fun scheduleRender() {
            requestRender()
        }

        override fun log(message: String) {
            Log.i("SwiftMap", message)
        }
    }

    init {
        // OpenGL ES 3.1, which Isomer's Metal draws the map with; OpenGL ES 2
        // where the device has no 3.1 (the map draws on a private OpenGL ES 2
        // device there).
        setEGLConfigChooser(ConfigChooser())
        setEGLContextFactory(ContextFactory())
        setRenderer(object : Renderer {
            override fun onSurfaceCreated(gl: GL10?, config: EGLConfig?) {
                // Fresh context: every GL handle is gone; restart the
                // engine so every visible tile is refetched (smStart resets
                // MetalRenderer device + scene).
                started = false
            }

            override fun onSurfaceChanged(gl: GL10?, width: Int, height: Int) {
                SwiftMapBridge.smSurfaceChanged(width, height)
                if (!started) {
                    started = true
                    SwiftMapBridge.smStart(
                        host,
                        width / density.toDouble(), height / density.toDouble(),
                        initialLatitude, initialLongitude, initialZoom,
                        initialBearing, initialTilt,
                    )
                    // Overlays set before start (or lost to a context-loss
                    // restart) are re-applied to the fresh engine.
                    if (annotationsSpec.isNotEmpty()) SwiftMapBridge.smSetAnnotations(annotationsSpec)
                    if (polygonsSpec.isNotEmpty()) SwiftMapBridge.smSetPolygons(polygonsSpec)
                    if (polylinesSpec.isNotEmpty()) SwiftMapBridge.smSetPolylines(polylinesSpec)
                } else {
                    SwiftMapBridge.smResize(width / density.toDouble(), height / density.toDouble())
                }
            }

            override fun onDrawFrame(gl: GL10?) {
                SwiftMapBridge.smRender()
            }
        })
        renderMode = RENDERMODE_WHEN_DIRTY
    }

    /**
     * An RGBA8 config that renders OpenGL ES 3 and 2 (so either context
     * below can be made on it), else one for OpenGL ES 2.
     */
    private class ConfigChooser : GLSurfaceView.EGLConfigChooser {
        override fun chooseConfig(egl: EGL10, display: EGLDisplay): EGLConfig =
            choose(egl, display, EGL_OPENGL_ES3_BIT or EGL_OPENGL_ES2_BIT)
                ?: choose(egl, display, EGL_OPENGL_ES2_BIT)
                ?: throw IllegalStateException("SwiftMap: no OpenGL ES config")

        private fun choose(egl: EGL10, display: EGLDisplay, renderableType: Int): EGLConfig? {
            val attributes = intArrayOf(
                EGL10.EGL_RED_SIZE, 8, EGL10.EGL_GREEN_SIZE, 8, EGL10.EGL_BLUE_SIZE, 8, EGL10.EGL_ALPHA_SIZE, 8,
                EGL10.EGL_DEPTH_SIZE, 0, EGL10.EGL_STENCIL_SIZE, 0,
                EGL10.EGL_RENDERABLE_TYPE, renderableType, EGL10.EGL_NONE,
            )
            val configs = arrayOfNulls<EGLConfig>(1)
            val count = IntArray(1)
            if (!egl.eglChooseConfig(display, attributes, configs, 1, count) || count[0] == 0) return null
            return configs[0]
        }
    }

    /** An OpenGL ES 3.1 context, else an OpenGL ES 2 one. */
    private class ContextFactory : GLSurfaceView.EGLContextFactory {
        override fun createContext(egl: EGL10, display: EGLDisplay, config: EGLConfig): EGLContext {
            val es31 = intArrayOf(EGL_CONTEXT_CLIENT_VERSION, 3, EGL_CONTEXT_MINOR_VERSION, 1, EGL10.EGL_NONE)
            val context = egl.eglCreateContext(display, config, EGL10.EGL_NO_CONTEXT, es31)
            if (context != null && context != EGL10.EGL_NO_CONTEXT) return context
            val es2 = intArrayOf(EGL_CONTEXT_CLIENT_VERSION, 2, EGL10.EGL_NONE)
            return egl.eglCreateContext(display, config, EGL10.EGL_NO_CONTEXT, es2)
        }

        override fun destroyContext(egl: EGL10, display: EGLDisplay, context: EGLContext) {
            egl.eglDestroyContext(display, context)
        }
    }

    private companion object {
        // EGL 1.4's and EGL_KHR_create_context's names, which EGL10 lacks.
        const val EGL_CONTEXT_CLIENT_VERSION = 0x3098
        const val EGL_OPENGL_ES2_BIT = 0x4
        const val EGL_OPENGL_ES3_BIT = 0x40
        const val EGL_CONTEXT_MINOR_VERSION = 0x30FB
    }

    // MARK: gestures — drag pans, pinch zooms about the focal point,
    // double-tap zooms in a level.

    private val scaleDetector = ScaleGestureDetector(
        context,
        object : ScaleGestureDetector.SimpleOnScaleGestureListener() {
            override fun onScale(detector: ScaleGestureDetector): Boolean {
                val delta = log2(detector.scaleFactor.toDouble())
                val x = detector.focusX / density.toDouble()
                val y = detector.focusY / density.toDouble()
                queueEvent { SwiftMapBridge.smZoom(delta, x, y) }
                return true
            }
        },
    )

    private val gestureDetector = GestureDetector(
        context,
        object : GestureDetector.SimpleOnGestureListener() {
            override fun onDoubleTap(event: MotionEvent): Boolean {
                val x = event.x / density.toDouble()
                val y = event.y / density.toDouble()
                queueEvent { SwiftMapBridge.smZoom(1.0, x, y) }
                return true
            }

            override fun onSingleTapConfirmed(event: MotionEvent): Boolean {
                val x = event.x / density.toDouble()
                val y = event.y / density.toDouble()
                queueEvent { SwiftMapBridge.smTap(x, y) }
                return true
            }
        },
    )

    override fun onTouchEvent(event: MotionEvent): Boolean {
        scaleDetector.onTouchEvent(event)
        gestureDetector.onTouchEvent(event)
        val x = event.x / density.toDouble()
        val y = event.y / density.toDouble()
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN ->
                queueEvent { SwiftMapBridge.smPointer(0, x, y) }
            // A second finger starts a pinch: end the drag.
            MotionEvent.ACTION_POINTER_DOWN ->
                queueEvent { SwiftMapBridge.smPointer(2, x, y) }
            MotionEvent.ACTION_MOVE ->
                if (event.pointerCount == 1 && !scaleDetector.isInProgress) {
                    queueEvent { SwiftMapBridge.smPointer(1, x, y) }
                }
            // Back to one finger: restart the drag from where it sits.
            MotionEvent.ACTION_POINTER_UP -> {
                if (event.pointerCount == 2) {
                    val remaining = if (event.actionIndex == 0) 1 else 0
                    val rx = event.getX(remaining) / density.toDouble()
                    val ry = event.getY(remaining) / density.toDouble()
                    queueEvent { SwiftMapBridge.smPointer(0, rx, ry) }
                }
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL ->
                queueEvent { SwiftMapBridge.smPointer(2, x, y) }
        }
        return true
    }
}
