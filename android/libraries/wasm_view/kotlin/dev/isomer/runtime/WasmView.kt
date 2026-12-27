package dev.isomer.runtime

// The Android peer of Apple's `WasmView` and the web's `<Isomer>`: a
// Jetpack Compose @Composable that embeds one *wasm feature bundle* in an
// existing Compose hierarchy. Where `Isomer()` (//android/libraries/
// swift_ui) runs the app's UI compiled directly to Android (compiled Swift),
// `WasmView` runs a downloadable/hot-reloadable wasm reactor in-process on
// **WasmKit** (`WasmKitRuntime`), the Swift interpreter compiled into the
// app's Swift library. It renders the tree the reactor emits with the SAME
// Compose interpreter (IsoNode) the native path uses.
//
// The reactor's render tree is the tree.proto the native path also emits, so the
// only wasm-specific glue is (1) launching the reactor with a bundle's bytes
// and (2) routing node events back to the reactor via `WasmEngine.event`
// (its tree state's events: IsoEventRouter for the app's own tree).
// Feature-flag / analytics DI is answered natively through the
// `WasmEngineCallbacks` (the swift_ffi dependency transport).

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.isActive

/**
 * Embed a wasm feature. [provider] supplies the initial bundle (a packaged
 * asset) and any newer bundles (a dev hot-reload shadow / dynamic delivery):
 * reactors, or side modules over [runtimeModule];
 * [ffiPrefix] + [dependencies] are the APP's swift_ffi dependency table
 * (opaque to this view — keys, ordinals, and blob dispatchers belong to the
 * app), injected into the feature's `dependencies` dictionary. With them
 * goes Foundation's networking (WasmNetworkHosts: URLSession's HTTP and
 * WebSockets on Android's), unless the app injects its own under those keys.
 *
 * [treeState] is the tree the reactor draws into: the app's own
 * (ComposeTreeState) for a whole-app WasmView, or one of its own
 * (`remember { IsoTreeState() }`) for a page inside an app that draws a tree
 * too (a compiled Isomer app's host view), whose tree and taps it then
 * leaves alone.
 */
