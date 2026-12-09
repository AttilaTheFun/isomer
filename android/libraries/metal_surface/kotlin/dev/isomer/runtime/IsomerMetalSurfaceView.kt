package dev.isomer.runtime

import android.content.Context
import android.opengl.EGL14
import android.opengl.EGLSurface
import android.os.Build
import android.view.Choreographer
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.ViewConfiguration
import java.lang.ref.WeakReference

/**
 * A surface for Metal outside SwiftUI (a map renderer, a game loop, C++
 * written against metal-cpp): a SurfaceView whose window surface is on the
 * process's one OpenGL ES context (IsomerEGL), drawn by QuartzCore's layers
 * bound to [surfaceID] (`CAMetalLayer(surface:)` in Swift,
 * `Isomer::layerForSurface` in C++), driven by Choreographer's frames
 * through CAMetalDisplayLink, its input to IsomerSurfaceInput's handler.
 *
 * - Frames come while a display link of the surface is running and the view
 *   is attached, shown and has its window; none are made up after a pause.
 * - A layer's bounds are the view's size in points, its contentsScale the
 *   display's density, and its drawableSize the window's pixels until the
 *   app sets one.
 * - While the surface has an input handler the view takes its touches,
 *   mouse and pen (pointers, with how many moves each stands for) and
 *   scrolls (wheels, in points); otherwise they go to its parents.
 * - Detached from its window, its input handler goes; attached again, its
 *   layers draw again.
 *
 * Usable in any layout, beside IsomerViews: they share the context and the
 * Metal device. docs/metal_surfaces.md, "On Android".
 */
