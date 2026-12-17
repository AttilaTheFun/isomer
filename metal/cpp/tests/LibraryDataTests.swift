// Libraries from data, URLs and paths through the metal-cpp-compatible
// headers (LibraryData.cpp): MSL source loads, a .metallib and bytes that
// aren't text are refused saying to ship the source. A backend of the
// test's own stands for the GPU, which making a library doesn't use.

import Foundation
import IsomerMetal
import Metal
import MetalCppLibraryDataCheck
import Testing

/// Performs nothing: libraries need no GPU.
final class NoGPUBackend: MetalBackend {
    var name: String { "no GPU" }
    var performsAtOnce: Bool { true }
    func perform(_ commands: [UInt8], completion: ((MetalReadback) -> Void)?) { completion?(MetalReadback()) }
    func drawableSize(surface: Int32) -> (width: Int, height: Int)? { nil }
}

@Suite struct LibraryDataTests {
    @Test func librariesFromDataURLsAndPathsThroughTheHeaders() {
        currentMetalBackend = NoGPUBackend()
        let directory = ProcessInfo.processInfo.environment["TEST_TMPDIR"] ?? FileManager.default.temporaryDirectory.path
        let failure = isomer_metal_cpp_library_data_check(directory).map { String(cString: $0) }
        #expect(failure == nil, "\(failure ?? "")")
    }
}
