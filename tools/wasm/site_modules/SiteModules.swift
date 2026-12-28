// The modules a web site's pages import, read from their text: what
// site_imports_check (every import is in the site) and site_preload (the page
// names them ahead) walk a site by. The expressions were site_imports_test.py's
// until 0.54, Python's `re` read by ICU's.
package import Foundation

package func pattern(_ text: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
    // The expressions are this file's own: a bad one is a bug here.
    try! NSRegularExpression(pattern: text, options: options)
}

package let staticImport = pattern(
    #"(?:^|[;\s}])(?:import|export)\s*(?:[^'"()]*?\sfrom\s*)?['"](\.{1,2}/[^'"]+)['"]"#, [.anchorsMatchLines])
package let dynamicImport = pattern(#"(?:import\s*\(\s*|new\s+URL\s*\(\s*)['"](\.{1,2}/[^'"]+)['"]"#)
package let scriptSource = pattern(#"<script\b[^>]*\bsrc\s*=\s*['"]([^'"]+)['"]"#, [.caseInsensitive])
package let inlineModule = pattern(
    #"<script\b[^>]*type\s*=\s*['"]module['"][^>]*>(.*?)</script>"#, [.caseInsensitive, .dotMatchesLineSeparators])
package let comments = pattern(#"/\*.*?\*/|(?<![:'"\\])//[^\n]*"#, [.dotMatchesLineSeparators])
package let scheme = pattern(#"^[a-z]+:|^//"#)

/// The first group of each match (Python's `findall` of a one-group pattern).
package func findAll(_ expression: NSRegularExpression, _ text: String) -> [String] {
    let range = NSRange(text.startIndex..., in: text)
    return expression.matches(in: text, range: range).map { match in
        Range(match.range(at: 1), in: text).map { String(text[$0]) } ?? ""
    }
}

/// (specifier, dynamic) pairs a file refers to.
package func references(_ path: String, _ contents: String) -> [(String, Bool)] {
    var text = contents
    var found: [(String, Bool)] = []
    if path.hasSuffix(".html") || path.hasSuffix(".htm") {
        for source in findAll(scriptSource, text) {
            let range = NSRange(source.startIndex..., in: source)
            if scheme.firstMatch(in: source, options: [.anchored], range: range) == nil {
                found.append((source, false))
            }
        }
        text = findAll(inlineModule, text).joined(separator: "\n")
    } else if !(path.hasSuffix(".js") || path.hasSuffix(".mjs")) {
        return found
    }
    text = comments.stringByReplacingMatches(
        in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    found += findAll(staticImport, text).map { ($0, false) }
    found += findAll(dynamicImport, text).map { ($0, true) }
    return found
}

private let relativeImport = pattern(#"\bimport\s*\(\s*["'`](\.{1,2}/[^"'`]+)"#)
private let inlineScript = pattern(
    #"<script\b(?![^>]*\bsrc\s*=)[^>]*>(.*?)</script>"#, [.caseInsensitive, .dotMatchesLineSeparators])

private let baseAddress = pattern(#"<base\b[^>]*\bhref\s*=\s*["']([^"']*)["']"#, [.caseInsensitive])

/// An `import(…)` of a page's own script that Safari takes from beside the
/// page, whatever its `<base>` says (WebKit bug 201692): the script stops
/// there. An `import` at the top of the script is right everywhere.
package struct BesidePage {
    package let description: String
    /// Whether it is another address for certain: a `<base>` that isn't
    /// relative may be where the site is served from.
    package let isCertain: Bool

    /// The first one of `html`, a page at `path` in its site; nil where the
    /// `<base>` changes nothing.
    package init?(_ html: String, at path: String) {
        let script = findAll(inlineScript, html).joined(separator: "\n")
        let code = comments.stringByReplacingMatches(
            in: script, range: NSRange(script.startIndex..., in: script), withTemplate: "")
        guard let base = findAll(baseAddress, html).first, let address = findAll(relativeImport, code).first else { return nil }
        isCertain = !base.hasPrefix("/") && !base.contains(":")
        if isCertain {
            let folder = joined(directory(path), bare(base).lastIndex(of: "/").map { String(base[...$0]) } ?? "")
            guard normalized(joined(folder, address)) != normalized(joined(directory(path), address)) else { return nil }
        }
        description = #"\#(path): Safari doesn't use the page's <base> for import("\#(address)"), and never loads it: "#
            + #"import it at the top of the script (import { … } from "\#(address)")"#
    }
}

/// Python's os.path.normpath of a relative or absolute POSIX path.
package func normalized(_ path: String) -> String {
    let absolute = path.hasPrefix("/")
    var parts: [Substring] = []
    for part in path.split(separator: "/", omittingEmptySubsequences: true) {
        if part == "." { continue }
        if part == ".." {
            if let last = parts.last, last != ".." {
                parts.removeLast()
            } else if !absolute {
                parts.append(part)
            }
            continue
        }
        parts.append(part)
    }
    let joined = parts.joined(separator: "/")
    if absolute {
        // POSIX keeps exactly two leading slashes, as Python does.
        let leading = path.hasPrefix("//") && !path.hasPrefix("///") ? "//" : "/"
        return leading + joined
    }
    return joined.isEmpty ? "." : joined
}

/// Python's os.path.join of two parts (an absolute second part replaces the first).
package func joined(_ base: String, _ part: String) -> String {
    if part.hasPrefix("/") || base.isEmpty { return part }
    return base.hasSuffix("/") ? base + part : base + "/" + part
}

/// Python's os.path.dirname: up to the last slash, without trailing slashes
/// unless it is all slashes.
package func directory(_ path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return "" }
    let head = String(path[...slash])
    if head.allSatisfy({ $0 == "/" }) { return head }
    return String(head.reversed().drop(while: { $0 == "/" }).reversed())
}

package func isFile(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
}

/// A file a specifier names, without its query and fragment.
package func bare(_ specifier: String) -> String {
    String(specifier.prefix { $0 != "?" && $0 != "#" })
}