class IsomerMetalSurfaceView(context: Context) :
    SurfaceView(context), SurfaceHolder.Callback, IsomerEGL.Owner {
    /** The surface's number, as a layer binds to it. */
    val surfaceID = IsomerEGL.newSurfaceID()

    private var glSurface: EGLSurface = EGL14.EGL_NO_SURFACE
    private var windowWidth = 0
    private var windowHeight = 0
    private var attached = false
    private var shown = false
    /** Swift asked for a frame and hasn't had it yet. */
    private var frameWanted = false
    private var frameScheduled = false
    /** The surface has an input handler. */
    private var watching = false

    private val frameCallback = Choreographer.FrameCallback { frameTimeNanos -> frame(frameTimeNanos) }

    init {
        holder.addCallback(this)
        IsomerEGL.installDebugHooks(context)
        Host.add(this)
    }

    // MARK: The window surface

    override fun surfaceCreated(holder: SurfaceHolder) {
        IsomerEGL.register(this)
        makeWindowSurface()
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
        windowWidth = width
        windowHeight = height
        IsomerMetalAndroidHostBridge.isomerAndroidSurfaceChanged(surfaceID, width, height, density().toDouble())
        scheduleFrame()
    }

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        IsomerEGL.unregister(this)
        dropWindowSurface()
    }

    override fun eglLost() = dropWindowSurface()

    override fun eglRemade() {
        makeWindowSurface()
        if (windowWidth > 0 && windowHeight > 0) {
            IsomerMetalAndroidHostBridge.isomerAndroidSurfaceChanged(surfaceID, windowWidth, windowHeight, density().toDouble())
        }
        scheduleFrame()
    }

    override fun requestRender() {
        frameWanted = true
        scheduleFrame()
    }

    /** Its window surface on the context, current while Swift takes it. */
    private fun makeWindowSurface() {
        val window = holder.surface
        if (window == null || !window.isValid) return
        glSurface = IsomerEGL.createWindowSurface(window)
        if (glSurface == EGL14.EGL_NO_SURFACE || !IsomerEGL.makeCurrent(glSurface)) return
        IsomerMetalAndroidHostBridge.isomerAndroidSurfaceAttached(
            surfaceID, IsomerEGL.display.nativeHandle.toString(), glSurface.nativeHandle.toString(), IsomerEGL.generation,
        )
    }

    private fun dropWindowSurface() {
        if (glSurface == EGL14.EGL_NO_SURFACE) return
        IsomerMetalAndroidHostBridge.isomerAndroidSurfaceDetached(surfaceID)
        IsomerEGL.destroySurface(glSurface)
        glSurface = EGL14.EGL_NO_SURFACE
    }

    // MARK: Frames

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        attached = true
        Host.add(this)
        scheduleFrame()
    }

    override fun onDetachedFromWindow() {
        super.onDetachedFromWindow()
        attached = false
        if (frameScheduled) Choreographer.getInstance().removeFrameCallback(frameCallback)
        frameScheduled = false
        IsomerMetalAndroidHostBridge.isomerAndroidSurfaceRemoved(surfaceID)
        watching = false
    }

    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(visibility)
        shown = visibility == VISIBLE
        scheduleFrame()
    }

    /** The next vsync's frame, if one is wanted and the view can show it. */
    private fun scheduleFrame() {
        if (frameScheduled || !frameWanted || !attached || !shown || glSurface == EGL14.EGL_NO_SURFACE) return
        frameScheduled = true
        Choreographer.getInstance().postFrameCallback(frameCallback)
    }

    private fun frame(frameTimeNanos: Long) {
        frameScheduled = false
        if (!frameWanted || !attached || !shown || glSurface == EGL14.EGL_NO_SURFACE) return
        // The frame's GL work needs a surface of the context current: any
        // will do (presenting makes this view's current and puts it back);
        // this view's when none is. When that fails (the context lost) the
        // frame is still wanted, for the window surface made again.
        val current = EGL14.eglGetCurrentSurface(EGL14.EGL_DRAW)
        if (EGL14.eglGetCurrentContext() != IsomerEGL.context || current == EGL14.EGL_NO_SURFACE) {
            if (!IsomerEGL.makeCurrent(glSurface)) return
        }
        frameWanted = false
        IsomerMetalAndroidHostBridge.isomerAndroidSurfaceFrame(surfaceID, (System.nanoTime() - frameTimeNanos) / 1e9)
        // A present that failed: the context lost (made again) or a window gone.
        val error = IsomerMetalAndroidHostBridge.isomerAndroidSurfaceTakeError()
        if (error != 0) IsomerEGL.failed(error)
    }

    // MARK: Input

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (!watching) return super.onTouchEvent(event)
        deliver(event)
        return true
    }

    override fun onGenericMotionEvent(event: MotionEvent): Boolean {
        if (!watching) return super.onGenericMotionEvent(event)
        when (event.actionMasked) {
            MotionEvent.ACTION_SCROLL -> {
                val scale = scrollPoints()
                IsomerMetalAndroidHostBridge.isomerAndroidSurfaceWheel(
                    surfaceID,
                    (-event.getAxisValue(MotionEvent.AXIS_HSCROLL) * scale).toDouble(),
                    (-event.getAxisValue(MotionEvent.AXIS_VSCROLL) * scale).toDouble(),
                    (event.x / density()).toDouble(), (event.y / density()).toDouble(), modifiers(event),
                )
                return true
            }
            MotionEvent.ACTION_HOVER_MOVE -> {
                pointer(event, 0, PHASE_MOVED, event.historySize + 1)
                return true
            }
        }
        return super.onGenericMotionEvent(event)
    }

    private fun deliver(event: MotionEvent) {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN, MotionEvent.ACTION_POINTER_DOWN -> pointer(event, event.actionIndex, PHASE_BEGAN, 1)
            MotionEvent.ACTION_UP, MotionEvent.ACTION_POINTER_UP -> pointer(event, event.actionIndex, PHASE_ENDED, 1)
            MotionEvent.ACTION_MOVE -> for (index in 0 until event.pointerCount) {
                pointer(event, index, PHASE_MOVED, event.historySize + 1)
            }
            MotionEvent.ACTION_CANCEL -> for (index in 0 until event.pointerCount) {
                pointer(event, index, PHASE_CANCELLED, 1)
            }
        }
    }

    /** One pointer of `event`, in points from the view's top left. */
    private fun pointer(event: MotionEvent, index: Int, phase: Int, coalesced: Int) {
        val kind = when (event.getToolType(index)) {
            MotionEvent.TOOL_TYPE_MOUSE -> KIND_MOUSE
            MotionEvent.TOOL_TYPE_STYLUS, MotionEvent.TOOL_TYPE_ERASER -> KIND_PEN
            else -> KIND_TOUCH
        }
        val down = phase == PHASE_BEGAN || phase == PHASE_MOVED
        val buttons = when {
            kind == KIND_MOUSE -> event.buttonState and 7
            down && event.actionMasked != MotionEvent.ACTION_HOVER_MOVE -> 1
            else -> 0
        }
        val pressure = when {
            kind == KIND_MOUSE -> if (buttons != 0) 0.5 else 0.0
            down -> event.getPressure(index).coerceIn(0f, 1f).toDouble()
            else -> 0.0
        }
        val density = density()
        IsomerMetalAndroidHostBridge.isomerAndroidSurfacePointer(
            surfaceID, phase, event.getPointerId(index),
            (event.getX(index) / density).toDouble(), (event.getY(index) / density).toDouble(),
            kind, buttons, pressure, modifiers(event), coalesced,
        )
    }

    private fun modifiers(event: MotionEvent): Int {
        val meta = event.metaState
        var modifiers = 0
        if (meta and KeyEvent.META_SHIFT_ON != 0) modifiers = modifiers or 1
        if (meta and KeyEvent.META_CTRL_ON != 0) modifiers = modifiers or 2
        if (meta and KeyEvent.META_ALT_ON != 0) modifiers = modifiers or 4
        if (meta and KeyEvent.META_META_ON != 0) modifiers = modifiers or 8
        return modifiers
    }

    /** Points a scroll axis's unit moves. */
    private fun scrollPoints(): Float {
        val pixels = if (Build.VERSION.SDK_INT >= 26) {
            ViewConfiguration.get(context).scaledVerticalScrollFactor
        } else {
            64 * density()
        }
        return pixels / density()
    }

    private fun density(): Float = resources.displayMetrics.density

    /** QuartzCore's host on Android's views: Swift asks it for frames and input. */
    private object Host : IsomerAndroidSurfaceHost {
        private val views = HashMap<Int, WeakReference<IsomerMetalSurfaceView>>()
        private var connected = false

        fun add(view: IsomerMetalSurfaceView) {
            views[view.surfaceID] = WeakReference(view)
            if (!connected) {
                connected = true
                IsomerMetalAndroidHostBridge.isomerAndroidSurfaceConnect(this)
            }
        }

        override fun requestFrame(surface: Int) {
            views[surface]?.get()?.requestRender()
        }

        override fun watchInput(surface: Int, watch: Boolean) {
            views[surface]?.get()?.watching = watch
        }
    }

    private companion object {
        const val PHASE_BEGAN = 0
        const val PHASE_MOVED = 1
        const val PHASE_ENDED = 2
        const val PHASE_CANCELLED = 3
        const val KIND_MOUSE = 0
        const val KIND_TOUCH = 1
        const val KIND_PEN = 2
    }
}
