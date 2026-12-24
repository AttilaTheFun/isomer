import Isomer
import SwiftUI

@main struct TextFlow: App {
    var body: some Scene { WindowGroup { Spread() } }
}

private struct Spread: View {
    @State private var text = """
    At the first bell the paper is still damp. A sheet lies on the stone, the faint outline of a river visible through the fibres. Clara has one morning to set a page of type around it.

    The river moves. She nudges the map to the left and a word slips across the water, taking the rest of its line along. A gap opens in the next column. She sets a finger on the last word she read.

    Outside, a bicycle rattles over the cobbles. The printer is two streets away. Clara picks up the sheet, checks the silver line against the window and thinks of a better ending. There is just enough room.
    """
    @State private var pages = TextContainerController()
    @State private var selection: TextSelection?
    @State private var origin = CGPoint(x: 200, y: 130)
    @GestureState private var drag = CGSize.zero

    private var status: String {
        guard let selection, case .selection(let range) = selection.indices else {
            return "Drag the sphere or select text to edit."
        }
        let start = range.lowerBound.utf16Offset(in: text)
        let end = range.upperBound.utf16Offset(in: text)
        return range.isEmpty ? "Caret at \(start)" : "Selection from \(start) to \(end)"
    }

    var body: some View {
        let back = pages.canGoBack
        let next = pages.canGoForward
        return GeometryReader { proxy in
            let width = max(120, min(720, proxy.size.width - 40))
            let height = max(120, min(width < 580 ? 560 : 420, proxy.size.height - 142))
            VStack(alignment: .leading, spacing: 14) {
                Text("The morning edition")
                    .font(.system(size: width > 360 ? 32 : 25, weight: .bold, design: .serif))
                Rectangle().fill(Color.black).frame(height: 1)
                document(width: width, height: height)
                if back || next {
                    HStack {
                        Button("Back") { pages.goBack() }.disabled(!back)
                        Spacer()
                        Button("Next") { pages.goForward() }.disabled(!next)
                    }
                } else {
                    Text(status).font(.system(size: 13, design: .monospaced))
                }
            }
            .frame(width: width)
            .frame(width: proxy.size.width, height: proxy.size.height)
            .background(Color(red: 0.98, green: 0.97, blue: 0.94))
            .foregroundColor(.black)
        }
    }

    private func document(width: CGFloat, height: CGFloat) -> some View {
        let r = min(62, min(width, height) * 0.16)
        let x = max(r, min(width - r, origin.x + drag.width))
        let y = max(r, min(height - r, origin.y + drag.height))
        let hole = CGRect(x: x - r - 10, y: y - r - 10, width: 2 * r + 20, height: 2 * r + 20)
        return ZStack(alignment: .topLeading) {
            TextEditor(text: $text, selection: $selection)
                .textContainer(columns: width >= 580 ? 2 : 1, spacing: 28, lineHeight: 25,
                               excluding: [.ellipse(hole)], controller: pages)
                .font(.system(size: 17, design: .serif))
                .frame(width: width, height: height)
            Circle().fill(RadialGradient(colors: [.white, .blue],
                center: UnitPoint(x: 0.35, y: 0.28), startRadius: 4, endRadius: r * 1.3))
                .frame(width: r * 2, height: r * 2)
                .gesture(DragGesture(minimumDistance: 2)
                    .updating($drag) { value, offset, _ in offset = value.translation }
                    .onEnded { value in
                        origin = CGPoint(x: max(r, min(width - r, origin.x + value.translation.width)),
                                         y: max(r, min(height - r, origin.y + value.translation.height)))
                    })
                .accessibilityLabel("Blue sphere")
                .offset(x: x - r, y: y - r)
        }
        .frame(width: width, height: height)
    }
}
