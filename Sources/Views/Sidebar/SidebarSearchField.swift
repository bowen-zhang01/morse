import AppKit
import SwiftUI

/// macOS's own search field, at the top of the sidebar.
///
/// `NSSearchField` rather than `.searchable`, which gives no way to hear the
/// down arrow: from the field it goes to the first machine found, so that a
/// name, ↓ and Return connect without the mouse.
struct SidebarSearchField: NSViewRepresentable {
    @Binding var text: String
    /// Whether there was a row to go to.
    var onMoveDown: () -> Bool

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "Search Sessions"
        field.controlSize = .large
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Search sessions")
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: SidebarSearchField

        init(_ parent: SidebarSearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveDown(_:)):
                return parent.onMoveDown()
            case #selector(NSResponder.cancelOperation(_:)):
                // Its own Escape clears the text and says so only to an
                // action, which would also fire on Return.
                parent.text = ""
                return true
            default:
                return false
            }
        }
    }
}
