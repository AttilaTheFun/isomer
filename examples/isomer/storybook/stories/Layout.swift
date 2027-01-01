// Layout: stacks, frames and spacers, padding and backgrounds, grids,
// GeometryReader and ViewThatFits.

import SwiftUI

extension StoryCatalog {
    static let layout = StoryArea(id: "layout", title: "Layout", symbol: "square.grid.2x2", stories: [
        Story(
            "layout.stacks", "Stacks",
            summary: "Views side by side, one above another, and layered, aligned and spaced."
        ) { StacksStory() },
        Story(
            "layout.frames", "Frames and spacers",
            summary: "A view's size, fixed or as wide as it may be; space that pushes its neighbours apart; a line between them."
        ) { FramesStory() },
        Story(
            "layout.dividers", "Dividers",
            summary: "A line across the stack it is in: between rows, as wide as the column; between the views of a row, as tall as the row."
        ) { DividersStory() },
        Story(
            "layout.decoration", "Padding, background, overlay",
            summary: "Space around a view, a view behind it, and a view in front of it at an alignment."
        ) { DecorationStory() },
        Story(
            "layout.grid", "Grid",
            summary: "Rows of cells whose columns line up, sized by their widest cell."
        ) { GridStory() },
        Story(
            "layout.lazygrid", "LazyVGrid",
            summary: "As many columns as fit, each at least a width, filled row by row."
        ) { LazyGridStory() },
        Story(
            "layout.geometry", "GeometryReader",
            summary: "The size a view is offered, read to lay out its content in proportion."
        ) { GeometryStory() },
        Story(
            "layout.thatfits", "ViewThatFits",
            summary: "The first of several layouts that fits the space: a row when there is room, a column when there is not."
        ) { ThatFitsStory() },
        Story(
            "layout.anylayout", "AnyLayout",
            summary: "A stack's layout as a value (HStackLayout, VStackLayout, ZStackLayout): the same views, laid out another way when the layout changes."
        ) { AnyLayoutStory() },
        Story(
            "layout.priority", "Layout priority",
            summary: "Two long lines sharing a row too narrow for both: without a priority they split the room; with .layoutPriority(1) the first keeps its whole line and the other truncates."
        ) { LayoutPriorityStory() },
        Story(
            "layout.centred", "Centred over a wider line",
            summary: "Two cards sharing a row, each a short label centred over a wider number: the label lands half a point off the pixel grid, and stays whole."
        ) { CentredLabelsStory() },
    ])
}

// story: layout.stacks
struct StacksStory: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .bottom, spacing: 8) {
                RoundedRectangle(cornerRadius: 6).fill(Color.red).frame(width: 40, height: 60)
                RoundedRectangle(cornerRadius: 6).fill(Color.green).frame(width: 40, height: 30)
                RoundedRectangle(cornerRadius: 6).fill(Color.blue).frame(width: 40, height: 45)
            }
            VStack(alignment: .trailing, spacing: 4) {
                Text("VStack, trailing")
                Text("aligned").font(.caption)
            }
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 10).fill(Color.purple.opacity(0.25)).frame(width: 140, height: 80)
                Circle().fill(Color.purple).frame(width: 28, height: 28).padding(6)
            }
        }
    }
}
// end story

// story: layout.frames
struct FramesStory: View {
    var body: some View {
        VStack(spacing: 12) {
            Text("width 160, height 44")
                .frame(width: 160, height: 44)
                .background(Color.orange.opacity(0.3))
            Text("maxWidth: .infinity, leading")
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.blue.opacity(0.2))
            Divider()
            HStack {
                Text("Leading")
                Spacer()
                Text("Trailing")
            }
            HStack {
                Spacer()
                Text("Centred by two spacers")
                Spacer()
            }
            .background(Color.green.opacity(0.2))
        }
    }
}
// end story

// story: layout.dividers
struct DividersStory: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sunrise")
            Divider()
            HStack(spacing: 12) {
                Text("07:12")
                Divider()
                VStack(alignment: .leading) {
                    Text("East")
                    Text("A clear sky").font(.caption)
                }
                Divider().padding(.vertical, 8)
                Text("4 °C")
            }
            .fixedSize(horizontal: false, vertical: true)
            Divider().padding(.leading, 24)
            HStack(spacing: 0) {
                Color.orange.opacity(0.3).frame(width: 44)
                Divider().overlay(.orange)
                Divider().background(.orange).padding(8)
                Text("Beside it").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(height: 60)
        }
    }
}
// end story

