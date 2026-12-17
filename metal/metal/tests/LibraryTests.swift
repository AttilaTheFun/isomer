// Isomer's Metal's libraries, with no GPU: made from data and from a file
// (MSL source; a .metallib refused, saying to ship the source), and function
// constants: halves and vectors taken, a type not taken failing only where
// it's used, and each set of values translated once.

import Foundation
import IsomerMetal
import Metal
import Testing

/// Performs nothing: libraries and functions need no GPU.
final class NoGPUBackend: MetalBackend {
    var name: String { "no GPU" }
    var performsAtOnce: Bool { true }
    func perform(_ commands: [UInt8], completion: ((MetalReadback) -> Void)?) { completion?(MetalReadback()) }
    func drawableSize(surface: Int32) -> (width: Int, height: Int)? { nil }
}

private func makeDevice() throws -> any MTLDevice {
    currentMetalBackend = NoGPUBackend()
    return try #require(MTLCreateSystemDefaultDevice())
}

private let triangleSource = """
    #include <metal_stdlib>
    using namespace metal;
    vertex float4 tri_v(uint id [[vertex_id]]) { return float4(float(id), 0.0, 0.0, 1.0); }
    fragment float4 tri_f() { return float4(1.0, 0.0, 0.0, 1.0); }
    """

private let constantsSource = """
    #include <metal_stdlib>
    using namespace metal;
    constant bool useTint [[function_constant(0)]];
    constant float4 tint [[function_constant(1)]];
    constant half gain [[function_constant(2)]];
    constant half4 glow [[function_constant(3)]];
    constant int2 tiles [[function_constant(4)]];
    constant uint3 sizes [[function_constant(5)]];
    constant bool2 flips [[function_constant(6)]];
    constant float3 fog [[function_constant(7)]];
    // Unused, of types Isomer's Metal doesn't take: no error.
    constant short unusedShort [[function_constant(8)]];
    constant float3x3 unusedMatrix [[function_constant(9)]];
    // Used where defined, of a type not taken.
    constant ushort steps [[function_constant(10)]];
    fragment float4 lit_f() {
        float4 c = float4(float(gain)) * float4(glow) + float4(float2(tiles), float(sizes.z), 1.0);
        if (flips.y) { c = c.yxzw; }
        if (useTint) { c = c * tint + float4(fog, 0.0); }
        return c;
    }
    fragment float4 steps_f() {
        if (is_function_constant_defined(steps)) { return float4(float(steps)); }
        return float4(0.5);
    }
    """

private func message(_ error: any Error) -> String {
    (error as? MTLLibraryError)?.userInfo["NSLocalizedDescription"] as? String ?? "\(error)"
}

private let refusal = "a .metallib can't be loaded off Apple's platforms; ship the MSL source"

/// Every constant lit_f uses, given; `useTint` by name, the rest by index.
private func litValues(useTint: Bool = true, gainBits: UInt16 = 0x3E00) -> MTLFunctionConstantValues {
    let values = MTLFunctionConstantValues()
    var tint = useTint
    values.setConstantValue(&tint, type: .bool, withName: "useTint")
    var tintValue: [Float] = [1, 0.5, 0.25, 1]
    values.setConstantValue(&tintValue, type: .float4, index: 1)
    var gain = gainBits  // 1.5
    values.setConstantValue(&gain, type: .half, index: 2)
    var glow: [UInt16] = [0x3C00, 0x3800, 0x3400, 0x0000]  // 1, 0.5, 0.25, 0
    values.setConstantValue(&glow, type: .half4, index: 3)
    var tiles: [Int32] = [4, -3]
    values.setConstantValue(&tiles, type: .int2, index: 4)
    var sizes: [UInt32] = [8, 4, 2, 0]  // a uint3 takes a uint4's 16 bytes
    values.setConstantValue(&sizes, type: .uint3, index: 5)
    var flips: [UInt8] = [0, 1]
    values.setConstantValue(&flips, type: .bool2, index: 6)
    var fog: [Float] = [0.5, 0.25, 0.125, 0]
    values.setConstantValue(&fog, type: .float3, index: 7)
    return values
}

@Suite(.serialized) struct LibraryTests {
    // MARK: Libraries from data and files

