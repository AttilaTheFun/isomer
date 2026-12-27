package dev.isomer.geometrytest

import android.os.Bundle
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.width
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import dev.isomer.runtime.*
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.receiveAsFlow
import kotlinx.coroutines.withTimeout

// From examples, build //isomer/tests/android_guest_geometry:geometry_apk,
// install it, then adb shell am start -n dev.isomer.geometrytest/.MainActivity
// and look for "PASS" in adb logcat -s GuestGeometry.
class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            val tree = remember { IsoTreeState() }
            val updates = remember { Channel<WasmServiceBundle>() }
            val engines = remember { Channel<Probe>(Channel.UNLIMITED) }
            val bundles = remember {
                object : WasmBundleProvider {
                    override suspend fun initialBundle() = WasmServiceBundle("early", byteArrayOf())
                    override fun bundleUpdates() = updates.receiveAsFlow()
                }
            }
            var width by remember { mutableStateOf(200) }
            var visible by remember { mutableStateOf(true) }
            CompositionLocalProvider(LocalDensity provides Density(2.75f)) {
                if (visible) WasmView(bundles, Modifier.width(width.dp), tree,
                    engineFactory = { _, _, _, _ -> Probe(tree).also { engines.trySend(it) } })
            }
            LaunchedEffect(Unit) {
                withTimeout(15000) {
                    val early = engines.receive()
                    early.publish()
                    width = 180
                    frames()
                    tree.events.send("tap", "before startup")
                    early.resume.complete(Unit)
                    frames()
                    updates.send(WasmServiceBundle("late", byteArrayOf()))
                    val late = engines.receive()
                    late.resume.complete(Unit)
                    late.ready.await()
                    late.publish()
                    frames()
                    updates.send(WasmServiceBundle("cancel", byteArrayOf()))
                    val cancelled = engines.receive()
                    cancelled.publish()
                    frames()
                    visible = false
                    frames()
                    cancelled.resume.complete(Unit)
                    frames()

                    for ((name, engine) in listOf("early" to early, "late" to late, "cancel" to cancelled)) {
                        Log.i("GuestGeometry", "$name ${engine.received}, destroyed=${engine.destroyed}")
                        check(engine.destroyed)
                    }
                    check(early.resizedWidth == 180.0)
                    check(cancelled.received.isEmpty() && !cancelled.ready.isCompleted)
                    // 101 x 73 dp laid out at 2.75x measures 278 x 201 pixels.
                    val expected = "nested.geo=${278 / 2.75}x${201 / 2.75}"
                    check(early.received == listOf(expected) && late.received == listOf(expected))
                    Log.i("GuestGeometry", "PASS")
                }
            }
        }
    }
}

private suspend fun frames() = repeat(4) { withFrameNanos { } }

// Control which comes first, the tree or the return from startOffMain.
// Both launches use the same reader ID and identical measured dimensions.
private class Probe(val tree: IsoTreeState) : WasmEngine {
    val resume = CompletableDeferred<Unit>()
    val ready = CompletableDeferred<Unit>()
    val received = mutableListOf<String>()
    var destroyed = false
    var resizedWidth = 0.0

    fun publish() {
        val reader = NodeAttrs().apply {
            width = 101.0
            height = 73.0
            params = Params.of("geo" to "nested.geo")
        }
        tree.tree.value = UNode(NodeAttrs(), listOf(UNode(reader, emptyList())))
    }

    override fun start(width: Double, height: Double) = error("Expected off-main startup")
    override suspend fun startOffMain(width: Double, height: Double) = resume.await()
    override fun render() { ready.complete(Unit) }
    override fun resize(width: Double, height: Double) {
        resizedWidth = width
        ready.complete(Unit)
    }
    override fun event(id: String, value: String) {
        check(ready.isCompleted && !destroyed)
        received.add("$id=${value.substringBefore('@')}")
    }
    override fun destroy() { destroyed = true }
}
