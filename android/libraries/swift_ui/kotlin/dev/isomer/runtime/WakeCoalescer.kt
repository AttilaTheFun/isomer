package dev.isomer.runtime

import java.util.concurrent.atomic.AtomicBoolean

/** Turns wakes from any thread into drains on one thread, coalesced: a wake
 *  posts a drain unless one is already posted and not yet started. The
 *  drain clears that mark before it runs, never after, so a wake that comes
 *  while it runs posts another and its work is never left queued. Plain
 *  Kotlin (MainThreadWake gives it the main looper's Handler.post), so the
 *  JVM test can drive it. */
class WakeCoalescer(private val post: (Runnable) -> Unit, private val drain: () -> Unit) {
    private val posted = AtomicBoolean(false)
    private val run = Runnable {
        posted.set(false)
        drain()
    }

    /** A wake: work was queued (from any thread). */
    fun wake() {
        if (posted.compareAndSet(false, true)) post(run)
    }
}