@Composable
fun WasmView(
    provider: WasmBundleProvider,
    modifier: Modifier = Modifier,
    treeState: IsoTreeState = ComposeTreeState,
    ffiPrefix: String? = null,
    dependencies: List<WasmDependency> = emptyList(),
    // The reactor's launch (parse, `_initialize`, first render) off the main
    // thread, on one of the engine's own, its result adopted on the main
    // thread (`WasmEngine.startOffMain`), so opening a page doesn't drop the
    // app's frames. False runs it all on the main thread, as before 0.64.
    offMainInit: Boolean = true,
    // The engine seam (Apple's WasmRuntimeRegistry, as a parameter): default
    // WasmKit; an app may pass a factory of its own.
    engineFactory: (ByteArray, WasmEngineCallbacks, String?, List<WasmDependency>) -> WasmEngine =
        { w, h, prefix, deps -> WasmKitRuntime(w, h, prefix, deps) },
    // The runtime module the provider's side-module bundles run over
    // (docs/side_modules.md), given once; a reload launches it again with
    // the new side module. Those bundles, and any whose module is a file or
    // an asset (read by the engine's Swift, not the JVM), run on WasmKit
    // (`WasmKitRuntime`); reactors in memory go to [engineFactory], as before.
    runtimeModule: WasmRuntimeModule? = null,
) {
    val context = LocalContext.current
    val density = LocalDensity.current.density
    val darkTheme = androidx.compose.foundation.isSystemInDarkTheme()
    var size by remember { mutableStateOf(0 to 0) }

    // The pure-Kotlin host services (image cache, scale) the interpreter reads.
    HostServices.appContext = context.applicationContext
    HostServices.density = density
    // An image loaded: the interpreter's images read the cache again (a
    // process that runs reactors has no compiled runtime to say so).
    HostServices.onImageLoaded = {
        android.os.Handler(android.os.Looper.getMainLooper()).post { ComposeTreeState.imageTick.value++ }
    }
    // The app's directories in the environment, as the compiled delivery
    // has them (the reactor's /tmp is a folder of TMPDIR's).
    remember { AppDirectories.prepare(context) }

    // Interpreting wasm in-process is synchronous — no async main-thread hop like
    // the web's JS — so all Compose<->wasm interaction (render, event, resize)
    // runs on the MAIN thread: the tree callback writes Compose state and events
    // call straight into the reactor, no marshaling. The one heavy, one-time cost
    // is instantiating the reactor (parse + `_initialize` + first render),
    // which the engine does on a thread of its own by default (`offMainInit`,
    // `WasmEngine.startOffMain`) while the main thread, which alone drives
    // the engine, waits without blocking; `offMainInit = false` keeps it
    // inline on the main thread.
    // `launching`: the engine whose launch runs off the main thread, not yet
    // `runtime`; what its dependencies answer meanwhile goes to it (the
    // engine holds such calls until its feature runs).
    val holder = remember { object { var runtime: WasmEngine? = null; var launching: WasmEngine? = null } }
    // Patches can arrive while startOffMain is suspended. Keep applying them,
    // but mount only once the reactor can receive the first layout events.
    var mount by remember { mutableStateOf<Any?>(null) }
    val mainHandler = remember { android.os.Handler(android.os.Looper.getMainLooper()) }
    // Foundation's networking (WasmNetworkHosts) joins the app's table for a
    // reactor with the swift_ffi transport (an `ffiPrefix`); an app's own
    // entry under one of its keys stands instead.
    val injected = remember {
        if (ffiPrefix == null) dependencies
        else dependencies + WasmNetworkHosts.dependencies(mainHandler).filter { host ->
            dependencies.none { it.key == host.key }
        }
    }
    val host = remember {
        object : WasmEngineCallbacks {
            override fun renderTree(tree: ByteArray) {
                // The reactor ships diff `Patch`es — the only wire format;
                // apply to the retained UNode tree so only changed views
                // recompose (the first patch is a full root op).
                val t0 = if (WasmPerf.on) System.nanoTime() else 0L
                treeState.applyPatch(tree)
                if (WasmPerf.on) WasmPerf.patch(System.nanoTime() - t0, tree.size)
            }
            // The guest's "render again soon" (an animation's next frame, a
            // change made outside an event): ONE render at the next display
            // frame, however many times it asks before then. Posted as plain
            // messages these ran back to back — an animating reactor asks
            // again from inside each render — three or four renders to a
            // displayed frame on a slow phone, each holding the main thread
            // the frame itself was waiting for.
            override fun scheduleRender() {
                if (android.os.Looper.myLooper() == android.os.Looper.getMainLooper()) renderNextFrame()
                else mainHandler.post { renderNextFrame() }
            }
            private var framePosted = false
            private fun renderNextFrame() {
                if (framePosted) return
                framePosted = true
                android.view.Choreographer.getInstance().postFrameCallback {
                    framePosted = false
                    val t0 = if (WasmPerf.on) System.nanoTime() else 0L
                    holder.runtime?.render()
                    if (WasmPerf.on) WasmPerf.call("render", System.nanoTime() - t0)
                }
            }
            override fun log(message: String) {
                android.util.Log.i("Isomer", "[wasm] $message")
            }
            override fun hostValue(key: String): String = HostServices.guestValue(key)
            override fun dispatchDependency(index: Int, args: ByteArray): ByteArray =
                injected.getOrNull(index)?.dispatch?.invoke(holder.runtime ?: holder.launching, args) ?: ByteArray(0)
        }
    }

    // System appearance: forward dark-mode toggles into the running reactor
    // (the initial value rides the launch below).
    androidx.compose.runtime.LaunchedEffect(darkTheme) {
        holder.runtime?.setColorScheme(darkTheme)
    }

    // The app's scene phase, which the guest follows (and reads the
    // system's settings again by, as it comes to the front).
    val scenePhase = appScenePhase()
    androidx.compose.runtime.LaunchedEffect(scenePhase) {
        holder.runtime?.setScenePhase(scenePhase)
    }

    // The parsed modules (WasmKitModules) are kept while a WasmView lives,
    // dropped with the last one and when the system trims the app's memory.
    DisposableEffect(Unit) {
        WasmEngineBridge.wasmKitViewOpened()
        val trims = object : android.content.ComponentCallbacks2 {
            override fun onTrimMemory(level: Int) {
                @Suppress("DEPRECATION")
                if (level >= android.content.ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW) WasmEngineBridge.wasmKitForgetModules()
            }
            override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {}
            @Deprecated("onTrimMemory is called instead")
            override fun onLowMemory() {}
        }
        context.applicationContext.registerComponentCallbacks(trims)
        onDispose {
            context.applicationContext.unregisterComponentCallbacks(trims)
            WasmEngineBridge.wasmKitViewClosed()
        }
    }

    // Node events go straight to THIS reactor on the main thread while alive,
    // its fields' keys (`.onKeyPress`) too, answered at once.
    DisposableEffect(Unit) {
        val events = treeState.events
        val previous = events.sink
        val previousKeys = events.keySink
        events.sink = { id, value ->
            val t0 = if (WasmPerf.on) System.nanoTime() else 0L
            holder.runtime?.event(id, value)
            if (WasmPerf.on) WasmPerf.call("event", System.nanoTime() - t0)
        }
        events.keySink = { id, value -> holder.runtime?.keyEvent(id, value) ?: false }
        onDispose {
            events.sink = previous
            events.keySink = previousKeys
            holder.runtime?.destroy()
            holder.runtime = null
        }
    }

    // A live resize: re-lay-out the running reactor. (One still starting is
    // given the size it finds when it is up.)
    LaunchedEffect(size) {
        val (w, h) = size
        if (w != 0 && h != 0) holder.runtime?.resize(w / density.toDouble(), h / density.toDouble())
    }

    // Launch once a size is known; relaunch as newer bundles arrive. ONE job
    // for the view's life owns launching: a reactor is replaced and destroyed
    // on the main thread only, between launches, so nothing on the main
    // thread (an event, a render) ever reaches an instance another thread is
    // tearing down — which a relaunch on every size change did, once
    // start-up could run off the main thread.
    val currentDark by androidx.compose.runtime.rememberUpdatedState(darkTheme)
    val currentPhase by androidx.compose.runtime.rememberUpdatedState(scenePhase)
    LaunchedEffect(Unit) {
        androidx.compose.runtime.snapshotFlow { size }.first { it.first != 0 && it.second != 0 }

        // Instantiate + first render. The [wasm-init] logs bracket the whole
        // create+start so it's visible in adb.
        suspend fun create(bundle: WasmServiceBundle, widthPt: Double, heightPt: Double): WasmEngine? {
            val t0 = android.os.SystemClock.uptimeMillis()
            val module = bundle.module
            val described = when (module) {
                is WasmModuleSource.Bytes -> "${module.bytes.size} bytes"
                is WasmModuleSource.File -> module.path
                is WasmModuleSource.Asset -> "asset ${module.name}"
            } + (bundle.sideModuleOf?.let { " over $it" } ?: "")
            android.util.Log.i(
                "Isomer", "[wasm-init] start — $described (offMain=$offMainInit)")
            // The engine once made: one whose start fails is destroyed here,
            // so its native handle and memory don't outlive the failure.
            var made: WasmEngine? = null
            val created = try {
                val engine = if (module is WasmModuleSource.Bytes && bundle.sideModuleOf == null) {
                    engineFactory(module.bytes, host, ffiPrefix, injected)
                } else {
                    WasmKitRuntime(
                        bundle, host, ffiPrefix, injected,
                        runtimeModule = runtimeModule, context = context.applicationContext)
                }
                made = engine
                engine.also {
                    holder.launching = it
                    try {
                        if (offMainInit) it.startOffMain(widthPt, heightPt) else it.start(widthPt, heightPt)
                    } finally {
                        holder.launching = null
                    }
                    it.setColorScheme(currentDark)
                }
            } catch (e: Throwable) {
                android.util.Log.e("Isomer", "wasm reactor failed to start", e)
                try {
                    made?.destroy()
                } catch (destroyFailure: Throwable) {
                    android.util.Log.e("Isomer", "destroying the reactor that failed to start", destroyFailure)
                }
                null
            }
            val ms = android.os.SystemClock.uptimeMillis() - t0
            android.util.Log.i("Isomer", "[wasm-init] done in ${ms}ms")
            return created
        }

        // Made and driven on the main thread. With [offMainInit] (the
        // default) the engine's launch runs its heavy steps on a thread of
        // its own (`startOffMain`) while this coroutine waits without
        // blocking the main thread; without it they run here.
        suspend fun launch(bundle: WasmServiceBundle) {
            mount = null
            holder.runtime?.destroy()
            holder.runtime = null
            // Fresh reactor => fresh diff state; drop the retained tree so the
            // first patch (a root op carrying the whole tree) rebuilds it.
            treeState.clear()
            val started = size
            val widthPt = started.first / density.toDouble()
            val heightPt = started.second / density.toDouble()
            // Not cancellable: a reactor made while the view was leaving is
            // destroyed below rather than leaked.
            val elsewhere = kotlinx.coroutines.NonCancellable
            // A compressed asset's copy (once per install, tens of megabytes)
            // made on an IO thread, so the start below finds it made.
            val appContext = context.applicationContext
            kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO + elsewhere) {
                prepareModule(bundle.module, appContext)
                runtimeModule?.let { prepareModule(it.source, appContext) }
            }
            val created = kotlinx.coroutines.withContext(elsewhere) { create(bundle, widthPt, heightPt) }
            if (!kotlinx.coroutines.currentCoroutineContext().isActive) {
                created?.destroy()
                throw kotlinx.coroutines.CancellationException("the view left while its reactor started")
            }
            holder.runtime = created
            if (created == null) return
            created.setScenePhase(currentPhase)
            // What happened while it started elsewhere: the view resized, and
            // the guest asked for frames this thread had no reactor to give.
            val now = size
            if (now != started && now.first != 0 && now.second != 0) {
                created.resize(now.first / density.toDouble(), now.second / density.toDouble())
            } else {
                created.render()
            }
            // A reload can finish within one frame and reuse the same reader
            // IDs. Its root must have fresh remembered measurements.
            mount = Any()
        }
        provider.initialBundle()?.let { bundle -> launch(bundle) }
        provider.bundleUpdates().collect { bundle -> launch(bundle) }
    }

    Box(modifier.fillMaxSize().onSizeChanged { size = it.width to it.height }) {
        // The system's appearance, as the guest is told it (setColorScheme
        // above): dark text on light, or light on dark — never one of each.
        // Grounds as iOS's: white or black, grouped greys for sidebars.
        val scheme = if (darkTheme) darkColorScheme(background = androidx.compose.ui.graphics.Color.Black, surface = androidx.compose.ui.graphics.Color.Black,
                surfaceVariant = androidx.compose.ui.graphics.Color(0xFF1C1C1E))
            else lightColorScheme(background = androidx.compose.ui.graphics.Color.White, surface = androidx.compose.ui.graphics.Color.White,
                surfaceVariant = androidx.compose.ui.graphics.Color(0xFFF2F2F7))
        MaterialTheme(colorScheme = scheme) {
            Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background) {
                mount?.let { id ->
                    key(id) {
                        treeState.tree.value?.let { IsoRoot(it, treeState.events) }
                    }
                }
            }
        }
    }
}


