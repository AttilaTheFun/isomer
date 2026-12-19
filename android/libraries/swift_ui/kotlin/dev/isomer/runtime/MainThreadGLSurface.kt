package dev.isomer.runtime

import android.content.Context
import android.opengl.EGL14
import android.opengl.EGLSurface
import android.opengl.GLSurfaceView
import android.os.Handler
import android.os.Looper
import android.view.Choreographer
import android.view.SurfaceHolder
import android.view.SurfaceView

/**
 * The SwiftGPU renderer's surface: a SurfaceView whose OpenGL ES context is
 * current on the main thread, so the Swift runtime runs and draws there, as
 * it does under Compose. The runtime is main-actor isolated, as SwiftUI's
 * is; GLSurfaceView's own render thread can't run it (a main-actor check
 * there traps: `MainActor.assumeIsolated` off the main queue).
 *
 * It keeps the part of GLSurfaceView's interface the runtime's callers use:
 * `queueEvent` runs work on the main thread (posted, never inline: a caller
 * may be inside a frame), and `requestRender` asks for a frame on the next
 * vsync (Choreographer), from any thread. The renderer's callbacks are
 * GLSurfaceView.Renderer's, called on the main thread.
 *
 * Its GL context is the process's one (IsomerEGL), which every view that
 * draws with Isomer's GL shares and which outlives the activity: only the
 * window surface is this view's, made and destroyed with its holder's, and
 * known to Swift by [surfaceID]. Several at once (two IsomerViews) each draw
 * the one app into their own window: a frame asked for is asked of each.
 */
class MainThreadGLSurface(context: Context, private val renderer: GLSurfaceView.Renderer) :
    SurfaceView(context), SurfaceHolder.Callback, IsomerEGL.Owner {
    private val main = Handler(Looper.getMainLooper())
    private var glSurface: EGLSurface = EGL14.EGL_NO_SURFACE
    private var frameScheduled = false
    private var redrawAfterSwap = false
    private var paused = false
    private var windowWidth = 0
    private var windowHeight = 0

    /** Its number among the process's surfaces (Swift's, and the registry's). */
    val surfaceID = IsomerEGL.newSurfaceID()

    init {
        holder.addCallback(this)
        IsomerEGL.installDebugHooks(context)
    }

    /** `work` on the main thread, after what is already queued there. */
    fun queueEvent(work: Runnable) {
        main.post(work)
    }

    /**
     * A frame on the next vsync (one however many ask before it), for this
     * view and every other with a window: they draw the one app.
     */
    override fun requestRender() {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            main.post { requestRender() }
            return
        }
        for (view in withWindows) if (view !== this) view.scheduleFrame()
        scheduleFrame()
    }

    private fun scheduleFrame() {
        if (frameScheduled) return
        frameScheduled = true
        Choreographer.getInstance().postFrameCallback {
            frameScheduled = false
            drawFrame()
        }
    }

    fun onResume() {
        paused = false
        requestRender()
    }

    fun onPause() {
        paused = true
    }

    override fun surfaceCreated(holder: SurfaceHolder) {
        IsomerEGL.register(this)
        withWindows.add(this)
        glSurface = IsomerEGL.createWindowSurface(holder.surface)
        if (!makeCurrent()) return
        renderer.onSurfaceCreated(null, null)
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
        windowWidth = width
        windowHeight = height
        if (!makeCurrent()) return
        // Some EGL drivers keep the old buffer until the first swap at
        // the new size. An idle tree would otherwise stay scaled or clipped.
        val display = EGL14.eglGetCurrentDisplay()
        val size = IntArray(2)
        val matches = EGL14.eglQuerySurface(display, glSurface, EGL14.EGL_WIDTH, size, 0) &&
            EGL14.eglQuerySurface(display, glSurface, EGL14.EGL_HEIGHT, size, 1) &&
            size[0] == width && size[1] == height
        redrawAfterSwap = width > 0 && height > 0 && !matches
        renderer.onSurfaceChanged(null, width, height)
        requestRender()
    }

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        redrawAfterSwap = false
        IsomerEGL.unregister(this)
        withWindows.remove(this)
        // The context stays (its programs and textures with it, for this
        // view's next window and every other view's); only the window's
        // surface goes.
        IsomerEGL.destroySurface(glSurface)
        glSurface = EGL14.EGL_NO_SURFACE
    }

    override fun eglLost() {
        redrawAfterSwap = false
        // Its display may be gone already, so destroying the surface may
        // fail; it is dropped all the same.
        IsomerEGL.destroySurface(glSurface)
        glSurface = EGL14.EGL_NO_SURFACE
    }

    override fun eglRemade() {
        val window = holder.surface
        if (window == null || !window.isValid) return
        glSurface = IsomerEGL.createWindowSurface(window)
        if (!makeCurrent()) return
        // As for a new window: the renderer hears of the new context
        // (UIRenderer passes its generation to Swift, which makes its
        // devices again) and of the window's size.
        renderer.onSurfaceCreated(null, null)
        if (windowWidth > 0 && windowHeight > 0) renderer.onSurfaceChanged(null, windowWidth, windowHeight)
        requestRender()
    }

    private fun drawFrame() {
        if (paused || !makeCurrent()) return
        renderer.onDrawFrame(null)
        if (IsomerEGL.swapBuffers(glSurface) && redrawAfterSwap) {
            // Only this surface needs another frame. Coalesce it with any
            // pending animation and never loop on a persistent mismatch.
            redrawAfterSwap = false
            scheduleFrame()
        }
    }

    private fun makeCurrent(): Boolean = IsomerEGL.makeCurrent(glSurface)

    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        // Gone from its window (its activity's end, a rotation): Swift drops
        // its state; attached again, it is made again.
        SwiftUIBridge.nativeSurfaceRemoved(surfaceID)
    }

    companion object {
        /** The views with a window surface now. */
        private val withWindows = LinkedHashSet<MainThreadGLSurface>()

        /**
         * The context's number (IsomerEGL's generation), bumped for each
         * context made: the renderer's devices are made again for a new one,
         * even one EGL gives the pointer of a destroyed one (UIRenderer
         * passes it to Swift).
         */
        val contextGeneration: Int
            get() = IsomerEGL.generation
    }
}
