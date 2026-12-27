// An app's wasm in parts: app.wasm with what the app's first screen runs, and
// the rest in app.1.wasm, app.2.wasm, … beside it, which the page downloads
// behind that screen (defs.bzl's static_site runs it, last;
// runtime/split_module.js has the page's side of it).
//
//   split --wasm-split <path> --node <path> --prerender <prerender.mjs> <site directory> (<page>... | --pages <JSON>)
//
// The pages are those prerender.mjs is given.
//
// Which functions a first screen runs is found by running it: Binaryen's
// wasm-split writes a copy of the module that notes each function's first
// call, and the prerenderer (tools/wasm/prerender) has each page's app draw
// its first screen with it, for a phone's window, a tablet's and a desktop's,
// light and dark, and what Swift's tasks do only at some timings
// (swift_ffi/swift_ffi/TaskRehearsal.swift), which any page may need as it
// starts. It then uses everything on that screen (a tap, a key, another tab):
// what only that runs is app.1.wasm, the first the page asks for. All else is
// in the parts after it. A function in the wrong part costs a wait, never a
// failure: called before its part is here, it is fetched there and then.
//
// The page may have to compile a part while it waits, which Chrome allows up
// to 8 MB: so the rest is cut into parts of less.
//
// Two splits of one module are two builds (Site.swift): each part says which
// it is of, and the site's addresses get a new stamp.
//
// A module that is small besides its first screen, or that imports its memory
// (a threaded one, whose workers each start it), stays whole.
import Foundation
import WasmToolSupport

let tool = "split"

/// The most code a part has, in bytes.
let partLimit = 7_000_000
/// Code not worth a request of its own.
let leastRest = 1_000_000

/// What every module the web builds may hold (wasm-opt's list, defs.bzl).
let features = [
    "bulk-memory", "extended-const", "multivalue", "mutable-globals", "nontrapping-float-to-int",
    "reference-types", "sign-ext", "simd", "threads",
].map { "--enable-" + $0 }

func run(_ program: String, _ arguments: [String]) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = arguments
    let output = Pipe()
    process.standardOutput = output
    do { try process.run() } catch { fail(tool, "can't run \(program): \(error.localizedDescription)") }
    let text = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        fail(tool, "\((program as NSString).lastPathComponent) \(arguments.first ?? "") failed (\(process.terminationStatus))")
    }
    return String(decoding: text, as: UTF8.self)
}

func contents(_ path: String) -> [UInt8] {
    guard let data = FileManager.default.contents(atPath: path) else { fail(tool, "can't read \(path)") }
    return [UInt8](data)
}

func write(_ bytes: some Sequence<UInt8>, _ path: String) {
    do { try Data(bytes).write(to: URL(fileURLWithPath: path)) } catch {
        fail(tool, "can't write \(path): \(error.localizedDescription)")
    }
}

struct Module {
    let bytes: [UInt8]
    private var at = 8

    /// The size of each function's code, in the module's order.
    private(set) var functionSizes: [Int] = []
    private(set) var importsMemory = false

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
        while at < bytes.count {
            let kind = bytes[at]
            at += 1
            let size = number()
            let end = at + size
            guard end <= bytes.count else { fail(tool, "the module ends early") }
            if kind == 2 { readImports() }
            if kind == 10 {
                functionSizes = (0..<number()).map { _ in
                    let size = number()
                    at += size
                    return size
                }
            }
            at = end
        }
    }

    private mutating func number() -> Int {
        var result = 0, shift = 0
        while true {
            guard at < bytes.count, shift < 64 else { fail(tool, "the module ends early") }
            let byte = bytes[at]
            at += 1
            result |= Int(byte & 0x7F) << shift
            shift += 7
            if byte & 0x80 == 0 { return result }
        }
    }

    private mutating func limits() {
        let flags = number()
        _ = number()
        if flags & 1 != 0 { _ = number() }
    }

    private mutating func readImports() {
        for _ in 0..<number() {
            at += number()
            at += number()
            let kind = bytes[at]
            at += 1
            switch kind {
            case 0: _ = number()
            case 1: at += 1; limits()
            case 2: importsMemory = true; limits()
            case 3: at += 2
            default: fail(tool, "an import of kind \(kind)")
            }
        }
    }
}

/// A module with a custom section more, at its end.
func adding(_ section: String, _ payload: String, to bytes: [UInt8]) -> [UInt8] {
    func leb(_ value: Int) -> [UInt8] {
        var rest = value, out: [UInt8] = []
        repeat {
            out.append(UInt8(rest & 0x7F) | (rest > 0x7F ? 0x80 : 0))
            rest >>= 7
        } while rest > 0
        return out
    }
    let body = leb(section.utf8.count) + Array(section.utf8) + Array(payload.utf8)
    return bytes + [0] + leb(body.count) + body
}

var options: [String: String] = [:]
var paths: [String] = []
var arguments = CommandLine.arguments.dropFirst()
while let argument = arguments.popFirst() {
    if argument == "--pages" { paths += [argument] } else if argument.hasPrefix("--") { options[argument] = arguments.popFirst() } else { paths.append(argument) }
}
guard let splitter = options["--wasm-split"], let node = options["--node"], let prerender = options["--prerender"], paths.count >= 2 else {
    fail(tool, "usage: split --wasm-split <path> --node <path> --prerender <prerender.mjs> <site directory> (<page>... | --pages <JSON>)")
}
let site = paths[0], pages = Array(paths.dropFirst())
let app = site + "/app.wasm"
let whole = contents(app)
let module = Module(whole)
if module.importsMemory { print("split: a threaded module stays whole"); exit(0) }

