package com.example.greeter

import android.app.Activity
import android.os.Bundle
import android.widget.ScrollView
import android.widget.TextView
import kotlin.coroutines.Continuation
import kotlin.coroutines.EmptyCoroutineContext
import kotlin.coroutines.startCoroutine

/** Exercises the generated swift_ffi bindings and shows the results. */
class MainActivity : Activity() {
  override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)

    val lines = mutableListOf<String>()

    // A String copied across the boundary in both directions.
    lines += GreeterBridge.greeting("Android")

    // Scalars over the flat C ABI.
    lines += "add(19, 23) = ${GreeterBridge.add(19, 23)}"
    lines += "isEven(42) = ${GreeterBridge.isEven(42)}"

    // An interface crossing as an owned handle: `use` gives the confined
    // (deterministic) disposal mode; leaked wrappers are backstopped by the
    // finalizer.
    GreeterBridge.makeCounter("taps").use { counter ->
      counter.increment()
      counter.increment()
      counter.increment()
      lines += counter.label()
    }

    // Interface parameters going Kotlin -> Swift: a Swift-owned wrapper
    // passes its handle; a plain Kotlin implementation of Counter crosses as
    // a foreign object Swift calls back into.
    GreeterBridge.makeCounter("swift-side").use { counter ->
      counter.increment()
      lines += GreeterBridge.describe(counter)
    }
    val kotlinCounter = object : Counter {
      override fun increment() = 7L
      override fun label() = "a Kotlin counter"
    }
    lines += GreeterBridge.describe(kotlinCounter)

    // The reverse direction: a Kotlin object implements the Swift protocol
    // GreetingObserver and is passed *into* Swift, which calls back out
    // through the foreign proxy — with parameters crossing both ways,
    // including an interface parameter going Swift -> Kotlin (sessionEnded
    // receives an owned SwiftCounter).
    val observer = object : GreetingObserver {
      override fun greetingDelivered(greeting: String, index: Long) {
        lines += "observer #$index: $greeting"
      }

      override fun shouldContinue(after: Long) = after < 3

      override fun sessionEnded(tally: SwiftCounter) {
        tally.use {
          it.increment()
          lines += "session ended: ${it.label()}"
        }
      }
    }
    val delivered = GreeterBridge.deliverGreetings(observer, "Kotlin", 10)
    lines += "delivered $delivered greetings"

    // Structs are copied field-wise as data classes; bytes as ByteArray.
    val metrics = GreeterBridge.measure("hi", 10.0)
    lines += "measure(\"hi\") = ${metrics.label} ${metrics.width}x${metrics.height}"
    lines += "area(3x4) = ${GreeterBridge.area(TextMetrics(3.0, 4.0, "x"))}"
    lines += GreeterBridge.describeMetrics(object : MetricsProvider {
      override fun metrics(scale: Double) = TextMetrics(scale * 3, 4.0, "from Kotlin")
    })
    lines += "checksum(1,2,3) = ${GreeterBridge.checksum(byteArrayOf(1, 2, 3))}"

    // Foundation's Data crosses as ByteArray, both ways.
    val big = ByteArray(1 shl 20) { (it * 13 + 1).toByte() }
    lines += "reversedData(1 MB) ok: ${GreeterBridge.reversedData(big).contentEquals(big.reversedArray())}"
    lines += "makeData(0).size = ${GreeterBridge.makeData(0L).size}"
    lines += "packetSize = ${GreeterBridge.packetSize(Packet(big, "p"))}"
    lines += "makeDataReverser: ${GreeterBridge.makeDataReverser()(byteArrayOf(1, 2)).toList()}"
    lines += "roundTripData: " + GreeterBridge.roundTripData(object : DataSink {
      override fun store(arg0: ByteArray) = arg0.reversedArray()
    }, 1L shl 20)

    // Returned Swift closures are Kotlin functions (each call runs the Swift
    // closure); Kotlin's own `lazy` gives a deferred, cached value.
    val expensive = GreeterBridge.expensiveGreeting("Kotlin")
    val cached by lazy { expensive() }
    lines += cached
    val accumulate = GreeterBridge.makeAccumulator(10L)
    accumulate(5L)
    lines += "accumulate: ${accumulate(5L)}"
    val halve = GreeterBridge.makeHalver()
    lines += runCatching { halve(7L) }.fold({ "halve(7) = $it" }, { "halve(7) failed: ${it.message}" })
    lines += GreeterBridge.makeMeasurer(10.0)("hi").label
    lines += GreeterBridge.makeToner()("Kotlin", GreetingTone.formal)

    // A closure as an interface method's parameter, both ways.
    GreeterBridge.makeTicker().use { ticker -> lines += ticker.tick(3L) { "kt$it" } }
    lines += GreeterBridge.driveTicker(object : Ticker {
      override fun tick(times: Long, arg1: (Long) -> String) = (1..times).joinToString(" ") { arg1(it) }
    }, 2L)

    // Swift `throws` and `Result` returns both bridge as kotlin.Result.
    lines += GreeterBridge.requireEven(42).fold(
      { "requireEven(42) = $it" },
      { "requireEven(42) failed: ${it.message}" })
    lines += GreeterBridge.parseNumber("nope").fold(
      { "parseNumber(\"nope\") = $it" },
      { "parseNumber(\"nope\") failed: ${it.message}" })

    val view = TextView(this)
    view.textSize = 20f
    view.setPadding(48, 96, 48, 48)
    view.text = lines.joinToString("\n\n")
    val scroller = ScrollView(this)
    scroller.addView(view)
    setContentView(scroller)

    // Async Swift functions bridge as suspend functions; the stdlib
    // startCoroutine keeps the example free of kotlinx-coroutines (a real app
    // would use lifecycleScope.launch). The completion resumes on Swift's
    // executor thread, so hop back to the main thread to touch the view.
    // A Kotlin NameSource: lists of every element type in and out, an
    // exception from a throwing method and from a suspend one, which Swift
    // hears as Errors.
    val names = object : NameSource {
      override fun names(parts: List<String>) = parts.joinToString("+")
      override fun pick(index: Long) = listOf("zero", "one")[index.toInt()]
      override suspend fun lookUp(key: String): String =
        if (key == "k") "value" else throw NoSuchElementException("no entry for $key")
      override fun total(values: List<Long>) = values.sum()
      override fun halves(values: List<Double>) = values.map { it / 2 }
      override fun flipped(values: List<Boolean>) = values.map { !it }
      override fun doubled(values: List<Int>) = values.map { it * 2 }
      override fun split(text: String) = text.split(",")
    }
    val fetchLines = suspend {
      listOf(
        GreeterBridge.describeNames(names),
        "motd: ${GreeterBridge.fetchMotd()}",
        GreeterBridge.fetchNumber(41).fold(
          { "fetchNumber(41) = $it" },
          { "fetchNumber(41) failed: ${it.message}" }),
        GreeterBridge.fetchNumber(1000).fold(
          { "fetchNumber(1000) = $it" },
          { "fetchNumber(1000) failed: ${it.message}" }),
      )
    }
    fetchLines.startCoroutine(
      Continuation(EmptyCoroutineContext) { result ->
        view.post {
          lines += result.getOrThrow()
          view.text = lines.joinToString("\n\n")
        }
      })
  }
}
