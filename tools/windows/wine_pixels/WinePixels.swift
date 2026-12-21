// The Direct3D 11 pixel checks of the Windows build, under Wine on Linux
// (tools/windows/README.md, "Running it on Linux"; docs/metal_gpu_plan.md).
// On Windows they are genrules run by Windows' own WARP and fxc
// (//metal/isomer_metal/tests:renderer_sm5_pixels, //metal/d3d11:renderer_pixels);
// here the same programs run under Wine on Vulkan (Mesa's lavapipe in CI):
//
// 1. the translator (a Linux build) writes the six renderer shaders' HLSL;
// 2. hlsl-compile (Windows, under Wine: Wine's d3dcompiler) compiles each to
//    Shader Model 5 bytecode, as fxc does on Windows;
// 3. renderer_pixels draws with that bytecode, then with the HLSL compiled
//    at run time, then through the native executor's swapchain;
// 4. renderer_check draws through the Swift Metal API and its D3D11 backend.
//
// Each check's own expectations decide; no picture is kept. Wine's Direct3D
// runs on Vulkan (whichever driver the host has; lavapipe in CI): its
// OpenGL renderer draws nothing into a device with no window. Against Windows' WARP, the same programs drew the
// same pixels, but interpolated and blended colours may be one UNORM step
// apart (WARP truncates where Mesa rounds); the checks allow that step only
// where WARP needs it (tools/windows/README.md).
//
//   wine-pixels --translator <translator_check> --hlsl-compile <hlsl_compile.exe>
//               --renderer-pixels <renderer_pixels.exe> --renderer-check <renderer_check.exe>
//               --runtime <dir of the Swift runtime's DLLs> --out <dir> [--wine <wine>]

import Foundation
import WineSession

/// The renderer's shaders, as //metal/isomer_metal/tests:BUILD.bazel's
/// _RENDER_SHADERS names them, in the order renderer_pixels takes them.
let shaders = ["tex_vs", "tex_fs", "color_vs", "color_fs", "rect_vs", "rect_fs"]

struct Options {
    var translator = ""
    var hlslCompile = ""
    var rendererPixels = ""
    var rendererCheck = ""
    var runtime = ""
    var out = ""
    var wine = "wine"

    init(_ arguments: [String]) throws {
        var rest = arguments[...]
        while let argument = rest.popFirst() {
            guard let value = rest.popFirst() else { throw Failure("\(argument) needs a value") }
            switch argument {
            case "--translator": translator = value
            case "--hlsl-compile": hlslCompile = value
            case "--renderer-pixels": rendererPixels = value
            case "--renderer-check": rendererCheck = value
            case "--runtime": runtime = value
            case "--out": out = value
            case "--wine": wine = value
            default: throw Failure("unknown option \(argument)")
            }
        }
        if [translator, hlslCompile, rendererPixels, rendererCheck, runtime, out].contains(where: \.isEmpty) {
            throw Failure("usage: wine-pixels --translator <path> --hlsl-compile <exe> --renderer-pixels <exe> --renderer-check <exe> --runtime <dir> --out <dir> [--wine <wine>]")
        }
    }
}

/// The translator's HLSL for one shader: its standard output alone.
func emitHLSL(_ translator: String, _ shader: String) throws -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: translator)
    process.arguments = ["--emit-hlsl", shader]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.standardError
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0, !data.isEmpty else {
        throw Failure("the translator wrote no HLSL for \(shader)")
    }
    return data
}

func check() throws {
    let options = try Options(Array(CommandLine.arguments.dropFirst()))
    let files = FileManager.default
    let out = URL(fileURLWithPath: options.out)
    try files.createDirectory(at: out, withIntermediateDirectories: true)
    let work = files.temporaryDirectory.appendingPathComponent("wine-pixels-\(UUID().uuidString)")
    let bin = work.appendingPathComponent("bin")
    try files.createDirectory(at: bin, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: work) }

    // The programs and the runtime's DLLs in one folder, Windows' search path.
    for program in [options.hlslCompile, options.rendererPixels, options.rendererCheck] {
        let source = URL(fileURLWithPath: program)
        try files.copyItem(at: source, to: bin.appendingPathComponent(source.lastPathComponent))
    }
    let runtime = URL(fileURLWithPath: options.runtime)
    let dlls = try files.contentsOfDirectory(atPath: runtime.path).filter { $0.lowercased().hasSuffix(".dll") }
    if dlls.isEmpty { throw Failure("no DLLs in \(runtime.path)") }
    for dll in dlls {
        try files.copyItem(at: runtime.appendingPathComponent(dll), to: bin.appendingPathComponent(dll))
    }

    for shader in shaders {
        let hlsl = try emitHLSL(options.translator, shader)
        try hlsl.write(to: bin.appendingPathComponent("\(shader).hlsl"))
        try hlsl.write(to: out.appendingPathComponent("\(shader).hlsl"))
    }

    let wine = try WineSession(work: work, logs: out)
    defer { wine.close() }
    var environment = wine.environment
    environment["WINE_D3D_CONFIG"] = "renderer=vulkan"
    func exe(_ path: String) -> String { URL(fileURLWithPath: path).lastPathComponent }

    for shader in shaders {
        let profile = shader.hasSuffix("_vs") ? "vs_5_0" : "ps_5_0"
        let log = out.appendingPathComponent("hlsl-compile-\(shader).log")
        if try run([options.wine, exe(options.hlslCompile), profile, "\(shader).hlsl", "\(shader).cso"],
                   environment: environment, directory: bin, log: log, timeout: 120) != 0
            || !files.fileExists(atPath: bin.appendingPathComponent("\(shader).cso").path) {
            throw Failure("hlsl-compile failed for \(shader) (\(log.path))")
        }
    }
    print("wine-pixels: six renderer shaders compiled to Shader Model 5 by Wine's d3dcompiler")

    let checks: [(name: String, arguments: [String])] = [
        ("renderer_pixels", [exe(options.rendererPixels)] + shaders.map { "\($0).cso" } + shaders.map { "\($0).hlsl" }),
        ("renderer_check", [exe(options.rendererCheck)]),
    ]
    var failures: [String] = []
    for check in checks {
        let log = out.appendingPathComponent("\(check.name).log")
        let status = try run([options.wine] + check.arguments, environment: environment, directory: bin,
                             log: log, timeout: 300)
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("MESA") {
            print("wine-pixels: \(check.name): \(line)")
        }
        if status != 0 { failures.append("\(check.name) exited \(status) (\(log.path))") }
    }
    if !failures.isEmpty { throw Failure("wine-pixels: " + failures.joined(separator: "; ")) }
    print("wine-pixels: the Direct3D 11 pixel checks passed under Wine (Vulkan: lavapipe on CI)")
}

@main
enum WinePixels {
    static func main() {
        do {
            try check()
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }
}
