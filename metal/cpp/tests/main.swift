// Runs the C++ checks (Triangle.cpp) on the OpenGL ES backend in a headless
// context; exits non-zero if one fails.

import IsomerMetal
import IsomerMetalGLES
import Metal
import MetalCppCheck

#if canImport(Glibc)
import Glibc
#endif

if let problem = makeHeadlessContext() {
    print("FAIL \(problem)")
    exit(1)
}
currentMetalBackend = GLESMetalBackend()
var failed = false

func check(_ ok: Bool, _ name: String, _ detail: String = "") {
    print(ok ? "PASS \(name)" : "FAIL \(name) \(detail)")
    if !ok { failed = true }
}

/// What the render check answered (OpenGL ES completes as it commits, so
/// before the call returns).
final class RenderResult {
    let pixels = UnsafeMutablePointer<UInt8>.allocate(capacity: 64 * 64 * 4)
    var answered = false
    var failure: String?
}
let result = RenderResult()
isomer_metal_cpp_render_check(result.pixels, { context, failure in
    let result = Unmanaged<RenderResult>.fromOpaque(context!).takeUnretainedValue()
    result.answered = true
    result.failure = failure.map { String(cString: $0) }
}, Unmanaged.passUnretained(result).toOpaque())
if !result.answered {
    check(false, "render", "the frame didn't complete before the check returned")
} else if let failure = result.failure {
    check(false, "render", failure)
} else {
    func pixel(_ x: Int, _ y: Int) -> [UInt8] { (0..<4).map { result.pixels[(y * 64 + x) * 4 + $0] } }
    check(pixel(16, 32) == [255, 0, 0, 255], "render: left half red", "\(pixel(16, 32))")
    check(pixel(48, 32) == [0, 0, 255, 255], "render: right half the clear color", "\(pixel(48, 32))")
}

if let failure = isomer_metal_cpp_ownership_check() {
    check(false, "ownership", String(cString: failure))
} else {
    check(true, "ownership: retain, release, autorelease pools, SharedPtr, labels")
}
if let failure = isomer_metal_cpp_function_constant_check() {
    check(false, "function constants", String(cString: failure))
} else {
    check(true, "function constants: unspecialized, wrong and unsupported types fail, naming the constant")
}
exit(failed ? 1 : 0)
