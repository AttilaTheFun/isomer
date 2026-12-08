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

var pixels = [UInt8](repeating: 0, count: 64 * 64 * 4)
if let failure = pixels.withUnsafeMutableBufferPointer({ isomer_metal_cpp_render_check($0.baseAddress) }) {
    check(false, "render", String(cString: failure))
} else {
    func pixel(_ x: Int, _ y: Int) -> [UInt8] { Array(pixels[(y * 64 + x) * 4..<(y * 64 + x) * 4 + 4]) }
    check(pixel(16, 32) == [255, 0, 0, 255], "render: left half red", "\(pixel(16, 32))")
    check(pixel(48, 32) == [0, 0, 255, 255], "render: right half the clear color", "\(pixel(48, 32))")
}

if let failure = isomer_metal_cpp_ownership_check() {
    check(false, "ownership", String(cString: failure))
} else {
    check(true, "ownership: retain, release, autorelease pools, SharedPtr, labels")
}
exit(failed ? 1 : 0)
