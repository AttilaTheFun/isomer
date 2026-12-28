// A page of its own for each address of an app's site: index.html, whose app
// shows what its address asks for (`.onOpenURL`), with the page's own title
// and description, which a search engine and a shared link show.
import Foundation
import SiteModules

struct SitePage: Decodable {
    /// Relative to the site's root, with a trailing slash; "" is the root.
    let path: String
    let title: String
    let description: String
}

struct PageError: Error, CustomStringConvertible {
    let description: String
}

func escaped(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
}

/// `text` with the first match of `expression` replaced, as it is written.
func replacing(_ expression: String, in text: String, with replacement: String) -> String? {
    guard let found = text.range(of: expression, options: [.regularExpression, .caseInsensitive]) else { return nil }
    return text.replacingCharacters(in: found, with: replacement)
}

/// index.html as another page of the site. A page below the root reads its
/// files from there (`<base>`), and its title ends with the site's name, where
/// index.html gives one (`og:site_name`) and the title isn't it already.
func page(_ page: SitePage, from index: String) throws -> String {
    var html = index
    var title = page.title
    if !page.path.isEmpty,
       let tag = index.range(of: #"<meta property="og:site_name" content="[^"]*""#, options: .regularExpression) {
        let name = index[tag].dropFirst(#"<meta property="og:site_name" content=""#.count).dropLast()
        if name != escaped(title) { title += " · " + name }
    }
    func required(_ expression: String, _ replacement: String, _ what: String) throws {
        guard let next = replacing(expression, in: html, with: replacement) else {
            throw PageError(description: "index.html has no \(what) to write for \(page.path.isEmpty ? "the site's root" : page.path)")
        }
        html = next
    }
    try required("<title>[^<]*</title>", "<title>\(escaped(title))</title>", "<title>")
    try required(#"<meta name="description" content="[^"]*""#,
                 #"<meta name="description" content="\#(escaped(page.description))""#, "description")
    for (property, value) in [("og:title", title), ("og:description", page.description)] {
        html = replacing(#"<meta property="\#(property)" content="[^"]*""#, in: html,
                         with: #"<meta property="\#(property)" content="\#(escaped(value))""#) ?? html
    }
    if !page.path.isEmpty {
        if let address = importBesidePage(index) { throw PageError(description: "\(page.path): " + besidePageError(address)) }
        let root = String(repeating: "../", count: page.path.split(separator: "/").count)
        // Before anything the page names by address, its scripts included.
        try required("<head>", "<head>\n  <base href=\"\(root)\">", "<head>")
    }
    return html
}

func writePages(_ list: String, in site: String) throws {
    let pages = try JSONDecoder().decode([SitePage].self, from: Data(contentsOf: URL(fileURLWithPath: list)))
    let path = joined(site, "index.html")
    let index = try String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8)
    for item in pages {
        guard !item.path.hasPrefix("/"), item.path.isEmpty || item.path.hasSuffix("/"), !item.path.contains("..") else {
            throw PageError(description: "a page's path is relative to the site's root and ends with a slash: \(item.path)")
        }
        let file = joined(site, item.path + "index.html")
        guard item.path.isEmpty || !isFile(file) else {
            throw PageError(description: "two files of the site are \(item.path)index.html")
        }
        try FileManager.default.createDirectory(atPath: directory(file), withIntermediateDirectories: true)
        try Data(page(item, from: index).utf8).write(to: URL(fileURLWithPath: file))
    }
}
