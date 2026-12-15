// The benchmark's native bench host on Android, the same file in every
// framework's app (benchmarks/README.md, "What is measured, and how"). It
// notes when an input arrives (a touch's ACTION_UP, a key's ACTION_DOWN,
// through the activity's window callback, before any framework sees it),
// and, when the app reports the change that input asked for, times it to
// the start of the first frame after the report. The framework only calls
// `changed(kind)` (and `begin(kind)` where the span starts in its own code,
// as search's does), and `contentReady()` once its first content is up.
//
// Results go to logcat (tag "Bench": `<kind> <microseconds>`), which the
// runner reads, and to a trace counter `bench-<kind>` for a Perfetto trace.

package dev.isomer.bench

import android.app.Activity
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Trace
import android.util.Log
import android.view.Choreographer
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.Window
import java.lang.ref.WeakReference

object BenchHost {
    private const val TAG = "Bench"

    @Volatile private var lastInputNanos = 0L
    private val begun = HashMap<String, Long>()
    private var activity: WeakReference<Activity>? = null
    private val main = Handler(Looper.getMainLooper())

    /** Watches [activity]'s input; call from its onCreate, after the
     *  framework has set up its window. */
    @JvmStatic
    fun install(activity: Activity) {
        this.activity = WeakReference(activity)
        val window = activity.window
        val inner = window.callback ?: return
        if (inner is Recording) return
        window.callback = Recording(inner)
    }

    private class Recording(private val inner: Window.Callback) : Window.Callback by inner {
        override fun dispatchTouchEvent(event: MotionEvent): Boolean {
            if (event.actionMasked == MotionEvent.ACTION_UP) lastInputNanos = System.nanoTime()
            return inner.dispatchTouchEvent(event)
        }

        override fun dispatchKeyEvent(event: KeyEvent): Boolean {
            if (event.action == KeyEvent.ACTION_DOWN) lastInputNanos = System.nanoTime()
            return inner.dispatchKeyEvent(event)
        }
    }

    /** The app's first content is up: reported as fully drawn at the next frame. */
    @JvmStatic
    fun contentReady() {
        main.post {
            Choreographer.getInstance().postFrameCallback {
                activity?.get()?.reportFullyDrawn()
                Log.i(TAG, "ready")
            }
        }
    }

    /** A span that starts in the app's own code (search: the query reached it). */
    @JvmStatic
    fun begin(kind: String) {
        val now = System.nanoTime()
        synchronized(begun) { begun[kind] = now }
    }

    /** What the last input (or [begin]) asked for is ready: timed to the
     *  start of the next frame. Without either, nothing is recorded (a
     *  screen appearing at launch). */
    @JvmStatic
    fun changed(kind: String) {
        val start = synchronized(begun) { begun.remove(kind) }
            ?: lastInputNanos.also { lastInputNanos = 0L }.takeIf { it != 0L }
            ?: return
        main.post {
            Choreographer.getInstance().postFrameCallback {
                val micros = (System.nanoTime() - start) / 1000
                Log.i(TAG, "$kind $micros")
                if (Build.VERSION.SDK_INT >= 29) Trace.setCounter("bench-$kind", micros)
            }
        }
    }
}
