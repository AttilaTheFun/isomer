# The keyboard

Keys reach an app in four ways, each SwiftUI's: a text field types them, a
`.keyboardShortcut` presses its button, `.onKeyPress` hears them while a view
inside it has the focus, and Tab moves the focus. `.focusable()` lets any view
have it, such as a waveform or a board:

```swift
struct Player: View {
    @FocusState private var focused: Bool
    @State private var playing = false
    @State private var position = 0.0

    var body: some View {
        Waveform(position: position)
            .focusable()
            .focused($focused)
            .onKeyPress(.space) { playing.toggle(); return .handled }
            .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                let step = press.modifiers.contains(.shift) ? 10.0 : 1.0
                position += press.key == .leftArrow ? -step : step
                return .handled
            }
    }
}
```

On the web a handler runs inside the browser's own key event, so it may start
sound (`AudioContext`), open a window or write to the clipboard.

## Who hears a key

- **The focused view's handlers, from the outermost inwards**, until one
  returns `.handled`. A text field asks the handlers around it in the same
  order, and types what they all ignore.
- **Only handlers written after `.focusable()`** (around it). One written
  before it is inside the focusable view and hears nothing. `.focused` goes
  after `.focusable()` too.
- **Each phase by itself:** the press, its repeats, the release. A handler that
  takes the press isn't spared the rest, and hears only the phases it asks for
  (`[.down, .repeat]` unless it says). A key held while the focus moves goes on
  with the view that has the focus then.
- **A shortcut without modifiers comes after the focused view's handlers**, and
  a text field types the key instead. A shortcut on an arrow key, or with ⌘ or
  Control, comes first.
- **Tab is a key like any other.** Return `.ignored` for it, or nobody can
  leave the view with the keyboard. A grid that moves its selection with Tab
  takes it only while there is somewhere to go:

  ```swift
  .onKeyPress(.tab, phases: .down) { press in
      let next = selection + (press.modifiers.contains(.shift) ? -1 : 1)
      guard cells.indices.contains(next) else { return .ignored }  // on to the next view
      selection = next
      return .handled
  }
  ```

A press on a `.focusable()` view focuses it, the innermost where one is in
another; a press on anything else leaves the focus where it is. The focused
view has the Mac's ring, which `.focusEffectDisabled()` takes away for a view
that shows its focus itself.

## What is ours

Measured against SwiftUI on macOS 27.0 and iOS 27.2. Isomer follows the Mac
where the two differ, on every platform, except:

- **A focused view that leaves the page** leaves nothing focused, and its
  handlers hear nothing more. The Mac focuses the next view; an iPhone's
  handlers go on hearing keys.
- **Text being composed** (Japanese, Chinese, a dead key) reaches no handler
  until it is typed. The Mac's hear some of its keys.
- **Shift-Tab is `\t` with `.shift`**, as on iOS. The Mac says U+0019.
- **Nothing has the focus when a page appears**, as on iOS. The Mac focuses the
  first field or focusable view.
- **On a touch screen the ring shows only once a keyboard has moved the
  focus.** (The web.)

## Where

| | `.focusable()` | `.onKeyPress` around a field |
|---|---|---|
| The web, drawn by the DOM | yes | yes |
| Linux, Windows | yes | yes |
| The web and Android, drawn by the GPU | no | as before |
| Android (Compose) | no | yes |
| Apple, a feature drawn by Isomer | no | yes |

Where it says no, the view is drawn and keeps its handlers, and never has the
focus (docs/open_items.md).
