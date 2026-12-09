package dev.isomer.runtime

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ApplicationInfo
import android.opengl.EGL14
import android.opengl.EGLConfig
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLSurface
import android.os.Build
import android.os.Looper
import android.util.Log

/**
 * The process's one OpenGL ES context, which every view that draws with
 * Isomer's GL (an IsomerView's MainThreadGLSurface, and Metal surfaces)
 * shares: one EGL display, config and context, made on first use on the
 * main thread and kept for the process, through any number of activities
 * and activities made again (a rotation). Isomer's Metal device is that
 * context's, so its buffers, textures, framebuffers and programs serve
 * every view; each view has only its own window surface, made and destroyed
 * with the view's SurfaceHolder.
 *
 * A context lost (EGL_CONTEXT_LOST), or its display torn down while the app
 * was in the background (EGL_BAD_DISPLAY, EGL_NOT_INITIALIZED, as some
 * devices do), is made again: [generation] goes up, and each view
 * registered as an [Owner] drops its window surface and makes it again on
 * the new context. Swift sees the new generation (UIRenderer passes it to
 * nativeSurfaceChanged) and makes its devices again, the Metal device too.
 *
 * Main thread only.
 */
object IsomerEGL {
    /** A view with a window surface on the context. */
    interface Owner {
        /** The context is gone: drop the window surface (it is destroyed already, or will be). */
        fun eglLost()

        /** A new context: make the window surface again, and draw. */
        fun eglRemade()

        /** A frame on the next vsync (which finds the context lost, if it is). */
        fun requestRender()
    }

    var display: EGLDisplay = EGL14.EGL_NO_DISPLAY
        private set
    var config: EGLConfig? = null
        private set
    var context: EGLContext = EGL14.EGL_NO_CONTEXT
        private set

    /**
     * Bumped for each context made: Swift's devices are made again for a new
     * one, even one EGL gives the pointer of a destroyed one.
     */
    @Volatile var generation = 0
        private set

    private val owners = LinkedHashSet<Owner>()
    private var remaking = false
    private var lastSurfaceID = 0

    /**
     * A number for a new surface on the context (an IsomerView's window, an
     * IsomerMetalSurfaceView's): unique in the process, as Swift's registry
     * of surfaces and QuartzCore's layers know them.
     */
    @Synchronized
    fun newSurfaceID(): Int {
        lastSurfaceID += 1
        return lastSurfaceID
    }

