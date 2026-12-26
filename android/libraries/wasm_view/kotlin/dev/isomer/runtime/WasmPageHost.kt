package dev.isomer.runtime

// Wasm pages over one shared runtime (docs/side_modules.md, "Pages over one
// runtime"): an app whose screens are native and wasm pages interleaved runs
// every wasm page over one runtime module, launched once. A `WasmPageHost`
// owns that runtime (Swift's `WasmPageHost`, through the engine's
// WasmPagesEngine.swift); `WasmPage` shows one page on it. Each page is a
// side module of its own, started as a feature with a root of its own:
// opening it loads its module off the main thread the first time, and
// closing it (the composable leaving) lets its root go and keeps the module,
// for the page shown again. It's Apple's `WasmPageView` on Android.
//
//   val pages = remember { WasmPageHost(context, WasmModuleSource.Asset("runtime.wasm"), ffiPrefix = "app") }
//   NavHost(…) {
//       composable("settings") { SettingsScreen() }                                   // native
//       composable("orders") { WasmPage(pages, WasmModuleSource.Asset("orders.wasm")) } // wasm
//   }
//
// Drive it from the main thread.

import android.content.Context
import android.os.Handler
import android.os.Looper
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver

/**
 * The runtime module [runtimeModule] that an app's wasm pages run over,
 * launched on WasmKit the first time a page opens, and kept while any page
 * is open. Foundation's networking (URLSession's HTTP and streams,
 * WebSockets: [WasmNetworkHosts]) joins [dependencies] when there's an
 * [ffiPrefix], as in [WasmView]; an app's own entry under one of its keys
 * stands instead. Past [moduleBudget] distinct page modules, the runtime is
 * launched anew the next time no page is open, which lets every module go
 * (a side module can't be unloaded).
 */
