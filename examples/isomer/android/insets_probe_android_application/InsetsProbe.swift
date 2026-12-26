// A screen for each container a view can be in, each with text and a field,
// some at the screen's edges, where a container hands the safe area on.
// @isomer//tools/android/apksim_insets opens them in this order and checks
// that no view is made again when the window's insets change, and that the
// navigation stacks in a grid and in a ViewThatFits have their room.

import SwiftUI

@main
struct InsetsProbeApp: App {
    var body: some Scene {
        WindowGroup { InsetsProbe() }
    }
}

enum Screen: String, CaseIterable {
    case vstack, hstack, zstack, nested, frame, overlay, edges, grid
    case scroll, form, list, inset, navigation, tabs
    case gridstack, fitsstack, fixedstack
}

struct InsetsProbe: View {
    @State private var index = 0

    private var screen: Screen { Screen.allCases[index] }

    /// Which screen this is, and the way to the next.
    private var header: some View {
        HStack {
            Text("Screen \(screen.rawValue)")
            Button("Next") { index = min(index + 1, Screen.allCases.count - 1) }
        }
    }

    var body: some View {
        switch screen {
        case .vstack:
            VStack {
                Text("First")
                header
                Field("Last")
            }
        case .hstack:
            HStack {
                header
                VStack {
                    Text("Above")
                    Field("Below")
                }
            }
        case .zstack:
            ZStack {
                Text("Behind")
                Field("In front")
                VStack {
                    header
                    Spacer()
                    Text("At the bottom")
                }
            }
        case .nested:
            VStack {
                VStack {
                    VStack { Text("Top") }
                    header
                }
                HStack {
                    Text("Beside")
                    ZStack { Field("Between") }
                }
                VStack {
                    Text("Lower")
                    VStack {
                        Text("Lowest")
                        Field("Bottom")
                    }
                }
            }
        case .frame:
            VStack {
                header
                Field("Framed")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .background(Color.yellow)
        case .overlay:
            Text("Under")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    VStack {
                        header
                        Field("Over")
                    }
                }
        case .edges:
            ZStack {
                Color.yellow.ignoresSafeArea()
                VStack {
                    header
                    Field("On the colour")
                }
            }
        case .grid:
            Grid {
                GridRow {
                    header
                    Text("Right")
                }
                GridRow {
                    Text("Left")
                    Field("Cell")
                }
            }
        case .scroll:
            ScrollView {
                VStack {
                    header
                    Field("Scrolled")
                }
            }
        case .form:
            Form {
                header
                Field("In a form")
            }
        case .list:
            List {
                header
                Text("Row")
                Field("In a row")
            }
        case .inset:
            VStack {
                header
                Text("Content")
            }
            .safeAreaInset(edge: .bottom) { Field("Bar") }
        case .navigation:
            NavigationStack {
                VStack {
                    header
                    VStack {
                        Text("Page")
                        Field("On the page")
                    }
                }
                .navigationTitle("Title")
            }
        case .tabs:
            TabView {
                VStack {
                    header
                    VStack {
                        Text("In a tab")
                        Field("Tabbed")
                    }
                }
                .tabItem { Label("One", systemImage: "star") }
                Text("Another").tabItem { Label("Two", systemImage: "circle") }
            }
        // A navigation stack takes the room it is offered and has no size of
        // its own: in a grid its cell takes what the others leave, a
        // ViewThatFits chooses it, and `.fixedSize()` leaves it none
        // (isomer#743: the app ended, or the cell was empty).
        case .gridstack:
            VStack {
                header
                Grid {
                    GridRow {
                        Text("Beside a short stack")
                        Page("In a short row").frame(height: 200)
                    }
                    GridRow {
                        Text("Beside a stack")
                        Page("In a tall row", inline: true)
                    }
                }
            }
        case .fitsstack:
            VStack {
                header
                ViewThatFits {
                    Page("Fits", inline: true)
                    Text("Doesn't fit")
                }
            }
        case .fixedstack:
            VStack {
                header
                Page("Fixed").fixedSize()
                Page("Fixed, with a bar", inline: true).fixedSize()
                Text("After the stacks")
            }
        }
    }
}

/// A navigation stack with a large title, or with a bar over its content.
struct Page: View {
    let text: String
    let inline: Bool

    init(_ text: String, inline: Bool = false) {
        self.text = text
        self.inline = inline
    }

    var body: some View {
        NavigationStack {
            Text(text)
                .navigationTitle("Title")
                .toolbarTitleDisplayMode(inline ? .inline : .large)
        }
    }
}

/// A text field with something in it.
struct Field: View {
    @State private var text: String

    init(_ text: String) { _text = State(initialValue: text) }

    var body: some View { TextField("Empty", text: $text) }
}
