// The C ABI of Isomer's Metal (c/IsomerMetalC.h), for C and C++ code: what
// the metal-cpp-compatible headers in include/ call. Each object is a Swift
// object of Isomer's Metal handed out as an opaque pointer and counted with
// Swift's own retain count, so `retain`/`release` are that object's, and
// it goes when the last reference does, C's or Swift's.

import Foundation
import IsomerMetalC
import IsomerSurfaceInput
import Metal
import QuartzCore
import Synchronization

// MARK: Handles

@inline(__always)
private func object(_ handle: IsoObject) -> AnyObject {
    Unmanaged<AnyObject>.fromOpaque(handle).takeUnretainedValue()
}

@inline(__always)
private func retained(_ value: AnyObject) -> IsoObject {
    Unmanaged.passRetained(value).toOpaque()
}

@inline(__always)
private func unretained(_ value: AnyObject) -> IsoObject {
    Unmanaged.passUnretained(value).toOpaque()
}

private func autoreleased(_ value: AnyObject) -> IsoObject {
    AutoreleasePools.add(retained(value))
}

private func cast<T>(_ handle: IsoObject, _ type: T.Type) -> T {
    guard let value = object(handle) as? T else {
        fatalError("Isomer's Metal: \(Swift.type(of: object(handle))) is not a \(T.self)")
    }
    return value
}

private func optionalCast<T>(_ handle: IsoObject?, _ type: T.Type) -> T? {
    handle.map { cast($0, type) }
}

private func enumValue<T: RawRepresentable>(_ raw: Int64, _ type: T.Type) -> T where T.RawValue == UInt {
    guard let value = T(rawValue: UInt(truncatingIfNeeded: raw)) else {
        fatalError("Isomer's Metal: \(raw) is no \(T.self)")
    }
    return value
}

private func raw<T: RawRepresentable>(_ value: T) -> Int64 where T.RawValue == UInt {
    Int64(truncatingIfNeeded: value.rawValue)
}

// MARK: Autorelease pools

/// An NS::AutoreleasePool: its objects are released when it goes (its last
/// release, as metal-cpp's `pool->release()` or `drain()`), with those of
/// every pool made after it. The stack keeps each pool's held objects by
/// the pool's identity, not the pool, so that the pool's own count decides
/// when it drains. One stack a process: a renderer's pools are its
/// rendering thread's, and code drawing from two threads at once is not
/// supported yet.
private final class AutoreleasePool {
    deinit { AutoreleasePools.drain(from: ObjectIdentifier(self)) }
}

private struct PoolEntry {
    let pool: ObjectIdentifier
    var held: [IsoObject] = []
}

private enum AutoreleasePools {
    static let stack = Mutex<[PoolEntry]>([])
    static let warned = Atomic<Bool>(false)

    static func push(_ pool: AutoreleasePool) {
        stack.withLock { $0.append(PoolEntry(pool: ObjectIdentifier(pool))) }
    }

    static func add(_ handle: IsoObject) -> IsoObject {
        let added = stack.withLock { entries -> Bool in
            guard !entries.isEmpty else { return false }
            entries[entries.count - 1].held.append(handle)
            return true
        }
        if !added, !warned.exchange(true, ordering: .relaxed) {
            print("[metal-cpp] an object was autoreleased with no pool in place: it is kept for good (make an NS::AutoreleasePool)")
        }
        return handle
    }

    /// Releases what `pool` and the pools made after it hold, newest first.
    static func drain(from pool: ObjectIdentifier) {
        let drained: [IsoObject] = stack.withLock { entries in
            guard let index = entries.lastIndex(where: { $0.pool == pool }) else { return [] }
            let gone = entries[index...].flatMap(\.held)
            entries.removeSubrange(index...)
            return gone
        }
        for held in drained.reversed() { Unmanaged<AnyObject>.fromOpaque(held).release() }
    }
}

@_cdecl("isomer_ns_autorelease_pool_push")
public func isomer_ns_autorelease_pool_push() -> IsoObject {
    let pool = AutoreleasePool()
    AutoreleasePools.push(pool)
    return retained(pool)
}

@_cdecl("isomer_ns_autorelease_pool_pop")
public func isomer_ns_autorelease_pool_pop(_ handle: IsoObject) {
    // Its last reference: the pool drains as it goes.
    Unmanaged<AnyObject>.fromOpaque(handle).release()
}

// MARK: Objects

@_cdecl("isomer_ns_retain")
public func isomer_ns_retain(_ handle: IsoObject) -> IsoObject {
    _ = Unmanaged<AnyObject>.fromOpaque(handle).retain()
    return handle
}

@_cdecl("isomer_ns_release")
public func isomer_ns_release(_ handle: IsoObject) {
    Unmanaged<AnyObject>.fromOpaque(handle).release()
}

@_cdecl("isomer_ns_autorelease")
public func isomer_ns_autorelease(_ handle: IsoObject) -> IsoObject {
    AutoreleasePools.add(handle)
}

@_cdecl("isomer_ns_retain_count")
public func isomer_ns_retain_count(_ handle: IsoObject) -> UInt64 {
    // The standard library's (it calls the runtime's swift_retainCount with
    // its C signature, which a wasm call checks).
    UInt64(_getRetainCount(object(handle)))
}

// MARK: Strings and errors

/// NS::String: its text, and its UTF-8 bytes in storage of its own (a
/// stable address for `utf8String`, freed with the string).
final class IsomerNSString {
    let string: String
    let utf8: UnsafeMutablePointer<CChar>

    init(_ string: String) {
        self.string = string
        let bytes = string.utf8CString
        utf8 = .allocate(capacity: bytes.count)
        bytes.withUnsafeBufferPointer { utf8.initialize(from: $0.baseAddress!, count: $0.count) }
    }

    deinit { utf8.deallocate() }
}

/// NS::URL: a URL, and its path as NS::String (a stable address for
/// `fileSystemRepresentation`).
final class IsomerNSURL {
    let url: URL
    let path: IsomerNSString

    init(_ url: URL) {
        self.url = url
        path = IsomerNSString(url.isFileURL ? url.path : "")
    }
}

/// NS::Error: a domain, a code and what went wrong.
final class IsomerNSError {
    let domain: IsomerNSString
    let code: Int
    let localizedDescription: IsomerNSString

    init(_ error: any Error) {
        if let error = error as? MTLLibraryError {
            domain = IsomerNSString(MTLLibraryError.errorDomain)
            code = error.errorCode
            localizedDescription = IsomerNSString(
                error.userInfo["NSLocalizedDescription"] as? String ?? "\(error)")
        } else {
            domain = IsomerNSString("IsomerMetalErrorDomain")
            code = 0
            localizedDescription = IsomerNSString("\(error)")
        }
    }
}

@_cdecl("isomer_ns_string_create")
public func isomer_ns_string_create(_ utf8: UnsafePointer<CChar>?) -> IsoObject? {
    // No C string, no string (as metal-cpp's answers nil).
    utf8.map { retained(IsomerNSString(String(cString: $0))) }
}

@_cdecl("isomer_ns_string_utf8")
public func isomer_ns_string_utf8(_ handle: IsoObject) -> UnsafePointer<CChar> {
    UnsafePointer(cast(handle, IsomerNSString.self).utf8)
}

@_cdecl("isomer_ns_string_length")
public func isomer_ns_string_length(_ handle: IsoObject) -> UInt64 {
    UInt64(cast(handle, IsomerNSString.self).string.utf16.count)
}

@_cdecl("isomer_ns_url_create_file")
public func isomer_ns_url_create_file(_ path: IsoObject) -> IsoObject {
    retained(IsomerNSURL(URL(fileURLWithPath: string(path))))
}

@_cdecl("isomer_ns_url_create")
public func isomer_ns_url_create(_ text: IsoObject) -> IsoObject? {
    URL(string: string(text)).map { retained(IsomerNSURL($0)) }
}

@_cdecl("isomer_ns_url_file_system_representation")
public func isomer_ns_url_file_system_representation(_ handle: IsoObject) -> UnsafePointer<CChar> {
    UnsafePointer(cast(handle, IsomerNSURL.self).path.utf8)
}

@_cdecl("isomer_ns_error_code")
public func isomer_ns_error_code(_ handle: IsoObject) -> Int64 {
    Int64(cast(handle, IsomerNSError.self).code)
}

@_cdecl("isomer_ns_error_domain")
public func isomer_ns_error_domain(_ handle: IsoObject) -> IsoObject {
    unretained(cast(handle, IsomerNSError.self).domain)
}

@_cdecl("isomer_ns_error_localized_description")
public func isomer_ns_error_localized_description(_ handle: IsoObject) -> IsoObject {
    unretained(cast(handle, IsomerNSError.self).localizedDescription)
}

private func string(_ handle: IsoObject) -> String {
    cast(handle, IsomerNSString.self).string
}

private func setError(_ out: UnsafeMutablePointer<IsoObject?>?, _ error: any Error) {
    out?.pointee = autoreleased(IsomerNSError(error))
}

// MARK: The device

@_cdecl("isomer_mtl_create_system_default_device")
public func isomer_mtl_create_system_default_device() -> IsoObject? {
    MTLCreateSystemDefaultDevice().map { retained($0) }
}

private func device(_ handle: IsoObject) -> any MTLDevice { cast(handle, (any MTLDevice).self) }

@_cdecl("isomer_mtl_device_new_command_queue")
public func isomer_mtl_device_new_command_queue(_ handle: IsoObject) -> IsoObject? {
    device(handle).makeCommandQueue().map { retained($0) }
}

@_cdecl("isomer_mtl_device_new_buffer")
public func isomer_mtl_device_new_buffer(_ handle: IsoObject, _ length: UInt64, _ options: UInt64) -> IsoObject? {
    device(handle).makeBuffer(length: Int(length), options: MTLResourceOptions(rawValue: UInt(options))).map { retained($0) }
}

@_cdecl("isomer_mtl_device_new_buffer_with_bytes")
public func isomer_mtl_device_new_buffer_with_bytes(
    _ handle: IsoObject, _ bytes: UnsafeRawPointer, _ length: UInt64, _ options: UInt64
) -> IsoObject? {
    device(handle).makeBuffer(bytes: bytes, length: Int(length), options: MTLResourceOptions(rawValue: UInt(options)))
        .map { retained($0) }
}

@_cdecl("isomer_mtl_device_new_texture")
public func isomer_mtl_device_new_texture(_ handle: IsoObject, _ descriptor: IsoObject) -> IsoObject? {
    device(handle).makeTexture(descriptor: cast(descriptor, MTLTextureDescriptor.self)).map { retained($0) }
}

@_cdecl("isomer_mtl_device_new_sampler_state")
public func isomer_mtl_device_new_sampler_state(_ handle: IsoObject, _ descriptor: IsoObject) -> IsoObject? {
    device(handle).makeSamplerState(descriptor: cast(descriptor, MTLSamplerDescriptor.self)).map { retained($0) }
}

@_cdecl("isomer_mtl_device_new_depth_stencil_state")
public func isomer_mtl_device_new_depth_stencil_state(_ handle: IsoObject, _ descriptor: IsoObject) -> IsoObject? {
    device(handle).makeDepthStencilState(descriptor: cast(descriptor, MTLDepthStencilDescriptor.self)).map { retained($0) }
}

@_cdecl("isomer_mtl_device_new_library_with_source")
public func isomer_mtl_device_new_library_with_source(
    _ handle: IsoObject, _ source: IsoObject, _ options: IsoObject?, _ error: UnsafeMutablePointer<IsoObject?>?
) -> IsoObject? {
    do {
        let library = try device(handle).makeLibrary(
            source: string(source), options: optionalCast(options, MTLCompileOptions.self))
        return retained(library)
    } catch let failure {
        setError(error, failure)
        return nil
    }
}