let files = FileManager.default
let work = NSTemporaryDirectory() + "/isomer-split-\(ProcessInfo.processInfo.globallyUniqueString)"
do { try files.createDirectory(atPath: work, withIntermediateDirectories: true) } catch {
    fail(tool, "can't make \(work): \(error.localizedDescription)")
}

// 1. The first screens, each noting what it runs.
let noting = work + "/noting.wasm"
_ = run(splitter, ["--instrument"] + features + [app, "-o", noting])
_ = run(node, [prerender, "--profile", noting, "\(work)/page", site] + pages)
/// The functions the runs with notes of this name ran, by their number.
func ran(_ name: String) -> Set<Int> {
    let notes = ((try? files.contentsOfDirectory(atPath: work)) ?? []).filter { $0.hasSuffix(".\(name)") }.sorted()
    guard !notes.isEmpty else { fail(tool, "the first screen ran without its notes") }
    _ = run(splitter, ["--merge-profiles"] + features + notes.map { work + "/" + $0 } + ["-o", work + "/ran-" + name])
    // Those that ran, then those that didn't, each by the name wasm-split has
    // for it: its number, in a module that has no names of its own.
    let lines = run(splitter, ["--print-profile=" + work + "/ran-" + name] + features + [app])
        .split(separator: "\n").filter { $0.hasPrefix("+ ") || $0.hasPrefix("- ") }
    guard Set(lines.compactMap { Int($0.dropFirst(2)) }) == Set(module.functionSizes.indices) else {
        fail(tool, "the profile's functions aren't the module's by number: is it stripped of its names?")
    }
    return Set(lines.filter { $0.hasPrefix("+") }.compactMap { Int($0.dropFirst(2)) })
}

// 2. What they didn't run: what using them ran first, then the rest, cut into
//    parts.
let onFirst = ran("first"), next = ran("next")
var parts: [(size: Int, functions: [Int])] = [(0, [])]
for soon in [true, false] {
    for (function, size) in module.functionSizes.enumerated() where !onFirst.contains(function) && next.contains(function) == soon {
        if parts[parts.count - 1].size + size > partLimit || (!soon && parts.count == 1 && !parts[0].functions.isEmpty) {
            parts.append((0, []))
        }
        parts[parts.count - 1].size += size
        parts[parts.count - 1].functions.append(function)
    }
}
parts.removeAll { $0.functions.isEmpty }
let rest = parts.reduce(0) { $0 + $1.size }
if rest < leastRest { print("split: only \(rest) bytes besides the first screen: the module stays whole"); exit(0) }

// 3. The parts, each saying which build it is of.
let manifest = parts.enumerated().map { "\($0.offset + 1)\n" + $0.element.functions.map(String.init).joined(separator: "\n") + "\n" }
    .joined(separator: "\n")
write(manifest.utf8, work + "/manifest")
_ = run(splitter, ["--multi-split"] + features + [
    app, "--manifest=" + work + "/manifest", "--out-prefix=" + work + "/app.", "-o", work + "/app.wasm", "--export-prefix=%", "--quiet",
])
let build = buildID(of: whole, split: manifest)
let list = parts.indices.map { #"{"name":"\#($0 + 1)","file":"app.\#($0 + 1).wasm"}"# }.joined(separator: ",")
let first = adding("isomer.parts", #"{"build":"\#(build)","parts":[\#(list)]}"#, to: contents(work + "/app.wasm"))
write(first, app)
for (index, part) in parts.enumerated() {
    let bytes = contents("\(work)/app.\(index + 1).wasm")
    let functions = Module(bytes).functionSizes
    guard functions.count == part.functions.count else {
        fail(tool, "part \(index + 1) has \(functions.count) functions, not the \(part.functions.count) meant for it")
    }
    write(adding("isomer.parts", #"{"build":"\#(build)"}"#, to: bytes), "\(site)/app.\(index + 1).wasm")
}

// 4. The site's addresses at a stamp of their own.
let texts = (files.enumerator(atPath: site)?.compactMap { $0 as? String } ?? [])
    .filter { $0.hasSuffix(".html") || $0.hasSuffix(".js") }.sorted()
    .map { (path: site + "/" + $0, text: String(decoding: contents(site + "/" + $0), as: UTF8.self)) }
guard let old = texts.lazy.compactMap({ stamp(in: $0.text) }).first else { fail(tool, "the site's addresses have no stamp") }
let new = stamp(old, split: build)
for (path, text) in texts where text.contains("?v=" + old) { write(restamped(text, from: old, to: new).utf8, path) }
try? files.removeItem(atPath: work)
print("split: \(module.functionSizes.count - parts.reduce(0) { $0 + $1.functions.count }) of \(module.functionSizes.count) functions run on the first screen: app.wasm \(whole.count) → \(first.count) bytes, the rest \(parts.map { "\($0.size)" }.joined(separator: ", ")) of code")
