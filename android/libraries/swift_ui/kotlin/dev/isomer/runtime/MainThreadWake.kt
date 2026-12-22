package dev.isomer.runtime

import android.os.Handler
import android.os.Looper
import android.os.Message
import android.os.MessageQueue.OnFileDescriptorEventListener
import android.os.SystemClock
import android.util.Log
import java.io.FileDescriptor
import java.io.FileInputStream
import java.io.IOException

/** Runs [drain] on the main thread whenever work is queued for it from another
 *  thread (libdispatch's main queue, whose wake handle [descriptor] is an
 *  eventfd). Two ways, chosen once at startup (WakePathChooser):
 *
 *  - the looper's file-descriptor events (MessageQueue's listener): one
 *    wake, as fast as the platform's own, wherever the looper fires them;
 *  - a watcher thread blocking in [await] (a native poll(2) and read(2) of
 *    the eventfd) that posts the drain to the main looper, coalesced
 *    (WakeCoalescer): where it doesn't (apksim's looper), at a thread hop's
 *    cost (about 0.9 ms on a Pixel 3a).
 *
 *  The check: the listener is set, [probe] queues a no-op from another
 *  thread, and CHECK_MS later the path is chosen, logged and handed to
 *  [chosen] (diagnostics). Nothing waits for it. Until it ends, a wake the
 *  listener misses stays on the eventfd, which the watcher's first poll then
 *  sees. Set up on the main thread. */
class MainThreadWake(
    private val name: String,
    private val descriptor: FileDescriptor,
    probe: () -> Unit,
    private val await: () -> Boolean,
    private val drain: () -> Unit,
    chosen: (String) -> Unit = {},
) {
    private val main = Handler(Looper.getMainLooper())

    init {
        val chooser = WakePathChooser(System.getProperty("isomer.mainThreadWake"))
        val queue = Looper.getMainLooper().queue
        val wakes = FileInputStream(descriptor)
        val began = SystemClock.uptimeMillis()
        val input = OnFileDescriptorEventListener.EVENT_INPUT
        queue.addOnFileDescriptorEventListener(descriptor, input) { _, _ ->
            chooser.fired(SystemClock.uptimeMillis() - began)
            // 0 removes the listener: the watcher delivers from here on.
            if (chooser.chosen == WakePathChooser.Path.WATCHER_THREAD) return@addOnFileDescriptorEventListener 0
            // An eventfd: reading it clears the wake.
            try { wakes.read(ByteArray(8)) } catch (_: IOException) {}
            drain()
            input
        }
        probe()
        main.postDelayed({
            if (chooser.decide(CHECK_MS) == WakePathChooser.Path.WATCHER_THREAD) {
                queue.removeOnFileDescriptorEventListener(descriptor)
                startWatcher()
            }
            Log.i("Isomer", "main-thread wake ($name): ${chooser.reason}")
            chosen(chooser.reason)
        }, CHECK_MS)
    }

    private fun startWatcher() {
        // Posted asynchronous: the frame's sync barrier (Choreographer's,
        // while a vsync frame is pending) holds back ordinary messages, never
        // these, as it never holds back file-descriptor events.
        val coalescer = WakeCoalescer({ main.sendMessage(Message.obtain(main, it).apply { isAsynchronous = true }) }, drain)
        Thread({ while (await()) coalescer.wake() }, name).apply { isDaemon = true; start() }
    }

    companion object {
        /** How long the check waits for the listener to deliver its wake. */
        const val CHECK_MS = 500L
    }
}
