# Editing around a moving shape

Run the two-column example from the examples workspace with WebGPU enabled in the browser.

```sh
cd examples
bazel run //isomer/web/text_flow_web_application
```

The target opens with `?renderer=webGPU`. A browser without WebGPU gets the DOM editor with its normal rectangular layout.

## Try it

1. Drag across the word “river” in the second paragraph. On a touchscreen you can also hold the word and release. Drag a blue handle to adjust the range.
2. Drag the sphere into the other column. The same word stays selected after the line breaks change. Copy it with the keyboard and check the clipboard.
3. Type a replacement. The footer now reports the insertion point in UTF-16 units. Move the sphere back over the insertion point. The caret follows the edited text.
4. Narrow the window below 620 points. The example switches to one column and keeps the edit and selection.

The same Swift source works in an Apple compiled feature with the Isomer renderer. The keyboard can change the available height, so use the sphere's current position after focusing the editor.

When text fills the last column of a standalone editor, swipe up or scroll down to read the next page. Reverse the gesture for the previous page. Reading this way leaves the keyboard closed. A narrow indicator shows how much text remains. When the editor is inside a scroll view, a new gesture at the first or last page moves the parent. Hold before dragging to select with a finger. A mouse drag always selects. A new selection or edit brings the active range back into view.

## Use a text container

Import SwiftUI and Isomer in the feature. Declare a `String` binding and an optional `TextSelection` binding. The exclusion shapes use points in the editor's local coordinates. Leave room for the shape's shadow or margin when constructing each ellipse.

```swift
TextEditor(text: $text, selection: $selection)
    .textContainer(columns: 2, spacing: 28, lineHeight: 25,
                   excluding: [.ellipse(circleBounds.insetBy(dx: -10, dy: -10)), .rectangle(exampleBounds)])
    .font(.system(size: 17, design: .serif))
```

The drawn renderer keeps the platform input control for text entry, composition and clipboard operations. It draws the document, selection and caret in the same coordinate space. A native editor without a drawn container keeps the platform's layout. For read-only text, apply `.textSelection(.enabled)` to the `Text` or its parent and use the Copy button.

## Layout and limits

The typesetter records runs with font, colour and UTF-16 ranges. It reuses advances when the exclusion moves. The layout manager subtracts each rectangle and the widest part of each ellipse that intersects a line. It fills the remaining intervals in column order, moving a word to the next available interval when it fits there. It can split an oversized word at a grapheme boundary. Moving the caret beyond the last visible fragment advances the document to the page containing it. Moving only an exclusion keeps the first visible source offset fixed. If it covers the caret, the next caret move or edit brings it back into view.

On Apple, insertion offsets within a word come from the same Core Text line. Android uses Paint with the whole run as context. The browser positions a collapsed range at each grapheme boundary in the same word and scales the result to the canvas width. Hosts without shaped positions measure prefixes at character boundaries. Single right-to-left words have reversed stops. Full bidirectional paragraph layout and language-specific hyphenation remain outside this subset.

The selection binding uses the plain-string `TextEditor(text:selection:)` initializer. Turning back restores the first character of the previous page even if an exclusion has moved.

## Back and Next controls

Keep a separate controller for each editor. On a drawn surface it reports
which directions are available after the first frame. Buttons follow those
flags independently of changes to the visible range.

```swift
@State private var pages = TextContainerController()
@State private var text = "…"

var body: some View {
    VStack {
        TextEditor(text: $text)
            .textContainer(columns: 2, controller: pages)
        HStack {
            Button("Back") { pages.goBack() }.disabled(!pages.canGoBack)
            Button("Next") { pages.goForward() }.disabled(!pages.canGoForward)
        }
    }
}
```

The optional `visibleRange` measures UTF-16 offsets in the source string.
A moving shape can change the end of that range without turning a page.
A request takes effect once, after the next layout. A second request while
one is pending has no effect. Native editors scroll independently, so the
range stays nil and both flags stay false.
