package dev.isomer.runtime

import android.os.Handler
import android.os.Looper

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
    private val coalescer = WakeCoalescer({ main.post(it) }, drain)

    init {
        Thread({ while (await()) coalescer.wake() }, name).apply { isDaemon = true; start() }
    }
}
