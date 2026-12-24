// Runtime draws the field border and unfocused text. While focused, the
// platform editor owns selection, composition, the caret and keyboard input.
import Foundation
package import IsomerSwiftUICore
#if os(macOS)
import AppKit
private typealias Field = NSTextField
private typealias Editor = NSTextView
private typealias PlatformFont = NSFont
#else
import UIKit
private typealias Field = UITextField
private typealias Editor = UITextView
private typealias PlatformFont = UIFont
#endif

@MainActor
final class TreeTextInput: NSObject {
    // Delegate callbacks arrive outside the draw or pointer call that
    // started editing, potentially while another view is current.
    private let root: Runtime

    init(root: Runtime) {
        self.root = root
        super.init()
    }

    private var field: Field?
    private var editor: Editor?
    #if os(macOS)
    private var scrollView: NSScrollView?

    // The field still owns keyboard input. Pointer gestures belong to
    // the drawn surface even if AppKit hits the transparent scroll view.
    func ownsHiddenView(_ hit: NSView) -> Bool {
        guard let scrollView, scrollView.alphaValue == 0 else { return false }
        return hit === scrollView || hit.isDescendant(of: scrollView)
    }
    #else
    private var editMenu: UIInteraction?
    #endif
    private var path: String?
    private var applyingSelection = false
    #if os(macOS)
    private weak var fieldEditor: NSTextView?
    #endif

