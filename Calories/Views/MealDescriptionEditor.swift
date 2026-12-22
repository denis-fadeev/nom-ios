import SwiftUI
import UIKit

struct MealDescriptionEditor: UIViewRepresentable {
    @Binding var text: String
    let autofocus: Bool
    let isDictating: Bool
    let accessibilityIdentifier: String
    let accessibilityLabel: String?
    let onStartTyping: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(editor: self) }

    func makeUIView(context: Context) -> TextView {
        let view = TextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.textColor = .label
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.keyboardDismissMode = .interactive
        view.accessibilityIdentifier = accessibilityIdentifier
        view.accessibilityLabel = accessibilityLabel

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapText(_:)))
        tap.delegate = context.coordinator
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: TextView, context: Context) {
        context.coordinator.update(view, with: self)
    }

    final class TextView: UITextView {
        private var wantsFocus = false

        func requestFocus() {
            wantsFocus = true
            focusWhenAttached()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            focusWhenAttached()
        }

        private func focusWhenAttached() {
            guard wantsFocus, window != nil else { return }
            wantsFocus = !isFirstResponder && !becomeFirstResponder()
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
        private var editor: MealDescriptionEditor
        private var handledInitialFocus = false
        // Keep UIKit's native insertion point active without opening the software keyboard.
        private let hiddenKeyboard = UIView(frame: .zero)

        init(editor: MealDescriptionEditor) { self.editor = editor }

        func update(_ view: TextView, with editor: MealDescriptionEditor) {
            let startedDictation = editor.isDictating && view.inputView !== hiddenKeyboard
            self.editor = editor
            if startedDictation {
                view.inputView = hiddenKeyboard
                if view.isFirstResponder { view.reloadInputViews() }
            }

            let textChanged = view.text != editor.text
            if textChanged { view.text = editor.text }
            if view.inputView === hiddenKeyboard, textChanged || startedDictation {
                let caret = NSRange(location: editor.text.utf16.count, length: 0)
                view.selectedRange = caret
                view.scrollRangeToVisible(caret)
            }

            let shouldAutofocus = !handledInitialFocus && editor.autofocus
            if shouldAutofocus { handledInitialFocus = true }
            if (editor.isDictating || shouldAutofocus) && !view.isFirstResponder {
                view.requestFocus()
            }
        }

        func textViewDidChange(_ textView: UITextView) {
            editor.text = textView.text
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            if textView.inputView === hiddenKeyboard { beginTyping(in: textView) }
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            (gestureRecognizer.view as? UITextView)?.inputView === hiddenKeyboard
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        @objc func tapText(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? UITextView, view.inputView === hiddenKeyboard else { return }
            let position = view.closestPosition(to: gesture.location(in: view))
            beginTyping(in: view)
            if let position {
                view.selectedTextRange = view.textRange(from: position, to: position)
            }
        }

        private func beginTyping(in view: UITextView) {
            editor.onStartTyping()
            view.inputView = nil
            if view.isFirstResponder { view.reloadInputViews() }
            else { view.becomeFirstResponder() }
        }
    }
}
