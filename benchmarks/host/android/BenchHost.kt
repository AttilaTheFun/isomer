// The benchmark's native bench host on Android, the same file in every
// framework's app (benchmarks/README.md, "What is measured, and how").
//
// An interaction starts at its first input (a touch's ACTION_DOWN or a key's
// ACTION_DOWN, through the activity's window callback, before any framework
// sees it), or at `begin(kind)` where the span starts in the app's own code
// (search: the query reached it; its latency and work start there). When the app reports the change it asked
// for (`changed(kind)`), the host logs one line for the harness:
//
//   <kind> input=<ns> report=<ns> start=<ns> end=<ns> cpu=<ns> idle=<ns> idleWindow=<ns>
//
// - input: the latency's start, the input's own event time (the touch's or
//   key's ACTION_UP, which is when a tap or Back acts), or begin()'s time;
// - report: when the app called changed(); the harness ends the latency
//   when the first frame the app queued after it was presented
//   (SurfaceFlinger's timestamps);
// - start, end, cpu: the process's CPU time over all of its threads, from
//   the interaction's start to 1000 ms after the report (the work);
// - idle, idleWindow: the same CPU time over a quiet window, from 1500 to
//   2000 ms after the report, which the harness scales to the work's window
//   and subtracts (what the process spends doing nothing).
//
// Every time is System.nanoTime()'s clock (CLOCK_MONOTONIC), which is also
// the clock of an input's event time and of SurfaceFlinger's timestamps.
// `contentReady()` reports the app's first content (fully drawn) at the next
// frame. Results go to logcat (tag "Bench").

package dev.isomer.bench

import android.app.Activity
import android.os.Debug
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import android.util.Log
import android.view.Choreographer
import android.view.InputEvent
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.Window
import java.io.File
import java.lang.ref.WeakReference
import java.lang.reflect.Method

object BenchHost {
    private const val TAG = "Bench"

    /** The work's window ends this long after the report (a press
     *  animation can go on 800 ms after it). */
    private const val SETTLE_MS = 1000L
    /** The quiet window: from this long after the report... */
    private const val IDLE_FROM_MS = 1500L
    /** ...to this long after it. */
    private const val IDLE_TO_MS = 2000L
    /** An interaction begun this long ago and never reported is dropped. */
    private const val STALE_NANOS = 2_000_000_000L

    private class Interaction(val startNanos: Long, val cpu: Map<Int, Long>) {
        /** The latency's start: the input's ACTION_UP, else its first event. */
        var inputNanos = startNanos
    }

    private val lock = Any()
    private var current: Interaction? = null
    private val begun = HashMap<String, Long>()
    private var activity: WeakReference<Activity>? = null
    private val main = Handler(Looper.getMainLooper())

    /** The thread that takes the readings after a report, left out of them. */
    @Volatile private var samplerTid = -1
    private val sampler: Handler by lazy {
        val thread = HandlerThread("bench-sampler").apply { start() }
        Handler(thread.looper)
    }

    /** Watches [activity]'s input; call from its onCreate, after the
     *  framework has set up its window. */
    @JvmStatic
    fun install(activity: Activity) {
        this.activity = WeakReference(activity)
        // The sampler started now, not at the first report.
        sampler.post { samplerTid = Process.myTid() }
        val window = activity.window
        val inner = window.callback ?: return
        if (inner is Recording) return
        window.callback = Recording(inner)
    }

    private class Recording(private val inner: Window.Callback) : Window.Callback by inner {
        override fun dispatchTouchEvent(event: MotionEvent): Boolean {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> started(System.nanoTime())
                MotionEvent.ACTION_UP -> inputEnded(event)
            }
            return inner.dispatchTouchEvent(event)
        }

