import AppKit
import SwiftUI

/// A new snippet, or one being changed: its name, the lines it types, and
/// whether Return follows them.
struct SnippetSheet: View {
    @Environment(\.closeForm) private var close
    @Environment(SnippetStore.self) private var snippets

    /// `nil` for a new one.
    var snippetID: UUID?

    @State private var name = ""
    @State private var text = ""
    @State private var pressReturn = true
    @State private var didLoad = false

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        FormScaffold(width: 560) {
            Section {
                FormRow(label: "Name") {
                    SBTextField(text: $name, placeholder: "Restart nginx", label: "Name", focusOnAppear: true)
                }
            }
            Section {
                TextEditor(text: $text)
                    .font(.body.monospaced())
                    .scrollContentBackground(.hidden)
                    .frame(height: 150)
                    .accessibilityLabel("Commands")
                Toggle(isOn: $pressReturn) {
                    CaptionedLabel("Press Return after the last line", pressReturn
                                   ? "Every line runs, the last one included."
                                   : "The last line is left on the prompt, to finish or change before running it.")
                }
            } header: {
                Text("Commands")
            } footer: {
                FormNote("Typed into the tab in front, line by line, as if you typed it. Use {{name}} in place of a shell argument: \(appName) asks for its value and quotes it for you.")
            }
        } actions: {
            Spacer(minLength: 0)
            Button("Cancel") { close() }
                .keyboardShortcut(.cancelAction)
            // Not Return: that is a new line in the commands. ⌘S saves.
            Button("Save", action: save)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!canSave)
        }
        .onAppear(perform: load)
    }

    private func load() {
        guard !didLoad else { return }
        didLoad = true
        guard let snippetID, let snippet = snippets.snippet(snippetID) else { return }
        name = snippet.name
        text = snippet.text
        pressReturn = snippet.pressReturn
    }

    private func save() {
        guard canSave else { return }
        var snippet = snippetID.flatMap(snippets.snippet) ?? Snippet(name: "", text: "")
        snippet.name = name.trimmingCharacters(in: .whitespaces)
        snippet.text = text
        snippet.pressReturn = pressReturn
        snippets.save(snippet)
        close()
    }
}

@MainActor
enum SnippetArgumentPrompt {
    static func present(in window: NSWindow, title: String, variables: [String],
                        destination: String, otherTerminals: Int,
                        onSend: @escaping ([String: String]) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        switch otherTerminals {
        case 0: alert.informativeText = "Send to \(destination)"
        case 1: alert.informativeText = "Send to \(destination) and 1 other terminal"
        default: alert.informativeText = "Send to \(destination) and \(otherTerminals) other terminals"
        }
        alert.addButton(withTitle: "Send")
        alert.addButton(withTitle: "Cancel")

        let grid = NSGridView(numberOfColumns: 1, rows: 0)
        grid.xPlacement = .fill
        grid.rowSpacing = 7
        let column = grid.column(at: 0)
        column.width = 300
        // The native focus ring extends beyond the field on all four sides.
        column.leadingPadding = 6
        column.trailingPadding = 6
        let fields = variables.map { name in
            let label = NSTextField(labelWithString: name)
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingMiddle
            label.toolTip = name
            grid.addRow(with: [label]).topPadding = 4
            let field = NSTextField(string: "")
            field.setAccessibilityLabel(name)
            grid.addRow(with: [field]).bottomPadding = 6
            return field
        }
        grid.frame.size = grid.fittingSize
        let visibleFields = 4
        if fields.count > visibleFields {
            // Fit whole label/field pairs at the system's control height.
            let rowHeight = (grid.frame.height + grid.rowSpacing) / CGFloat(fields.count)
            let height = CGFloat(visibleFields) * rowHeight - grid.rowSpacing
            let scroll = ArgumentScrollView(frame: NSRect(x: 0, y: 0, width: grid.frame.width + 20, height: height))
            scroll.rowHeight = rowHeight
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.documentView = grid
            alert.accessoryView = scroll
        } else {
            alert.accessoryView = grid
        }
        alert.window.initialFirstResponder = fields.first
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            onSend(Dictionary(uniqueKeysWithValues: zip(variables, fields.map(\.stringValue))))
        }
    }

    private final class ArgumentScrollView: NSScrollView {
        var rowHeight: CGFloat = 0

        override func scroll(_ clipView: NSClipView, to point: NSPoint) {
            guard let window, let event = NSApp.currentEvent, event.type == .keyDown,
                  event.keyCode == 48, rowHeight > 0 else {
                super.scroll(clipView, to: point)
                return
            }
            // Between fields, Tab briefly makes the alert itself first responder.
            // Ignore its scroll back to the first field while focus changes.
            guard window.firstResponder !== window else { return }
            // Shift-Tab can leave the label just outside the visible area.
            let y = (point.y / rowHeight).rounded() * rowHeight
            super.scroll(clipView, to: NSPoint(x: point.x, y: y))
        }
    }
}
