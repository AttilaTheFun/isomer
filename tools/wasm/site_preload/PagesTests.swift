import Foundation
import SiteModules
import Testing

private let index = """
<!doctype html>
<html>
<head>
  <title>x</title>
  <meta name="description" content="">
  <meta property="og:site_name" content="Isomer">
  <meta property="og:title" content="">
  <meta property="og:description" content="">
</head>
<body></body>
</html>
"""

@Test func aPageBelowTheRootHasABaseAndTheSitesName() throws {
    let html = try page(SitePage(path: "documentation/SwiftUI/", title: "SwiftUI", description: "Views & \"state\""), from: index)
    #expect(html.contains("<head>\n  <base href=\"../../\">"))
    #expect(html.contains("<title>SwiftUI · Isomer</title>"))
    #expect(html.contains(#"<meta name="description" content="Views &amp; &quot;state&quot;""#))
    #expect(html.contains(#"<meta property="og:title" content="SwiftUI · Isomer""#))
    #expect(html.contains(#"<meta property="og:description" content="Views &amp; &quot;state&quot;""#))
}

@Test func theRootHasNoBaseAndItsTitleAlone() throws {
    let html = try page(SitePage(path: "", title: "Isomer: $1 <everywhere>", description: "d"), from: index)
    #expect(!html.contains("<base"))
    #expect(html.contains("<title>Isomer: $1 &lt;everywhere&gt;</title>"))
}

@Test func aPageOfTheSitesNameIsNotNamedTwice() throws {
    let html = try page(SitePage(path: "documentation/Isomer/", title: "Isomer", description: "d"), from: index)
    #expect(html.contains("<title>Isomer</title>"))
}

@Test(arguments: [
    #"const { boot } = await import("./runtime/boot.js");"#,
    "import('../app/runtime/boot.js').then(start)",
]) func aPageSafariCannotStartIsRefused(_ script: String) throws {
    let index = index.replacingOccurrences(of: "<body></body>", with: "<body><script type=\"module\">\(script)</script></body>")
    let error = #expect(throws: PageError.self) { try page(SitePage(path: "a/", title: "A", description: "d"), from: index) }
    #expect(error?.description.hasPrefix("a/index.html: Safari") == true)
    // Without a <base>, Safari finds it.
    _ = try page(SitePage(path: "", title: "A", description: "d"), from: index)
}

@Test(arguments: [
    #"import { boot } from "./runtime/boot.js"; // not import("./runtime/boot.js")"#,
    #"import(new URL("./runtime/boot.js", document.baseURI).href)"#,
]) func anotherImportIsNot(_ script: String) throws {
    let index = index.replacingOccurrences(of: "<body></body>", with: "<body><script type=\"module\">\(script)</script></body>")
    _ = try page(SitePage(path: "a/", title: "A", description: "d"), from: index)
}

@Test(arguments: [
    ("./", "index.html", nil), ("index.html", "index.html", nil), ("../a/", "a/index.html", nil), ("", "index.html", nil),
    ("../", "a/index.html", true), ("app/", "index.html", true), ("/three/", "index.html", false), ("https://a.b/", "index.html", false),
] as [(String, String, Bool?)]) func onlyABaseThatMovesTheImportCounts(_ base: String, _ path: String, _ isCertain: Bool?) {
    let html = "<base href=\"\(base)\"><script type=\"module\">await import(\"./x.js\")</script>"
    #expect(BesidePage(html, at: path)?.isCertain == isCertain)
    #expect(BesidePage(html.replacingOccurrences(of: "href=\"\(base)\"", with: "target=\"_blank\""), at: path) == nil)
}

@Test func anIndexWithNoTitleIsRefused() {
    #expect(throws: PageError.self) {
        try page(SitePage(path: "a/", title: "A", description: "d"), from: "<html><head></head></html>")
    }
}
