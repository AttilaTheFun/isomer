package dev.isomer.runtime

import android.os.Handler
import android.os.Looper
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.system.StructPollfd
import java.io.FileDescriptor

/** Runs [drain] on the main thread whenever [descriptor], an eventfd its
 *  producer signals from any thread (libdispatch's main queue), is
 *  readable. A daemon thread waits in poll(), clears the eventfd and posts
 *  the drain to the main looper with Handler.post, coalesced
 *  (WakeCoalescer). Every Looper runs posted work; file-descriptor events
 *  (MessageQueue.addOnFileDescriptorEventListener) are a feature some hosts'
 *  loopers lack (apksim's), so Isomer doesn't rely on them. */
class MainThreadWake(private val descriptor: FileDescriptor, name: String, drain: () -> Unit) {
    private val main = Handler(Looper.getMainLooper())
    private val coalescer = WakeCoalescer({ main.post(it) }, drain)

    init {
        Thread(::watch, name).apply { isDaemon = true; start() }
    }

    private fun watch() {
        val poll = arrayOf(StructPollfd().apply { fd = descriptor; events = OsConstants.POLLIN.toShort() })
        val counter = ByteArray(8)
        while (true) {
            try {
                Os.poll(poll, -1)
            } catch (e: ErrnoException) {
                if (e.errno == OsConstants.EINTR) continue
                return
            }
            val events = poll[0].revents.toInt()
            if (events and (OsConstants.POLLNVAL or OsConstants.POLLERR or OsConstants.POLLHUP) != 0) return
            // An eventfd: reading it clears the wake. Non-blocking, so when
            // another watcher of the same queue read it first this fails
            // (EAGAIN) and the drain posted is an empty one.
            try { Os.read(descriptor, counter, 0, counter.size) } catch (_: ErrnoException) {}
            coalescer.wake()
        }
    }
}
