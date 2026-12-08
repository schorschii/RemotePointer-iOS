import SwiftUI
import UIKit

/// Invisible view that shows the system keyboard and reports every key press immediately
/// (the equivalent of the Android "send immediately" input view).
struct KeyCaptureView: UIViewRepresentable {
    @Binding var isFirstResponder: Bool
    let onInsert: (String) -> Void
    let onDelete: () -> Void

    func makeUIView(context: Context) -> KeyCaptureUIView {
        let view = KeyCaptureUIView()
        view.onResignedByUser = { isFirstResponder = false }
        return view
    }

    func updateUIView(_ view: KeyCaptureUIView, context: Context) {
        view.onInsert = onInsert
        view.onDelete = onDelete
        DispatchQueue.main.async {
            if isFirstResponder && !view.isFirstResponder {
                view.becomeFirstResponder()
            } else if !isFirstResponder && view.isFirstResponder {
                _ = view.resignFirstResponder()
            }
        }
    }

    static func dismantleUIView(_ view: KeyCaptureUIView, coordinator: ()) {
        view.onResignedByUser = nil
        _ = view.resignFirstResponder()
    }
}

final class KeyCaptureUIView: UIView, UIKeyInput {
    var onInsert: ((String) -> Void)?
    var onDelete: (() -> Void)?
    var onResignedByUser: (() -> Void)?

    // UITextInputTraits
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardType: UIKeyboardType = .default
    var returnKeyType: UIReturnKeyType = .default

    override var canBecomeFirstResponder: Bool { true }

    /// Always report text so the backspace key keeps working.
    var hasText: Bool { true }

    func insertText(_ text: String) {
        onInsert?(text)
    }

    func deleteBackward() {
        onDelete?()
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onResignedByUser?() }
        return resigned
    }
}
