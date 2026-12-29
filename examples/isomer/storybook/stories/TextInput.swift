// Text input: fields, secure fields, multi-line entry and focus.

import Isomer
import SwiftUI

extension StoryCatalog {
    static let textInput = StoryArea(id: "input", title: "Text Input", symbol: "character.cursor.ibeam", stories: [
        Story(
            "input.field", "TextField",
            summary: "One line of text bound to a String. Return submits it."
        ) { TextFieldStory() },
        Story(
            "input.secure", "SecureField",
            summary: "A field whose characters are hidden as they are typed: passwords and keys."
        ) { SecureFieldStory() },
        Story(
            "input.multiline", "Multi-line text",
            summary: "A field that grows with its text up to a number of lines, and an editor for longer text."
        ) { MultilineStory() },
        Story(
            "input.focus", "Focus",
            summary: "Which field has the keyboard, as state: read it, and move it from code."
        ) { FocusStory() },
        Story(
            "input.disabled", "Disabled fields",
            summary: "A disabled field shows its text and can't be edited."
        ) { DisabledFieldsStory() },
        Story(
            "input.flow", "Text around a shape", resultFirst: true,
            summary: "Edit the letter. In drawn editors, drag the sun to reflow the text and swipe to turn a page. Native editors scroll."
        ) { TextFlowStory() },
    ])
}

// story: input.field
struct TextFieldStory: View {
    @State private var name = ""
    @State private var greeting = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Your name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit { greeting = name.isEmpty ? "" : "Hello, \(name)!" }
            TextField("Plain style", text: $name)
                .textFieldStyle(.plain)
            Text(greeting.isEmpty ? "Type a name and press Return" : greeting)
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }
}
// end story

// story: input.secure
struct SecureFieldStory: View {
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SecureField("Password", text: $password)
                .textFieldStyle(.roundedBorder)
            Text(password.count < 8 ? "At least 8 characters (\(password.count) so far)" : "Strong enough")
                .font(.footnote)
                .foregroundColor(password.count < 8 ? .orange : .green)
        }
    }
}
// end story

// story: input.multiline
struct MultilineStory: View {
    @State private var message = ""
    @State private var notes = "Notes run on for as many lines as they need. The editor scrolls once they fill it."

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("Message", text: $message, axis: .vertical)
                .lineLimit(1 ... 4)
                .textFieldStyle(.roundedBorder)
            TextEditor(text: $notes)
                .frame(height: 110)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.4)))
        }
    }
}
// end story

// story: input.focus
struct FocusStory: View {
    enum Field { case first, last }

    @State private var first = ""
    @State private var last = ""
    @FocusState private var focus: Field?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField("First name", text: $first)
                .textFieldStyle(.roundedBorder)
                .focused($focus, equals: .first)
                .submitLabel(.next)
                .onSubmit { focus = .last }
            TextField("Last name", text: $last)
                .textFieldStyle(.roundedBorder)
                .focused($focus, equals: .last)
                .submitLabel(.done)
                .onSubmit { focus = nil }
            HStack {
                Button("Focus first") { focus = .first }
                Button("Focus last") { focus = .last }
                Button("Dismiss") { focus = nil }
            }
            .buttonStyle(.bordered)
            Text("Focused: \(focus.map { "\($0)" } ?? "none")")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }
}
// end story

// story: input.disabled
struct DisabledFieldsStory: View {
    @State private var editing = false
    @State private var name = "Ada Lovelace"
    @State private var password = "secret"
    @State private var notes = "Notes for the engine."

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Allow editing", isOn: $editing)
            Group {
                TextField("Name", text: $name)
                    .textFieldStyle(.roundedBorder)
                TextField("Plain style", text: $name)
                    .textFieldStyle(.plain)
                SecureField("Password", text: $password)
                    .textFieldStyle(.roundedBorder)
                TextEditor(text: $notes)
                    .frame(height: 64)
            }
            .disabled(!editing)
        }
    }
}
// end story

// story: input.flow
struct TextFlowStory: View {
    @State private var letter = """
    Dear June,

    We reached the island before sunrise. There was no wind at the pier, and the water was so still that we could see the ferry reflected all the way down to its red stripe.

    The first boat home leaves on Friday. I have two more mornings to walk the cliffs and find the little path you marked on the map.

    Yesterday I took the wrong turn at the footbridge and found a sheltered beach instead. A row of tiny footprints led from the dunes to the water. I sat on a rock until the tide came in, hoping to see who had made them.

    I will bring the sketchbook home so you can see the view from here.

    Love, Sam
    """
    @State private var pages = TextContainerController()
    @State private var width: CGFloat = 0
    @State private var x: CGFloat = 72
    @GestureState private var shift: CGFloat = 0

    var body: some View {
        let limit = max(0, width - 64)
        let left = min(limit, max(0, x + shift))
        let sun = CGRect(x: left, y: 56, width: 64, height: 64)
        VStack(spacing: 12) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $letter)
                    .textContainer(excluding: [.ellipse(sun)], controller: pages)
                    .frame(maxWidth: .infinity)
                    .frame(height: 202)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                if pages.visibleRange != nil {
                    Circle().fill(Color.orange)
                        .frame(width: 52, height: 52)
                        .gesture(DragGesture(coordinateSpace: .global)
                            .updating($shift) { value, offset, _ in offset = value.translation.width }
                            .onEnded { value in
                                x = min(limit, max(0, x + value.translation.width))
                            })
                        .accessibilityLabel("Sun")
                        .offset(x: left + 6, y: 62)
                }
            }
            if pages.canGoBack || pages.canGoForward {
                HStack {
                    Button("Back") { pages.goBack() }.disabled(!pages.canGoBack)
                    Spacer()
                    Button("Next") { pages.goForward() }.disabled(!pages.canGoForward)
                }
            }
        }
    }
}
// end story