@_cdecl("isomer_mtl_device_new_library_with_data")
public func isomer_mtl_device_new_library_with_data(
    _ handle: IsoObject, _ bytes: UnsafeRawPointer?, _ length: UInt64, _ error: UnsafeMutablePointer<IsoObject?>?
) -> IsoObject? {
    do {
        let data = UnsafeRawBufferPointer(start: bytes, count: bytes == nil ? 0 : Int(length))
        return retained(try device(handle)._isomerMakeLibrary(bytes: data))
    } catch let failure {
        setError(error, failure)
        return nil
    }
}

@_cdecl("isomer_mtl_device_new_library_with_url")
public func isomer_mtl_device_new_library_with_url(
    _ handle: IsoObject, _ url: IsoObject, _ error: UnsafeMutablePointer<IsoObject?>?
) -> IsoObject? {
    do {
        return retained(try device(handle).makeLibrary(URL: cast(url, IsomerNSURL.self).url))
    } catch let failure {
        setError(error, failure)
        return nil
    }
}

@_cdecl("isomer_mtl_device_new_render_pipeline_state")
public func isomer_mtl_device_new_render_pipeline_state(
    _ handle: IsoObject, _ descriptor: IsoObject, _ error: UnsafeMutablePointer<IsoObject?>?
) -> IsoObject? {
    do {
        return retained(try device(handle).makeRenderPipelineState(
            descriptor: cast(descriptor, MTLRenderPipelineDescriptor.self)))
    } catch let failure {
        setError(error, failure)
        return nil
    }
}

@_cdecl("isomer_mtl_device_supports_family")
public func isomer_mtl_device_supports_family(_ handle: IsoObject, _ family: Int64) -> Bool {
    guard let family = MTLGPUFamily(rawValue: Int(family)) else { return false }
    return device(handle).supportsFamily(family)
}

@_cdecl("isomer_mtl_device_supports_texture_sample_count")
public func isomer_mtl_device_supports_texture_sample_count(_ handle: IsoObject, _ count: UInt64) -> Bool {
    device(handle).supportsTextureSampleCount(Int(count))
}

// MARK: Libraries

@_cdecl("isomer_mtl_library_new_function")
public func isomer_mtl_library_new_function(_ handle: IsoObject, _ name: IsoObject) -> IsoObject? {
    cast(handle, (any MTLLibrary).self).makeFunction(name: string(name)).map { retained($0) }
}

@_cdecl("isomer_mtl_library_new_function_with_constants")
public func isomer_mtl_library_new_function_with_constants(
    _ handle: IsoObject, _ name: IsoObject, _ values: IsoObject, _ error: UnsafeMutablePointer<IsoObject?>?
) -> IsoObject? {
    do {
        let function = try cast(handle, (any MTLLibrary).self).makeFunction(
            name: string(name), constantValues: cast(values, MTLFunctionConstantValues.self))
        return retained(function)
    } catch let failure {
        setError(error, failure)
        return nil
    }
}

private func constantValues(_ handle: IsoObject) -> MTLFunctionConstantValues { cast(handle, MTLFunctionConstantValues.self) }

@_cdecl("isomer_mtl_function_constant_values_set_index")
public func isomer_mtl_function_constant_values_set_index(_ handle: IsoObject, _ value: UnsafeRawPointer, _ type: UInt64, _ index: UInt64) {
    constantValues(handle).setConstantValue(value, type: enumValue(Int64(type), MTLDataType.self), index: Int(index))
}

@_cdecl("isomer_mtl_function_constant_values_set_name")
public func isomer_mtl_function_constant_values_set_name(_ handle: IsoObject, _ value: UnsafeRawPointer, _ type: UInt64, _ name: IsoObject) {
    constantValues(handle).setConstantValue(value, type: enumValue(Int64(type), MTLDataType.self), withName: string(name))
}

@_cdecl("isomer_mtl_function_constant_values_set_range")
public func isomer_mtl_function_constant_values_set_range(
    _ handle: IsoObject, _ value: UnsafeRawPointer, _ type: UInt64, _ location: UInt64, _ length: UInt64
) {
    constantValues(handle).setConstantValues(
        value, type: enumValue(Int64(type), MTLDataType.self), range: Int(location)..<Int(location + length))
}

@_cdecl("isomer_mtl_function_constant_values_reset")
public func isomer_mtl_function_constant_values_reset(_ handle: IsoObject) {
    constantValues(handle).reset()
}

// MARK: Command queues and buffers

private func commandBuffer(_ handle: IsoObject) -> any MTLCommandBuffer { cast(handle, (any MTLCommandBuffer).self) }

@_cdecl("isomer_mtl_command_queue_command_buffer")
public func isomer_mtl_command_queue_command_buffer(_ handle: IsoObject) -> IsoObject? {
    cast(handle, (any MTLCommandQueue).self).makeCommandBuffer().map { autoreleased($0) }
}

@_cdecl("isomer_mtl_command_queue_command_buffer_with_descriptor")
public func isomer_mtl_command_queue_command_buffer_with_descriptor(_ handle: IsoObject, _ descriptor: IsoObject) -> IsoObject? {
    cast(handle, (any MTLCommandQueue).self).makeCommandBuffer(descriptor: cast(descriptor, MTLCommandBufferDescriptor.self))
        .map { autoreleased($0) }
}

@_cdecl("isomer_mtl_command_queue_command_buffer_with_unretained_references")
public func isomer_mtl_command_queue_command_buffer_with_unretained_references(_ handle: IsoObject) -> IsoObject? {
    cast(handle, (any MTLCommandQueue).self).makeCommandBufferWithUnretainedReferences().map { autoreleased($0) }
}

@_cdecl("isomer_mtl_command_buffer_render_command_encoder")
public func isomer_mtl_command_buffer_render_command_encoder(_ handle: IsoObject, _ descriptor: IsoObject) -> IsoObject? {
    commandBuffer(handle).makeRenderCommandEncoder(descriptor: cast(descriptor, MTLRenderPassDescriptor.self))
        .map { autoreleased($0) }
}

@_cdecl("isomer_mtl_command_buffer_blit_command_encoder")
public func isomer_mtl_command_buffer_blit_command_encoder(_ handle: IsoObject) -> IsoObject? {
    commandBuffer(handle).makeBlitCommandEncoder().map { autoreleased($0) }
}

@_cdecl("isomer_mtl_command_buffer_commit")
public func isomer_mtl_command_buffer_commit(_ handle: IsoObject) {
    commandBuffer(handle).commit()
}

/// Why a wait for `buffer` to reach `wanted` can't be kept here, or nil
/// where it can. Isomer's Metal can't block: on a backend that completes as
/// it commits (OpenGL ES) a committed buffer has completed already, and the
/// wait returns; on one that completes later (WebGPU, on the page's event
/// loop, which a wait would hold) a buffer not yet complete can't be waited
/// for, and returning as if it were would read results not yet there.
public func isomerMetalWaitFailure(_ buffer: any MTLCommandBuffer, until wanted: MTLCommandBufferStatus) -> String? {
    let name = wanted == .completed ? "waitUntilCompleted" : "waitUntilScheduled"
    switch buffer.status {
    case .notEnqueued, .enqueued:
        return "MTL::CommandBuffer::\(name)() before commit(): commit the command buffer first"
    // `commit()` marks a buffer scheduled before it returns, on every
    // backend: a scheduled wait after commit always passes here.
    case let status where status.rawValue >= wanted.rawValue:
        return nil
    default:
        return "MTL::CommandBuffer::\(name)() can't wait here: this backend (WebGPU) finishes a command buffer's "
            + "work later, on the page's event loop, which a wait would hold. Read the results in a completed "
            + "handler (MTL::CommandBuffer::addCompletedHandler) instead (docs/metal_cpp.md, \"Waiting\")."
    }
}

@_cdecl("isomer_mtl_command_buffer_wait_until_completed")
public func isomer_mtl_command_buffer_wait_until_completed(_ handle: IsoObject) {
    if let failure = isomerMetalWaitFailure(commandBuffer(handle), until: .completed) { fatalError(failure) }
}

@_cdecl("isomer_mtl_command_buffer_wait_until_scheduled")
public func isomer_mtl_command_buffer_wait_until_scheduled(_ handle: IsoObject) {
    if let failure = isomerMetalWaitFailure(commandBuffer(handle), until: .scheduled) { fatalError(failure) }
}

/// A C handler and its context, called with the buffer (unretained: it
/// lives while its handlers run).
private struct BufferHandler: @unchecked Sendable {
    let call: @convention(c) (UnsafeMutableRawPointer?, IsoObject?) -> Void
    let context: UnsafeMutableRawPointer?
}

@_cdecl("isomer_mtl_command_buffer_add_completed_handler")
public func isomer_mtl_command_buffer_add_completed_handler(
    _ handle: IsoObject, _ call: @convention(c) (UnsafeMutableRawPointer?, IsoObject?) -> Void,
    _ context: UnsafeMutableRawPointer?
) {
    let handler = BufferHandler(call: call, context: context)
    commandBuffer(handle).addCompletedHandler { buffer in handler.call(handler.context, unretained(buffer)) }
}

@_cdecl("isomer_mtl_command_buffer_add_scheduled_handler")
public func isomer_mtl_command_buffer_add_scheduled_handler(
    _ handle: IsoObject, _ call: @convention(c) (UnsafeMutableRawPointer?, IsoObject?) -> Void,
    _ context: UnsafeMutableRawPointer?
) {
    let handler = BufferHandler(call: call, context: context)
    commandBuffer(handle).addScheduledHandler { buffer in handler.call(handler.context, unretained(buffer)) }
}

private func encoder(_ handle: IsoObject) -> any MTLCommandEncoder { cast(handle, (any MTLCommandEncoder).self) }

@_cdecl("isomer_mtl_command_encoder_end_encoding")
public func isomer_mtl_command_encoder_end_encoding(_ handle: IsoObject) { encoder(handle).endEncoding() }

@_cdecl("isomer_mtl_command_encoder_push_debug_group")
public func isomer_mtl_command_encoder_push_debug_group(_ handle: IsoObject, _ name: IsoObject) {
    encoder(handle).pushDebugGroup(string(name))
}

@_cdecl("isomer_mtl_command_encoder_pop_debug_group")
public func isomer_mtl_command_encoder_pop_debug_group(_ handle: IsoObject) { encoder(handle).popDebugGroup() }

@_cdecl("isomer_mtl_command_encoder_insert_debug_signpost")
public func isomer_mtl_command_encoder_insert_debug_signpost(_ handle: IsoObject, _ name: IsoObject) {
    encoder(handle).insertDebugSignpost(string(name))
}

// MARK: Render commands

private func render(_ handle: IsoObject) -> any MTLRenderCommandEncoder { cast(handle, (any MTLRenderCommandEncoder).self) }

@_cdecl("isomer_mtl_render_set_render_pipeline_state")
public func isomer_mtl_render_set_render_pipeline_state(_ handle: IsoObject, _ state: IsoObject) {
    render(handle).setRenderPipelineState(cast(state, (any MTLRenderPipelineState).self))
}

@_cdecl("isomer_mtl_render_set_buffer")
public func isomer_mtl_render_set_buffer(_ handle: IsoObject, _ stage: Int32, _ buffer: IsoObject?, _ offset: UInt64, _ index: UInt64) {
    let buffer = optionalCast(buffer, (any MTLBuffer).self)
    if stage == 0 {
        render(handle).setVertexBuffer(buffer, offset: Int(offset), index: Int(index))
    } else {
        render(handle).setFragmentBuffer(buffer, offset: Int(offset), index: Int(index))
    }
}

@_cdecl("isomer_mtl_render_set_buffer_offset")
public func isomer_mtl_render_set_buffer_offset(_ handle: IsoObject, _ stage: Int32, _ offset: UInt64, _ index: UInt64) {
    if stage == 0 {
        render(handle).setVertexBufferOffset(Int(offset), index: Int(index))
    } else {
        render(handle).setFragmentBufferOffset(Int(offset), index: Int(index))
    }
}

