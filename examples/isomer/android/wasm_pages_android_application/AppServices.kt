// The wasm pages' host views: "wasm:page" representables drawn as WasmPages
// over one WasmPageHost, which runs the Storybook's runtime module with the
// platform services (shared/platform_services) and Foundation's networking.

package dev.isomer.runtime

import dev.isomer.platform.PlatformServicesWasm

object WasmPagesAppServices {
    fun install() {
        WasmPages.registerShared(host = { context ->
            val main = android.os.Handler(android.os.Looper.getMainLooper())
            WasmPageHost(
                context,
                WasmModuleSource.Asset("storybook_runtime.wasm"),
                ffiPrefix = PlatformServicesWasm.FFI_PREFIX,
                dependencies = PlatformServicesWasm.all(main, "wasm_pages_android", context),
            )
        })
    }
}