class WasmPageHost(
    context: Context,
    private val runtimeModule: WasmModuleSource,
    ffiPrefix: String? = null,
    dependencies: List<WasmDependency> = emptyList(),
    /** The guest's home (/home/app); empty gives it none. */
    homeDirectory: String = "",
    bundleIdentifier: String = "",
    moduleBudget: Int = 32,
) {
    private val context = context.applicationContext
    private val main = Handler(Looper.getMainLooper())
    /** Each open page's frames, by its request number. */
    private val pages = HashMap<Int, (ByteArray) -> Unit>()
    /** Frames that came for a request before its page took them. */
    private val early = HashMap<Int, MutableList<ByteArray>>()
    private var nextRequest = 1
    private val injected = if (ffiPrefix == null) dependencies
        else dependencies + WasmNetworkHosts.dependencies(main).filter { host -> dependencies.none { it.key == host.key } }

    private var handle: Long = WasmEngineBridge.wasmPagesCreate(object : WasmPagesHost {
        override fun frame(request: Int, tree: ByteArray) {
            val to = pages[request]
            if (to != null) to(tree) else early.getOrPut(request) { mutableListOf() }.add(tree)
        }
        override fun log(message: String) { android.util.Log.i("Isomer", message) }
        override fun hostValue(key: String): String = HostServices.guestValue(key)
        override fun dispatchDependency(index: Int, args: ByteArray): ByteArray =
            injected.getOrNull(index)?.dispatch?.invoke(answers, args) ?: ByteArray(0)
    })

    /** What a dependency answers through later (an async call's result,
     *  [WasmEngine.ffiCall]): the pages' runtime. Nothing else of
     *  [WasmEngine] applies to a page host. */
    private val answers: WasmEngine = object : WasmEngine {
        override fun start(width: Double, height: Double) {}
        override fun render() {}
        override fun resize(width: Double, height: Double) {}
        override fun event(id: String, value: String) {}
        override fun destroy() {}
        override fun ffiCall(suffix: String, scalars: IntArray, payload: ByteArray?) {
            if (handle == 0L) return
            val packed = java.nio.ByteBuffer.allocate(scalars.size * 4).order(java.nio.ByteOrder.LITTLE_ENDIAN)
            scalars.forEach { packed.putInt(it) }
            WasmEngineBridge.wasmPagesCall(handle, suffix, packed.array(), payload ?: ByteArray(0))
        }
    }

    /** Why the runtime module couldn't be set, or null. */
    private val setupFailure: String?

    init {
        if (HostServices.appContext == null) HostServices.appContext = this.context
        MainQueue.watch()
        injected.forEachIndexed { index, dependency ->
            WasmEngineBridge.wasmPagesAddDependency(
                handle, index, dependency.key, dependency.registryKey, dependency.registerSymbol, dependency.factory,
            )
        }
        prepareModule(runtimeModule, this.context)
        // Read now, in the engine's Swift: the JVM never holds it.
        setupFailure = resolveModule(runtimeModule, this.context).use { module ->
            WasmEngineBridge.wasmPagesSetRuntimeModule(
                handle, module.bytes, module.path, module.offset, module.length, ffiPrefix ?: "",
                homeDirectory, bundleIdentifier, moduleBudget,
            )
        }.ifEmpty { null }
        setupFailure?.let { android.util.Log.e("Isomer", "[wasm-pages] $it") }
    }

    /** One open page, or one opening. */
    internal inner class Page(val request: Int) {
        /** Compose state: the composable's effects follow it. */
        var isOpen by mutableStateOf(false)
            private set
        private var opening = false

        /** Opens [page] at [width] × [height] points; its frames to [frames].
         *  Null when it's open, else why not. */
        suspend fun open(
            page: WasmModuleSource, width: Double, height: Double, dark: Boolean, hClass: Int, vClass: Int,
            frames: (ByteArray) -> Unit,
        ): String? {
            setupFailure?.let { return it }
            if (handle == 0L) return "the page host was let go"
            // Once: the composable's effect may start again (its size went
            // to zero and back in a transition) while the first open waits.
            if (opening || isOpen) return null
            opening = true
            pages[request] = frames
            early.remove(request)?.forEach(frames)
            prepareModule(page, context)
            val failure = resolveModule(page, context).use { module ->
                WasmEngineBridge.wasmPagesOpen(
                    handle, request, module.bytes, module.path, module.offset, module.length,
                    width, height, dark, hClass, vClass,
                )
            }
            opening = false
            if (failure.isNotEmpty()) {
                pages.remove(request)
                return failure
            }
            isOpen = true
            val (open, launches, modules) = status
            android.util.Log.i("Isomer", "[wasm-pages] page $request open: $open open, $launches launch(es), $modules module(s)")
            return null
        }

        fun event(id: String, value: String) {
            if (handle != 0L) WasmEngineBridge.wasmPageEvent(handle, request, id, value)
        }

        fun keyEvent(id: String, value: String): Boolean =
            handle != 0L && WasmEngineBridge.wasmPageKeyEvent(handle, request, id, value)

        fun resize(width: Double, height: Double) {
            if (handle != 0L) WasmEngineBridge.wasmPageResize(handle, request, width, height)
        }

        fun traits(dark: Boolean, hClass: Int, vClass: Int) {
            if (handle != 0L) WasmEngineBridge.wasmPageTraits(handle, request, dark, hClass, vClass)
        }

        fun visibility(shown: Boolean, appScenePhase: Int) {
            if (handle != 0L) WasmEngineBridge.wasmPageVisibility(handle, request, shown, appScenePhase)
        }

        /** Its root goes; its module stays. A page still opening goes as it opens. */
        fun close() {
            pages.remove(request)
            early.remove(request)
            isOpen = false
            if (handle != 0L) WasmEngineBridge.wasmPageClose(handle, request)
        }
    }

    internal fun page(): Page = Page(nextRequest++)

    /** The pages open, the runtime's launches and the page modules loaded. */
    val status: Triple<Int, Int, Int>
        get() {
            val parts = (if (handle == 0L) "" else WasmEngineBridge.wasmPagesStatus(handle))
                .split(" ").mapNotNull { it.toIntOrNull() }
            return if (parts.size == 3) Triple(parts[0], parts[1], parts[2]) else Triple(0, 0, 0)
        }

    /** Lets the runtime go, and every page with it. */
    fun destroy() {
        if (handle == 0L) return
        WasmEngineBridge.wasmPagesDestroy(handle)
        handle = 0L
        pages.clear()
        early.clear()
    }
}