@_cdecl("isomer_mtl_render_set_bytes")
public func isomer_mtl_render_set_bytes(_ handle: IsoObject, _ stage: Int32, _ bytes: UnsafeRawPointer, _ length: UInt64, _ index: UInt64) {
    if stage == 0 {
        render(handle).setVertexBytes(bytes, length: Int(length), index: Int(index))
    } else {
        render(handle).setFragmentBytes(bytes, length: Int(length), index: Int(index))
    }
}

@_cdecl("isomer_mtl_render_set_texture")
public func isomer_mtl_render_set_texture(_ handle: IsoObject, _ stage: Int32, _ texture: IsoObject?, _ index: UInt64) {
    let texture = optionalCast(texture, (any MTLTexture).self)
    if stage == 0 {
        render(handle).setVertexTexture(texture, index: Int(index))
    } else {
        render(handle).setFragmentTexture(texture, index: Int(index))
    }
}

@_cdecl("isomer_mtl_render_set_sampler_state")
public func isomer_mtl_render_set_sampler_state(_ handle: IsoObject, _ stage: Int32, _ sampler: IsoObject?, _ index: UInt64) {
    let sampler = optionalCast(sampler, (any MTLSamplerState).self)
    if stage == 0 {
        render(handle).setVertexSamplerState(sampler, index: Int(index))
    } else {
        render(handle).setFragmentSamplerState(sampler, index: Int(index))
    }
}

@_cdecl("isomer_mtl_render_set_viewport")
public func isomer_mtl_render_set_viewport(
    _ handle: IsoObject, _ x: Double, _ y: Double, _ width: Double, _ height: Double, _ znear: Double, _ zfar: Double
) {
    render(handle).setViewport(MTLViewport(originX: x, originY: y, width: width, height: height, znear: znear, zfar: zfar))
}

@_cdecl("isomer_mtl_render_set_scissor_rect")
public func isomer_mtl_render_set_scissor_rect(_ handle: IsoObject, _ x: UInt64, _ y: UInt64, _ width: UInt64, _ height: UInt64) {
    render(handle).setScissorRect(MTLScissorRect(x: Int(x), y: Int(y), width: Int(width), height: Int(height)))
}

@_cdecl("isomer_mtl_render_set_front_facing_winding")
public func isomer_mtl_render_set_front_facing_winding(_ handle: IsoObject, _ winding: UInt64) {
    render(handle).setFrontFacing(enumValue(Int64(winding), MTLWinding.self))
}

@_cdecl("isomer_mtl_render_set_cull_mode")
public func isomer_mtl_render_set_cull_mode(_ handle: IsoObject, _ mode: UInt64) {
    render(handle).setCullMode(enumValue(Int64(mode), MTLCullMode.self))
}

@_cdecl("isomer_mtl_render_set_depth_clip_mode")
public func isomer_mtl_render_set_depth_clip_mode(_ handle: IsoObject, _ mode: UInt64) {
    render(handle).setDepthClipMode(enumValue(Int64(mode), MTLDepthClipMode.self))
}

@_cdecl("isomer_mtl_render_set_depth_bias")
public func isomer_mtl_render_set_depth_bias(_ handle: IsoObject, _ bias: Float, _ slopeScale: Float, _ clamp: Float) {
    render(handle).setDepthBias(bias, slopeScale: slopeScale, clamp: clamp)
}

@_cdecl("isomer_mtl_render_set_triangle_fill_mode")
public func isomer_mtl_render_set_triangle_fill_mode(_ handle: IsoObject, _ mode: UInt64) {
    render(handle).setTriangleFillMode(enumValue(Int64(mode), MTLTriangleFillMode.self))
}

@_cdecl("isomer_mtl_render_set_blend_color")
public func isomer_mtl_render_set_blend_color(_ handle: IsoObject, _ red: Float, _ green: Float, _ blue: Float, _ alpha: Float) {
    render(handle).setBlendColor(red: red, green: green, blue: blue, alpha: alpha)
}

@_cdecl("isomer_mtl_render_set_depth_stencil_state")
public func isomer_mtl_render_set_depth_stencil_state(_ handle: IsoObject, _ state: IsoObject?) {
    render(handle).setDepthStencilState(optionalCast(state, (any MTLDepthStencilState).self))
}

@_cdecl("isomer_mtl_render_set_stencil_reference_values")
public func isomer_mtl_render_set_stencil_reference_values(_ handle: IsoObject, _ front: UInt32, _ back: UInt32) {
    render(handle).setStencilReferenceValues(front: front, back: back)
}

@_cdecl("isomer_mtl_render_draw_primitives")
public func isomer_mtl_render_draw_primitives(
    _ handle: IsoObject, _ type: UInt64, _ vertexStart: UInt64, _ vertexCount: UInt64, _ instanceCount: UInt64, _ baseInstance: UInt64
) {
    render(handle).drawPrimitives(
        type: enumValue(Int64(type), MTLPrimitiveType.self), vertexStart: Int(vertexStart), vertexCount: Int(vertexCount),
        instanceCount: Int(instanceCount), baseInstance: Int(baseInstance))
}

@_cdecl("isomer_mtl_render_draw_indexed_primitives")
public func isomer_mtl_render_draw_indexed_primitives(
    _ handle: IsoObject, _ type: UInt64, _ indexCount: UInt64, _ indexType: UInt64, _ indexBuffer: IsoObject,
    _ indexBufferOffset: UInt64, _ instanceCount: UInt64, _ baseVertex: Int64, _ baseInstance: UInt64
) {
    render(handle).drawIndexedPrimitives(
        type: enumValue(Int64(type), MTLPrimitiveType.self), indexCount: Int(indexCount),
        indexType: enumValue(Int64(indexType), MTLIndexType.self), indexBuffer: cast(indexBuffer, (any MTLBuffer).self),
        indexBufferOffset: Int(indexBufferOffset), instanceCount: Int(instanceCount), baseVertex: Int(baseVertex),
        baseInstance: Int(baseInstance))
}

// MARK: Blit commands

private func blit(_ handle: IsoObject) -> any MTLBlitCommandEncoder { cast(handle, (any MTLBlitCommandEncoder).self) }
private func size(_ values: UnsafePointer<UInt64>) -> MTLSize {
    MTLSize(width: Int(values[0]), height: Int(values[1]), depth: Int(values[2]))
}
private func origin(_ values: UnsafePointer<UInt64>) -> MTLOrigin {
    MTLOrigin(x: Int(values[0]), y: Int(values[1]), z: Int(values[2]))
}
private func region(_ values: UnsafePointer<UInt64>) -> MTLRegion {
    MTLRegion(origin: origin(values), size: size(values + 3))
}

@_cdecl("isomer_mtl_blit_copy_buffer_to_buffer")
public func isomer_mtl_blit_copy_buffer_to_buffer(
    _ handle: IsoObject, _ source: IsoObject, _ sourceOffset: UInt64, _ destination: IsoObject, _ destinationOffset: UInt64, _ size: UInt64
) {
    blit(handle).copy(
        from: cast(source, (any MTLBuffer).self), sourceOffset: Int(sourceOffset),
        to: cast(destination, (any MTLBuffer).self), destinationOffset: Int(destinationOffset), size: Int(size))
}

@_cdecl("isomer_mtl_blit_copy_buffer_to_texture")
public func isomer_mtl_blit_copy_buffer_to_texture(
    _ handle: IsoObject, _ source: IsoObject, _ sourceOffset: UInt64, _ bytesPerRow: UInt64, _ bytesPerImage: UInt64,
    _ sourceSize: UnsafePointer<UInt64>, _ destination: IsoObject, _ slice: UInt64, _ level: UInt64,
    _ destinationOrigin: UnsafePointer<UInt64>
) {
    blit(handle).copy(
        from: cast(source, (any MTLBuffer).self), sourceOffset: Int(sourceOffset), sourceBytesPerRow: Int(bytesPerRow),
        sourceBytesPerImage: Int(bytesPerImage), sourceSize: size(sourceSize), to: cast(destination, (any MTLTexture).self),
        destinationSlice: Int(slice), destinationLevel: Int(level), destinationOrigin: origin(destinationOrigin))
}

@_cdecl("isomer_mtl_blit_copy_texture_to_buffer")
public func isomer_mtl_blit_copy_texture_to_buffer(
    _ handle: IsoObject, _ source: IsoObject, _ slice: UInt64, _ level: UInt64, _ sourceOrigin: UnsafePointer<UInt64>,
    _ sourceSize: UnsafePointer<UInt64>, _ destination: IsoObject, _ offset: UInt64, _ bytesPerRow: UInt64, _ bytesPerImage: UInt64
) {
    blit(handle).copy(
        from: cast(source, (any MTLTexture).self), sourceSlice: Int(slice), sourceLevel: Int(level),
        sourceOrigin: origin(sourceOrigin), sourceSize: size(sourceSize), to: cast(destination, (any MTLBuffer).self),
        destinationOffset: Int(offset), destinationBytesPerRow: Int(bytesPerRow), destinationBytesPerImage: Int(bytesPerImage))
}

@_cdecl("isomer_mtl_blit_copy_texture_to_texture")
public func isomer_mtl_blit_copy_texture_to_texture(
    _ handle: IsoObject, _ source: IsoObject, _ sourceSlice: UInt64, _ sourceLevel: UInt64, _ sourceOrigin: UnsafePointer<UInt64>,
    _ sourceSize: UnsafePointer<UInt64>, _ destination: IsoObject, _ destinationSlice: UInt64, _ destinationLevel: UInt64,
    _ destinationOrigin: UnsafePointer<UInt64>
) {
    blit(handle).copy(
        from: cast(source, (any MTLTexture).self), sourceSlice: Int(sourceSlice), sourceLevel: Int(sourceLevel),
        sourceOrigin: origin(sourceOrigin), sourceSize: size(sourceSize), to: cast(destination, (any MTLTexture).self),
        destinationSlice: Int(destinationSlice), destinationLevel: Int(destinationLevel),
        destinationOrigin: origin(destinationOrigin))
}

@_cdecl("isomer_mtl_blit_copy_texture")
public func isomer_mtl_blit_copy_texture(_ handle: IsoObject, _ source: IsoObject, _ destination: IsoObject) {
    blit(handle).copy(from: cast(source, (any MTLTexture).self), to: cast(destination, (any MTLTexture).self))
}

@_cdecl("isomer_mtl_blit_fill_buffer")
public func isomer_mtl_blit_fill_buffer(_ handle: IsoObject, _ buffer: IsoObject, _ location: UInt64, _ length: UInt64, _ value: UInt8) {
    blit(handle).fill(buffer: cast(buffer, (any MTLBuffer).self), range: Int(location)..<Int(location + length), value: value)
}

@_cdecl("isomer_mtl_blit_generate_mipmaps")
public func isomer_mtl_blit_generate_mipmaps(_ handle: IsoObject, _ texture: IsoObject) {
    blit(handle).generateMipmaps(for: cast(texture, (any MTLTexture).self))
}

@_cdecl("isomer_mtl_blit_synchronize_resource")
public func isomer_mtl_blit_synchronize_resource(_ handle: IsoObject, _ resource: IsoObject) {
    blit(handle).synchronize(resource: cast(resource, (any MTLResource).self))
}

// MARK: Buffers and textures

@_cdecl("isomer_mtl_buffer_contents")
public func isomer_mtl_buffer_contents(_ handle: IsoObject) -> UnsafeMutableRawPointer {
    cast(handle, (any MTLBuffer).self).contents()
}

@_cdecl("isomer_mtl_buffer_did_modify_range")
public func isomer_mtl_buffer_did_modify_range(_ handle: IsoObject, _ location: UInt64, _ length: UInt64) {
    cast(handle, (any MTLBuffer).self).didModifyRange(Int(location)..<Int(location + length))
}

