// Checks that a web site's directory holds every module its pages import
// (defs.bzl's site_imports_test runs it).
//
// A page whose module graph has a missing file does not run at all: the browser
// drops the whole graph and the page stays blank, with the error only in the
// console. (The Playground's "Run on the web" page shipped blank twice that way,
// when the renderer gained an import its site's file list did not name.)
//
//   site_imports_check <site directory> <entry> [<entry> ...] [--optional <path> ...]
//
// Walks from each entry (an .html page or a .js module, relative to the site)
// through the relative imports: `import … from "./x.js"`, `export … from`,
// `import "./x.js"`, `import("./x.js")`, `new URL("./x.js", import.meta.url)`
// and an html page's `<script src>`. Anything not found fails the test, unless
// it is imported dynamically and named by --optional (a module a page loads
// only in a configuration this site is not).
import Foundation
import SiteModules

var arguments = Array(CommandLine.arguments)
var optional = Set<String>()
if let at = arguments.firstIndex(of: "--optional") {
    optional = Set(arguments[(at + 1)...])
    arguments = Array(arguments[..<at])
}
guard arguments.count >= 2 else {
    FileHandle.standardError.write(Data("usage: site_imports_check <site directory> <entry>... [--optional <path>...]\n".utf8))
    exit(2)
}
let site = arguments[1]
var queue = Array(arguments.dropFirst(2))
var seen = Set<String>()
struct Missing: Hashable {
    let target: String
    let importer: String
    let dynamic: Bool
}
var missing = Set<Missing>()
while let relative = queue.popLast() {
    if seen.contains(relative) { continue }
    seen.insert(relative)
    let path = joined(site, relative)
    guard isFile(path), let data = FileManager.default.contents(atPath: path) else {
        missing.insert(Missing(target: relative, importer: "an entry of the test", dynamic: false))
        continue
    }
    // Undecodable bytes read as U+FFFD, as Python's errors="replace".
    let text = String(decoding: data, as: UTF8.self)
    for (specifier, dynamic) in references(relative, text) {
        let target = normalized(joined(directory(relative), bare(specifier)))
        if target.hasPrefix("..") { continue }  // outside the site: another origin path, not ours to check
        if isFile(joined(site, target)) {
            queue.append(target)
        } else if !(dynamic && optional.contains(target)) {
            missing.insert(Missing(target: target, importer: relative, dynamic: dynamic))
        }
    }
}
if !missing.isEmpty {
    print("The site is missing files its pages import (the page would be blank):")
    // In Python's tuple order: target, importer, then static before dynamic.
    let ordered = missing.sorted {
        if $0.target != $1.target { return $0.target.utf8.lexicographicallyPrecedes($1.target.utf8) }
        if $0.importer != $1.importer { return $0.importer.utf8.lexicographicallyPrecedes($1.importer.utf8) }
        return !$0.dynamic && $1.dynamic
    }
    for item in ordered {
        print("  \(item.target), imported\(item.dynamic ? " dynamically" : "") by \(item.importer)")
    }
    print("Add them to the site's file list.")
    exit(1)
}
print("\(seen.count) files checked, every import is in the site")
