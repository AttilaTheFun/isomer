// The tap counter's Android activity: the bench host watches its input, and
// the shared app shows.

package dev.isomer.bench.tapcounter.kotlinmultiplatform

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import dev.isomer.bench.Bench
import dev.isomer.bench.BenchHost
import dev.isomer.bench.TapCounterApp

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        BenchHost.install(this)
        setContent { TapCounterApp(AndroidBench) }
    }
}

/** The shared app's calls, to the bench host. */
object AndroidBench : Bench {
    override fun contentReady() = BenchHost.contentReady()
    override fun begin(kind: String) = BenchHost.begin(kind)
    override fun changed(kind: String) = BenchHost.changed(kind)
}