@_cdecl("isomer_mtl_texture_replace_region")
public func isomer_mtl_texture_replace_region(
    _ handle: IsoObject, _ values: UnsafePointer<UInt64>, _ level: UInt64, _ slice: UInt64, _ bytes: UnsafeRawPointer,
    _ bytesPerRow: UInt64, _ bytesPerImage: UInt64
) {
    cast(handle, (any MTLTexture).self).replace(
        region: region(values), mipmapLevel: Int(level), slice: Int(slice), withBytes: bytes,
        bytesPerRow: Int(bytesPerRow), bytesPerImage: Int(bytesPerImage))
}

@_cdecl("isomer_mtl_texture_get_bytes")
public func isomer_mtl_texture_get_bytes(
    _ handle: IsoObject, _ bytes: UnsafeMutableRawPointer, _ bytesPerRow: UInt64, _ bytesPerImage: UInt64,
    _ values: UnsafePointer<UInt64>, _ level: UInt64, _ slice: UInt64
) {
    cast(handle, (any MTLTexture).self).getBytes(
        bytes, bytesPerRow: Int(bytesPerRow), bytesPerImage: Int(bytesPerImage), from: region(values),
        mipmapLevel: Int(level), slice: Int(slice))
}

@_cdecl("isomer_mtl_texture_new_texture_view")
public func isomer_mtl_texture_new_texture_view(_ handle: IsoObject, _ pixelFormat: UInt64) -> IsoObject? {
    cast(handle, (any MTLTexture).self).makeTextureView(pixelFormat: enumValue(Int64(pixelFormat), MTLPixelFormat.self))
        .map { retained($0) }
}

// MARK: Descriptors

@_cdecl("isomer_mtl_descriptor_new")
public func isomer_mtl_descriptor_new(_ kind: Int32) -> IsoObject {
    let made: AnyObject
    switch kind {
    case Int32(ISO_MTL_TEXTURE_DESCRIPTOR.rawValue): made = MTLTextureDescriptor()
    case Int32(ISO_MTL_SAMPLER_DESCRIPTOR.rawValue): made = MTLSamplerDescriptor()
    case Int32(ISO_MTL_STENCIL_DESCRIPTOR.rawValue): made = MTLStencilDescriptor()
    case Int32(ISO_MTL_DEPTH_STENCIL_DESCRIPTOR.rawValue): made = MTLDepthStencilDescriptor()
    case Int32(ISO_MTL_COMPILE_OPTIONS.rawValue): made = MTLCompileOptions()
    case Int32(ISO_MTL_VERTEX_DESCRIPTOR.rawValue): made = MTLVertexDescriptor()
    case Int32(ISO_MTL_VERTEX_ATTRIBUTE_DESCRIPTOR.rawValue): made = MTLVertexAttributeDescriptor()
    case Int32(ISO_MTL_VERTEX_BUFFER_LAYOUT_DESCRIPTOR.rawValue): made = MTLVertexBufferLayoutDescriptor()
    case Int32(ISO_MTL_RENDER_PIPELINE_DESCRIPTOR.rawValue): made = MTLRenderPipelineDescriptor()
    case Int32(ISO_MTL_RENDER_PIPELINE_COLOR_ATTACHMENT_DESCRIPTOR.rawValue): made = MTLRenderPipelineColorAttachmentDescriptor()
    case Int32(ISO_MTL_RENDER_PASS_DESCRIPTOR.rawValue): made = MTLRenderPassDescriptor()
    case Int32(ISO_MTL_RENDER_PASS_COLOR_ATTACHMENT_DESCRIPTOR.rawValue): made = MTLRenderPassColorAttachmentDescriptor()
    case Int32(ISO_MTL_RENDER_PASS_DEPTH_ATTACHMENT_DESCRIPTOR.rawValue): made = MTLRenderPassDepthAttachmentDescriptor()
    case Int32(ISO_MTL_RENDER_PASS_STENCIL_ATTACHMENT_DESCRIPTOR.rawValue): made = MTLRenderPassStencilAttachmentDescriptor()
    case Int32(ISO_MTL_COMMAND_BUFFER_DESCRIPTOR.rawValue): made = MTLCommandBufferDescriptor()
    case Int32(ISO_MTL_FUNCTION_CONSTANT_VALUES.rawValue): made = MTLFunctionConstantValues()
    default: fatalError("Isomer's Metal: no descriptor of kind \(kind)")
    }
    return retained(made)
}

@_cdecl("isomer_mtl_texture_descriptor_2d")
public func isomer_mtl_texture_descriptor_2d(_ pixelFormat: UInt64, _ width: UInt64, _ height: UInt64, _ mipmapped: Bool) -> IsoObject {
    retained(MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: enumValue(Int64(pixelFormat), MTLPixelFormat.self), width: Int(width), height: Int(height),
        mipmapped: mipmapped))
}

@_cdecl("isomer_mtl_descriptor_copy")
public func isomer_mtl_descriptor_copy(_ handle: IsoObject) -> IsoObject {
    switch object(handle) {
    case let descriptor as MTLTextureDescriptor: return retained(descriptor.copy() as AnyObject)
    case let descriptor as MTLStencilDescriptor: return retained(descriptor.copy() as AnyObject)
    case let values as MTLFunctionConstantValues: return retained(values.copy() as AnyObject)
    default: fatalError("Isomer's Metal: \(type(of: object(handle))) can't be copied yet")
    }
}

@_cdecl("isomer_mtl_array_object")
public func isomer_mtl_array_object(_ handle: IsoObject, _ index: UInt64) -> IsoObject {
    let index = Int(index)
    switch object(handle) {
    case let array as MTLVertexAttributeDescriptorArray: return unretained(array[index])
    case let array as MTLVertexBufferLayoutDescriptorArray: return unretained(array[index])
    case let array as MTLRenderPipelineColorAttachmentDescriptorArray: return unretained(array[index])
    case let array as MTLRenderPassColorAttachmentDescriptorArray: return unretained(array[index])
    default: fatalError("Isomer's Metal: \(type(of: object(handle))) is no descriptor array")
    }
}

@_cdecl("isomer_mtl_array_set_object")
public func isomer_mtl_array_set_object(_ handle: IsoObject, _ element: IsoObject?, _ index: UInt64) {
    let index = Int(index)
    switch object(handle) {
    case let array as MTLVertexAttributeDescriptorArray:
        array[index] = optionalCast(element, MTLVertexAttributeDescriptor.self)
    case let array as MTLVertexBufferLayoutDescriptorArray:
        array[index] = optionalCast(element, MTLVertexBufferLayoutDescriptor.self)
    case let array as MTLRenderPipelineColorAttachmentDescriptorArray:
        array[index] = optionalCast(element, MTLRenderPipelineColorAttachmentDescriptor.self)
    case let array as MTLRenderPassColorAttachmentDescriptorArray:
        array[index] = optionalCast(element, MTLRenderPassColorAttachmentDescriptor.self)
    default: fatalError("Isomer's Metal: \(type(of: object(handle))) is no descriptor array")
    }
}

// MARK: Properties

private func noProperty(_ property: Int32, _ handle: IsoObject) -> Never {
    fatalError("Isomer's Metal: \(type(of: object(handle))) has no property \(property) of this kind")
}

