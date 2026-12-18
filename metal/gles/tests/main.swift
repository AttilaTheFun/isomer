// Runs the Metal checks (metal/tests/checks) on the OpenGL ES backend in a
// headless context; exits non-zero if one fails.

import IsomerMetal
import IsomerMetalGLES
import Metal
import MetalChecks

#if canImport(Glibc)
import Glibc
#endif

if let problem = makeHeadlessContext() {
    print("FAIL \(problem)")
    exit(1)
}
let backend = GLESMetalBackend()
currentMetalBackend = backend
var failed = false
runMetalChecks(report: { line in
    print(line)
    if line.hasPrefix("FAIL") { failed = true }
})

// What the device says this GPU can do: read from its limits, at least
// OpenGL ES 3.1's minimums, and the device's answers the same.
func check(_ ok: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
    print(ok ? "PASS \(name)" : "FAIL \(name) \(detail())")
    if !ok { failed = true }
}
let capabilities = backend.capabilities
print("capabilities: \(capabilities)")
if let device = MTLCreateSystemDefaultDevice() {
    let threads = device.maxThreadsPerThreadgroup
    check(capabilities.textureSampleCounts.first == 1 && device.supportsTextureSampleCount(1), "capabilities: 1 sample")
    check(capabilities.textureSampleCounts.allSatisfy(device.supportsTextureSampleCount)
        && !device.supportsTextureSampleCount(3), "capabilities: sample counts", "\(capabilities.textureSampleCounts)")
    check(device.maxBufferLength >= 1 << 27, "capabilities: buffer length", "\(device.maxBufferLength)")
    check(device.maxThreadgroupMemoryLength >= 16 << 10, "capabilities: threadgroup memory", "\(device.maxThreadgroupMemoryLength)")
    check(threads.width >= 128 && threads.height >= 128 && threads.depth >= 64, "capabilities: threadgroup size", "\(threads)")
    check(capabilities.maxTotalThreadsPerThreadgroup >= 128, "capabilities: threads", "\(capabilities.maxTotalThreadsPerThreadgroup)")
    check([1, 2, 4, 8, 16, 32, 64, 128, 256].contains(capabilities.bufferOffsetAlignment), "capabilities: offset alignment",
          "\(capabilities.bufferOffsetAlignment)")
    check(!capabilities.baseVertexAndInstance, "capabilities: no base vertex")
    check(device.supportsFamily(.common1) == (capabilities.maxVertexBuffers >= 8 && capabilities.maxFragmentBuffers >= 8)
        && !device.supportsFamily(.common2) && !device.supportsFamily(.apple1), "capabilities: families")
    check(device.readWriteTextureSupport == .tierNone, "capabilities: read-write textures")
} else {
    check(false, "capabilities", "no device")
}
exit(failed ? 1 : 0)
