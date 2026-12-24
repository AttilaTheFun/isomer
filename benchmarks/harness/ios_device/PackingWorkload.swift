import IsomerSwiftUICore

enum Workload: String, CaseIterable {
    case article, short, reflow

    @MainActor func view() -> any View {
        if self == .reflow { return Page() }
        return ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(0..<120, id: \.self) { i in
                    Text(self == .short ? "Line \(i) · News" : "Line \(i) · The river and the morning edition.")
                        .font(.system(size: 16, design: .serif))
                }
            }
        }.frame(maxWidth: .infinity)
    }
}

// Same 582 UTF-16 units, exclusion and gesture as the Android comparison.
private struct Page: View {
    private let text = """
    At the first bell the paper is still damp. A sheet lies on the stone, the faint outline of a river visible through the fibres. Clara has one morning to set a page of type around it.

    The river moves. She nudges the map to the left and a word slips across the water, taking the rest of its line along. A gap opens in the next column. She sets a finger on the last word she read.

    Outside, a bicycle rattles over the cobbles. The printer is two streets away. Clara picks up the sheet, checks the silver line against the window and thinks of a better ending. There is just enough room.
    """
    @GestureState private var drag = CGSize.zero

    var body: some View {
        let y = 130 + drag.height
        let hole = CGRect(x: 134, y: y - 66, width: 132, height: 132)
        ZStack(alignment: .topLeading) {
            TextEditor(text: .constant(text))
                .withTextContainer(columns: 1, spacing: 28, lineHeight: 25, excluding: [.ellipse(hole)])
                .font(.system(size: 17, design: .serif))
                .frame(width: 350, height: 560)
            Circle()
                .fill(RadialGradient(colors: [.white, .blue], center: UnitPoint(x: 0.35, y: 0.28),
                                     startRadius: 4, endRadius: 72.8))
                .frame(width: 112, height: 112)
                .gesture(DragGesture(minimumDistance: 2).updating($drag) { value, offset, _ in
                    offset = value.translation
                })
                .offset(x: 144, y: y - 56)
        }
        .frame(width: 350, height: 560)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.white).foregroundColor(.black)
    }
}
