// The symbols as outlines, for a host that draws its own and has no SF
// Symbols: Linux's and Windows'. The drawings are Lucide's, the web's and
// Android's too (tools/symbols writes Table.swift); a module of its own, so
// that no other app carries the table.

package import IsomerSwiftUI

package enum SymbolOutlines {
    /// The outline of the SF Symbol of that name; for a `.fill` the table
    /// lacks, the open one, as on the web and Android.
    package static func named(_ name: String) -> SymbolOutline? {
        if let found = kept[name] { return found }
        let open = name.hasSuffix(".fill") ? String(name.dropLast(5)) : name
        guard let line = lines[name] ?? lines[open] else { return nil }
        // Name, "1" for a filled one, the drawing, what is cut out of it.
        let fields = line.split(separator: "|", omittingEmptySubsequences: false)
        let outline = SymbolOutline(
            lines: SVGPath.lines(fields[2]), filled: fields[1] == "1",
            cut: fields.count > 3 ? SVGPath.lines(fields[3]) : [])
        kept[name] = outline
        return outline
    }

    /// Every name in the table.
    package static var names: [String] { lines.keys.sorted() }

    private static let lines: [String: Substring] = {
        var found: [String: Substring] = [:]
        for line in symbolTable.split(separator: "\n") {
            guard let bar = line.firstIndex(of: "|") else { continue }
            found[String(line[..<bar])] = line
        }
        return found
    }()

    /// Drawn on the main thread alone.
    private nonisolated(unsafe) static var kept: [String: SymbolOutline] = [:]
}