@_cdecl("isomer_mtl_get_int")
public func isomer_mtl_get_int(_ handle: IsoObject, _ property: Int32) -> Int64 {
    let target = object(handle)
    switch (UInt32(property), target) {
    case (ISO_MTL_DEVICE_MAX_BUFFER_LENGTH.rawValue, let o as any MTLDevice): return Int64(o.maxBufferLength)
    case (ISO_MTL_DEVICE_HAS_UNIFIED_MEMORY.rawValue, let o as any MTLDevice): return o.hasUnifiedMemory ? 1 : 0
    case (ISO_MTL_DEVICE_REGISTRY_ID.rawValue, let o as any MTLDevice): return Int64(bitPattern: o.registryID)
    case (ISO_MTL_DEVICE_CURRENT_ALLOCATED_SIZE.rawValue, let o as any MTLDevice): return Int64(o.currentAllocatedSize)

    case (ISO_MTL_RESOURCE_STORAGE_MODE.rawValue, let o as any MTLResource): return raw(o.storageMode)
    case (ISO_MTL_RESOURCE_CPU_CACHE_MODE.rawValue, let o as any MTLResource): return raw(o.cpuCacheMode)
    case (ISO_MTL_RESOURCE_HAZARD_TRACKING_MODE.rawValue, let o as any MTLResource): return raw(o.hazardTrackingMode)
    case (ISO_MTL_RESOURCE_OPTIONS.rawValue, let o as any MTLResource): return Int64(o.resourceOptions.rawValue)
    case (ISO_MTL_RESOURCE_ALLOCATED_SIZE.rawValue, let o as any MTLResource): return Int64(o.allocatedSize)
    case (ISO_MTL_BUFFER_LENGTH.rawValue, let o as any MTLBuffer): return Int64(o.length)
    case (ISO_MTL_TEXTURE_TYPE.rawValue, let o as any MTLTexture): return raw(o.textureType)
    case (ISO_MTL_TEXTURE_PIXEL_FORMAT.rawValue, let o as any MTLTexture): return raw(o.pixelFormat)
    case (ISO_MTL_TEXTURE_WIDTH.rawValue, let o as any MTLTexture): return Int64(o.width)
    case (ISO_MTL_TEXTURE_HEIGHT.rawValue, let o as any MTLTexture): return Int64(o.height)
    case (ISO_MTL_TEXTURE_DEPTH.rawValue, let o as any MTLTexture): return Int64(o.depth)
    case (ISO_MTL_TEXTURE_MIPMAP_LEVEL_COUNT.rawValue, let o as any MTLTexture): return Int64(o.mipmapLevelCount)
    case (ISO_MTL_TEXTURE_SAMPLE_COUNT.rawValue, let o as any MTLTexture): return Int64(o.sampleCount)
    case (ISO_MTL_TEXTURE_ARRAY_LENGTH.rawValue, let o as any MTLTexture): return Int64(o.arrayLength)
    case (ISO_MTL_TEXTURE_USAGE.rawValue, let o as any MTLTexture): return Int64(o.usage.rawValue)
    case (ISO_MTL_TEXTURE_FRAMEBUFFER_ONLY.rawValue, let o as any MTLTexture): return o.isFramebufferOnly ? 1 : 0

    case (ISO_MTL_FUNCTION_TYPE.rawValue, let o as any MTLFunction): return raw(o.functionType)
    case (ISO_MTL_COMMAND_BUFFER_STATUS.rawValue, let o as any MTLCommandBuffer): return raw(o.status)
    case (ISO_MTL_PIPELINE_MAX_TOTAL_THREADS_PER_THREADGROUP.rawValue, let o as any MTLRenderPipelineState):
        return Int64(o.maxTotalThreadsPerThreadgroup)

    case (ISO_MTL_TD_TEXTURE_TYPE.rawValue, let o as MTLTextureDescriptor): return raw(o.textureType)
    case (ISO_MTL_TD_PIXEL_FORMAT.rawValue, let o as MTLTextureDescriptor): return raw(o.pixelFormat)
    case (ISO_MTL_TD_WIDTH.rawValue, let o as MTLTextureDescriptor): return Int64(o.width)
    case (ISO_MTL_TD_HEIGHT.rawValue, let o as MTLTextureDescriptor): return Int64(o.height)
    case (ISO_MTL_TD_DEPTH.rawValue, let o as MTLTextureDescriptor): return Int64(o.depth)
    case (ISO_MTL_TD_MIPMAP_LEVEL_COUNT.rawValue, let o as MTLTextureDescriptor): return Int64(o.mipmapLevelCount)
    case (ISO_MTL_TD_SAMPLE_COUNT.rawValue, let o as MTLTextureDescriptor): return Int64(o.sampleCount)
    case (ISO_MTL_TD_ARRAY_LENGTH.rawValue, let o as MTLTextureDescriptor): return Int64(o.arrayLength)
    case (ISO_MTL_TD_RESOURCE_OPTIONS.rawValue, let o as MTLTextureDescriptor): return Int64(o.resourceOptions.rawValue)
    case (ISO_MTL_TD_CPU_CACHE_MODE.rawValue, let o as MTLTextureDescriptor): return raw(o.cpuCacheMode)
    case (ISO_MTL_TD_STORAGE_MODE.rawValue, let o as MTLTextureDescriptor): return raw(o.storageMode)
    case (ISO_MTL_TD_HAZARD_TRACKING_MODE.rawValue, let o as MTLTextureDescriptor): return raw(o.hazardTrackingMode)
    case (ISO_MTL_TD_USAGE.rawValue, let o as MTLTextureDescriptor): return Int64(o.usage.rawValue)
    case (ISO_MTL_TD_ALLOW_GPU_OPTIMIZED_CONTENTS.rawValue, let o as MTLTextureDescriptor): return o.allowGPUOptimizedContents ? 1 : 0

    case (ISO_MTL_SD_MIN_FILTER.rawValue, let o as MTLSamplerDescriptor): return raw(o.minFilter)
    case (ISO_MTL_SD_MAG_FILTER.rawValue, let o as MTLSamplerDescriptor): return raw(o.magFilter)
    case (ISO_MTL_SD_MIP_FILTER.rawValue, let o as MTLSamplerDescriptor): return raw(o.mipFilter)
    case (ISO_MTL_SD_MAX_ANISOTROPY.rawValue, let o as MTLSamplerDescriptor): return Int64(o.maxAnisotropy)
    case (ISO_MTL_SD_S_ADDRESS_MODE.rawValue, let o as MTLSamplerDescriptor): return raw(o.sAddressMode)
    case (ISO_MTL_SD_T_ADDRESS_MODE.rawValue, let o as MTLSamplerDescriptor): return raw(o.tAddressMode)
    case (ISO_MTL_SD_R_ADDRESS_MODE.rawValue, let o as MTLSamplerDescriptor): return raw(o.rAddressMode)
    case (ISO_MTL_SD_BORDER_COLOR.rawValue, let o as MTLSamplerDescriptor): return raw(o.borderColor)
    case (ISO_MTL_SD_NORMALIZED_COORDINATES.rawValue, let o as MTLSamplerDescriptor): return o.normalizedCoordinates ? 1 : 0
    case (ISO_MTL_SD_LOD_AVERAGE.rawValue, let o as MTLSamplerDescriptor): return o.lodAverage ? 1 : 0
    case (ISO_MTL_SD_COMPARE_FUNCTION.rawValue, let o as MTLSamplerDescriptor): return raw(o.compareFunction)
    case (ISO_MTL_SD_SUPPORT_ARGUMENT_BUFFERS.rawValue, let o as MTLSamplerDescriptor): return o.supportArgumentBuffers ? 1 : 0

    case (ISO_MTL_STD_COMPARE_FUNCTION.rawValue, let o as MTLStencilDescriptor): return raw(o.stencilCompareFunction)
    case (ISO_MTL_STD_STENCIL_FAILURE_OPERATION.rawValue, let o as MTLStencilDescriptor): return raw(o.stencilFailureOperation)
    case (ISO_MTL_STD_DEPTH_FAILURE_OPERATION.rawValue, let o as MTLStencilDescriptor): return raw(o.depthFailureOperation)
    case (ISO_MTL_STD_DEPTH_STENCIL_PASS_OPERATION.rawValue, let o as MTLStencilDescriptor): return raw(o.depthStencilPassOperation)
    case (ISO_MTL_STD_READ_MASK.rawValue, let o as MTLStencilDescriptor): return Int64(o.readMask)
    case (ISO_MTL_STD_WRITE_MASK.rawValue, let o as MTLStencilDescriptor): return Int64(o.writeMask)
    case (ISO_MTL_DSD_DEPTH_COMPARE_FUNCTION.rawValue, let o as MTLDepthStencilDescriptor): return raw(o.depthCompareFunction)
    case (ISO_MTL_DSD_DEPTH_WRITE_ENABLED.rawValue, let o as MTLDepthStencilDescriptor): return o.isDepthWriteEnabled ? 1 : 0

    case (ISO_MTL_CO_FAST_MATH_ENABLED.rawValue, let o as MTLCompileOptions): return o.fastMathEnabled ? 1 : 0
    case (ISO_MTL_CO_LANGUAGE_VERSION.rawValue, let o as MTLCompileOptions): return raw(o.languageVersion)
    case (ISO_MTL_CO_MATH_MODE.rawValue, let o as MTLCompileOptions): return Int64(o.mathMode.rawValue)
    case (ISO_MTL_CO_PRESERVE_INVARIANCE.rawValue, let o as MTLCompileOptions): return o.preserveInvariance ? 1 : 0

    case (ISO_MTL_VAD_FORMAT.rawValue, let o as MTLVertexAttributeDescriptor): return raw(o.format)
    case (ISO_MTL_VAD_OFFSET.rawValue, let o as MTLVertexAttributeDescriptor): return Int64(o.offset)
    case (ISO_MTL_VAD_BUFFER_INDEX.rawValue, let o as MTLVertexAttributeDescriptor): return Int64(o.bufferIndex)
    case (ISO_MTL_VBLD_STRIDE.rawValue, let o as MTLVertexBufferLayoutDescriptor): return Int64(o.stride)
    case (ISO_MTL_VBLD_STEP_FUNCTION.rawValue, let o as MTLVertexBufferLayoutDescriptor): return raw(o.stepFunction)
    case (ISO_MTL_VBLD_STEP_RATE.rawValue, let o as MTLVertexBufferLayoutDescriptor): return Int64(o.stepRate)

    case (ISO_MTL_RPD_DEPTH_ATTACHMENT_PIXEL_FORMAT.rawValue, let o as MTLRenderPipelineDescriptor): return raw(o.depthAttachmentPixelFormat)
    case (ISO_MTL_RPD_STENCIL_ATTACHMENT_PIXEL_FORMAT.rawValue, let o as MTLRenderPipelineDescriptor): return raw(o.stencilAttachmentPixelFormat)
    case (ISO_MTL_RPD_RASTER_SAMPLE_COUNT.rawValue, let o as MTLRenderPipelineDescriptor): return Int64(o.rasterSampleCount)
    case (ISO_MTL_RPD_ALPHA_TO_COVERAGE_ENABLED.rawValue, let o as MTLRenderPipelineDescriptor): return o.isAlphaToCoverageEnabled ? 1 : 0
    case (ISO_MTL_RPD_ALPHA_TO_ONE_ENABLED.rawValue, let o as MTLRenderPipelineDescriptor): return o.isAlphaToOneEnabled ? 1 : 0
    case (ISO_MTL_RPD_RASTERIZATION_ENABLED.rawValue, let o as MTLRenderPipelineDescriptor): return o.isRasterizationEnabled ? 1 : 0
    case (ISO_MTL_RPD_INPUT_PRIMITIVE_TOPOLOGY.rawValue, let o as MTLRenderPipelineDescriptor): return raw(o.inputPrimitiveTopology)
    case (ISO_MTL_RPCAD_PIXEL_FORMAT.rawValue, let o as MTLRenderPipelineColorAttachmentDescriptor): return raw(o.pixelFormat)
    case (ISO_MTL_RPCAD_BLENDING_ENABLED.rawValue, let o as MTLRenderPipelineColorAttachmentDescriptor): return o.isBlendingEnabled ? 1 : 0
    case (ISO_MTL_RPCAD_SOURCE_RGB_BLEND_FACTOR.rawValue, let o as MTLRenderPipelineColorAttachmentDescriptor): return raw(o.sourceRGBBlendFactor)
    case (ISO_MTL_RPCAD_DESTINATION_RGB_BLEND_FACTOR.rawValue, let o as MTLRenderPipelineColorAttachmentDescriptor): return raw(o.destinationRGBBlendFactor)
    case (ISO_MTL_RPCAD_RGB_BLEND_OPERATION.rawValue, let o as MTLRenderPipelineColorAttachmentDescriptor): return raw(o.rgbBlendOperation)
    case (ISO_MTL_RPCAD_SOURCE_ALPHA_BLEND_FACTOR.rawValue, let o as MTLRenderPipelineColorAttachmentDescriptor): return raw(o.sourceAlphaBlendFactor)
    case (ISO_MTL_RPCAD_DESTINATION_ALPHA_BLEND_FACTOR.rawValue, let o as MTLRenderPipelineColorAttachmentDescriptor): return raw(o.destinationAlphaBlendFactor)
    case (ISO_MTL_RPCAD_ALPHA_BLEND_OPERATION.rawValue, let o as MTLRenderPipelineColorAttachmentDescriptor): return raw(o.alphaBlendOperation)
    case (ISO_MTL_RPCAD_WRITE_MASK.rawValue, let o as MTLRenderPipelineColorAttachmentDescriptor): return Int64(o.writeMask.rawValue)

    case (ISO_MTL_RPASS_RENDER_TARGET_WIDTH.rawValue, let o as MTLRenderPassDescriptor): return Int64(o.renderTargetWidth)
    case (ISO_MTL_RPASS_RENDER_TARGET_HEIGHT.rawValue, let o as MTLRenderPassDescriptor): return Int64(o.renderTargetHeight)
    case (ISO_MTL_RPASS_RENDER_TARGET_ARRAY_LENGTH.rawValue, let o as MTLRenderPassDescriptor): return Int64(o.renderTargetArrayLength)
    case (ISO_MTL_RPASS_DEFAULT_RASTER_SAMPLE_COUNT.rawValue, let o as MTLRenderPassDescriptor): return Int64(o.defaultRasterSampleCount)
    case (ISO_MTL_RPA_LEVEL.rawValue, let o as MTLRenderPassAttachmentDescriptor): return Int64(o.level)
    case (ISO_MTL_RPA_SLICE.rawValue, let o as MTLRenderPassAttachmentDescriptor): return Int64(o.slice)
    case (ISO_MTL_RPA_DEPTH_PLANE.rawValue, let o as MTLRenderPassAttachmentDescriptor): return Int64(o.depthPlane)
    case (ISO_MTL_RPA_RESOLVE_LEVEL.rawValue, let o as MTLRenderPassAttachmentDescriptor): return Int64(o.resolveLevel)
    case (ISO_MTL_RPA_RESOLVE_SLICE.rawValue, let o as MTLRenderPassAttachmentDescriptor): return Int64(o.resolveSlice)
    case (ISO_MTL_RPA_RESOLVE_DEPTH_PLANE.rawValue, let o as MTLRenderPassAttachmentDescriptor): return Int64(o.resolveDepthPlane)
    case (ISO_MTL_RPA_LOAD_ACTION.rawValue, let o as MTLRenderPassAttachmentDescriptor): return raw(o.loadAction)
    case (ISO_MTL_RPA_STORE_ACTION.rawValue, let o as MTLRenderPassAttachmentDescriptor): return raw(o.storeAction)
    case (ISO_MTL_RPA_CLEAR_STENCIL.rawValue, let o as MTLRenderPassStencilAttachmentDescriptor): return Int64(o.clearStencil)
    case (ISO_MTL_CBD_RETAINED_REFERENCES.rawValue, let o as MTLCommandBufferDescriptor): return o.retainedReferences ? 1 : 0
    case (ISO_MTL_CBD_ERROR_OPTIONS.rawValue, let o as MTLCommandBufferDescriptor): return Int64(o.errorOptions.rawValue)
    default: noProperty(property, handle)
    }
}

