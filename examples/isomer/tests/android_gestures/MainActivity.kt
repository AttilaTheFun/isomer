package dev.isomer.gesturetest

import android.os.Bundle
import android.os.SystemClock
import android.util.Log
import android.view.KeyEvent
import android.view.MotionEvent
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.requiredWidth
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.positionInWindow
import androidx.compose.ui.unit.dp
import dev.isomer.runtime.*

// Touches on a view inside or above a moved one (`.offset`), while the app
// moves it back to its place under the finger.
//
// @isomer//tools/android/apksim_gestures runs it, in CI too. On a phone: from
// examples, build //isomer/tests/android_gestures:gestures_apk, install it, open
// it, and look for "PASS" (or "FAIL" and why) in adb logcat -s IsomerGestures.
class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            val shown = remember { mutableStateOf<UNode?>(null) }
            // The width it is given, in points; null, the window's.
            val side = remember { mutableStateOf<Int?>(null) }
            val picture = remember { mutableStateOf<PictureCase?>(null) }
            val corner = remember { arrayOf(Offset.Zero) }
            val sent = remember { ArrayList<String>() }
            val events = remember { IsoEvents().apply { sink = { id, value -> sent += "$id=${if (value.toDoubleOrNull() != null) "number" else value.substringBefore(':')}" } } }
            val center = remember { arrayOf(Offset.Zero) }
            Box(Modifier.fillMaxSize().onGloballyPositioned {
                center[0] = it.positionInWindow() + Offset(it.size.width / 2f, it.size.height / 2f)
            }, contentAlignment = Alignment.Center) {
                val wide = side.value
                Box(if (wide == null) Modifier else Modifier.requiredWidth(wide.dp), contentAlignment = Alignment.Center) {
                    shown.value?.let { key(it) { IsoRoot(it, events) } }
                }
                picture.value?.let { key(it.view) { PicturePlace(it, events) { at -> corner[0] = at } } }
            }
            LaunchedEffect(Unit) {
                val density = resources.displayMetrics.density
                val wrong = ArrayList<String>()
                suspend fun case(name: String, root: UNode, wanted: List<String>, touches: suspend Finger.() -> Unit) {
                    shown.value = root
                    frames()
                    sent.clear()
                    Finger(center[0], density).touches()
                    frames()
                    val got = sent.filterIndexed { i, s -> i == 0 || sent[i - 1] != s }
                    say("$name: $got")
                    if (got != wanted) wrong += "$name sent $got, not $wanted"
                }

                // A drag in a moved view that is back in its place before the
                // finger lifts, by offset, scale or both.
                for ((name, x, scale) in listOf(Triple("offset", 30.0, 1.0), Triple("scale", 0.0, 1.5), Triple("both", 30.0, 1.5))) {
                    val mover = node(200.0, listOf(node(150.0) { drag = "drag" })) { moved(x, scale) }
                    case("drag, $name to rest", mover, listOf("drag=changed", "drag=ended")) {
                        down(); move(0f, 40f); move(0f, 60f)
                        mover.rest()
                        frames()
                        move(0f, 70f); up()
                    }
                }
                // It leaves and comes back twice under one finger.
                val twice = node(200.0, listOf(node(150.0) { drag = "drag" })) { moved(30.0) }
                case("drag, to rest twice", twice, listOf("drag=changed", "drag=ended")) {
                    down(); move(0f, 40f)
                    repeat(2) {
                        twice.rest(); frames(); move(0f, 50f)
                        twice.layer!!.set(NodeAttrs().apply { moved(30.0) }); frames(); move(0f, 60f)
                    }
                    twice.rest(); frames(); up()
                }
                // A drag the system takes is still a cancelled one.
                val taken = node(200.0, listOf(node(150.0) { drag = "drag" })) { moved(30.0) }
                case("drag, taken away", taken, listOf("drag=changed", "drag=cancelled")) {
                    down(); move(0f, 40f); taken.rest(); frames(); cancel()
                }
                // At rest a decoration lets a touch through to the button
                // behind it, also after a finger was on it as it came to rest.
                val above = node(200.0) { moved(30.0) }
                val pile = UNode(NodeAttrs().apply { kind = "stack"; axis = "z" }, listOf(node(150.0) { tap = "tap" }, above))
                case("tap behind, after the rest", pile, listOf("tap=")) {
                    down(); above.rest(); frames(); up(); frames()
                    down(); up()
                }
                // A slider says when an edit begins and ends, to an app that asks.
                fun slider(vararg asks: Pair<String, String>) = node(200.0) { kind = "slider"; edit = "slider"; num = 0.2; params = Params.of(*asks) }
                val edit = listOf("slider=begin", "slider=number", "slider=end")
                case("slider, dragged", slider("editing" to "1"), edit) { down(); move(30f, 0f); move(60f, 0f); up() }
                case("slider, tapped", slider("editing" to "1"), edit) { down(); up() }
                case("slider, taken away", slider("editing" to "1"), edit) { down(); move(30f, 0f); move(60f, 0f); cancel() }
                case("slider, an app that doesn't ask", slider(), listOf("slider=number")) { down(); move(30f, 0f); up() }
                // An alert waits for a button and a dialog goes at a tap beside
                // it. Android's Back closes either. Each is a window of its own.
                fun asking(vararg rest: Pair<String, String>) = UNode(NodeAttrs().apply { kind = "stack"; axis = "z" }, listOf(
                    node(200.0) {}, UNode(NodeAttrs().apply {
                        kind = "presentation"; style = "alert"; title = "Sure?"; dismiss = "dismiss"; params = Params.of(*rest)
                    }, listOf(node(40.0) { tap = "tap" }))))
                val own = window.decorView
                fun opened() = android.view.inspector.WindowInspector.getGlobalWindowViews().last().also {
                    if (it === own) wrong += "an alert opened no window"
                }
                suspend fun beside() {
                    val now = SystemClock.uptimeMillis()
                    for (action in listOf(MotionEvent.ACTION_DOWN, MotionEvent.ACTION_UP)) {
                        val event = MotionEvent.obtain(now, SystemClock.uptimeMillis(), action, -40f, -40f, 0)
                        event.source = android.view.InputDevice.SOURCE_TOUCHSCREEN
                        opened().dispatchTouchEvent(event)
                        event.recycle()
                        frames()
                    }
                }
                suspend fun back() {
                    for (action in listOf(KeyEvent.ACTION_DOWN, KeyEvent.ACTION_UP)) {
                        opened().dispatchKeyEvent(KeyEvent(action, KeyEvent.KEYCODE_BACK))
                        frames()
                    }
                }
                case("a tap beside a dialog", asking(), listOf("dismiss=")) { beside() }
                case("a tap beside an alert", asking("nodismiss" to "1"), emptyList()) { beside() }
                case("Back on a dialog", asking(), listOf("dismiss=")) { back() }
                case("Back on an alert", asking("nodismiss" to "1"), listOf("dismiss=")) { back() }
                // Not gestures, but this app is where CI runs the renderers'
                // Kotlin by itself: a split view whose window gets narrow and
                // wide, and the texts' colours (TextColors.kt).
                shown.value = splitView()
                for ((width, pane) in listOf(900 to "both", 400 to "the detail alone", 900 to "both again", 650 to "the detail again")) {
                    side.value = width
                    frames()
                    say("split, $width points wide, $pane: detail made ${made["detail"]} time(s), ${live["detail"]} there, ${live["sidebar"]} sidebar(s)")
                    if (made["detail"] != 1 || live["detail"] != 1) wrong += "split at $width: its detail was made ${made["detail"]} times, ${live["detail"]} there"
                    if (live["sidebar"] != (if (width < 700) 0 else 1)) wrong += "split at $width: ${live["sidebar"]} sidebar(s)"
                }
                side.value = null
                // How large a picture is in each kind of place, against SwiftUI.
                shown.value = null
                val pictures = pictureCases(this@MainActivity)
                repeat(100) { if (!picturesAreIn()) frames() }
                var misplaced = 0
                for (case in pictures) {
                    picture.value = case
                    frames()
                    val faults = if (case.clips) clipFaults(case, window.decorView, corner[0], density)
                        else listOfNotNull(pictureFault(case, window.decorView, corner[0], density))
                    wrong += faults
                    // A tap gesture is there to press also where the clip cuts.
                    if (case.taps) for ((x, y) in case.wanted.chunked(3)) {
                        sent.clear()
                        val middle = corner[0] + Offset(case.width.toFloat() / 2 + x.toFloat(), case.height.toFloat() / 2 + y.toFloat()) * density
                        val finger = Finger(middle, density)
                        finger.down()
                        // A press shows in the clip alone.
                        repeat(4) { frames() }
                        wrong += clipFaults(case, window.decorView, corner[0], density, pressed = true)
                        finger.up()
                        frames()
                        if (sent.count { it.endsWith(".tap=") } != 1) wrong += "${case.name}: a tap at $x, $y sent $sent"
                    }
                    if (faults.isNotEmpty()) misplaced += 1
                }
                picture.value = null
                say("pictures: ${pictures.size} compared, $misplaced wrong")
                if (pictures.size < 80) wrong += "only ${pictures.size} pictures"
                // What stands on a row's line of text.
                val rows = baselineCases(this@MainActivity)
                var astray = 0
                for (case in rows) {
                    picture.value = case.place
                    frames()
                    baselineFault(case, window.decorView, density)?.let { wrong += it; astray += 1 }
                }
                picture.value = null
                say("rows: ${rows.size} compared, $astray wrong")
                if (rows.size < 39) wrong += "only ${rows.size} rows"
                val textColors = textColorFaults()
                say("coloured text: ${textColors.ifEmpty { "as it should be" }}")
                wrong += textColors
                if (wrong.isEmpty()) say("PASS") else wrong.forEach { say("FAIL $it") }
                say("DONE")
            }
        }
    }

    /** One finger, at a distance in points from the window's middle. */
    private inner class Finger(val center: Offset, val density: Float) {
        private var start = 0L
        private var at = center
        fun down() { start = SystemClock.uptimeMillis(); at = center; send(MotionEvent.ACTION_DOWN) }
        suspend fun move(x: Float, y: Float) {
            at = center + Offset(x * density, y * density)
            send(MotionEvent.ACTION_MOVE)
            frames()
        }
        fun up() = send(MotionEvent.ACTION_UP)
        fun cancel() = send(MotionEvent.ACTION_CANCEL)
        private fun send(action: Int) {
            val event = MotionEvent.obtain(start, SystemClock.uptimeMillis(), action, at.x, at.y, 0)
            event.source = android.view.InputDevice.SOURCE_TOUCHSCREEN
            window.decorView.dispatchTouchEvent(event)
            event.recycle()
        }
    }
}

