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

/** The startup check: a listener that fired keeps the looper's path; one
 *  that stayed silent hands over to the watcher; a fire after the check
 *  doesn't change it; a forced path wins either way. */
private fun choosesPath() {
    val fired = WakePathChooser()
    fired.fired(3)
    check(fired.decide(500) == WakePathChooser.Path.LOOPER_EVENTS, "a listener that fired lost its path")
    check(fired.reason.contains("3 ms"), "the reason doesn't say when it fired: ${fired.reason}")
    check(fired.shown.none { it.isDigit() }, "what the app shows has a timing: ${fired.shown}")

    val silent = WakePathChooser()
    check(silent.decide(500) == WakePathChooser.Path.WATCHER_THREAD, "a silent listener kept its path")
    check(silent.reason.contains("500 ms"), "the reason doesn't say how long the check waited: ${silent.reason}")
    check(silent.shown.none { it.isDigit() }, "what the app shows has a timing: ${silent.shown}")
    silent.fired(700)
    check(silent.decide(500) == WakePathChooser.Path.WATCHER_THREAD, "a fire after the check changed the path")

    val forcedWatcher = WakePathChooser("watcher")
    forcedWatcher.fired(1)
    check(forcedWatcher.decide(500) == WakePathChooser.Path.WATCHER_THREAD, "isomer.mainThreadWake=watcher wasn't honoured")
    check(WakePathChooser("looper").decide(500) == WakePathChooser.Path.LOOPER_EVENTS, "isomer.mainThreadWake=looper wasn't honoured")
}

/** Each path delivers every wake's work, forced in turn: the looper's (each
 *  fire drains) and the watcher's (coalesced posts to one main thread). */
private fun bothPathsDeliver() {
    for (forced in listOf("looper", "watcher")) {
        val path = WakePathChooser(forced).decide(500)
        val main = Executors.newSingleThreadExecutor()
        val queue = ConcurrentLinkedQueue<Int>()
        val done = AtomicInteger(0)
        val total = 4 * 5_000
        val allRan = CountDownLatch(1)
        val drain = {
            while (true) {
                queue.poll() ?: break
                if (done.incrementAndGet() == total) allRan.countDown()
            }
        }
        // The looper's path: each wake's fire runs the drain on the main
        // thread. The watcher's: wakes coalesce into posted drains.
        val coalescer = WakeCoalescer({ main.execute(it) }, drain)
        val wake: () -> Unit = when (path) {
            WakePathChooser.Path.LOOPER_EVENTS -> { -> main.execute { drain() } }
            WakePathChooser.Path.WATCHER_THREAD -> coalescer::wake
        }
        val producers = (0 until 4).map { t ->
            Thread {
                for (i in 0 until 5_000) {
                    queue += t * 5_000 + i
                    wake()
                }
            }.apply { start() }
        }
        producers.forEach { it.join() }
        val finished = allRan.await(30, TimeUnit.SECONDS)
        main.shutdown()
        check(finished, "$path: ${done.get()} of $total items ran")
    }
}

fun main() {
    coalesces()
    wakeDuringDrain()
    manyThreads()
    choosesPath()
    bothPathsDeliver()
    println("WakeCoalescer and WakePathChooser: coalesces, keeps a wake during a drain, loses none across threads, chooses and forces each path, and each path delivers every wake")
}
