// Flat ABI shared with native/Executor.h. Avoid a Windows bridging PCH.
typealias Handle = UnsafeMutableRawPointer
@_extern(c) func iso_d3d_create(_ hwnd: Handle?, _ warp: Int32) -> Handle?
@_extern(c) func iso_d3d_release(_ d: Handle)
@_extern(c) func iso_d3d_destroy(_ d: Handle, _ id: Int32)
@_extern(c) func iso_d3d_shader(_ d: Handle, _ id: Int32, _ stage: Int32, _ source: UnsafePointer<CChar>, _ length: Int32) -> Int32
@_extern(c) func iso_d3d_pipeline(_ d: Handle, _ id: Int32, _ vs: Int32, _ ps: Int32, _ blend: Int32) -> Int32
@_extern(c) func iso_d3d_use(_ d: Handle, _ id: Int32) -> Int32
@_extern(c) func iso_d3d_buffer(_ d: Handle, _ id: Int32, _ bytes: UnsafeRawPointer?, _ length: Int32) -> Int32
@_extern(c) func iso_d3d_storage(_ d: Handle, _ stage: Int32, _ slot: Int32, _ id: Int32, _ offset: Int32) -> Int32
@_extern(c) func iso_d3d_constant(_ d: Handle, _ stage: Int32, _ slot: Int32, _ bytes: UnsafeRawPointer, _ length: Int32) -> Int32
@_extern(c) func iso_d3d_texture(_ d: Handle, _ id: Int32, _ w: Int32, _ h: Int32, _ format: Int32) -> Int32
@_extern(c) func iso_d3d_write(_ d: Handle, _ id: Int32, _ x: Int32, _ y: Int32, _ w: Int32, _ h: Int32,
                              _ pitch: Int32, _ bytes: UnsafeRawPointer?, _ length: Int32) -> Int32
@_extern(c) func iso_d3d_sample(_ d: Handle, _ stage: Int32, _ slot: Int32, _ id: Int32) -> Int32
@_extern(c) func iso_d3d_sampler(_ d: Handle, _ stage: Int32, _ slot: Int32) -> Int32
@_extern(c) func iso_d3d_begin(_ d: Handle, _ id: Int32, _ w: Int32, _ h: Int32, _ clear: Int32,
                              _ r: Float, _ g: Float, _ b: Float, _ a: Float) -> Int32
@_extern(c) func iso_d3d_viewport(_ d: Handle, _ x: Float, _ y: Float, _ w: Float, _ h: Float, _ near: Float, _ far: Float)
@_extern(c) func iso_d3d_scissor(_ d: Handle, _ x: Int32, _ y: Int32, _ right: Int32, _ bottom: Int32)
@_extern(c) func iso_d3d_draw(_ d: Handle, _ start: Int32, _ count: Int32, _ instances: Int32, _ base: Int32)
@_extern(c) func iso_d3d_end(_ d: Handle)
@_extern(c) func iso_d3d_read(_ d: Handle, _ id: Int32, _ bytes: UnsafeMutableRawPointer?, _ length: Int32) -> Int32
@_extern(c) func iso_d3d_present(_ d: Handle, _ id: Int32) -> Int32
@_extern(c) func iso_d3d_finish(_ d: Handle) -> Int32