/** How often the split view's columns were made, and how many are there. */
private val made = HashMap<String, Int>()
private val live = HashMap<String, Int>()

/** A sidebar and a detail, narrow windows showing the detail. */
private fun splitView(): UNode {
    for (name in listOf("sidebar", "detail")) {
        made[name] = 0
        live[name] = 0
        AppHostViews.factories["counted:$name"] = { _, modifier, _ ->
            DisposableEffect(Unit) {
                made[name] = made.getValue(name) + 1
                live[name] = live.getValue(name) + 1
                onDispose { live[name] = live.getValue(name) - 1 }
            }
            Box(modifier)
        }
    }
    fun column(name: String) = UNode(NodeAttrs().apply { kind = "hostView"; view = "counted:$name" }, emptyList())
    return UNode(NodeAttrs().apply { kind = "hostView"; view = "navsplit"; params = Params.of("compact" to "detail", "compactTick" to "1") },
                 listOf(column("sidebar"), column("detail")))
}

private suspend fun frames() = repeat(4) { withFrameNanos { } }

private fun node(side: Double, children: List<UNode> = emptyList(), change: NodeAttrs.() -> Unit) =
    UNode(NodeAttrs().apply { width = side; height = side; change() }, children)

/** `.offset(x:)` and `.scaleEffect`, as the encoder sends them: a value at
 *  rest is left out, and "fx" names the modifiers all the same. */
private fun NodeAttrs.moved(x: Double, scale: Double = 1.0) {
    params = Params.of("fx" to "os")
    if (x != 0.0) wireOffsetX = x
    if (scale != 1.0) wireScale = scale
}

/** The patch that brings a moved view back to its place. */
private fun UNode.rest() = layer!!.set(NodeAttrs())

/** To the log, and to standard output, which apksim shows. */
private fun say(line: String) {
    Log.i("IsomerGestures", line)
    println("IsomerGestures: $line")
}