    @Test func aLibraryFromDataIsMadeFromItsSource() throws {
        let device = try makeDevice()
        let data = Array(triangleSource.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        let library = try device.makeLibrary(data: data)
        #expect(library.functionNames == ["tri_f", "tri_v"])
        #expect(library.makeFunction(name: "tri_v") != nil)
    }

    @Test func aLibraryFromFoundationsDataOrBytes() throws {
        let device = try makeDevice()
        #expect(try device.makeLibrary(data: Data(triangleSource.utf8)).functionNames == ["tri_f", "tri_v"])
        #expect(try device.makeLibrary(data: Array(triangleSource.utf8)).functionNames == ["tri_f", "tri_v"])
    }

    @Test func aCStringsTerminatorIsNotPartOfTheSource() throws {
        let device = try makeDevice()
        let data = Array(triangleSource.utf8CString.map { UInt8(bitPattern: $0) }).withUnsafeBytes { DispatchData(bytes: $0) }
        #expect(try device.makeLibrary(data: data).functionNames == ["tri_f", "tri_v"])
    }

    @Test func aLibraryFromAFileIsMadeFromItsSource() throws {
        let device = try makeDevice()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("isomer-library-\(UUID().uuidString).metal")
        try Data(triangleSource.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let library = try device.makeLibrary(URL: url)
        #expect(library.functionNames == ["tri_f", "tri_v"])
    }

    @Test func aFileThatIsntThereIsFileNotFound() throws {
        let device = try makeDevice()
        let url = URL(fileURLWithPath: "/nonexistent/isomer/shaders.metallib")
        #expect {
            try device.makeLibrary(URL: url)
        } throws: { error in
            (error as? MTLLibraryError)?.code == .fileNotFound && message(error).contains("/nonexistent/isomer/shaders.metallib")
        }
    }

    @Test func aMetallibIsRefusedSayingToShipTheSource() throws {
        let device = try makeDevice()
        // A .metallib's header: "MTLB", then its version and offsets.
        let metallib: [UInt8] = Array("MTLB".utf8) + [0x01, 0x80, 0x02, 0x00, 0x07, 0x00, 0x00, 0x81, 0xff, 0x00]
        let data = metallib.withUnsafeBytes { DispatchData(bytes: $0) }
        #expect {
            try device.makeLibrary(data: data)
        } throws: { error in
            (error as? MTLLibraryError)?.code == .unsupported && message(error).contains(".metallib")
                && message(error).contains(refusal)
        }
        // From a file too.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("isomer-library-\(UUID().uuidString).metallib")
        try Data(metallib).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect {
            try device.makeLibrary(URL: url)
        } throws: { error in
            message(error).contains(refusal)
        }
    }