@_cdecl("isomer_mtl_set_int")
public func isomer_mtl_set_int(_ handle: IsoObject, _ property: Int32, _ value: Int64) {
    let target = object(handle)
    let int = Int(truncatingIfNeeded: value)
    let bool = value != 0
    switch (UInt32(property), target) {
    case (ISO_MTL_TD_TEXTURE_TYPE.rawValue, let o as MTLTextureDescriptor): o.textureType = enumValue(value, MTLTextureType.self)
    case (ISO_MTL_TD_PIXEL_FORMAT.rawValue, let o as MTLTextureDescriptor): o.pixelFormat = enumValue(value, MTLPixelFormat.self)
    case (ISO_MTL_TD_WIDTH.rawValue, let o as MTLTextureDescriptor): o.width = int
    case (ISO_MTL_TD_HEIGHT.rawValue, let o as MTLTextureDescriptor): o.height = int
    case (ISO_MTL_TD_DEPTH.rawValue, let o as MTLTextureDescriptor): o.depth = int
    case (ISO_MTL_TD_MIPMAP_LEVEL_COUNT.rawValue, let o as MTLTextureDescriptor): o.mipmapLevelCount = int
    case (ISO_MTL_TD_SAMPLE_COUNT.rawValue, let o as MTLTextureDescriptor): o.sampleCount = int
    case (ISO_MTL_TD_ARRAY_LENGTH.rawValue, let o as MTLTextureDescriptor): o.arrayLength = int
    case (ISO_MTL_TD_RESOURCE_OPTIONS.rawValue, let o as MTLTextureDescriptor): o.resourceOptions = MTLResourceOptions(rawValue: UInt(truncatingIfNeeded: value))
    case (ISO_MTL_TD_CPU_CACHE_MODE.rawValue, let o as MTLTextureDescriptor): o.cpuCacheMode = enumValue(value, MTLCPUCacheMode.self)
    case (ISO_MTL_TD_STORAGE_MODE.rawValue, let o as MTLTextureDescriptor): o.storageMode = enumValue(value, MTLStorageMode.self)
    case (ISO_MTL_TD_HAZARD_TRACKING_MODE.rawValue, let o as MTLTextureDescriptor): o.hazardTrackingMode = enumValue(value, MTLHazardTrackingMode.self)
    case (ISO_MTL_TD_USAGE.rawValue, let o as MTLTextureDescriptor): o.usage = MTLTextureUsage(rawValue: UInt(truncatingIfNeeded: value))
    case (ISO_MTL_TD_ALLOW_GPU_OPTIMIZED_CONTENTS.rawValue, let o as MTLTextureDescriptor): o.allowGPUOptimizedContents = bool

    case (ISO_MTL_SD_MIN_FILTER.rawValue, let o as MTLSamplerDescriptor): o.minFilter = enumValue(value, MTLSamplerMinMagFilter.self)
    case (ISO_MTL_SD_MAG_FILTER.rawValue, let o as MTLSamplerDescriptor): o.magFilter = enumValue(value, MTLSamplerMinMagFilter.self)
    case (ISO_MTL_SD_MIP_FILTER.rawValue, let o as MTLSamplerDescriptor): o.mipFilter = enumValue(value, MTLSamplerMipFilter.self)
    case (ISO_MTL_SD_MAX_ANISOTROPY.rawValue, let o as MTLSamplerDescriptor): o.maxAnisotropy = int
    case (ISO_MTL_SD_S_ADDRESS_MODE.rawValue, let o as MTLSamplerDescriptor): o.sAddressMode = enumValue(value, MTLSamplerAddressMode.self)
    case (ISO_MTL_SD_T_ADDRESS_MODE.rawValue, let o as MTLSamplerDescriptor): o.tAddressMode = enumValue(value, MTLSamplerAddressMode.self)
    case (ISO_MTL_SD_R_ADDRESS_MODE.rawValue, let o as MTLSamplerDescriptor): o.rAddressMode = enumValue(value, MTLSamplerAddressMode.self)
    case (ISO_MTL_SD_BORDER_COLOR.rawValue, let o as MTLSamplerDescriptor): o.borderColor = enumValue(value, MTLSamplerBorderColor.self)
    case (ISO_MTL_SD_NORMALIZED_COORDINATES.rawValue, let o as MTLSamplerDescriptor): o.normalizedCoordinates = bool
    case (ISO_MTL_SD_LOD_AVERAGE.rawValue, let o as MTLSamplerDescriptor): o.lodAverage = bool
    case (ISO_MTL_SD_COMPARE_FUNCTION.rawValue, let o as MTLSamplerDescriptor): o.compareFunction = enumValue(value, MTLCompareFunction.self)
    case (ISO_MTL_SD_SUPPORT_ARGUMENT_BUFFERS.rawValue, let o as MTLSamplerDescriptor): o.supportArgumentBuffers = bool

    case (ISO_MTL_STD_COMPARE_FUNCTION.rawValue, let o as MTLStencilDescriptor): o.stencilCompareFunction = enumValue(value, MTLCompareFunction.self)
    case (ISO_MTL_STD_STENCIL_FAILURE_OPERATION.rawValue, let o as MTLStencilDescriptor): o.stencilFailureOperation = enumValue(value, MTLStencilOperation.self)
    case (ISO_MTL_STD_DEPTH_FAILURE_OPERATION.rawValue, let o as MTLStencilDescriptor): o.depthFailureOperation = enumValue(value, MTLStencilOperation.self)
    case (ISO_MTL_STD_DEPTH_STENCIL_PASS_OPERATION.rawValue, let o as MTLStencilDescriptor): o.depthStencilPassOperation = enumValue(value, MTLStencilOperation.self)
    case (ISO_MTL_STD_READ_MASK.rawValue, let o as MTLStencilDescriptor): o.readMask = UInt32(truncatingIfNeeded: value)
    case (ISO_MTL_STD_WRITE_MASK.rawValue, let o as MTLStencilDescriptor): o.writeMask = UInt32(truncatingIfNeeded: value)
    case (ISO_MTL_DSD_DEPTH_COMPARE_FUNCTION.rawValue, let o as MTLDepthStencilDescriptor): o.depthCompareFunction = enumValue(value, MTLCompareFunction.self)
    case (ISO_MTL_DSD_DEPTH_WRITE_ENABLED.rawValue, let o as MTLDepthStencilDescriptor): o.isDepthWriteEnabled = bool

    case (ISO_MTL_CO_FAST_MATH_ENABLED.rawValue, let o as MTLCompileOptions): o.fastMathEnabled = bool
    case (ISO_MTL_CO_LANGUAGE_VERSION.rawValue, let o as MTLCompileOptions): o.languageVersion = enumValue(value, MTLLanguageVersion.self)
    case (ISO_MTL_CO_MATH_MODE.rawValue, let o as MTLCompileOptions):
        guard let mode = MTLMathMode(rawValue: Int(truncatingIfNeeded: value)) else { fatalError("Isomer's Metal: \(value) is no MTLMathMode") }
        o.mathMode = mode
    case (ISO_MTL_CO_PRESERVE_INVARIANCE.rawValue, let o as MTLCompileOptions): o.preserveInvariance = bool

    case (ISO_MTL_VAD_FORMAT.rawValue, let o as MTLVertexAttributeDescriptor): o.format = enumValue(value, MTLVertexFormat.self)
    case (ISO_MTL_VAD_OFFSET.rawValue, let o as MTLVertexAttributeDescriptor): o.offset = int
    case (ISO_MTL_VAD_BUFFER_INDEX.rawValue, let o as MTLVertexAttributeDescriptor): o.bufferIndex = int
    case (ISO_MTL_VBLD_STRIDE.rawValue, let o as MTLVertexBufferLayoutDescriptor): o.stride = int
    case (ISO_MTL_VBLD_STEP_FUNCTION.rawValue, let o as MTLVertexBufferLayoutDescriptor): o.stepFunction = enumValue(value, MTLVertexStepFunction.self)
    case (ISO_MTL_VBLD_STEP_RATE.rawValue, let o as MTLVertexBufferLayoutDescriptor): o.stepRate = int

    case (ISO_MTL_RPD_DEPTH_ATTACHMENT_PIXEL_FORMAT.rawValue, let o as MTLRenderPipelineDescriptor): o.depthAttachmentPixelFormat = enumValue(value, MTLPixelFormat.self)
    case (ISO_MTL_RPD_STENCIL_ATTACHMENT_PIXEL_FORMAT.rawValue, let o as MTLRenderPipelineDescriptor): o.stencilAttachmentPixelFormat = enumValue(value, MTLPixelFormat.self)
    case (ISO_MTL_RPD_RASTER_SAMPLE_COUNT.rawValue, let o as MTLRenderPipelineDescriptor): o.rasterSampleCount = int
    case (ISO_MTL_RPD_ALPHA_TO_COVERAGE_ENABLED.rawValue, let o as MTLRenderPipelineDescriptor): o.isAlphaToCoverageEnabled = bool
    case (ISO_MTL_RPD_ALPHA_TO_ONE_ENABLED.rawValue, let o as MTLRenderPipelineDescriptor): o.isAlphaToOneEnabled = bool
    case (ISO_MTL_RPD_RASTERIZATION_ENABLED.rawValue, let o as MTLRenderPipelineDescriptor): o.isRasterizationEnabled = bool
    case (ISO_MTL_RPD_INPUT_PRIMITIVE_TOPOLOGY.rawValue, let o as MTLRenderPipelineDescriptor): o.inputPrimitiveTopology = enumValue(value, MTLPrimitiveTopologyClass.self)
    case (ISO_MTL_RPCAD_PIXEL_FORMAT.rawValue, let o as MTLRenderPipelineColorAttachmentDescriptor): o.pixelFormat = enumValue(value, MTLPixelFormat.self)
    case (ISO_MTL_RPCAD_BLENDING_ENABLED.rawValue, let o as MTLRenderPipelineColorAttachmentDescriptor): o.isBlendingEnabled = bool
    case (ISO_MTL_RPCAD_SOURCE_RGB_BLEND_FACTOR.rawValue, let o as MTLRenderPipelineColorAttachmentDescriptor): o.sourceRGBBlendFactor = enumValue(value, MTLBlendFactor.self)
    case (ISO_MTL_RPCAD_DESTINATION_RGB_BLEND_FACTOR.rawValue, let o as MTLRenderPipelineColorAttachmentDescriptor): o.destinationRGBBlendFactor = enumValue(value, MTLBlendFactor.self)
    case (ISO_MTL_RPCAD_RGB_BLEND_OPERATION.rawValue, let o as MTLRenderPipelineColorAttachmentDescriptor): o.rgbBlendOperation = enumValue(value, MTLBlendOperation.self)
    case (ISO_MTL_RPCAD_SOURCE_ALPHA_BLEND_FACTOR.rawValue, let o as MTLRenderPipelineColorAttachmentDescriptor): o.sourceAlphaBlendFactor = enumValue(value, MTLBlendFactor.self)
    case (ISO_MTL_RPCAD_DESTINATION_ALPHA_BLEND_FACTOR.rawValue, let o as MTLRenderPipelineColorAttachmentDescriptor): o.destinationAlphaBlendFactor = enumValue(value, MTLBlendFactor.self)
    case (ISO_MTL_RPCAD_ALPHA_BLEND_OPERATION.rawValue, let o as MTLRenderPipelineColorAttachmentDescriptor): o.alphaBlendOperation = enumValue(value, MTLBlendOperation.self)
    case (ISO_MTL_RPCAD_WRITE_MASK.rawValue, let o as MTLRenderPipelineColorAttachmentDescriptor): o.writeMask = MTLColorWriteMask(rawValue: UInt(truncatingIfNeeded: value))

    case (ISO_MTL_RPASS_RENDER_TARGET_WIDTH.rawValue, let o as MTLRenderPassDescriptor): o.renderTargetWidth = int
    case (ISO_MTL_RPASS_RENDER_TARGET_HEIGHT.rawValue, let o as MTLRenderPassDescriptor): o.renderTargetHeight = int
    case (ISO_MTL_RPASS_RENDER_TARGET_ARRAY_LENGTH.rawValue, let o as MTLRenderPassDescriptor): o.renderTargetArrayLength = int
    case (ISO_MTL_RPASS_DEFAULT_RASTER_SAMPLE_COUNT.rawValue, let o as MTLRenderPassDescriptor): o.defaultRasterSampleCount = int
    case (ISO_MTL_RPA_LEVEL.rawValue, let o as MTLRenderPassAttachmentDescriptor): o.level = int
    case (ISO_MTL_RPA_SLICE.rawValue, let o as MTLRenderPassAttachmentDescriptor): o.slice = int
    case (ISO_MTL_RPA_DEPTH_PLANE.rawValue, let o as MTLRenderPassAttachmentDescriptor): o.depthPlane = int
    case (ISO_MTL_RPA_RESOLVE_LEVEL.rawValue, let o as MTLRenderPassAttachmentDescriptor): o.resolveLevel = int
    case (ISO_MTL_RPA_RESOLVE_SLICE.rawValue, let o as MTLRenderPassAttachmentDescriptor): o.resolveSlice = int
    case (ISO_MTL_RPA_RESOLVE_DEPTH_PLANE.rawValue, let o as MTLRenderPassAttachmentDescriptor): o.resolveDepthPlane = int
    case (ISO_MTL_RPA_LOAD_ACTION.rawValue, let o as MTLRenderPassAttachmentDescriptor): o.loadAction = enumValue(value, MTLLoadAction.self)
    case (ISO_MTL_RPA_STORE_ACTION.rawValue, let o as MTLRenderPassAttachmentDescriptor): o.storeAction = enumValue(value, MTLStoreAction.self)
    case (ISO_MTL_RPA_CLEAR_STENCIL.rawValue, let o as MTLRenderPassStencilAttachmentDescriptor): o.clearStencil = UInt32(truncatingIfNeeded: value)
    case (ISO_MTL_CBD_RETAINED_REFERENCES.rawValue, let o as MTLCommandBufferDescriptor): o.retainedReferences = bool
    case (ISO_MTL_CBD_ERROR_OPTIONS.rawValue, let o as MTLCommandBufferDescriptor):
        o.errorOptions = MTLCommandBufferErrorOption(rawValue: UInt(truncatingIfNeeded: value))
    default: noProperty(property, handle)
    }
}

