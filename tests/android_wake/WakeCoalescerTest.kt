package dev.isomer.runtime

import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

private fun check(condition: Boolean, message: String) {
    if (!condition) throw AssertionError(message)
}

/** Wakes before the drain runs share one post. */
private fun coalesces() {
    val posted = ArrayList<Runnable>()
    var drains = 0
    val wake = WakeCoalescer({ posted += it }) { drains += 1 }
    wake.wake()
    wake.wake()
    wake.wake()
    check(posted.size == 1, "three wakes before a drain posted ${posted.size} drains, not 1")
    posted.removeAt(0).run()
    check(drains == 1, "the drain ran $drains times")
    wake.wake()
    check(posted.size == 1, "a wake after the drain posted nothing")
}

/** A wake from another thread while a drain runs, after the drain has taken
 *  what was queued, posts another drain, and the work it signalled runs:
 *  the flag is cleared before the drain, never after (cleared after, this
 *  wake would find a drain still posted and the late work would wait for
 *  the next wake, which may never come). */
private fun wakeDuringDrain() {
    val posted = ArrayList<Runnable>()
    val queue = ConcurrentLinkedQueue<String>()
    val ran = ArrayList<String>()
    lateinit var wake: WakeCoalescer
    var first = true
    wake = WakeCoalescer({ synchronized(posted) { posted += it } }) {
        while (true) ran += queue.poll() ?: break
        if (first) {
            first = false
            // Work enqueued, and its wake sent, from another thread after
            // this drain took the queue but before it returned.
            val other = Thread {
                queue += "late"
                wake.wake()
            }
            other.start()
            other.join()
        }
    }
    queue += "early"
    wake.wake()
    synchronized(posted) { posted.removeAt(0) }.run()
    check(ran == listOf("early"), "the first drain ran $ran")
    val again = synchronized(posted) { posted.toList().also { posted.clear() } }
    check(again.size == 1, "the wake during the drain posted ${again.size} drains, not 1")
    again[0].run()
    check(ran == listOf("early", "late"), "ran $ran, not [early, late]")
}

/** Many threads enqueue and wake; one "main" thread runs the posted drains.
 *  Every item runs. */
private fun manyThreads() {
    val main = Executors.newSingleThreadExecutor()
    val queue = ConcurrentLinkedQueue<Int>()
    val done = AtomicInteger(0)
    val total = 8 * 10_000
    val allRan = CountDownLatch(1)
    val wake = WakeCoalescer({ main.execute(it) }) {
        while (true) {
            queue.poll() ?: break
            if (done.incrementAndGet() == total) allRan.countDown()
        }
    }
    val producers = (0 until 8).map { t ->
        Thread {
            for (i in 0 until 10_000) {
                queue += t * 10_000 + i
                wake.wake()
            }
        }.apply { start() }
    }
    producers.forEach { it.join() }
    val finished = allRan.await(30, TimeUnit.SECONDS)
    main.shutdown()
    check(finished, "${done.get()} of $total items ran: a wake was lost")
}

fun main() {
    coalesces()
    wakeDuringDrain()
    manyThreads()
    println("WakeCoalescer: coalesces, keeps a wake during a drain, and loses none across 8 threads")
}
