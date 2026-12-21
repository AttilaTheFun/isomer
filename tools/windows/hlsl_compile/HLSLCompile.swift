// HLSL to Shader Model 5 bytecode, as fxc writes it, through D3DCompile:
//
//   hlsl-compile <profile> <source.hlsl> <out.cso>
//
// The entry point is `main` and no flags are given (fxc's defaults). CI runs
// it under Wine, whose D3DCompile is vkd3d-shader's HLSL compiler, to make
// the bytecode the Direct3D pixel checks load
// (//metal/isomer_metal/tests:renderer_pixels).

import WinSDK
import WinSDK.DirectX.D3DCompiler
import WinSDK.DirectX.Direct3D11  // ID3D10Blob (d3dcommon.h, which it includes first)

/// ucrt's stderr is a macro, which Swift doesn't import.
let standardError = __acrt_iob_func(2)

func read(_ path: String) -> [UInt8]? {
    guard let file = fopen(path, "rb") else { return nil }
    defer { fclose(file) }
    var bytes: [UInt8] = []
    var chunk = [UInt8](repeating: 0, count: 1 << 16)
    while true {
        let count = fread(&chunk, 1, chunk.count, file)
        if count == 0 { break }
        bytes += chunk[0..<count]
    }
    return bytes
}

func fail(_ message: String) -> Never {
    fputs(message + "\n", standardError)
    exit(1)
}

@main
enum HLSLCompile {
    static func main() {
        let arguments = CommandLine.arguments
        guard arguments.count == 4 else {
            fputs("usage: hlsl-compile <profile> <source.hlsl> <out.cso>\n", standardError)
            exit(2)
        }
        let (profile, sourcePath, outPath) = (arguments[1], arguments[2], arguments[3])
        guard let source = read(sourcePath), !source.isEmpty else { fail("no HLSL at \(sourcePath)") }
        var code: UnsafeMutablePointer<ID3D10Blob>?
        var errors: UnsafeMutablePointer<ID3D10Blob>?
        let result = source.withUnsafeBytes { bytes in
            D3DCompile(bytes.baseAddress, SIZE_T(bytes.count), sourcePath, nil, nil, "main", profile, 0, 0, &code, &errors)
        }
        if let errors {
            let blob = errors.pointee.lpVtbl.pointee
            if let text = blob.GetBufferPointer(errors) {
                fwrite(text, 1, Int(blob.GetBufferSize(errors)), standardError)
            }
            _ = blob.Release(errors)
        }
        guard result >= 0, let code else {
            fail("D3DCompile \(sourcePath) (\(profile)) failed: HRESULT \(String(UInt32(bitPattern: result), radix: 16))")
        }
        let blob = code.pointee.lpVtbl.pointee
        defer { _ = blob.Release(code) }
        guard let out = fopen(outPath, "wb") else { fail("can't write \(outPath)") }
        let size = Int(blob.GetBufferSize(code))
        let written = fwrite(blob.GetBufferPointer(code), 1, size, out)
        if fclose(out) != 0 || written != size { fail("can't write \(outPath)") }
    }
}