    /** The context, made if there is none yet; false when EGL gives none. */
    fun ensure(): Boolean {
        checkMainThread()
        if (context != EGL14.EGL_NO_CONTEXT) return true
        display = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY)
        val version = IntArray(2)
        if (!EGL14.eglInitialize(display, version, 0, version, 1)) {
            Log.w("Isomer", "EGL: eglInitialize failed (0x${Integer.toHexString(EGL14.eglGetError())})")
            return false
        }
        if (!createContext(EGL_OPENGL_ES3_BIT, 3, 1) && !createContext(EGL14.EGL_OPENGL_ES2_BIT, 2, 0)) {
            Log.w("Isomer", "EGL: no OpenGL ES context (0x${Integer.toHexString(EGL14.eglGetError())})")
            return false
        }
        generation += 1
        return true
    }

    fun register(owner: Owner) {
        owners.add(owner)
    }

    fun unregister(owner: Owner) {
        owners.remove(owner)
    }

    /** A window surface on the context for `window` (a SurfaceHolder's surface), or EGL_NO_SURFACE. */
    fun createWindowSurface(window: Any): EGLSurface {
        if (!ensure()) return EGL14.EGL_NO_SURFACE
        val surface = EGL14.eglCreateWindowSurface(display, config, window, intArrayOf(EGL14.EGL_NONE), 0)
        if (surface == null || surface == EGL14.EGL_NO_SURFACE) {
            val error = EGL14.eglGetError()
            Log.w("Isomer", "EGL: eglCreateWindowSurface failed (0x${Integer.toHexString(error)})")
            if (isLoss(error)) remake()
            return EGL14.EGL_NO_SURFACE
        }
        return surface
    }

    /**
     * Destroys a window surface, first making no surface current if it is
     * (the context stays, with its objects).
     */
    fun destroySurface(surface: EGLSurface) {
        if (surface == EGL14.EGL_NO_SURFACE || display == EGL14.EGL_NO_DISPLAY) return
        if (EGL14.eglGetCurrentSurface(EGL14.EGL_DRAW) == surface || EGL14.eglGetCurrentSurface(EGL14.EGL_READ) == surface) {
            EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, context)
        }
        EGL14.eglDestroySurface(display, surface)
    }

    /** `surface` current on the context; false (and the context made again, if it was lost) when it can't be. */
    fun makeCurrent(surface: EGLSurface): Boolean {
        if (surface == EGL14.EGL_NO_SURFACE || context == EGL14.EGL_NO_CONTEXT) return false
        if (EGL14.eglMakeCurrent(display, surface, surface, context)) return true
        val error = EGL14.eglGetError()
        if (isLoss(error)) remake() else Log.w("Isomer", "EGL: eglMakeCurrent failed (0x${Integer.toHexString(error)})")
        return false
    }

    /** Shows `surface`'s frame; false (and the context made again, if it was lost) when it can't. */
    fun swapBuffers(surface: EGLSurface): Boolean {
        if (EGL14.eglSwapBuffers(display, surface)) return true
        val error = EGL14.eglGetError()
        if (isLoss(error)) remake() else Log.w("Isomer", "EGL: eglSwapBuffers failed (0x${Integer.toHexString(error)})")
        return false
    }

    /**
     * An EGL call made elsewhere (Swift's present to a view's window)
     * failed with `error`: the context made again if that is a loss.
     */
    fun failed(error: Int) {
        if (isLoss(error)) remake() else Log.w("Isomer", "EGL: a present failed (0x${Integer.toHexString(error)})")
    }

    /**
     * The context lost: every owner drops its window surface, the old
     * context and display go, and a new context is made (a new generation)
     * for the owners to make their surfaces again on. Posted, so a caller
     * inside a frame finishes it first.
     */
    private fun remake() {
        if (remaking) return
        remaking = true
        Log.w("Isomer", "EGL: the context was lost; making it again")
        for (owner in owners.toList()) owner.eglLost()
        android.os.Handler(Looper.getMainLooper()).post {
            remaking = false
            if (display != EGL14.EGL_NO_DISPLAY) {
                EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
                if (context != EGL14.EGL_NO_CONTEXT) EGL14.eglDestroyContext(display, context)
            }
            EGL14.eglReleaseThread()
            // Only the context and its config go: an app's other EGL users
            // may share the display, so it isn't terminated here.
            context = EGL14.EGL_NO_CONTEXT
            config = null
            display = EGL14.EGL_NO_DISPLAY
            if (!ensure()) return@post
            for (owner in owners.toList()) owner.eglRemade()
        }
    }

    private fun isLoss(error: Int) =
        error == EGL14.EGL_CONTEXT_LOST || error == EGL14.EGL_BAD_DISPLAY || error == EGL14.EGL_NOT_INITIALIZED ||
            error == EGL14.EGL_BAD_CONTEXT

    /**
     * RGBA8, no depth or stencil, OpenGL ES 3.1: what Isomer's Metal draws
     * through. A device without it (API 23 allows OpenGL ES 2 or 3.0) gets
     * OpenGL ES 2, which the renderer's fallback draws with.
     */
    private fun createContext(renderableType: Int, major: Int, minor: Int): Boolean {
        val attributes = intArrayOf(
            EGL14.EGL_RED_SIZE, 8, EGL14.EGL_GREEN_SIZE, 8, EGL14.EGL_BLUE_SIZE, 8, EGL14.EGL_ALPHA_SIZE, 8,
            EGL14.EGL_DEPTH_SIZE, 0, EGL14.EGL_STENCIL_SIZE, 0,
            EGL14.EGL_RENDERABLE_TYPE, renderableType, EGL14.EGL_NONE,
        )
        val configs = arrayOfNulls<EGLConfig>(1)
        val count = IntArray(1)
        if (!EGL14.eglChooseConfig(display, attributes, 0, configs, 0, 1, count, 0) || count[0] == 0) return false
        val contextAttributes =
            if (minor > 0) {
                intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, major, EGL_CONTEXT_MINOR_VERSION, minor, EGL14.EGL_NONE)
            } else {
                intArrayOf(EGL14.EGL_CONTEXT_CLIENT_VERSION, major, EGL14.EGL_NONE)
            }
        val created = EGL14.eglCreateContext(display, configs[0], EGL14.EGL_NO_CONTEXT, contextAttributes, 0)
        if (created == null || created == EGL14.EGL_NO_CONTEXT) return false
        config = configs[0]
        context = created
        return true
    }

    private fun checkMainThread() {
        check(Looper.myLooper() == Looper.getMainLooper()) { "IsomerEGL is used on the main thread only" }
    }

    // MARK: A context lost, by hand (debuggable apps)

    private var debugReceiver: BroadcastReceiver? = null

    /**
     * In a debuggable app, `adb shell am broadcast -a dev.isomer.LOSE_GL_CONTEXT`
     * destroys the context, as a lost one is: the next frame finds it gone
     * (EGL_BAD_CONTEXT) and the context is made again, each view's window
     * surface and Swift's devices with it. How the recovery is checked. (A
     * display torn down can't be made so by hand: the default display is
     * HWUI's too, and its RenderThread aborts.)
     */
    fun installDebugHooks(context: Context) {
        val app = context.applicationContext
        if (debugReceiver != null || app.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE == 0) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                if (display == EGL14.EGL_NO_DISPLAY || this@IsomerEGL.context == EGL14.EGL_NO_CONTEXT) return
                Log.w("Isomer", "EGL: destroying the context (${intent.action})")
                EGL14.eglMakeCurrent(display, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT)
                EGL14.eglDestroyContext(display, this@IsomerEGL.context)
                // A frame asked for finds it lost.
                for (owner in owners.toList()) owner.requestRender()
            }
        }
        val filter = IntentFilter(DEBUG_LOSE_ACTION)
        if (Build.VERSION.SDK_INT >= 33) {
            app.registerReceiver(receiver, filter, Context.RECEIVER_EXPORTED)
        } else {
            app.registerReceiver(receiver, filter)
        }
        debugReceiver = receiver
    }

    private const val DEBUG_LOSE_ACTION = "dev.isomer.LOSE_GL_CONTEXT"

    /** EGL_KHR_create_context's (EGL 1.5's) names, which EGL14 lacks. */
    private const val EGL_OPENGL_ES3_BIT = 0x40
    private const val EGL_CONTEXT_MINOR_VERSION = 0x30FB
}