    func begin(in view: GPUTreeView, text: String, rect: CoreFoundation.CGRect,
               fontSize: Double, secure: Bool, multiline: Bool, monospaced: Bool, drawn: Bool, path: String) {
        end()
        self.path = path
        let font = monospaced
            ? PlatformFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
            : PlatformFont.systemFont(ofSize: fontSize)
        if multiline && !secure {
            beginEditor(in: view, text: text, rect: rect, font: font, code: monospaced, drawn: drawn)
            return
        }
        #if os(macOS)
        let input: NSTextField = secure ? NSSecureTextField(frame: .zero) : NSTextField(frame: .zero)
        input.stringValue = text
        input.isBordered = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.usesSingleLineMode = true
        input.font = font
        input.delegate = self
        #else
        let input = UITextField(frame: .zero)
        input.isSecureTextEntry = secure
        input.text = text
        input.font = font
        input.addTarget(self, action: #selector(changed(_:)), for: .editingChanged)
        input.delegate = self
        input.addTarget(self, action: #selector(ended(_:)), for: .editingDidEnd)
        #endif
        field = input
        view.addSubview(input)
        place(in: rect)
        #if os(macOS)
        guard view.window?.makeFirstResponder(input) == true else { lostFocus(input); return }
        if let active = input.currentEditor() as? NSTextView {
            fieldEditor = active
            NotificationCenter.default.addObserver(
                self, selector: #selector(fieldSelectionChanged(_:)),
                name: NSTextView.didChangeSelectionNotification, object: active)
        }
        #else
        guard input.becomeFirstResponder() else { lostFocus(input); return }
        #endif
    }

    private func beginEditor(in view: GPUTreeView, text: String, rect: CoreFoundation.CGRect,
                             font: PlatformFont, code: Bool, drawn: Bool) {
        #if os(macOS)
        let scroll = NSTextView.scrollableTextView()
        guard let input = scroll.documentView as? NSTextView else {
            reset()
            return
        }
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true
        input.isRichText = false
        input.drawsBackground = false
        input.textColor = .textColor
        input.textContainerInset = .zero
        input.textContainer?.lineFragmentPadding = 0
        if code {
            input.isAutomaticQuoteSubstitutionEnabled = false
            input.isAutomaticDashSubstitutionEnabled = false
            input.isAutomaticTextReplacementEnabled = false
            input.isAutomaticSpellingCorrectionEnabled = false
        }
        input.string = text
        if drawn { scroll.alphaValue = 0 }
        scrollView = scroll
        view.addSubview(scroll)
        #else
        let input = UITextView(frame: .zero, textContainer: nil)
        input.backgroundColor = .clear
        input.textColor = .label
        input.textContainerInset = .zero
        input.textContainer.lineFragmentPadding = 0
        if code {
            input.autocorrectionType = .no
            input.autocapitalizationType = .none
            input.smartQuotesType = .no
            input.smartDashesType = .no
            input.spellCheckingType = .no
        }
        input.text = text
        if drawn { input.alpha = 0.001 }
        view.addSubview(input)
        #endif
        editor = input
        input.font = font
        input.delegate = self
        place(in: rect)
        #if os(macOS)
        if view.window?.makeFirstResponder(input) != true { reset() }
        #else
        if !input.becomeFirstResponder() { reset() }
        #endif
    }

    private func place(in rect: CoreFoundation.CGRect) {
        if editor != nil {
            let frame = CoreFoundation.CGRect(x: rect.minX + 8, y: rect.minY + 7,
                                              width: max(0, rect.width - 16), height: max(0, rect.height - 14))
            #if os(macOS)
            scrollView?.frame = frame
            #else
            editor?.frame = frame
            #endif
            return
        }
        guard let field else { return }
        let height = min(rect.height, max(1, field.intrinsicContentSize.height))
        field.frame = CoreFoundation.CGRect(x: rect.minX + 8, y: rect.midY - height / 2,
                                          width: max(0, rect.width - 16), height: height)
    }

    func select(_ text: String, start: Int, end: Int) {
        applyingSelection = true
        defer { applyingSelection = false }
        let range = NSRange(location: start, length: end - start)
        #if os(macOS)
        guard let input = editor ?? fieldEditor, !input.hasMarkedText() else { return }
        if input.string != text { input.string = text }
        input.setSelectedRange(range)
        input.scrollRangeToVisible(range)
        #else
        if let editor {
            guard editor.markedTextRange == nil else { return }
            if editor.text != text { editor.text = text }
            editor.selectedRange = range
            editor.scrollRangeToVisible(range)
        } else if let field {
            guard field.markedTextRange == nil else { return }
            if field.text != text { field.text = text }
            let zero = field.beginningOfDocument
            if let first = field.position(from: zero, offset: start),
               let last = field.position(from: zero, offset: end) {
                field.selectedTextRange = field.textRange(from: first, to: last)
            }
        }
        #endif
    }

    private func report(_ range: NSRange) {
        guard !applyingSelection, range.location != NSNotFound, path != nil else { return }
        Runtime.run(in: root) {
            root.textSelectionChanged(start: range.location, end: NSMaxRange(range))
        }
    }

    func updateFrame() {
        guard let path, let frame = root.editorFrame(for: path) else { return }
        place(in: frame)
    }

    // Remove the reference before resigning. Delegate callbacks can be
    // synchronous and must never blur the next field.
    func end() {
        path = nil
        #if os(macOS)
        if let fieldEditor {
            NotificationCenter.default.removeObserver(
                self, name: NSTextView.didChangeSelectionNotification, object: fieldEditor)
            self.fieldEditor = nil
        }
        #endif
        if let input = editor {
            editor = nil
            input.delegate = nil
            #if os(macOS)
            if input.window?.firstResponder === input { input.window?.makeFirstResponder(nil) }
            scrollView?.removeFromSuperview()
            scrollView = nil
            #else
            if #available(iOS 16, *) { dismissMenu() }
            input.resignFirstResponder()
            input.removeFromSuperview()
            #endif
        }
        guard let input = field else { return }
        field = nil
        input.delegate = nil
        #if os(macOS)
        if input.currentEditor() != nil { input.window?.makeFirstResponder(nil) }
        #else
        input.resignFirstResponder()
        #endif
        input.removeFromSuperview()
    }

    func reset() {
        guard path != nil else { return }
        end()
        Runtime.run(in: root) { root.textInputEnded() }
    }

    private func lostFocus(_ input: Field) {
        if input === field { reset() }
    }

    #if !os(macOS)
    @objc private func changed(_ input: UITextField) {
        guard input === field else { return }
        Runtime.run(in: root) { root.textChanged(input.text ?? "") }
        textFieldDidChangeSelection(input)
    }

    @objc private func ended(_ input: UITextField) { lostFocus(input) }
    #endif
}

#if os(macOS)
extension TreeTextInput: NSTextViewDelegate {
    @objc private func fieldSelectionChanged(_ notification: Notification) {
        guard let input = notification.object as? NSTextView, input === fieldEditor else { return }
        report(input.selectedRange())
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard let input = notification.object as? NSTextView, input === editor else { return }
        report(input.selectedRange())
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        // Option-Return (insertNewlineIgnoringFieldEditor:) and TextEditor
        // both keep AppKit's normal newline insertion.
        guard textView === editor, commandSelector == #selector(NSResponder.insertNewline(_:)),
              !textView.hasMarkedText(), NSApp.currentEvent?.modifierFlags.contains(.option) != true
        else { return false }
        return Runtime.run(in: root) { root.submitVerticalField() }
    }

    func textDidChange(_ notification: Notification) {
        guard let input = notification.object as? NSTextView, input === editor else { return }
        Runtime.run(in: root) { root.textChanged(input.string) }
        // AppKit may have reported selection before the edit, when the
        // binding still described the shorter string.
        if input === editor { report(input.selectedRange()) }
    }

    func textDidEndEditing(_ notification: Notification) {
        guard let input = notification.object as? NSTextView, input === editor else { return }
        reset()
    }
}

extension TreeTextInput: NSTextFieldDelegate {
    // Handle Return while the field is still focused. End-editing alone
    // also fires when clicking away and must never submit the form.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === field, commandSelector == #selector(NSResponder.insertNewline(_:)),
              !textView.hasMarkedText() else { return false }
        Runtime.run(in: root) { root.textSubmitted() }
        return true
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let input = notification.object as? NSTextField, input === field else { return }
        Runtime.run(in: root) { root.textChanged(input.stringValue) }
        if input === field, let fieldEditor { report(fieldEditor.selectedRange()) }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let input = notification.object as? NSTextField else { return }
        lostFocus(input)
    }
}
#else
// The drawn view owns the gesture and supplies the anchor. UIKit resolves
// Cut, Copy and Paste against the first responder, including undo and IME.
@available(iOS 16, *)
extension TreeTextInput: UIEditMenuInteractionDelegate {
    func showMenu(at point: CGPoint, in view: GPUTreeView) {
        guard let editor, editor.isFirstResponder, editor.markedTextRange == nil else { return }
        dismissMenu()
        let menu = UIEditMenuInteraction(delegate: self)
        view.addInteraction(menu)
        editMenu = menu
        // UIKit can still be installing the first responder at touch-up.
        DispatchQueue.main.async { [weak self, weak menu] in
            guard let self, let menu, self.editMenu === menu,
                  self.editor?.isFirstResponder == true, self.editor?.markedTextRange == nil else { return }
            menu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
        }
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction,
                             menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
        // The surface hosts the interaction, but its text view is a child,
        // outside the surface's responder chain. Route actions to it.
        guard let editor, editor.isFirstResponder, editor.markedTextRange == nil else { return nil }
        var items: [UIMenuElement] = []
        if editor.selectedRange.length > 0 {
            items.append(UIAction(title: "Cut") { [weak editor] _ in editor?.cut(nil) })
            items.append(UIAction(title: "Copy") { [weak editor] _ in editor?.copy(nil) })
        }
        if editor.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil) {
            items.append(UIAction(title: "Paste") { [weak editor] _ in editor?.paste(nil) })
        }
        if editor.selectedRange.length < editor.text.utf16.count {
            let point = configuration.sourcePoint
            items.append(UIAction(title: "Select All") { [weak self, weak editor, weak interaction] _ in
                guard let editor, let view = interaction?.view as? GPUTreeView else { return }
                editor.selectAll(nil)
                // Rebuild at the same anchor so Cut and Copy are available
                // without another tap, which would collapse the range.
                self?.showMenu(at: point, in: view)
            })
        }
        return items.isEmpty ? nil : UIMenu(children: items)
    }

