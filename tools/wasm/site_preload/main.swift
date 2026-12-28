// Names what a site's pages load at the top of each page, so the browser asks
// for all of it at once (defs.bzl's static_site runs it, last).
//
// A page's module graph is otherwise found a level at a time (the page, then
// boot.js, then what boot.js imports, ...), and the app's wasm, the largest
// file by far, asked for only when all of that has run. On a slow connection
// each level is another round trip before the download that matters begins.
//
//   site_preload <site directory> [<pages>]
//
// Every .html page at the site's root whose script says `wasmURL: "./x.wasm"`
// gets, before its </head>:
//   <link rel="preload" as="fetch" crossorigin href="./x.wasm">
//   <link rel="modulepreload" href="./runtime/boot.js">   one for each module
// The addresses are the ones the page and its modules use, their `?v=` (the
// cache stamp) included: another address would be another download. `as="fetch"
// crossorigin` is what boot.js's plain `fetch(wasmURL)` matches. Modules
// imported dynamically are left out (a page may never load them), but for a
// page's own `await import("./runtime/boot.js")`, which starts its app; so are
// pages without a wasm of their own to start (webview.html, whose app the
// session names).
//
// `<pages>` (tools/site_docs/defs.bzl's site_pages: a JSON array of `path`,
// `title` and `description`) then gives the site a page of its own at each
// address, all of them index.html with that title and description
// (Pages.swift).
import Foundation
import SiteModules

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("site_preload: \(message)\n".utf8))
    exit(1)
}

guard (2...3).contains(CommandLine.arguments.count) else { fail("usage: site_preload <site directory> [<pages>]") }
let site = CommandLine.arguments[1]

func contents(_ relative: String) -> String? {
    let path = joined(site, relative)
    guard isFile(path), let data = FileManager.default.contents(atPath: path) else { return nil }
    return String(decoding: data, as: UTF8.self)
}

let wasmAddress = pattern(#"\bwasmURL\s*:\s*["'](\./[^"'\s<>&]+\.wasm(?:\?[^"'\s<>&]*)?)["']"#)

/// The modules a page imports, each by the address it is asked for by,
/// relative to the page, nearest first.
func modules(of page: String, _ text: String) -> [String] {
    var addresses: [String] = []
    var seen = Set<String>()
    var level = [(page, text)]
    while !level.isEmpty {
        var next: [(String, String)] = []
        for (importer, text) in level {
            for (specifier, dynamic) in references(importer, text) {
                let target = normalized(joined(directory(importer), bare(specifier)))
                guard !dynamic || (importer == page && target.hasSuffix("runtime/boot.js")) else { continue }
                // A missing file is site_imports_check's to report.
                guard !target.hasPrefix(".."), let source = contents(target) else { continue }
                let address = "./" + target + specifier.dropFirst(bare(specifier).count)
                guard seen.insert(address).inserted else { continue }
                if target.hasSuffix(".js") || target.hasSuffix(".mjs") { addresses.append(address) }
                next.append((target, source))
            }
        }
        level = next
    }
    return addresses
}

let pages: [String]
do {
    pages = try FileManager.default.contentsOfDirectory(atPath: site).filter { $0.hasSuffix(".html") }.sorted()
} catch {
    fail("can't read \(site): \(error)")
}
for page in pages {
    if let error = contents(page).flatMap({ BesidePage($0, at: page) }) {
        if error.isCertain { fail(error.description) }
        FileHandle.standardError.write(Data("site_preload: warning: \(error.description), unless the <base> is the page's own folder\n".utf8))
    }
    guard let text = contents(page), let wasm = findAll(wasmAddress, text).first,
          isFile(joined(site, normalized(bare(wasm)))),
          let end = text.range(of: "</head>", options: .caseInsensitive) else { continue }
    var links = #"  <link rel="preload" as="fetch" crossorigin href="\#(wasm)">"# + "\n"
    for module in modules(of: page, text) {
        links += #"  <link rel="modulepreload" href="\#(module)">"# + "\n"
    }
    let named = text[..<end.lowerBound] + links + text[end.lowerBound...]
    do {
        try Data(named.utf8).write(to: URL(fileURLWithPath: joined(site, page)))
    } catch {
        fail("can't write \(page): \(error)")
    }
}

if CommandLine.arguments.count == 3 {
    do {
        try writePages(CommandLine.arguments[2], in: site)
    } catch {
        fail("\(error)")
    }
}
