package dev.isomer.runtime

// The Android engine seam — the Kotlin peer of Apple's `WasmRuntimeRegistry`:
// `WasmView` drives whatever engine its factory produces. `WasmKitRuntime` is
// the batteries-included default; an app may supply its own.
interface WasmEngine {
    fun start(width: Double, height: Double)
    /** [start] with the launch's heavy steps (parse, instantiate, the first
     *  build) off the main thread where the engine can: called, and
     *  answering, on the main thread, which stays free meanwhile. */
    suspend fun startOffMain(width: Double, height: Double) = start(width, height)
    fun render()
    fun resize(width: Double, height: Double)
    /** The host's system appearance (re-renders); engines without the export
     * ignore it. */
    fun setColorScheme(dark: Boolean) {}
    /** The app's scene phase (0 active, 1 inactive, 2 background): the
     *  guest's `scenePhase`, and when it reads the system's settings again. */
    fun setScenePhase(phase: Int) {}
    fun event(id: String, value: String)
    /** A field's key (`.onKeyPress`), answered at once: true when the page
     *  took it, so the field doesn't type it. Engines without the export
     *  take no keys. */
    fun keyEvent(id: String, value: String): Boolean = false
    /** Generic app-export call — the FULL export name
     *  (`swift_ffi_[<ns>_]<name>(scalars..., [ptr, len])`) with an optional
     *  staged byte payload, then a re-render (the shape of any async
     *  completion delivery). What the export means belongs to the app;
     *  engines without the swift_ffi transport ignore it. */
    fun ffiCall(suffix: String, scalars: IntArray, payload: ByteArray? = null) {}
    fun destroy()
}
