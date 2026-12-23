package dev.isomer.runtime

/** One guest drag or pinch on Compose (ComposeRenderer's guestGestures): what
 *  to send the guest as pointer events arrive, "changed:…" once past the
 *  touch slop or the zoom threshold, then "ended:…" on a release, or
 *  "cancelled" when the gesture was taken away. Plain Kotlin (the Compose
 *  side reads each PointerEvent into [event]), so the JVM test drives it.
 *
 *  Taken away: Compose cancels a pointer input by sending each held pointer
 *  a synthetic release that is already consumed
 *  (SuspendingPointerInputFilter.onCancelPointerInput), and another handler
 *  may consume a move or a release first (a parent or a child took the
 *  pointer). Either is `takenAway`, never a normal end. [lost] covers the
 *  gesture's coroutine itself being cancelled. Nothing is sent for a
 *  gesture that never became active. */
class GuestGestureTracker(
    private val dragID: String,
    private val magnifyID: String,
    private val touchSlop: Float,
    private val density: Float,
    private val send: (String, String) -> Unit,
) {
    private var zoom = 1f
    private var panX = 0f
    private var panY = 0f
    private var done = false

    /** Past the slop (or the zoom threshold): the guest hears of it, and the
     *  pointer's events are this gesture's (the caller consumes them). */
    var active = false
        private set

    /** A pointer event: its zoom and pan since the last, whether a pointer is
     *  still down, and whether it was taken away. False when the gesture is
     *  over. */
    fun event(zoomChange: Float, panDx: Float, panDy: Float, pressed: Boolean, takenAway: Boolean): Boolean {
        if (done) return false
        if (takenAway) {
            finish(cancelled = true)
            return false
        }
        zoom *= zoomChange
        panX += panDx
        panY += panDy
        if (!active) {
            val pinching = magnifyID.isNotEmpty() && kotlin.math.abs(zoom - 1f) > 0.02f
            val dragging = dragID.isNotEmpty() && kotlin.math.hypot(panX, panY) > touchSlop
            active = pinching || dragging
        }
        if (active) {
            if (magnifyID.isNotEmpty()) send(magnifyID, "changed:$zoom")
            if (dragID.isNotEmpty()) send(dragID, "changed:${panX / density},${panY / density}")
        }
        if (!pressed) {
            finish(cancelled = false)
            return false
        }
        return true
    }

    /** The gesture's coroutine ended without an end of its own. */
    fun lost() {
        if (!done) finish(cancelled = true)
    }

    private fun finish(cancelled: Boolean) {
        done = true
        if (!active) return
        if (cancelled) {
            if (magnifyID.isNotEmpty()) send(magnifyID, "cancelled")
            if (dragID.isNotEmpty()) send(dragID, "cancelled")
        } else {
            if (magnifyID.isNotEmpty()) send(magnifyID, "ended:$zoom")
            if (dragID.isNotEmpty()) send(dragID, "ended:${panX / density},${panY / density}")
        }
    }
}

/** The encoder drops identity values but keeps the ordered modifiers in fx.
 * Removing the graphics layer under an active gesture cancels its pointer
 * handler, even for a single frame at the origin or at unit scale. */
internal object GestureLayers {
    const val X = 1
    const val Y = 2
    const val SCALE = 4
    const val ROTATION = 8

    fun moved(x: Float, y: Float, scale: Float, rotation: Float): Boolean =
        x != 0f || y != 0f || scale != 1f || rotation != 0f

    fun modifiers(effects: String): Int {
        var mask = 0
        for (effect in effects) {
            mask = mask or when (effect) {
                'o' -> X or Y
                's' -> SCALE
                'r' -> ROTATION
                else -> 0
            }
        }
        return mask
    }

    // Older trees can provide just the numeric values.
    fun mask(modifiers: Int, x: Double?, y: Double?, scale: Double?, rotation: Double?): Int =
        modifiers or (if (x != null || y != null) X or Y else 0) or
            (if (scale != null) SCALE else 0) or (if (rotation != null) ROTATION else 0)
}
