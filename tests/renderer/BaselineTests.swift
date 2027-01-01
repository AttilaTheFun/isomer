// Rows aligned by a line of text, for the tests of the renderers that lay them
// out themselves, the web's and Android's: given `--baseline-pages <file>`,
// this writes each row as they get it, a line each (guide|name|what stands on
// the line|its bytes in base64). Each view is marked with its number, the row
// with "row".
//
// What they are checked against was measured on iOS 27.2. The views' first (or
// last) lines of text are one line; of a view with something over it only its
// own words count ("title"). A view without text stands on the line ("box"). A
// symbol stands on it as a capital of its size does, half a capital under its
// middle (its size). The row is as tall as what is over and under the line.
import Foundation
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)

private struct BaselineRow: View {
    let name: String
    let alignment: VerticalAlignment

    static let all: [(name: String, lines: String)] = [
        ("same", "text text"), ("mixed", "text text"), ("one line", "text text"), ("two at most", "text text"),
        ("wrap", "text text box"), ("padding", "text text text"), ("stack", "text text text"), ("space", "text text"),
        ("icon", "12 17 28 44"), ("symbol", "text 34 box"), ("badge", "text title"), ("button", "text text"),
        ("tall", "text text"),
    ]

    private var small: some View { Text("Row").font(.system(size: 17)) }
    private var large: some View { Text("Big").font(.system(size: 34)) }
    private func folder(_ size: CGFloat) -> some View { Image(systemName: "folder").font(.system(size: size)) }

    var body: some View {
        HStack(alignment: alignment, spacing: 8) {
            switch name {
            case "same":
                small.accessibilityIdentifier("0")
                small.accessibilityIdentifier("1")
            case "mixed":
                small.accessibilityIdentifier("0")
                large.accessibilityIdentifier("1")
            case "one line":
                small.lineLimit(1).accessibilityIdentifier("0")
                large.lineLimit(1).accessibilityIdentifier("1")
            case "two at most":
                Text("Line\nTwo\nThree").font(.system(size: 17)).lineLimit(2).accessibilityIdentifier("0")
                large.accessibilityIdentifier("1")
            case "wrap":
                large.accessibilityIdentifier("0")
                Text("Line\nTwo").font(.system(size: 17)).accessibilityIdentifier("1")
                Rectangle().fill(Color.blue).frame(width: 29, height: 33).accessibilityIdentifier("2")
            case "padding":
                small.padding(8).accessibilityIdentifier("0")
                small.frame(width: 82, height: 62).accessibilityIdentifier("1")
                large.accessibilityIdentifier("2")
            case "stack":
                large.accessibilityIdentifier("0")
                VStack(alignment: .leading, spacing: 2) { small; small }.accessibilityIdentifier("1")
                small.accessibilityIdentifier("2")
            case "space":
                small.accessibilityIdentifier("0")
                Spacer(minLength: 4)
                large.accessibilityIdentifier("1")
            case "icon":
                folder(12).accessibilityIdentifier("0")
                folder(17).accessibilityIdentifier("1")
                folder(28).accessibilityIdentifier("2")
                folder(44).accessibilityIdentifier("3")
            case "symbol":
                small.accessibilityIdentifier("0")
                Image(systemName: "star.fill").font(.system(size: 34)).accessibilityIdentifier("1")
                Circle().fill(Color.red).frame(width: 24, height: 24).accessibilityIdentifier("2")
            case "badge":
                small.accessibilityIdentifier("0")
                large.overlay(alignment: .topTrailing) { Text("9").font(.system(size: 9)) }.accessibilityIdentifier("1")
            case "button":
                large.accessibilityIdentifier("0")
                Button("Press") {}.buttonStyle(.plain).accessibilityIdentifier("1")
            default:
                small.accessibilityIdentifier("0")
                large.accessibilityIdentifier("1")
            }
        }
        // (A row in a taller place keeps its views together, in the middle.)
        .frame(height: name == "tall" ? 120 : nil)
        .accessibilityIdentifier("row")
    }
}

@MainActor
func writeBaselinePages(_ mock: MockRenderer, to file: String) {
    var pages = ""
    for (guide, alignment) in [("first", VerticalAlignment.firstTextBaseline), ("last", .lastTextBaseline), ("center", .center)] {
        for (name, lines) in BaselineRow.all {
            Runtime.shared.installRootView { BaselineRow(name: name, alignment: alignment) }
            Runtime.shared.start(host: StubHost(), width: 390, height: 200)
            let tree = mock.lastTree!
            expect(flatNodes(HostFrame(tree).root) { param($0, "alignBaseline") == guide }.count == (guide == "center" ? 0 : 1), "\(name) says its line")
            pages += "\(guide)|\(name)|\(lines)|\(Data(FlatTreeEncoder().encode(root: tree)).base64EncodedString())\n"
        }
    }
    do { try pages.write(toFile: file, atomically: true, encoding: .utf8) } catch { expect(false, "\(error)") }
}
