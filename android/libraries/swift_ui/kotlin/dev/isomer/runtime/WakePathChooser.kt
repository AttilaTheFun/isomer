package dev.isomer.runtime

/** The main-thread wake's startup check (MainThreadWake), plain Kotlin so the
 *  JVM test can drive it. The looper's file-descriptor listener is set and a
 *  wake sent; when the check runs, a listener that fired keeps its path (the
 *  looper runs file-descriptor callbacks before its messages, so a fire that
 *  came first is always seen), else the watcher thread takes over. Decided
 *  once. [forced] ("looper" or "watcher", from the `isomer.mainThreadWake`
 *  system property) picks a path whatever the check sees. */
class WakePathChooser(private val forced: String? = null) {
    enum class Path { LOOPER_EVENTS, WATCHER_THREAD }

    private var firedAfterMs: Long? = null
    var chosen: Path? = null
        private set
    /** The path and why, with the check's timings: for the log. */
    var reason: String = ""
        private set
    /** The path and why without timings, which change from launch to launch:
     *  what the app shows (Bridge.mainThreadWake), so the Storybook's
     *  pictures hold still. */
    var shown: String = ""
        private set

    /** The looper's listener delivered a wake, [elapsedMs] after the check began. */
    fun fired(elapsedMs: Long) {
        if (firedAfterMs == null) firedAfterMs = elapsedMs
    }

    /** The check's end, [waitedMs] after it began: the path, chosen once. */
    fun decide(waitedMs: Long): Path {
        chosen?.let { return it }
        val fired = firedAfterMs
        val path = when (forced) {
            "looper" -> Path.LOOPER_EVENTS
            "watcher" -> Path.WATCHER_THREAD
            else -> if (fired != null) Path.LOOPER_EVENTS else Path.WATCHER_THREAD
        }
        when {
            forced == "looper" || forced == "watcher" -> {
                shown = "${describe(path)} (forced by isomer.mainThreadWake=$forced)"
                reason = shown
            }
            fired != null -> {
                shown = "${describe(path)} (they delivered the check)"
                reason = "${describe(path)} (they delivered the check in $fired ms)"
            }
            else -> {
                shown = "${describe(path)} (the looper's file-descriptor events delivered nothing during the check)"
                reason = "${describe(path)} (the looper's file-descriptor events delivered nothing in $waitedMs ms)"
            }
        }
        chosen = path
        return path
    }

    private fun describe(path: Path) = when (path) {
        Path.LOOPER_EVENTS -> "the looper's file-descriptor events"
        Path.WATCHER_THREAD -> "a watcher thread"
    }
}
