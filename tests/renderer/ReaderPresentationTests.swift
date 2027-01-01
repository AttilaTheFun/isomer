// What is presented from inside a `GeometryReader`, whose content is built
// once its size is known, after the rest of the page.

import Foundation
import SwiftUI  // IsomerCore, aliased (BUILD.bazel)
import UniformTypeIdentifiers
import IsomerSwiftUI

private struct Note: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    var words = "Hello"
    init() {}
    init(configuration: ReadConfiguration) throws {}
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(words.utf8))
    }
}

private struct Presenting: View {
    let what: String
    @State private var shown = false
    @State private var done = 0
    @State private var count = 0

    @ViewBuilder var presenting: some View {
        let button = VStack { Button("Show") { shown = true }; Text("Done \(done)"); Button("Count \(count)") { count += 1 } }
        switch what {
        case "a sheet": button.sheet(isPresented: $shown) { Text("Inside"); Button("Close") { shown = false; done += 1 } }
        case "an alert": button.alert("Inside", isPresented: $shown) { Button("Close") { done += 1 } }
        default: button.fileExporter(isPresented: $shown, document: Note(), contentType: .data, defaultFilename: "note.txt") { _ in done += 1 }
        }
    }
    var body: some View { presenting }
}

@MainActor
func checkReaderPresentations(_ mock: MockRenderer) {
    let runtime = Runtime.shared
    for what in ["a sheet", "an alert", "a saved file"] {
        for depth in 0 ... 2 {
            let name = "\(what), \(depth) readers deep"
            runtime.installRootView {
                VStack {
                    Text("Top")
                    switch depth {
                    case 0: Presenting(what: what)
                    case 1: GeometryReader { _ in Presenting(what: what) }
                    default: GeometryReader { _ in ScrollView { GeometryReader { _ in Presenting(what: what) } } }
                    }
                }
                .id(name)
            }
            runtime.start(host: StubHost(), width: 390, height: 844)
            // As a renderer does: each frame's tree sent, with its handlers.
            let encoder = FlatTreeEncoder()
            var tree = lastFlatTree(mock, encoder)
            func settle() {
                var n = 0
                repeat {
                    if runtime.wantsFrame { runtime.renderFrame() }
                    tree = lastFlatTree(mock, encoder)
                    runtime.installTreeHandlers(encoder.handlers)
                    n += 1
                } while runtime.wantsFrame && n < 20
            }
            func presented() -> [IsoFlat_Node] { flatNodes(tree) { $0.kind == .presentation } }
            func tap(_ label: String) {
                let found = flatNodes(tree) { $0.tap != nil && countFlatTexts($0, label) == 1 }
                guard let id = found.last?.tap else { return expect(false, "\(name): \(label) is there") }
                runtime.hostViewEvent(id: id, value: "")
                settle()
            }
            settle()
            expect(presented().isEmpty, "\(name): nothing at first")
            for round in 1 ... 2 {
                tap("Show")
                expect(presented().count == 1, "\(name): shown at once, \(presented().count)")
                tap("Count \(round - 1)")
                expect(presented().count == 1, "\(name): and once, as the page changes: \(presented().count)")
                if what == "a saved file" {
                    guard let result = presented().first.flatMap({ param($0, "result") }) else { expect(false, "\(name): where the host answers"); continue }
                    runtime.hostViewEvent(id: result, value: "note.txt")
                    settle()
                } else {
                    tap("Close")
                }
                expect(presented().isEmpty && countFlatTexts(tree, "Done \(round)") == 1, "\(name): gone when it is done")
            }
        }
    }
}

/// The same where the runtime draws the page, as in Linux's window: drawn
/// once a frame, however often the page is drawn.
@MainActor
func checkDrawnReaderPresentations(_ mock: MockRenderer) {
    for what in ["a sheet", "an alert"] {
        let runtime = Runtime.shared, host = StubHost()
        var places: [String: CGPoint] = [:], drawn: [String] = []
        host.onTextCenter = { places[$0] = CGPoint(x: $1, y: $2); drawn.append($0) }
        runtime.installRootView { GeometryReader { _ in ScrollView { Presenting(what: what).frame(height: 300) } }.id("drawn \(what)") }
        runtime.start(host: host, width: 390, height: 844)
        func draw() {
            for _ in 0 ..< 8 {
                places = [:]
                drawn = []
                stubHostNow += 1
                runtime.setNeedsRender()
                runtime.renderFrame()
                runtime.drawTree(root: mock.lastTree!)
            }
        }
        func inside() -> Int { drawn.filter { $0 == "Inside" }.count }
        func tap(_ text: String) {
            guard let at = places[text] else { return expect(false, "\(what): \(text) is drawn: \(places.keys.sorted())") }
            runtime.pointerEvent(kind: 4, x: at.x, y: at.y)
            runtime.pointerEvent(kind: 1, x: at.x, y: at.y)
            draw()
        }
        draw()
        expect(inside() == 0, "\(what), drawn: nothing at first")
        for round in 1 ... 2 {
            tap("Show")
            expect(inside() == 1, "\(what), drawn: shown once, \(inside())")
            tap("Close")
            expect(inside() == 0 && places["Done \(round)"] != nil, "\(what), drawn: and gone, \(inside())")
        }
    }
}
