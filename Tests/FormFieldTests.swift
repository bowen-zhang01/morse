import AppKit
import SwiftUI
import Testing
@testable import Termstead

/// The fields of the forms are the system's own, which is what gives them
/// their focus ring, their menus and their undo.
@MainActor
struct FormFieldTests {
    /// The ring goes where the keyboard goes. It was once a flag the form set
    /// on its first field, so after Tab the ring stayed there while the typing
    /// went to the next one.
    @Test func tabMovesTheKeyboardAndTheRing() async throws {
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 300, height: 120),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = NSHostingView(rootView: Fields().environment(\.theme, .graphite))
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await pause()

        let fields = textFields(in: try #require(window.contentView))
            .sorted { $0.convert($0.bounds, to: nil).minY > $1.convert($1.bounds, to: nil).minY }
        try #require(fields.count == 2)
        #expect(fields.allSatisfy { $0.focusRingType != .none }, "a field that does not show it has the keyboard")

        // A test app is never active, so the window does not choose a first
        // field the way a form window does; give it the first one.
        window.makeFirstResponder(fields[0])
        try await pause()
        #expect(fields[0].currentEditor() != nil)

        let tab = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                timestamp: 0, windowNumber: window.windowNumber,
                                                context: nil, characters: "\t",
                                                charactersIgnoringModifiers: "\t",
                                                isARepeat: false, keyCode: 48))
        window.sendEvent(tab)
        for _ in 0..<200 where fields[1].currentEditor() == nil { try await pause() }
        #expect(fields[0].currentEditor() == nil, "the first field still has the keyboard")
        #expect(fields[1].currentEditor() != nil, "Tab did not reach the second field")
    }

    private struct Fields: View {
        @State private var first = ""
        @State private var second = ""
        var body: some View {
            VStack(spacing: 20) {
                SBTextField(text: $first, placeholder: "first")
                SBTextField(text: $second, placeholder: "second", isMono: true)
            }
            .padding(14)
            .frame(width: 300, height: 120)
        }
    }

    private func textFields(in view: NSView) -> [NSTextField] {
        ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap { textFields(in: $0) }
    }

    private func pause() async throws {
        for _ in 0..<6 { try await Task.sleep(for: .milliseconds(25)) }
    }
}