/** Where a wasm-driven frame's main-thread time goes, logged once a second
 *  while `adb shell setprop debug.isomer.wasm.perf 1` is set (read once):
 *  each event and each scheduled render the host makes into the reactor —
 *  the guest's work, the patch it sends back included — and, within those,
 *  applying the patch to the Compose tree. */
internal object WasmPerf {
    val on: Boolean by lazy {
        try {
            (Class.forName("android.os.SystemProperties").getMethod("get", String::class.java)
                .invoke(null, "debug.isomer.wasm.perf") as? String) == "1"
        } catch (e: Throwable) { false }
    }
    private var events = 0; private var eventNs = 0L
    private var renders = 0; private var renderNs = 0L
    private var patches = 0; private var patchNs = 0L; private var patchBytes = 0L
    private var since = 0L

    fun patch(ns: Long, bytes: Int) { patches++; patchNs += ns; patchBytes += bytes }

    fun call(kind: String, ns: Long) {
        if (kind == "event") { events++; eventNs += ns } else { renders++; renderNs += ns }
        val now = android.os.SystemClock.uptimeMillis()
        if (since == 0L) since = now
        if (now - since < 1000) return
        fun ms(total: Long, n: Int) = if (n == 0) "-" else String.format("%.1f", total / 1e6 / n)
        android.util.Log.i("Isomer", "[wasm-perf] events $events avg ${ms(eventNs, events)}ms; renders $renders avg ${ms(renderNs, renders)}ms; " +
            "of which patches $patches avg ${ms(patchNs, patches)}ms, ${if (patches == 0) 0 else patchBytes / patches}B")
        events = 0; eventNs = 0; renders = 0; renderNs = 0; patches = 0; patchNs = 0; patchBytes = 0; since = now
    }
}
