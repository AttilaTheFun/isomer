// The Flutter apps' Android activity: the bench host watches its input, and
// the Dart side reaches it over the "bench" channel (benchmarks/README.md).
// Copied into each Flutter project by //tools/bench (PACKAGE replaced).

package dev.isomer.bench.tapcounter

import android.os.Bundle
import dev.isomer.bench.BenchHost
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        BenchHost.install(this)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "bench").setMethodCallHandler { call, result ->
            when (call.method) {
                "contentReady" -> BenchHost.contentReady()
                "begin" -> BenchHost.begin(call.arguments as String)
                "changed" -> BenchHost.changed(call.arguments as String)
            }
            result.success(null)
        }
    }
}