// story: layout.decoration
struct DecorationStory: View {
    var body: some View {
        HStack(spacing: 16) {
            Text("Padded")
                .padding()
                .background(Color.yellow.opacity(0.4))
                .cornerRadius(10)
            Text("Horizontal")
                .padding(.horizontal, 20)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.teal.opacity(0.35)))
            Image(systemName: "bell")
                .font(.title)
                .padding(10)
                .overlay(alignment: .topTrailing) {
                    Circle().fill(Color.red).frame(width: 12, height: 12)
                }
        }
    }
}
// end story

// story: layout.grid
struct GridStory: View {
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
            GridRow {
                Text("Planet").bold()
                Text("Moons").bold()
                Text("Day").bold()
            }
            GridRow {
                Text("Earth")
                Text("1")
                Text("24 h")
            }
            GridRow {
                Text("Mars")
                Text("2")
                Text("24.6 h")
            }
            GridRow {
                Text("Jupiter")
                Text("95")
                Text("9.9 h")
            }
        }
    }
}
// end story

// story: layout.lazygrid
struct LazyGridStory: View {
    private let colors: [Color] = [.red, .orange, .yellow, .green, .mint, .teal, .cyan, .blue, .indigo, .purple, .pink, .brown]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 64))], spacing: 10) {
            ForEach(colors.indices, id: \.self) { index in
                RoundedRectangle(cornerRadius: 10)
                    .fill(colors[index])
                    .frame(height: 64)
                    .overlay(Text("\(index + 1)").font(.headline).foregroundColor(.white))
            }
        }
    }
}
// end story

// story: layout.geometry
struct GeometryStory: View {
    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 6).fill(Color.accentColor)
                    .frame(width: proxy.size.width * 0.6)
                    .overlay(Text("60%").foregroundColor(.white))
                RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.4))
                    .overlay(Text("\(Int(proxy.size.width)) pt wide").font(.caption))
            }
        }
        .frame(height: 56)
    }
}
// end story

// story: layout.thatfits
struct ThatFitsStory: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            choice.frame(width: 320, alignment: .leading)
            choice.frame(width: 110, alignment: .leading)
        }
    }

    private var choice: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Button("Accept") {}.buttonStyle(.borderedProminent)
                Button("Decline") {}.buttonStyle(.bordered)
            }
            VStack(alignment: .leading) {
                Button("Accept") {}.buttonStyle(.borderedProminent)
                Button("Decline") {}.buttonStyle(.bordered)
            }
        }
    }
}
// end story

// story: layout.anylayout
struct AnyLayoutStory: View {
    @State private var vertical = false

    var body: some View {
        let layout = vertical ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Vertical", isOn: $vertical)
            layout {
                ForEach(["One", "Two", "Three"], id: \.self) { word in
                    Text(word)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.blue.opacity(0.15), in: Capsule())
                }
            }
        }
    }
}
// end story

// story: layout.priority
struct LayoutPriorityStory: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("The title, which matters most")
                Text("A long subtitle that can give way")
            }
            .lineLimit(1)
            HStack {
                Text("The title, which matters most").layoutPriority(1)
                Text("A long subtitle that can give way")
            }
            .lineLimit(1)
        }
        .frame(width: 320, alignment: .leading)
    }
}
// end story

// story: layout.centred
struct CentredLabelsStory: View {
    var body: some View {
        VStack(spacing: 8) {
            ForEach([100, 104, 106, 108, 109], id: \.self) { value in
                HStack(spacing: 16) {
                    ScoreCard(title: "SCORE", value: value)
                    ScoreCard(title: "BEST", value: value)
                }
            }
        }
    }
}

struct ScoreCard: View {
    let title: String
    let value: Int

    var body: some View {
        VStack(spacing: 2) {
            Text(title).font(.caption2.weight(.bold)).foregroundColor(Color(red: 0.93, green: 0.89, blue: 0.83))
            Text("\(value)").font(.title3.weight(.bold)).foregroundColor(.white)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color(red: 0.55, green: 0.49, blue: 0.42))
        .cornerRadius(10)
    }
}
// end story
