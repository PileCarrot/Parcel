import SwiftUI

/// A tap anywhere but a text box puts the keyboard away, on every page. The tap still does what it would have done.
struct KeyboardDismissal: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { Installer() }
    func updateUIView(_ view: UIView, context: Context) {}

    /// The last time a tap put the keyboard away, for places where a blank tap also does something else.
    @MainActor private static var last = Date.distantPast
    @MainActor static var justHappened: Bool { Date.now.timeIntervalSince(last) < 0.4 }

    private final class Installer: UIView, UIGestureRecognizerDelegate {
        private lazy var tap: UITapGestureRecognizer = {
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            return tap
        }()

        /// On the window, so sheets and full-screen pages are covered too.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            tap.view?.removeGestureRecognizer(tap)
            window?.addGestureRecognizer(tap)
        }

        @objc private func tapped() {
            guard let window, Self.typing(in: window) else { return }
            KeyboardDismissal.last = .now
            window.endEditing(true)
        }

        private static func typing(in view: UIView) -> Bool {
            view.isFirstResponder ? view is UITextInput : view.subviews.contains(where: typing)
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let here = view {
                // An alert moves down when the keyboard goes, from under the finger on its button.
                if here is UITextInput || here.next is UIAlertController { return false }
                view = here.superview
            }
            return true
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
