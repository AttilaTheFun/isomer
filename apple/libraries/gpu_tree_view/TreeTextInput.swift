// Runtime draws the field border and unfocused text. While focused, the
// platform editor owns selection, composition, the caret and keyboard input.
import Foundation
#if os(macOS)
import AppKit
private typealias Field = NSTextField
#else
import UIKit
private typealias Field = UITextField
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
    private var path: String?

    func begin(in view: GPUTreeView, text: String, rect: CoreFoundation.CGRect,
               fontSize: Double, secure: Bool, path: String) {
        end()
        #if os(macOS)
        let input: NSTextField = secure ? NSSecureTextField(frame: .zero) : NSTextField(frame: .zero)
        input.stringValue = text
        input.isBordered = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.usesSingleLineMode = true
        input.font = NSFont.systemFont(ofSize: fontSize)
        input.delegate = self
        #else
        let input = UITextField(frame: .zero)
        input.isSecureTextEntry = secure
        input.text = text
        input.font = UIFont.systemFont(ofSize: fontSize)
        input.addTarget(self, action: #selector(changed(_:)), for: .editingChanged)
        input.delegate = self
        input.addTarget(self, action: #selector(ended(_:)), for: .editingDidEnd)
        #endif
        field = input
        self.path = path
        view.addSubview(input)
        place(in: rect)
        #if os(macOS)
        guard view.window?.makeFirstResponder(input) == true else { lostFocus(input); return }
        #else
        guard input.becomeFirstResponder() else { lostFocus(input); return }
        #endif
    }

    private func place(in rect: CoreFoundation.CGRect) {
        guard let field else { return }
        let height = min(rect.height, max(1, field.intrinsicContentSize.height))
        field.frame = CoreFoundation.CGRect(x: rect.minX + 8, y: rect.midY - height / 2,
                                          width: max(0, rect.width - 16), height: height)
    }

    func updateFrame() {
        guard let path, let field = root.textFieldRegions.first(where: { $0.path == path })
        else { return }
        place(in: field.rect)
    }

    // Remove the reference before resigning. Delegate callbacks can be
    // synchronous and must never blur the next field.
    func end() {
        guard let input = field else { return }
        field = nil
        path = nil
        input.delegate = nil
        #if os(macOS)
        if input.currentEditor() != nil { input.window?.makeFirstResponder(nil) }
        #else
        input.resignFirstResponder()
        #endif
        input.removeFromSuperview()
    }

    func reset() {
        if let field { lostFocus(field) }
    }

    private func lostFocus(_ input: Field) {
        guard input === field else { return }
        end()
        Runtime.run(in: root) { root.textInputEnded() }
    }

    #if !os(macOS)
    @objc private func changed(_ input: UITextField) {
        if input === field { Runtime.run(in: root) { root.textChanged(input.text ?? "") } }
    }

    @objc private func ended(_ input: UITextField) { lostFocus(input) }
    #endif
}

#if os(macOS)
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
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let input = notification.object as? NSTextField else { return }
        lostFocus(input)
    }
}
#else
extension TreeTextInput: UITextFieldDelegate {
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