    func dismissMenu() {
        guard let menu = editMenu as? UIEditMenuInteraction else { return }
        menu.dismissMenu()
        menu.view?.removeInteraction(menu)
        editMenu = nil
    }
}

extension TreeTextInput: UITextViewDelegate {
    func textViewDidChangeSelection(_ input: UITextView) {
        if input === editor { report(input.selectedRange) }
    }

    func textViewDidChange(_ input: UITextView) {
        guard input === editor else { return }
        if #available(iOS 16, *) { dismissMenu() }
        Runtime.run(in: root) { root.textChanged(input.text ?? "") }
        report(input.selectedRange)
    }

    func textViewDidEndEditing(_ input: UITextView) {
        if input === editor { reset() }
    }
}

extension TreeTextInput: UITextFieldDelegate {
    func textFieldDidChangeSelection(_ input: UITextField) {
        guard input === field, let range = input.selectedTextRange else { return }
        let start = input.offset(from: input.beginningOfDocument, to: range.start)
        let count = input.offset(from: range.start, to: range.end)
        if start >= 0, count >= 0 { report(NSRange(location: start, length: count)) }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        guard textField === field, textField.markedTextRange == nil else { return true }
        Runtime.run(in: root) { root.textSubmitted() }
        // Return dismisses on iOS. The action may have already replaced
        // this field, in which case its successor keeps focus.
        if textField === field { lostFocus(textField) }
        return false
    }
}
#endif