    @Test func bytesThatArentTextAreRefused() throws {
        let device = try makeDevice()
        let blob: [UInt8] = [0xff, 0xfe, 0x00, 0x12, 0x80, 0x81, 0xc3]
        let data = blob.withUnsafeBytes { DispatchData(bytes: $0) }
        #expect {
            try device.makeLibrary(data: data)
        } throws: { error in
            (error as? MTLLibraryError)?.code == .unsupported && message(error).contains("isn't Metal Shading Language source")
                && message(error).contains(refusal)
        }
        #expect(throws: MTLLibraryError.self) { try device.makeLibrary(data: DispatchData.empty) }
    }

    @Test func textThatIsntMSLFailsToCompile() throws {
        let device = try makeDevice()
        let data = Array("this is not a shader {".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        #expect {
            try device.makeLibrary(data: data)
        } throws: { error in
            (error as? MTLLibraryError)?.code == .compileFailure
        }
    }

    // MARK: Function constants

    @Test func halvesAndVectorsAreTakenAndUnusedConstantsOfOtherTypesDontFail() throws {
        let device = try makeDevice()
        let library = try device.makeLibrary(source: constantsSource, options: nil)
        #expect(library.functionNames == ["lit_f", "steps_f"])
        let function = try library.makeFunction(name: "lit_f", constantValues: litValues())
        #expect(function.name == "lit_f")
    }

    @Test func valuesAreReadAsTheirTypesLayThemOut() throws {
        // A value of the wrong type is an error that says what was read.
        let device = try makeDevice()
        let library = try device.makeLibrary(source: constantsSource, options: nil)
        let values = litValues()
        var asHalf3: [UInt16] = [0x3E00, 0xC000, 0x3400, 0]  // 1.5, -2, 0.25
        values.setConstantValue(&asHalf3, type: .half3, index: 7)
        #expect {
            try library.makeFunction(name: "lit_f", constantValues: values)
        } throws: { error in
            message(error).contains("'fog' (index 7) is a float3 but was given a half3 (half3(1.5h, -2.0h, 0.25h))")
        }
        // Consecutive uint3s are 16 bytes apart, as MSL lays them out.
        let shifted = litValues()
        var pairs: [UInt32] = [1, 2, 3, 0, 4, 5, 6, 0]
        shifted.setConstantValues(&pairs, type: .uint3, range: 6..<8)
        #expect {
            try library.makeFunction(name: "lit_f", constantValues: shifted)
        } throws: { error in
            message(error).contains("'flips' (index 6) is a bool2 but was given a uint3 (uint3(1u, 2u, 3u))")
        }
    }

    @Test func aConstantOfATypeNotTakenFailsOnlyWhereItsUsed() throws {
        let device = try makeDevice()
        let library = try device.makeLibrary(source: constantsSource, options: nil)
        // Not given: its guarded use goes.
        _ = try library.makeFunction(name: "steps_f", constantValues: MTLFunctionConstantValues())
        // Given: used, so an error naming it.
        let values = MTLFunctionConstantValues()
        var steps: UInt16 = 3
        values.setConstantValue(&steps, type: .ushort, withName: "steps")
        #expect {
            try library.makeFunction(name: "steps_f", constantValues: values)
        } throws: { error in
            message(error).contains("function constant 'steps' is a ushort, and this function uses it")
        }
        // lit_f doesn't use it: given or not, nothing.
        let lit = litValues()
        lit.setConstantValue(&steps, type: .ushort, withName: "steps")
        _ = try library.makeFunction(name: "lit_f", constantValues: lit)
        // A value of a type not taken for a constant of a type taken is the wrong type.
        let wrong = litValues()
        wrong.setConstantValue(&steps, type: .ushort, index: 2)
        #expect {
            try library.makeFunction(name: "lit_f", constantValues: wrong)
        } throws: { error in
            message(error).contains("'gain' (index 2) is a half but was given a value of MTLDataType.ushort")
        }
    }

    @Test func aFunctionsSpecializationIsTranslatedOnce() throws {
        let device = try makeDevice()
        let library = try device.makeLibrary(source: constantsSource, options: nil)
        let start = MSLTranslator.translationCount
        _ = try library.makeFunction(name: "lit_f", constantValues: litValues())
        #expect(MSLTranslator.translationCount == start + 1)
        // The same values again, in a new MTLFunctionConstantValues: no translation.
        _ = try library.makeFunction(name: "lit_f", constantValues: litValues())
        #expect(MSLTranslator.translationCount == start + 1)
        // The same values given by name rather than by index come to the same.
        let byName = litValues()
        var gain: UInt16 = 0x3E00
        byName.setConstantValue(&gain, type: .half, withName: "gain")
        _ = try library.makeFunction(name: "lit_f", constantValues: byName)
        #expect(MSLTranslator.translationCount == start + 1)
        // Other values: translated, once.
        _ = try library.makeFunction(name: "lit_f", constantValues: litValues(useTint: false))
        _ = try library.makeFunction(name: "lit_f", constantValues: litValues(useTint: false))
        #expect(MSLTranslator.translationCount == start + 2)
        _ = try library.makeFunction(name: "lit_f", constantValues: litValues(gainBits: 0x4000))
        #expect(MSLTranslator.translationCount == start + 3)
        // Another function with values already seen: its own translation.
        _ = try library.makeFunction(name: "steps_f", constantValues: litValues())
        _ = try library.makeFunction(name: "steps_f", constantValues: litValues())
        #expect(MSLTranslator.translationCount == start + 4)
        // The functions made from one translation are each their own.
        let a = try library.makeFunction(name: "lit_f", constantValues: litValues())
        let b = try library.makeFunction(name: "lit_f", constantValues: litValues())
        #expect(a !== b)
        #expect(MSLTranslator.translationCount == start + 4)
    }
}
