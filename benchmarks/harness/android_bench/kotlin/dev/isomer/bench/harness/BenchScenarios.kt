// The cross-framework benchmark's scenarios on an Android phone, the same for
// every framework's app (benchmarks/README.md), run on the phone by this
// instrumentation: cold starts with `am start -W` to the bench host's
// reportFullyDrawn; taps, opens, backs and searches injected through
// UiAutomator one at a time, each timed from its input to the first frame
// SurfaceFlinger presented for the app after the app's report (latency), with
// the process's CPU time over it (work) from the bench host's logcat line;
// and scrolling from the frames SurfaceFlinger presented for the app's layer.
//
// Arguments: -e package <the app's package> -e app tap_counter|contacts,
// and optionally -e runs <measured interactions of each kind, 30>,
// -e warmups <discarded first, 3>, -e startups <cold starts, 10>,
// -e scenarios <startup,tap,navigation,search,scroll: those of the app>,
// -e tag <a name for this run's file>, -e frames true (each interaction's
// SurfaceFlinger frames in the results, to check the latency's end by eye).
// Results: <this app's media folder>/<package>[.<tag>].json, milliseconds.

package dev.isomer.bench.harness

import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Point
import android.graphics.Rect
import android.os.SystemClock
import android.view.KeyEvent
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import androidx.test.uiautomator.Until
import java.io.File
import java.util.regex.Pattern
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class BenchScenarios {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val device = UiDevice.getInstance(instrumentation)
    private val arguments = InstrumentationRegistry.getArguments()
    private val pkg: String = arguments.getString("package") ?: error("pass -e package <the app's package>")
    private val app: String = arguments.getString("app") ?: "contacts"
    private val runs = arguments.getString("runs")?.toInt() ?: 30
    private val warmups = arguments.getString("warmups")?.toInt() ?: 3
    private val startupRuns = arguments.getString("startups")?.toInt() ?: 10
    private val tag = arguments.getString("tag")
    private val keepFrames = arguments.getString("frames") == "true"
    private val scenarios: Set<String> = arguments.getString("scenarios")?.split(",")?.toSet()
        ?: if (app == "tap_counter") setOf("startup", "tap") else setOf("startup", "navigation", "search", "scroll")

    private val results = JSONObject()
    /** The refresh period SurfaceFlinger reports, in ms. */
    private var refreshMs = 1000.0 / 60

    @Test
    fun run() {
        results.put("package", pkg)
        results.put("model", android.os.Build.MODEL)
        results.put("runs", runs)
        results.put("warmups", warmups)
        if ("startup" in scenarios) results.put("startup", JSONArray(startups(startupRuns)))
        if (app == "tap_counter") {
            if ("tap" in scenarios) taps()
        } else {
            if ("navigation" in scenarios) navigation()
            if ("search" in scenarios) searches(listOf("ma", "lee", "sar"))
            if ("scroll" in scenarios) {
                val (jank, frames) = scrolling(10)
                results.put("scrollJank", jank)
                results.put("scrollFrames", frames)
            }
        }
        results.put("refreshMs", refreshMs)
        File(folder(), if (tag == null) "$pkg.json" else "$pkg.$tag.json").writeText(results.toString())
    }

    // MARK: The scenarios

    private fun startups(runs: Int): List<Double> {
        val activity = launcher()
        shell("am start -W -n $activity")  // a first launch, unmeasured
        Thread.sleep(2000)
        val times = mutableListOf<Double>()
        repeat(runs) {
            shell("am force-stop $pkg")
            Thread.sleep(1000)
            shell("logcat -c")
            shell("am start -W -n $activity")
            val deadline = System.currentTimeMillis() + 15_000
            var drawn: Double? = null
            while (drawn == null && System.currentTimeMillis() < deadline) {
                drawn = shell("logcat -d -s ActivityTaskManager:I").lines().lastOrNull { "Fully drawn" in it && pkg in it }
                    ?.substringAfterLast("+")?.let(::parseDuration)
                if (drawn == null) Thread.sleep(200)
            }
            drawn?.let { times += it }
        }
        return times
    }

    private fun taps() {
        launch()
        val compare = pkg == "dev.isomer.bench.tapcounter.isomer" ||
            pkg == "dev.isomer.bench.tapcounter.metalrenderer"
        val center = if (compare) {
            val layers = appLayers()
            check(layers.isNotEmpty()) { "No active layer for $pkg" }
            val surface = layers.any { "SurfaceView" in it }
            check(surface == pkg.endsWith(".metalrenderer")) { "Unexpected renderer layers: $layers" }
            results.put("renderer", if (surface) "MetalRenderer" else "Jetpack Compose")
            results.put("layers", JSONArray(layers))
            results.put("os", android.os.Build.FINGERPRINT)
            results.put("fontScale", instrumentation.targetContext.resources.configuration.fontScale)
            results.put("density", shell("wm density").trim())
            results.put("locale", instrumentation.targetContext.resources.configuration.locales.toLanguageTags())
            counterCapture(0)
        } else findLabeled("Tap me").visibleCenter
        val tap = Recorder("tap")
        repeat(warmups + runs) { tap.measure { device.click(center.x, center.y) } }
        tap.save()
        if (compare) counterCapture(warmups + runs)
    }

    // The two layouts can place the button differently. The drawn button has
    // no Android accessibility node. Capture only outside the timing windows.
    private fun counterCapture(count: Int): Point {
        val screenshot = checkNotNull(instrumentation.uiAutomation.takeScreenshot())
        val image = try {
            checkNotNull(screenshot.copy(Bitmap.Config.ARGB_8888, true))
        } finally {
            screenshot.recycle()
        }
        try {
            // Remove the changing clock and notifications without shifting
            // any coordinates. Leave the app pixels and system settings alone.
            val resources = instrumentation.targetContext.resources
            val statusBar = resources.getIdentifier("status_bar_height", "dimen", "android")
            val mask = if (statusBar != 0) resources.getDimensionPixelSize(statusBar) else 0
            val rows = if (mask > 0) mask else (32 * resources.displayMetrics.density).toInt()
            check(rows in 1 until image.height) { "Unexpected status bar height: $rows" }
            val row = IntArray(image.width) { Color.BLACK }
            for (y in 0 until rows) image.setPixels(row, 0, image.width, 0, y, image.width, 1)
            results.put("maskedTopPx", rows)
            val stem = if (tag == null) pkg else "$pkg.$tag"
            File(folder(), "$stem.count-$count.png").outputStream().use {
                check(image.compress(Bitmap.CompressFormat.PNG, 100, it))
            }
            results.put("width", image.width).put("height", image.height)
            // The only indigo region in this fixture is the button (#5957D6).
            // Changing the theme or button tint requires updating this matcher.
            // Skip system bars, and allow small differences in color conversion.
            val box = Rect()
            for (y in maxOf(rows, image.height / 10) until image.height * 9 / 10 step 2) {
                image.getPixels(row, 0, image.width, 0, y, image.width, 1)
                for (x in row.indices step 2) {
                    val c = row[x]
                    if (Color.red(c) in 77..101 && Color.green(c) in 75..99 && Color.blue(c) in 202..226) {
                        box.union(x, y, x + 1, y + 1)
                    }
                }
            }
            check(box.width() >= 40 && box.height() >= 16 && box.width() > box.height()) {
                "Missing counter button in $pkg: $box"
            }
            if (count == 0) {
                results.put("button", box.flattenToString())
                results.put("tapPointPx", JSONArray(listOf(box.centerX(), box.centerY())))
            } else {
                results.put("finalButton", box.flattenToString())
            }
            return Point(box.centerX(), box.centerY())
        } finally {
            image.recycle()
        }
    }

    private fun navigation() {
        launch()
        // The first row's name, the topmost label below the search field (no
        // suggestions while it is empty): a tap on the label itself, so a
        // framework whose row takes taps only on its content is measured too.
        val field = find(By.clazz("android.widget.EditText")).visibleBounds
        val labels = device.findObjects(By.text(Pattern.compile("(?s).+"))) + device.findObjects(By.desc(Pattern.compile("(?s).+")))
        val name = labels.map { it.visibleBounds }.filter { it.top >= field.bottom }.minByOrNull { it.top }
            ?: error("no row below the search field")
        val x = name.centerX()
        val y = name.centerY()
        val open = Recorder("open")
        val back = Recorder("back")
        repeat(warmups + runs) {
            open.measure { device.click(x, y) }
            back.measure { device.pressKeyCode(KeyEvent.KEYCODE_BACK) }
        }
        open.save()
        back.save()
    }

    /** Each key of the queries typed, then each deleted, a search each,
     *  over the queries again until there are enough. */
    private fun searches(queries: List<String>) {
        launch()
        find(By.clazz("android.widget.EditText")).click()
        Thread.sleep(1500)
        val keys = queries.flatMap { query ->
            query.uppercase().map { KeyEvent.keyCodeFromString("KEYCODE_$it") } + List(query.length) { KeyEvent.KEYCODE_DEL }
        }
        val search = Recorder("search")
        for (index in 0 until warmups + runs) {
            search.measure { device.pressKeyCode(keys[index % keys.size]) }
        }
        search.save()
    }

    /** The list flung [count] times: the share of the frames SurfaceFlinger
     *  presented for the app that took longer than 1.5 refreshes. */
    private fun scrolling(count: Int): Pair<Double, Int> {
        launch()
        val layers = appLayers().ifEmpty { error("no SurfaceFlinger layer for $pkg") }
        val width = device.displayWidth
        val height = device.displayHeight
        val intervals = mutableListOf<Double>()
        repeat(count) { index ->
            clearFrames(layers)
            val (from, to) = if (index % 2 == 0) height * 4 / 5 to height / 5 else height / 5 to height * 4 / 5
            device.swipe(width / 2, from, width / 2, to, 8)
            Thread.sleep(2000)
            // The layer that presented the frames (the window's BLAST layer,
            // or Flutter's SurfaceView).
            val presents = frames(layers).values.maxByOrNull { it.size }.orEmpty().map { it.present / 1e6 }
            intervals += presents.zipWithNext { a, b -> b - a }.filter { it in 0.0..500.0 }
        }
        val janky = intervals.count { it > refreshMs * 1.5 }
        return (if (intervals.isEmpty()) 0.0 else janky.toDouble() / intervals.size) to intervals.size
    }

    // MARK: One interaction at a time

    /** The bench host's line for one interaction (BenchHost.kt). */
    private class HostLine(val values: Map<String, Long>) {
        operator fun get(key: String): Long = values[key] ?: 0L
    }

    /** One frame SurfaceFlinger presented: when it was queued (its desired
     *  present time, which is the queue time where the app sets none, as
     *  every app here: it comes before the frame's GPU work is done),
     *  presented, and ready (its GPU work done), in ns. */
    private class Frame(val desired: Long, val present: Long, val ready: Long)

    /**
     * Measures interactions of one kind, one at a time: SurfaceFlinger's
     * frames cleared, the input, then a wait for the bench host's line (its
     * work and quiet windows end 2 s after the report, during which nothing
     * else is done to the app), then the frames read back. The first
     * [warmups] are discarded.
     */
    private inner class Recorder(val kind: String) {
        val latency = mutableListOf<Double>()
        val work = mutableListOf<Double>()
        val idle = mutableListOf<Double>()
        val lastFrame = mutableListOf<Double>()
        val frameLog = JSONArray()
        var missed = 0
        var done = 0
        // Only the SurfaceView carries the drawn counter. Window updates
        // such as system chrome must not count as a renderer presentation.
        private fun contentLayers() = appLayers().filter {
            pkg != "dev.isomer.bench.tapcounter.metalrenderer" || "SurfaceView" in it
        }
        var layers = contentLayers()

        fun measure(input: () -> Unit) {
            if (layers.isEmpty()) layers = contentLayers()
            clearFrames(layers)
            Thread.sleep(300)
            val before = System.nanoTime()
            input()
            Thread.sleep(2100)
            val line = awaitLine(kind, before)
            val presented = frames(layers)
            val counted = done++ >= warmups
            if (line == null) {
                if (counted) missed++
            } else if (counted) {
                // The latency: the input to when the first frame the app
                // queued after the report was presented. (Not the first
                // presented after it: a press animation's frame queued just
                // before the report is often presented just after it.)
                val report = line["report"]
                val all = presented.values.flatten()
                val first = all.filter { it.desired > report }.minByOrNull { it.desired }
                if (first != null) latency += (first.present - line["input"]) / 1e6 else missed++
                // How long after the report the app still presented frames
                // (whether the work's window reached quiescence).
                all.maxOfOrNull { it.present }?.let { lastFrame += (it - report) / 1e6 }
                val window = (line["end"] - line["start"]).toDouble()
                val idleWindow = line["idleWindow"].toDouble()
                val idleRate = if (idleWindow > 0) line["idle"] / idleWindow else 0.0
                work += (line["cpu"] - idleRate * window) / 1e6
                idle += idleRate * 1000  // ms of CPU a second
                if (keepFrames) {
                    frameLog.put(JSONObject().apply {
                        put("input", line["input"])
                        put("report", line["report"])
                        put("frames", JSONObject().apply {
                            for ((layer, list) in presented) {
                                put(layer, JSONArray(list.map { JSONArray(listOf(it.desired, it.present, it.ready)) }))
                            }
                        })
                    })
                }
            }
            Thread.sleep(200)
        }

        fun save() {
            results.put("${kind}LatencyMs", JSONArray(latency))
            results.put("${kind}WorkMs", JSONArray(work))
            results.put("${kind}IdleMsPerS", JSONArray(idle))
            results.put("${kind}LastFrameMs", JSONArray(lastFrame))
            results.put("${kind}Missed", missed)
            if (keepFrames) results.put("${kind}Frames", frameLog)
        }
    }

    /** The bench host's line of [kind] reported after [after] (ns), waited
     *  for up to 8 s. */
    private fun awaitLine(kind: String, after: Long): HostLine? {
        val deadline = SystemClock.uptimeMillis() + 8_000
        while (SystemClock.uptimeMillis() < deadline) {
            hostLines(kind).firstOrNull { it["report"] > after }?.let { return it }
            Thread.sleep(250)
        }
        return hostLines(kind).firstOrNull { it["report"] > after }
    }

    /** The bench host's lines of [kind] in logcat: "<kind> key=value …". */
    private fun hostLines(kind: String): List<HostLine> =
        shell("logcat -d -s Bench:I").lines().mapNotNull { line ->
            // "12-15 06:10:00.123  1234  1234 I Bench   : tap input=… report=…"
            val message = line.substringAfter(" Bench", "").substringAfter(": ", "").trim()
            val parts = message.split(" ")
            if (parts.firstOrNull() != kind || parts.size < 2) return@mapNotNull null
            HostLine(parts.drop(1).mapNotNull { part ->
                val key = part.substringBefore("=", "")
                part.substringAfter("=").toLongOrNull()?.let { key to it }
            }.toMap())
        }

    // MARK: SurfaceFlinger

    private fun clearFrames(layers: List<String>) {
        if (layers.isNotEmpty()) script(layers.joinToString("\n") { "dumpsys SurfaceFlinger --latency-clear '$it'" })
    }

    /** Each layer's frames since the last clear (`--latency`: the refresh
     *  period, then a line a frame: desired present, actual present, frame
     *  ready). A frame still pending has INT64_MAX. */
    private fun frames(layers: List<String>): Map<String, List<Frame>> =
        layers.associateWith { layer ->
            val lines = script("dumpsys SurfaceFlinger --latency '$layer'").lines()
            lines.firstOrNull()?.trim()?.toDoubleOrNull()?.takeIf { it > 0 }?.let { refreshMs = it / 1e6 }
            lines.drop(1).mapNotNull { line ->
                val columns = line.trim().split(Regex("\\s+")).mapNotNull { it.toLongOrNull() }
                if (columns.size != 3 || columns[1] <= 0 || columns[1] == Long.MAX_VALUE) null
                else Frame(columns[0], columns[1], columns[2])
            }
        }

    /** The app's layers that can hold buffers (not its input sink, its
     *  activity record or a SurfaceView's background): the window's BLAST
     *  layer, and Flutter's SurfaceView where it has one. */
    private fun appLayers(): List<String> =
        shell("dumpsys SurfaceFlinger --list").lines().map { it.trim() }.filter {
            pkg in it && "InputSink" !in it && !it.startsWith("ActivityRecord") && "Background" !in it && "'" !in it
        }

    // MARK: The phone

    private fun shell(command: String): String = device.executeShellCommand(command)

    /** A command line run by the shell as written: executeShellCommand
     *  splits on spaces and passes quotes through, and a layer's name has
     *  spaces, so the line goes into a file the shell can read. */
    private fun script(line: String): String {
        val file = File(folder(), "command.sh")
        file.writeText(line + "\n")
        return shell("sh ${file.absolutePath}")
    }

    /** This app's media folder, which the shell reads (and adb pulls from). */
    private fun folder(): File =
        instrumentation.targetContext.externalMediaDirs.first().also { it.mkdirs() }

    private fun launcher(): String =
        shell("cmd package resolve-activity --brief -c android.intent.category.LAUNCHER $pkg")
            .lines().last { "/" in it }.trim()

    private fun launch() {
        shell("am force-stop $pkg")
        shell("logcat -c")
        shell("am start -W -n ${launcher()}")
        awaitReady()
        Thread.sleep(1500)
    }

    private fun awaitReady() {
        val deadline = SystemClock.uptimeMillis() + 15_000
        while (SystemClock.uptimeMillis() < deadline) {
            if (shell("logcat -d -s Bench:I").lines().any { it.trimEnd().endsWith(": ready") }) return
            Thread.sleep(200)
        }
    }

    private fun find(selector: androidx.test.uiautomator.BySelector): UiObject2 =
        device.wait(Until.findObject(selector), 10_000) ?: error("not on screen: $selector")

    /** An element by what it says: its text, or its content description
     *  (Flutter's semantics give a label as the description). */
    private fun findLabeled(label: String): UiObject2 {
        val deadline = System.currentTimeMillis() + 10_000
        while (System.currentTimeMillis() < deadline) {
            device.findObject(By.text(label))?.let { return it }
            device.findObject(By.desc(label))?.let { return it }
            Thread.sleep(200)
        }
        error("not on screen: $label")
    }

    /** "1s234ms", "456ms" (ActivityTaskManager's) in milliseconds. */
    private fun parseDuration(text: String): Double? {
        val match = Regex("^(?:(\\d+)s)?(\\d+)ms").find(text.trim()) ?: return null
        return (match.groupValues[1].toDoubleOrNull() ?: 0.0) * 1000 + match.groupValues[2].toDouble()
    }
}