@_cdecl("isomer_mtl_get_double")
public func isomer_mtl_get_double(_ handle: IsoObject, _ property: Int32) -> Double {
    switch (UInt32(property), object(handle)) {
    case (ISO_MTL_SD_LOD_MIN_CLAMP.rawValue, let o as MTLSamplerDescriptor): return Double(o.lodMinClamp)
    case (ISO_MTL_SD_LOD_MAX_CLAMP.rawValue, let o as MTLSamplerDescriptor): return Double(o.lodMaxClamp)
    case (ISO_MTL_RPA_CLEAR_RED.rawValue, let o as MTLRenderPassColorAttachmentDescriptor): return o.clearColor.red
    case (ISO_MTL_RPA_CLEAR_GREEN.rawValue, let o as MTLRenderPassColorAttachmentDescriptor): return o.clearColor.green
    case (ISO_MTL_RPA_CLEAR_BLUE.rawValue, let o as MTLRenderPassColorAttachmentDescriptor): return o.clearColor.blue
    case (ISO_MTL_RPA_CLEAR_ALPHA.rawValue, let o as MTLRenderPassColorAttachmentDescriptor): return o.clearColor.alpha
    case (ISO_MTL_RPA_CLEAR_DEPTH.rawValue, let o as MTLRenderPassDepthAttachmentDescriptor): return o.clearDepth
    default: noProperty(property, handle)
    }
}

@_cdecl("isomer_mtl_set_double")
public func isomer_mtl_set_double(_ handle: IsoObject, _ property: Int32, _ value: Double) {
    switch (UInt32(property), object(handle)) {
    case (ISO_MTL_SD_LOD_MIN_CLAMP.rawValue, let o as MTLSamplerDescriptor): o.lodMinClamp = Float(value)
    case (ISO_MTL_SD_LOD_MAX_CLAMP.rawValue, let o as MTLSamplerDescriptor): o.lodMaxClamp = Float(value)
    case (ISO_MTL_RPA_CLEAR_RED.rawValue, let o as MTLRenderPassColorAttachmentDescriptor): o.clearColor.red = value
    case (ISO_MTL_RPA_CLEAR_GREEN.rawValue, let o as MTLRenderPassColorAttachmentDescriptor): o.clearColor.green = value
    case (ISO_MTL_RPA_CLEAR_BLUE.rawValue, let o as MTLRenderPassColorAttachmentDescriptor): o.clearColor.blue = value
    case (ISO_MTL_RPA_CLEAR_ALPHA.rawValue, let o as MTLRenderPassColorAttachmentDescriptor): o.clearColor.alpha = value
    case (ISO_MTL_RPA_CLEAR_DEPTH.rawValue, let o as MTLRenderPassDepthAttachmentDescriptor): o.clearDepth = value
    default: noProperty(property, handle)
    }
}

/// A label or a name as NS::String, made on the fly (autoreleased).
private func autoreleasedString(_ value: String?) -> IsoObject? {
    value.map { autoreleased(IsomerNSString($0)) }
}

@_cdecl("isomer_mtl_get_object")
public func isomer_mtl_get_object(_ handle: IsoObject, _ property: Int32) -> IsoObject? {
    let target = object(handle)
    switch (UInt32(property), target) {
    case (ISO_MTL_LABEL.rawValue, let o as any MTLResource): return autoreleasedString(o.label)
    case (ISO_MTL_LABEL.rawValue, let o as any MTLCommandQueue): return autoreleasedString(o.label)
    case (ISO_MTL_LABEL.rawValue, let o as any MTLCommandBuffer): return autoreleasedString(o.label)
    case (ISO_MTL_LABEL.rawValue, let o as any MTLCommandEncoder): return autoreleasedString(o.label)
    case (ISO_MTL_LABEL.rawValue, let o as any MTLLibrary): return autoreleasedString(o.label)
    case (ISO_MTL_LABEL.rawValue, let o as any MTLFunction): return autoreleasedString(o.label)
    case (ISO_MTL_LABEL.rawValue, let o as any MTLRenderPipelineState): return autoreleasedString(o.label)
    case (ISO_MTL_LABEL.rawValue, let o as any MTLSamplerState): return autoreleasedString(o.label)
    case (ISO_MTL_LABEL.rawValue, let o as any MTLDepthStencilState): return autoreleasedString(o.label)
    case (ISO_MTL_LABEL.rawValue, let o as MTLSamplerDescriptor): return autoreleasedString(o.label)
    case (ISO_MTL_LABEL.rawValue, let o as MTLDepthStencilDescriptor): return autoreleasedString(o.label)
    case (ISO_MTL_LABEL.rawValue, let o as MTLRenderPipelineDescriptor): return autoreleasedString(o.label)
    case (ISO_MTL_DEVICE.rawValue, let o as any MTLResource): return unretained(o.device)
    case (ISO_MTL_DEVICE.rawValue, let o as any MTLCommandQueue): return unretained(o.device)
    case (ISO_MTL_DEVICE.rawValue, let o as any MTLCommandBuffer): return unretained(o.device)
    case (ISO_MTL_DEVICE.rawValue, let o as any MTLCommandEncoder): return unretained(o.device)
    case (ISO_MTL_DEVICE.rawValue, let o as any MTLLibrary): return unretained(o.device)
    case (ISO_MTL_DEVICE.rawValue, let o as any MTLFunction): return unretained(o.device)
    case (ISO_MTL_DEVICE.rawValue, let o as any MTLRenderPipelineState): return unretained(o.device)

    case (ISO_MTL_DEVICE_NAME.rawValue, let o as any MTLDevice): return autoreleasedString(o.name)
    case (ISO_MTL_FUNCTION_NAME.rawValue, let o as any MTLFunction): return autoreleasedString(o.name)
    case (ISO_MTL_COMMAND_BUFFER_ERROR.rawValue, let o as any MTLCommandBuffer):
        return o.error.map { autoreleased(IsomerNSError($0)) }
    case (ISO_MTL_COMMAND_BUFFER_COMMAND_QUEUE.rawValue, let o as any MTLCommandBuffer): return unretained(o.commandQueue)

    case (ISO_MTL_DSD_FRONT_FACE_STENCIL.rawValue, let o as MTLDepthStencilDescriptor): return o.frontFaceStencil.map { unretained($0) }
    case (ISO_MTL_DSD_BACK_FACE_STENCIL.rawValue, let o as MTLDepthStencilDescriptor): return o.backFaceStencil.map { unretained($0) }
    case (ISO_MTL_VD_ATTRIBUTES.rawValue, let o as MTLVertexDescriptor): return unretained(o.attributes)
    case (ISO_MTL_VD_LAYOUTS.rawValue, let o as MTLVertexDescriptor): return unretained(o.layouts)
    case (ISO_MTL_RPD_VERTEX_FUNCTION.rawValue, let o as MTLRenderPipelineDescriptor): return o.vertexFunction.map { unretained($0) }
    case (ISO_MTL_RPD_FRAGMENT_FUNCTION.rawValue, let o as MTLRenderPipelineDescriptor): return o.fragmentFunction.map { unretained($0) }
    case (ISO_MTL_RPD_VERTEX_DESCRIPTOR.rawValue, let o as MTLRenderPipelineDescriptor): return o.vertexDescriptor.map { unretained($0) }
    case (ISO_MTL_RPD_COLOR_ATTACHMENTS.rawValue, let o as MTLRenderPipelineDescriptor): return unretained(o.colorAttachments)
    case (ISO_MTL_RPASS_COLOR_ATTACHMENTS.rawValue, let o as MTLRenderPassDescriptor): return unretained(o.colorAttachments)
    case (ISO_MTL_RPASS_DEPTH_ATTACHMENT.rawValue, let o as MTLRenderPassDescriptor): return o.depthAttachment.map { unretained($0) }
    case (ISO_MTL_RPASS_STENCIL_ATTACHMENT.rawValue, let o as MTLRenderPassDescriptor): return o.stencilAttachment.map { unretained($0) }
    case (ISO_MTL_RPASS_VISIBILITY_RESULT_BUFFER.rawValue, let o as MTLRenderPassDescriptor): return o.visibilityResultBuffer.map { unretained($0) }
    case (ISO_MTL_RPA_TEXTURE.rawValue, let o as MTLRenderPassAttachmentDescriptor): return o.texture.map { unretained($0) }
    case (ISO_MTL_RPA_RESOLVE_TEXTURE.rawValue, let o as MTLRenderPassAttachmentDescriptor): return o.resolveTexture.map { unretained($0) }
    default: noProperty(property, handle)
    }
}

