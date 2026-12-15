// The cross-framework benchmark's scenarios on an Android phone, the same for
// every framework's app (benchmarks/README.md), run on the phone by this
// instrumentation: cold starts with `am start -W` to the bench host's
// reportFullyDrawn, the scenarios' inputs injected through UiAutomator, their
// latencies from the bench host's logcat lines, and scrolling from the
// frames SurfaceFlinger presented for the app's layer.
//
// Arguments: -e package <the app's package> -e app tap_counter|contacts.
// Results: <this app's media folder>/<package>.json, milliseconds.

package dev.isomer.bench.harness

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

    @Test
    fun run() {
        val results = JSONObject()
        results.put("package", pkg)
        results.put("model", android.os.Build.MODEL)
        results.put("startup", JSONArray(startups(10)))
        if (app == "tap_counter") {
            results.put("tap", JSONArray(taps(20)))
        } else {
            val (open, back) = navigation(10)
            results.put("open", JSONArray(open))
            results.put("back", JSONArray(back))
            results.put("search", JSONArray(searches(listOf("ma", "lee", "sar"))))
            val (jank, frames) = scrolling(10)
            results.put("scrollJank", jank)
            results.put("scrollFrames", frames)
        }
        File(folder(), "$pkg.json").writeText(results.toString(2))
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

    private fun taps(count: Int): List<Double> {
        launch()
        val button = findLabeled("Tap me")
        val x = button.visibleCenter.x
        val y = button.visibleCenter.y
        shell("logcat -c")
        repeat(count) {
            device.click(x, y)
            Thread.sleep(500)
        }
        return waitFor("tap", count)
    }

    private fun navigation(count: Int): Pair<List<Double>, List<Double>> {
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
        shell("logcat -c")
        repeat(count) {
            device.click(x, y)
            Thread.sleep(1200)
            device.pressBack()
            Thread.sleep(1200)
        }
        return waitFor("open", count) to waitFor("back", count)
    }

    private fun searches(queries: List<String>): List<Double> {
        launch()
        find(By.clazz("android.widget.EditText")).click()
        Thread.sleep(1000)
        shell("logcat -c")
        var keys = 0
        for (query in queries) {
            for (character in query.uppercase()) {
                device.pressKeyCode(KeyEvent.keyCodeFromString("KEYCODE_$character"))
                keys++
                Thread.sleep(600)
            }
            repeat(query.length) {
                device.pressKeyCode(KeyEvent.KEYCODE_DEL)
                keys++
                Thread.sleep(600)
            }
        }
        // Each key and each delete is a search.
        return waitFor("search", keys, timeoutMs = 15_000)
    }

    /** The list flung [count] times: the share of the frames SurfaceFlinger
     *  presented for the app that took longer than 1.5 refreshes. Which of
     *  the app's layers holds its buffers depends on the Android version and
     *  the framework (the window's BLAST layer, Flutter's SurfaceView), so
     *  every candidate is read and the one that presented frames is kept. */
    private fun scrolling(count: Int): Pair<Double, Int> {
        launch()
        val layers = appLayers().ifEmpty { error("no SurfaceFlinger layer for $pkg") }
        val width = device.displayWidth
        val height = device.displayHeight
        val intervals = mutableListOf<Double>()
        var refresh = 1000.0 / 60
        repeat(count) { index ->
            script(layers.joinToString("\n") { "dumpsys SurfaceFlinger --latency-clear '$it'" })
            val (from, to) = if (index % 2 == 0) height * 4 / 5 to height / 5 else height / 5 to height * 4 / 5
            device.swipe(width / 2, from, width / 2, to, 8)
            Thread.sleep(2000)
            val presents = layers.map { layer ->
                val lines = script("dumpsys SurfaceFlinger --latency '$layer'").lines()
                lines.firstOrNull()?.trim()?.toDoubleOrNull()?.takeIf { it > 0 }?.let { refresh = it / 1_000_000 }
                lines.drop(1).mapNotNull { line ->
                    val columns = line.trim().split(Regex("\\s+"))
                    columns.getOrNull(1)?.toDoubleOrNull()?.takeIf { columns.size == 3 && it > 0 && it < 9e18 }?.div(1_000_000)
                }
            }.maxByOrNull { it.size }.orEmpty()
            intervals += presents.zipWithNext { a, b -> b - a }.filter { it in 0.0..500.0 }
        }
        val janky = intervals.count { it > refresh * 1.5 }
        return (if (intervals.isEmpty()) 0.0 else janky.toDouble() / intervals.size) to intervals.size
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
        waitFor("ready", 1)
        Thread.sleep(1000)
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

    /** The bench host's lines of [kind] since the last clear, in ms. */
    private fun benchValues(kind: String): List<Double> =
        shell("logcat -d -s Bench:I").lines().mapNotNull { line ->
            // "12-15 06:10:00.123  1234  1234 I Bench   : tap 12345"
            val message = line.substringAfter(" Bench", "").substringAfter(": ", "")
            val parts = message.trim().split(" ")
            if (parts.size >= 2 && parts[parts.size - 2] == kind) parts.last().toDoubleOrNull()?.div(1000) else null
        }

    private fun waitFor(kind: String, count: Int, timeoutMs: Long = 10_000): List<Double> {
        val deadline = System.currentTimeMillis() + timeoutMs
        var found = benchValues(kind)
        while (found.size < count && System.currentTimeMillis() < deadline) {
            Thread.sleep(200)
            found = benchValues(kind)
        }
        return found
    }

    /** The app's layers that can hold buffers (not its input sink, its
     *  activity record or a SurfaceView's background). */
    private fun appLayers(): List<String> =
        shell("dumpsys SurfaceFlinger --list").lines().map { it.trim() }.filter {
            pkg in it && "InputSink" !in it && !it.startsWith("ActivityRecord") && "Background" !in it && "'" !in it
        }

    /** "1s234ms", "456ms" (ActivityTaskManager's) in milliseconds. */
    private fun parseDuration(text: String): Double? {
        val match = Regex("^(?:(\\d+)s)?(\\d+)ms").find(text.trim()) ?: return null
        return (match.groupValues[1].toDoubleOrNull() ?: 0.0) * 1000 + match.groupValues[2].toDouble()
    }
}