/**
 * The wasm page [page] (a side module's bytes, a file or an asset) on [host]:
 * opened when it's first composed and closed when it leaves the composition,
 * its frames drawn in a tree of its own, its events, size, appearance, size
 * classes and visibility sent to it. A page that's composed but not shown
 * (behind another screen kept in the back stack) is told so through
 * [shown], and goes to the background, its state kept.
 */
@Composable
fun WasmPage(
    host: WasmPageHost,
    page: WasmModuleSource,
    modifier: Modifier = Modifier,
    shown: Boolean = true,
) {
    val density = LocalDensity.current.density
    val dark = androidx.compose.foundation.isSystemInDarkTheme()
    val configuration = LocalConfiguration.current
    // Size classes as SwiftUI has them: compact below 600 dp, else regular.
    val hClass = if (configuration.screenWidthDp < 600) 1 else 2
    val vClass = if (configuration.screenHeightDp < 600) 1 else 2
    val treeState = remember(page) { IsoTreeState() }
    val opened = remember(page) { host.page() }
    var size by remember { mutableStateOf(0 to 0) }
    var failure by remember(page) { mutableStateOf<String?>(null) }
    val scenePhase = appScenePhase()

    // The page's events go to it alone: its tree is its own.
    DisposableEffect(opened) {
        treeState.events.sink = { id, value -> opened.event(id, value) }
        treeState.events.keySink = { id, value -> opened.keyEvent(id, value) }
        onDispose { opened.close() }
    }

    // Opened once it has a size: its first frame is drawn at it.
    LaunchedEffect(opened, size.first != 0 && size.second != 0) {
        if (opened.isOpen || size.first == 0 || size.second == 0) return@LaunchedEffect
        failure = opened.open(
            page, size.first / density.toDouble(), size.second / density.toDouble(), dark, hClass, vClass,
        ) { tree -> treeState.applyPatch(tree) }
    }
    // The latest of each, once it's open.
    LaunchedEffect(opened.isOpen, size) {
        if (opened.isOpen && size.first != 0 && size.second != 0) {
            opened.resize(size.first / density.toDouble(), size.second / density.toDouble())
        }
    }
    LaunchedEffect(opened.isOpen, dark, hClass, vClass) {
        if (opened.isOpen) opened.traits(dark, hClass, vClass)
    }
    LaunchedEffect(opened.isOpen, shown, scenePhase) {
        if (opened.isOpen) opened.visibility(shown, scenePhase)
    }

    Box(modifier.fillMaxSize().onSizeChanged { size = it.width to it.height }) {
        val root = treeState.tree.value
        // The system's appearance, as the page is told it: iOS's grounds, as WasmView's.
        val scheme = if (dark) darkColorScheme(background = Color.Black, surface = Color.Black, surfaceVariant = Color(0xFF1C1C1E))
            else lightColorScheme(background = Color.White, surface = Color.White, surfaceVariant = Color(0xFFF2F2F7))
        MaterialTheme(colorScheme = scheme) {
            Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
                when {
                    root != null -> IsoRoot(root, treeState.events)
                    failure != null -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        Text(failure ?: "", Modifier.padding(16.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    else -> Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                }
            }
        }
    }
}

/** The app's scene phase, from the lifecycle: resumed is active (0), started
 *  inactive (1), anything less the background (2). */
@Composable
internal fun appScenePhase(): Int {
    fun phase(state: Lifecycle.State) = when {
        state.isAtLeast(Lifecycle.State.RESUMED) -> 0
        state.isAtLeast(Lifecycle.State.STARTED) -> 1
        else -> 2
    }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    var scenePhase by remember { mutableStateOf(0) }
    DisposableEffect(lifecycle) {
        scenePhase = phase(lifecycle.currentState)
        val observer = LifecycleEventObserver { _, _ -> scenePhase = phase(lifecycle.currentState) }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    return scenePhase
}
