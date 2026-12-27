package dev.isomer.runtime

private fun check(condition: Boolean, message: String) {
    if (!condition) throw AssertionError(message)
}

/** A tracker for a drag and/or a pinch, with what it sent. Slop 8 px, density 2. */
private class Probe(drag: Boolean, magnify: Boolean, from: String = "") {
    val sent = ArrayList<String>()
    val tracker = GuestGestureTracker(if (drag) "d" else "", if (magnify) "m" else "", 8f, 2f, from) { id, value ->
        sent += "$id=$value"
    }
    fun kinds(id: String) = sent.filter { it.startsWith("$id=") }.map { it.substringAfter('=').substringBefore(':') }
}

/** A drag past the slop, then Compose's cancellation: a synthetic release,
 *  already consumed. The guest hears "cancelled", never "ended". */
private fun dragThenSyntheticRelease() {
    val p = Probe(drag = true, magnify = false)
    check(p.tracker.event(1f, 20f, 0f, pressed = true, takenAway = false), "the drag ended early")
    check(p.tracker.active, "20 px past an 8 px slop didn't activate")
    check(!p.tracker.event(1f, 0f, 0f, pressed = false, takenAway = true), "a consumed release didn't end the gesture")
    p.tracker.lost() // the coroutine's finally: nothing more
    check(p.kinds("d") == listOf("changed", "cancelled"), "drag + synthetic release sent ${p.sent}")
}

/** A pinch, then its coroutine cancelled (the finally's lost()). */
private fun pinchThenLost() {
    val p = Probe(drag = false, magnify = true)
    check(p.tracker.event(1.2f, 0f, 0f, pressed = true, takenAway = false), "the pinch ended early")
    p.tracker.lost()
    check(p.kinds("m") == listOf("changed", "cancelled"), "pinch + cancellation sent ${p.sent}")
}

/** A drag and a pinch released normally: "ended" with the totals. */
private fun normalRelease() {
    val p = Probe(drag = true, magnify = true)
    p.tracker.event(1.5f, 10f, 4f, pressed = true, takenAway = false)
    check(!p.tracker.event(1f, 2f, 0f, pressed = false, takenAway = false), "the release didn't end the gesture")
    p.tracker.lost()
    check(p.kinds("d") == listOf("changed", "changed", "ended"), "drag release sent ${p.sent}")
    check(p.kinds("m") == listOf("changed", "changed", "ended"), "pinch release sent ${p.sent}")
    check(p.sent.contains("d=ended:6.0,2.0"), "the drag's end isn't its total in points: ${p.sent}")
    check(p.sent.contains("m=ended:1.5"), "the pinch's end isn't its total: ${p.sent}")
}

/** `minimumDistance: 0`: the press begins the drag, and a release ends it
 *  though nothing moved; each says where it began. */
private fun pressWithNoDistance() {
    val p = Probe(drag = true, magnify = false, from = ",5.0,7.0")
    p.tracker.begin()
    check(!p.tracker.active, "a press took the pointer from what is inside")
    p.tracker.event(1f, 0f, 0f, pressed = false, takenAway = false)
    p.tracker.lost()
    check(p.sent == listOf("d=changed:0.0,0.0,5.0,7.0", "d=ended:0.0,0.0,5.0,7.0"), "a still press sent ${p.sent}")

    val taken = Probe(drag = true, magnify = false)
    taken.tracker.begin()
    taken.tracker.event(1f, 0f, 0f, pressed = false, takenAway = true)
    check(taken.kinds("d") == listOf("changed", "cancelled"), "a press taken by a button inside sent ${taken.sent}")
}

/** A tap whose finger slid as it lifted is no drag. */
private fun slipOnRelease() {
    val p = Probe(drag = true, magnify = true)
    p.tracker.event(1f, 2f, 0f, pressed = true, takenAway = false)
    p.tracker.event(1f, 30f, 0f, pressed = false, takenAway = false)
    check(p.sent.isEmpty(), "a slip on release sent ${p.sent}")
}

/** Taken away (or lost) before the slop: nothing is sent at all. */
private fun cancelBeforeActivation() {
    val taken = Probe(drag = true, magnify = true)
    taken.tracker.event(1f, 3f, 0f, pressed = true, takenAway = false)
    taken.tracker.event(1f, 0f, 0f, pressed = false, takenAway = true)
    taken.tracker.lost()
    check(taken.sent.isEmpty(), "an inactive gesture taken away sent ${taken.sent}")

    val lost = Probe(drag = true, magnify = false)
    lost.tracker.event(1f, 3f, 0f, pressed = true, takenAway = false)
    lost.tracker.lost()
    check(lost.sent.isEmpty(), "an inactive gesture lost sent ${lost.sent}")
}

private fun transformsAtIdentity() {
    check(!GestureLayers.moved(0f, 0f, 1f, 0f), "an unmoved overlay would block the button behind it")
    check(GestureLayers.moved(0f, 4f, 1f, 0f), "lost moved hit target")
    check(GestureLayers.moved(0f, 0f, 2f, 0f), "lost scaled hit target")
    check(GestureLayers.moved(0f, 0f, 1f, -0.01f), "lost rotated hit target")

    fun mask(fx: String, x: Double? = null, y: Double? = null, scale: Double? = null, rotation: Double? = null) =
        GestureLayers.mask(GestureLayers.modifiers(fx), x, y, scale, rotation)
    val offset = GestureLayers.X or GestureLayers.Y
    for ((x, y) in listOf(12.0 to 3.0, 9.0 to null, null to null, null to 4.0, 2.0 to 8.0)) {
        check(mask("o", x, y) == offset, "offset layer changed at ($x, $y)")
    }
    for (value in listOf(1.2, null, null, 1.8)) {
        check(mask("s", scale = value) == GestureLayers.SCALE, "scale layer changed at $value")
    }
    for (value in listOf(-0.1, null, 0.1)) {
        check(mask("r", rotation = value) == GestureLayers.ROTATION, "rotation layer changed at $value")
    }
    check(mask("sor") == mask("sor", 1.0, 2.0, 2.0, 1.0), "mixed transforms lost their layer")
    check(mask("", 2.0) == offset && mask("", y = 3.0) == offset, "lost a legacy offset")
    check(mask("") == 0, "a plain node acquired a transform")
}

fun main() {
    transformsAtIdentity()
    dragThenSyntheticRelease()
    pinchThenLost()
    normalRelease()
    slipOnRelease()
    cancelBeforeActivation()
    pressWithNoDistance()
    println("GuestGestureTracker: a synthetic consumed release and a lost coroutine cancel, a release ends, and an inactive gesture sends nothing")
}
