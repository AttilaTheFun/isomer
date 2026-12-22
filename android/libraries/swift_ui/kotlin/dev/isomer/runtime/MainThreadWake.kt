package dev.isomer.runtime

import android.os.Handler
import android.os.Looper
import android.os.Message

/** Runs [drain] on the main thread whenever work is queued for it from any
 *  thread (libdispatch's main queue). A daemon thread blocks in [await], a
 *  native wait on the queue's wake handle (poll(2) on its eventfd, then
 *  read(2) to clear it), and posts the drain to the main looper with
 *  Handler.post, coalesced (WakeCoalescer). Every Looper runs posted work,
 *  where file-descriptor events (MessageQueue.addOnFileDescriptorEventListener)
 *  and Java's Os.poll/Os.read are features some hosts lack (apksim's), so
 *  Isomer relies on neither. [await] returns false when the handle is gone,
 *  which ends the thread. */
class MainThreadWake(name: String, private val await: () -> Boolean, drain: () -> Unit) {
    private val main = Handler(Looper.getMainLooper())

    // Posted asynchronous: the frame's sync barrier (Choreographer's, while
    // a vsync frame is pending) holds back ordinary messages, never these,
    // as it never held back the file-descriptor events this replaces.
    private val coalescer = WakeCoalescer({ main.sendMessage(Message.obtain(main, it).apply { isAsynchronous = true }) }, drain)

    init {
        Thread({ while (await()) coalescer.wake() }, name).apply { isDaemon = true; start() }
    }
}