        override fun dispatchKeyEvent(event: KeyEvent): Boolean {
            when (event.action) {
                KeyEvent.ACTION_DOWN -> if (event.repeatCount == 0) started(System.nanoTime())
                KeyEvent.ACTION_UP -> inputEnded(event)
            }
            return inner.dispatchKeyEvent(event)
        }
    }

    /** A new interaction: the CPU time read now (on the thread the input or
     *  begin() came in on), replacing any that was never reported. */
    private fun started(now: Long) {
        val interaction = Interaction(now, readCpu())
        synchronized(lock) { current = interaction }
    }

    private fun inputEnded(event: InputEvent) {
        val time = eventTimeNanos(event)
        synchronized(lock) { current?.inputNanos = time }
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

    /** A span that starts in the app's own code (search: the query reached
     *  it): its interaction starts here too, latency and work alike, whether
     *  or not its input came through the window (a typed letter comes
     *  through the keyboard's connection, a Delete as a key event). */
    @JvmStatic
    fun begin(kind: String) {
        val now = System.nanoTime()
        synchronized(lock) { begun[kind] = now }
        started(now)
    }

    /** What the interaction asked for is ready: logged once its work and
     *  quiet windows have passed. Without an interaction, nothing is
     *  recorded (a screen appearing at launch). */
    @JvmStatic
    fun changed(kind: String) {
        val report = System.nanoTime()
        val (interaction, input) = synchronized(lock) {
            val interaction = current?.takeIf { report - it.startNanos < STALE_NANOS }
            current = null
            interaction to (begun.remove(kind) ?: interaction?.inputNanos)
        }
        if (interaction == null || input == null) return
        val reportUptime = SystemClock.uptimeMillis()
        sampler.postAtTime({
            val end = System.nanoTime()
            val endCpu = readCpu()
            sampler.postAtTime({
                val idleStart = System.nanoTime()
                val idleStartCpu = readCpu()
                sampler.postAtTime({
                    val idleEnd = System.nanoTime()
                    val idleEndCpu = readCpu()
                    Log.i(
                        TAG,
                        "$kind input=$input report=$report start=${interaction.startNanos} end=$end " +
                            "cpu=${delta(interaction.cpu, endCpu)} idle=${delta(idleStartCpu, idleEndCpu)} " +
                            "idleWindow=${idleEnd - idleStart}",
                    )
                }, reportUptime + IDLE_TO_MS)
            }, reportUptime + IDLE_FROM_MS)
        }, reportUptime + SETTLE_MS)
    }

    // MARK: CPU time

    /** Each thread's CPU time (ns): the first field of its schedstat, but
     *  the calling thread's own from its CPU clock (a running thread's
     *  schedstat lags), read last so that the reading's own cost falls
     *  before it. The sampler's thread is left out. */
    private fun readCpu(): HashMap<Int, Long> {
        val me = Process.myTid()
        val times = HashMap<Int, Long>()
        for (name in File("/proc/self/task").list() ?: emptyArray()) {
            val tid = name.toIntOrNull() ?: continue
            if (tid == me || tid == samplerTid) continue
            val stat = try {
                File("/proc/self/task/$name/schedstat").readText()
            } catch (e: Exception) {
                continue  // the thread ended
            }
            stat.substringBefore(' ').trim().toLongOrNull()?.let { times[tid] = it }
        }
        if (me != samplerTid) {
            val own = Debug.threadCpuTimeNanos()
            if (own >= 0) times[me] = own
        }
        return times
    }

    /** The CPU time spent between two readings, over the threads alive at
     *  the second (a thread started between them counts from zero; one that
     *  ended between them is lost). */
    private fun delta(from: Map<Int, Long>, to: Map<Int, Long>): Long =
        to.entries.sumOf { (tid, time) -> (time - (from[tid] ?: 0L)).coerceAtLeast(0L) }

    // MARK: The input's own time

    /** InputEvent's event time in nanoseconds where the platform keeps it
     *  (its hidden getEventTimeNano, public as getEventTimeNanos from API
     *  34), else its milliseconds. Uptime, System.nanoTime()'s clock. */
    private val eventTimeNano: Method? by lazy {
        listOf("getEventTimeNanos", "getEventTimeNano").firstNotNullOfOrNull { name ->
            try {
                InputEvent::class.java.getMethod(name)
            } catch (e: Exception) {
                null
            }
        }
    }

    private fun eventTimeNanos(event: InputEvent): Long =
        try {
            eventTimeNano?.invoke(event) as? Long
        } catch (e: Exception) {
            null
        } ?: (event.eventTime * 1_000_000)
}
