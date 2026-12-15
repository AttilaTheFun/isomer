// Isomer's benchmark apps on Android: BenchHost watches the activity, and the
// app's Swift reaches it through the generated BenchSignals interface
// (BenchSignals.swift). isomer_android_app's services_installer:
// "dev.isomer.bench.BenchSignalsInstaller.install(this)".

package dev.isomer.bench

import android.app.Activity
import dev.isomer.runtime.BenchSignals
import dev.isomer.runtime.SwiftUIBridge

object BenchSignalsInstaller {
    @JvmStatic
    fun install(activity: Activity) {
        BenchHost.install(activity)
        SwiftUIBridge.installBenchSignals(signals = object : BenchSignals {
            override fun contentReady() = BenchHost.contentReady()
            override fun begin(kind: String) = BenchHost.begin(kind)
            override fun changed(kind: String) = BenchHost.changed(kind)
        })
    }
}
