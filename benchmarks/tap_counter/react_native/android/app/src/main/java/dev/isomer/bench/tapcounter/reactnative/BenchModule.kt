// The React Native apps' Bench native module on Android: the JavaScript
// side's calls to the bench host (benchmarks/README.md). Copied into each
// React Native project by //tools/bench (PACKAGE replaced), with
// BenchPackage registered in MainApplication.

package dev.isomer.bench.tapcounter.reactnative

import com.facebook.react.ReactPackage
import com.facebook.react.bridge.NativeModule
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.bridge.ReactContextBaseJavaModule
import com.facebook.react.bridge.ReactMethod
import com.facebook.react.uimanager.ViewManager
import dev.isomer.bench.BenchHost

class BenchModule(context: ReactApplicationContext) : ReactContextBaseJavaModule(context) {
    override fun getName() = "Bench"

    @ReactMethod fun contentReady() = BenchHost.contentReady()

    @ReactMethod fun begin(kind: String) = BenchHost.begin(kind)

    @ReactMethod fun changed(kind: String) = BenchHost.changed(kind)
}

class BenchPackage : ReactPackage {
    override fun createNativeModules(context: ReactApplicationContext): List<NativeModule> = listOf(BenchModule(context))

    override fun createViewManagers(context: ReactApplicationContext): List<ViewManager<*, *>> = emptyList()
}
