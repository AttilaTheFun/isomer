// The drag repro, Isomer's: a horizontally paged row of six cards, each a
// column of text, an icon, a shaped background and five buttons of a custom
// style, whose offset, scale and opacity all follow one drag. Its twin in
// plain Jetpack Compose is //drag_cards/native_compose; both are measured
// the same way (benchmarks/README.md, "Drag").

import SwiftUI

@main
struct DragCardsApp: App {
    var body: some Scene {
        WindowGroup { DragCardsView() }
    }
}

let cardCount = 6
let cardWidth: CGFloat = 260
let cardSpacing: CGFloat = 20
let pitch = cardWidth + cardSpacing

let cardTitles = ["Morning", "Weather", "Energy", "Alerts", "Clouds", "Night"]
let cardSymbols = ["sun.max.fill", "cloud.fill", "bolt.fill", "bell.fill", "star.fill", "moon.fill"]
let cardColors: [Color] = [
    Color(red: 0.95, green: 0.55, blue: 0.20), Color(red: 0.25, green: 0.55, blue: 0.90),
    Color(red: 0.55, green: 0.35, blue: 0.85), Color(red: 0.90, green: 0.30, blue: 0.40),
    Color(red: 0.20, green: 0.65, blue: 0.55), Color(red: 0.20, green: 0.25, blue: 0.45),
]

struct DragCardsView: View {
    @State private var page = 0
    @State private var drag: CGFloat = 0

    var body: some View {
        // Where the row is scrolled to, in points: the page's, less the drag.
        let position = CGFloat(page) * pitch - drag
        HStack(spacing: cardSpacing) {
            ForEach(0..<cardCount, id: \.self) { index in
                // 0 for the card in the middle, 1 for one a card away.
                let distance = min(abs(CGFloat(index) * pitch - position) / pitch, 1)
                CardView(index: index)
                    .scaleEffect(1 - distance * 0.12)
                    .opacity(1 - distance * 0.45)
            }
        }
        .fixedSize()
        // The row's middle is the screen's: the page's card is brought there.
        .offset(x: CGFloat(cardCount - 1) * pitch / 2 - position)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.96, green: 0.96, blue: 0.97))
        .contentShape(Rectangle())
        .gesture(
            DragGesture()
                .onChanged { value in drag = value.translation.width }
                .onEnded { value in
                    let next = page - Int((value.translation.width / pitch).rounded())
                    withAnimation(.easeOut(duration: 0.25)) {
                        page = max(0, min(cardCount - 1, next))
                        drag = 0
                    }
                }
        )
    }
}

struct CardView: View {
    let index: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: cardSymbols[index])
                    .font(.system(size: 28))
                    .foregroundColor(.white)
                Spacer()
                Text("#\(index + 1)")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white.opacity(0.8))
            }
            Text(cardTitles[index])
                .font(.system(size: 24, weight: .bold))
                .foregroundColor(.white)
            Text("A card of text, an icon and five buttons, all moved by one drag.")
                .font(.system(size: 14))
                .foregroundColor(.white.opacity(0.85))
            ForEach(0..<5, id: \.self) { button in
                Button("Action \(button + 1)") {}
                    .buttonStyle(PillButtonStyle())
            }
        }
        .padding(18)
        .frame(width: cardWidth)
        .background(RoundedRectangle(cornerRadius: 22).fill(cardColors[index]))
    }
}

struct PillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(.black)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Capsule().fill(Color.white.opacity(configuration.isPressed ? 0.6 : 0.9)))
    }
}