@_cdecl("isomer_mtl_set_object")
public func isomer_mtl_set_object(_ handle: IsoObject, _ property: Int32, _ value: IsoObject?) {
    let target = object(handle)
    // A label is an NS::String; read only where the property is one.
    var label: String? { value.map(string) }
    switch (UInt32(property), target) {
    case (ISO_MTL_LABEL.rawValue, let o as any MTLResource): o.label = label
    case (ISO_MTL_LABEL.rawValue, let o as any MTLCommandQueue): o.label = label
    case (ISO_MTL_LABEL.rawValue, let o as any MTLCommandBuffer): o.label = label
    case (ISO_MTL_LABEL.rawValue, let o as any MTLCommandEncoder): o.label = label
    case (ISO_MTL_LABEL.rawValue, let o as any MTLLibrary): o.label = label
    case (ISO_MTL_LABEL.rawValue, let o as any MTLFunction): o.label = label
    case (ISO_MTL_LABEL.rawValue, let o as MTLSamplerDescriptor): o.label = label
    case (ISO_MTL_LABEL.rawValue, let o as MTLDepthStencilDescriptor): o.label = label
    case (ISO_MTL_LABEL.rawValue, let o as MTLRenderPipelineDescriptor): o.label = label

    case (ISO_MTL_DSD_FRONT_FACE_STENCIL.rawValue, let o as MTLDepthStencilDescriptor):
        o.frontFaceStencil = optionalCast(value, MTLStencilDescriptor.self)
    case (ISO_MTL_DSD_BACK_FACE_STENCIL.rawValue, let o as MTLDepthStencilDescriptor):
        o.backFaceStencil = optionalCast(value, MTLStencilDescriptor.self)
    case (ISO_MTL_RPD_VERTEX_FUNCTION.rawValue, let o as MTLRenderPipelineDescriptor):
        o.vertexFunction = optionalCast(value, (any MTLFunction).self)
    case (ISO_MTL_RPD_FRAGMENT_FUNCTION.rawValue, let o as MTLRenderPipelineDescriptor):
        o.fragmentFunction = optionalCast(value, (any MTLFunction).self)
    case (ISO_MTL_RPD_VERTEX_DESCRIPTOR.rawValue, let o as MTLRenderPipelineDescriptor):
        o.vertexDescriptor = optionalCast(value, MTLVertexDescriptor.self)
    case (ISO_MTL_RPASS_DEPTH_ATTACHMENT.rawValue, let o as MTLRenderPassDescriptor):
        o.depthAttachment = optionalCast(value, MTLRenderPassDepthAttachmentDescriptor.self)
    case (ISO_MTL_RPASS_STENCIL_ATTACHMENT.rawValue, let o as MTLRenderPassDescriptor):
        o.stencilAttachment = optionalCast(value, MTLRenderPassStencilAttachmentDescriptor.self)
    case (ISO_MTL_RPASS_VISIBILITY_RESULT_BUFFER.rawValue, let o as MTLRenderPassDescriptor):
        o.visibilityResultBuffer = optionalCast(value, (any MTLBuffer).self)
    case (ISO_MTL_RPA_TEXTURE.rawValue, let o as MTLRenderPassAttachmentDescriptor):
        o.texture = optionalCast(value, (any MTLTexture).self)
    case (ISO_MTL_RPA_RESOLVE_TEXTURE.rawValue, let o as MTLRenderPassAttachmentDescriptor):
        o.resolveTexture = optionalCast(value, (any MTLTexture).self)
    default: noProperty(property, handle)
    }
}

// MARK: Drawables and layers (QuartzCore)

@_cdecl("isomer_ca_metal_layer_create")
public func isomer_ca_metal_layer_create() -> IsoObject {
    retained(CAMetalLayer())
}

@_cdecl("isomer_ca_metal_layer_device")
public func isomer_ca_metal_layer_device(_ layer: IsoObject) -> IsoObject? {
    cast(layer, CAMetalLayer.self).device.map { unretained($0 as AnyObject) }
}

@_cdecl("isomer_ca_metal_layer_set_device")
public func isomer_ca_metal_layer_set_device(_ layer: IsoObject, _ device: IsoObject?) {
    cast(layer, CAMetalLayer.self).device = optionalCast(device, (any MTLDevice).self)
}

@_cdecl("isomer_ca_metal_layer_pixel_format")
public func isomer_ca_metal_layer_pixel_format(_ layer: IsoObject) -> UInt64 {
    UInt64(cast(layer, CAMetalLayer.self).pixelFormat.rawValue)
}

@_cdecl("isomer_ca_metal_layer_set_pixel_format")
public func isomer_ca_metal_layer_set_pixel_format(_ layer: IsoObject, _ format: UInt64) {
    guard let format = MTLPixelFormat(rawValue: UInt(format)) else {
        fatalError("Isomer's Metal: \(format) is no MTLPixelFormat")
    }
    cast(layer, CAMetalLayer.self).pixelFormat = format
}

@_cdecl("isomer_ca_metal_layer_framebuffer_only")
public func isomer_ca_metal_layer_framebuffer_only(_ layer: IsoObject) -> Bool {
    cast(layer, CAMetalLayer.self).framebufferOnly
}

@_cdecl("isomer_ca_metal_layer_set_framebuffer_only")
public func isomer_ca_metal_layer_set_framebuffer_only(_ layer: IsoObject, _ framebufferOnly: Bool) {
    cast(layer, CAMetalLayer.self).framebufferOnly = framebufferOnly
}

@_cdecl("isomer_ca_metal_layer_drawable_size")
public func isomer_ca_metal_layer_drawable_size(
    _ layer: IsoObject, _ width: UnsafeMutablePointer<Double>?, _ height: UnsafeMutablePointer<Double>?
) {
    let size = cast(layer, CAMetalLayer.self).drawableSize
    width?.pointee = Double(size.width)
    height?.pointee = Double(size.height)
}

@_cdecl("isomer_ca_metal_layer_set_drawable_size")
public func isomer_ca_metal_layer_set_drawable_size(_ layer: IsoObject, _ width: Double, _ height: Double) {
    cast(layer, CAMetalLayer.self).drawableSize = CGSize(width: width, height: height)
}

@_cdecl("isomer_ca_metal_layer_next_drawable")
public func isomer_ca_metal_layer_next_drawable(_ layer: IsoObject) -> IsoObject? {
    cast(layer, CAMetalLayer.self).nextDrawable().map { autoreleased($0 as AnyObject) }
}

@_cdecl("isomer_ca_metal_drawable_texture")
public func isomer_ca_metal_drawable_texture(_ drawable: IsoObject) -> IsoObject {
    unretained(cast(drawable, (any CAMetalDrawable).self).texture as AnyObject)
}

@_cdecl("isomer_ca_metal_drawable_layer")
public func isomer_ca_metal_drawable_layer(_ drawable: IsoObject) -> IsoObject {
    unretained(cast(drawable, (any CAMetalDrawable).self).layer)
}

@_cdecl("isomer_mtl_drawable_present")
public func isomer_mtl_drawable_present(_ drawable: IsoObject) {
    cast(drawable, (any MTLDrawable).self).present()
}

@_cdecl("isomer_mtl_drawable_present_at_time")
public func isomer_mtl_drawable_present_at_time(_ drawable: IsoObject, _ presentationTime: Double) {
    cast(drawable, (any MTLDrawable).self).present(at: presentationTime)
}

@_cdecl("isomer_mtl_drawable_present_after_minimum_duration")
public func isomer_mtl_drawable_present_after_minimum_duration(_ drawable: IsoObject, _ duration: Double) {
    cast(drawable, (any MTLDrawable).self).present(afterMinimumDuration: duration)
}

@_cdecl("isomer_mtl_drawable_id")
public func isomer_mtl_drawable_id(_ drawable: IsoObject) -> UInt64 {
    UInt64(cast(drawable, (any MTLDrawable).self).drawableID)
}

@_cdecl("isomer_mtl_drawable_presented_time")
public func isomer_mtl_drawable_presented_time(_ drawable: IsoObject) -> Double {
    cast(drawable, (any MTLDrawable).self).presentedTime
}

@_cdecl("isomer_mtl_command_buffer_present_drawable")
public func isomer_mtl_command_buffer_present_drawable(_ buffer: IsoObject, _ drawable: IsoObject) {
    cast(buffer, (any MTLCommandBuffer).self).present(cast(drawable, (any MTLDrawable).self))
}

@_cdecl("isomer_mtl_command_buffer_present_drawable_at_time")
public func isomer_mtl_command_buffer_present_drawable_at_time(
    _ buffer: IsoObject, _ drawable: IsoObject, _ presentationTime: Double
) {
    cast(buffer, (any MTLCommandBuffer).self).present(cast(drawable, (any MTLDrawable).self), atTime: presentationTime)
}

@_cdecl("isomer_mtl_command_buffer_present_drawable_after_minimum_duration")
public func isomer_mtl_command_buffer_present_drawable_after_minimum_duration(
    _ buffer: IsoObject, _ drawable: IsoObject, _ duration: Double
) {
    cast(buffer, (any MTLCommandBuffer).self).present(
        cast(drawable, (any MTLDrawable).self), afterMinimumDuration: duration)
}

// MARK: Isomer's own: surfaces, display links and input

@_cdecl("isomer_metal_layer_for_surface")
public func isomer_metal_layer_for_surface(_ surface: Int32) -> IsoObject {
    let layer = CAMetalLayer()
    layer._surface = surface
    layer._refreshMetrics()
    return retained(layer)
}

/// A C display link: CAMetalDisplayLink's updates to a C callback. It holds
/// the link (whose delegate it is, weakly); going, it stops it.
private final class CDisplayLink: NSObject, CAMetalDisplayLinkDelegate {
    let link: CAMetalDisplayLink
    let callback: IsoDisplayLinkCallback
    let context: UnsafeMutableRawPointer?

    init(layer: CAMetalLayer, callback: IsoDisplayLinkCallback, context: UnsafeMutableRawPointer?) {
        link = CAMetalDisplayLink(metalLayer: layer)
        self.callback = callback
        self.context = context
        super.init()
        link.delegate = self
        link.add(to: .main, forMode: .default)
    }

    deinit { link.invalidate() }

    func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
        callback(context, unretained(update.drawable as AnyObject), update.targetTimestamp,
                 update.targetPresentationTimestamp)
    }
}

@_cdecl("isomer_display_link_create")
public func isomer_display_link_create(
    _ layer: IsoObject?, _ callback: IsoDisplayLinkCallback?, _ context: UnsafeMutableRawPointer?
) -> IsoObject? {
    guard let layer, let callback else { return nil }
    return retained(CDisplayLink(layer: cast(layer, CAMetalLayer.self), callback: callback, context: context))
}

@_cdecl("isomer_display_link_set_paused")
public func isomer_display_link_set_paused(_ link: IsoObject, _ paused: Bool) {
    cast(link, CDisplayLink.self).link.isPaused = paused
}

@_cdecl("isomer_display_link_set_preferred_frame_rate")
public func isomer_display_link_set_preferred_frame_rate(_ link: IsoObject, _ maximum: Float) {
    cast(link, CDisplayLink.self).link.preferredFrameRateRange = CAFrameRateRange(minimum: 0, maximum: maximum)
}

@_cdecl("isomer_display_link_invalidate")
public func isomer_display_link_invalidate(_ link: IsoObject) {
    cast(link, CDisplayLink.self).link.invalidate()
}

/// A C handler's context, released (its `release`) when the handler that
/// holds it goes.
private final class CHandlerContext {
    let context: UnsafeMutableRawPointer?
    let release: IsoSurfaceEventRelease?

    init(context: UnsafeMutableRawPointer?, release: IsoSurfaceEventRelease?) {
        self.context = context
        self.release = release
    }

    deinit { release?(context) }
}

@_cdecl("isomer_surface_set_event_handler")
public func isomer_surface_set_event_handler(
    _ surface: Int32, _ callback: IsoSurfaceEventCallback?, _ context: UnsafeMutableRawPointer?,
    _ release: IsoSurfaceEventRelease?
) {
    guard let callback else {
        IsomerSurfaceInput.setHandler(surface: surface, nil)
        return
    }
    // The context goes with the closure: when the handler is replaced or
    // removed (its surface too), once no call of it is running.
    let owner = CHandlerContext(context: context, release: release)
    IsomerSurfaceInput.setHandler(surface: surface) { event in
        let context = owner.context
        var c = IsoSurfaceEvent()
        switch event {
        case .pointer(let phase, let id, let x, let y, let kind, let buttons, let pressure, let modifiers, let coalesced):
            c.kind = Int32(ISO_SURFACE_EVENT_POINTER.rawValue)
            c.phase = phase.rawValue
            c.id = id
            c.x = x
            c.y = y
            c.pointerKind = kind.rawValue
            c.buttons = buttons
            c.pressure = pressure
            c.modifiers = modifiers.rawValue
            c.coalesced = coalesced
        case .wheel(let deltaX, let deltaY, let x, let y, let modifiers):
            c.kind = Int32(ISO_SURFACE_EVENT_WHEEL.rawValue)
            c.deltaX = deltaX
            c.deltaY = deltaY
            c.x = x
            c.y = y
            c.modifiers = modifiers.rawValue
        }
        withUnsafePointer(to: &c) { callback(context, $0) }
    }
}
