import AppKit
import SwiftUI
import Testing
@testable import Termstead

/// The session form's Color row as a user meets it.
@MainActor
struct SessionColorFormTests {
    /// The form for session "box" in a Web group of the given color, scrolled
    /// to how the session looks in the sidebar.
    private func openForm(groupColor: String?, sessionColor: String? = nil) async throws -> (SessionStore, WindowReader) {
        let session = Session(id: "box", user: "u", host: "h", port: 22, icon: .server, colorID: sessionColor)
        let web = SessionGroup(id: "web", name: "Web", colorID: groupColor, children: [.session("box")])
        let top = SessionGroup(id: "prod", name: "Production", colorID: nil, children: [.group(web)])
        let store = SessionStore(tree: [top], sessions: ["box": session], selectedID: nil, pinnedIDs: [])
        let form = try await WindowReader.open(
            SessionSheet(mode: .edit(sessionID: "box"))
                .environment(store).environment(ConnectionStore()).environment(SnippetStore(url: nil))
                .environment(\.theme, .system(dark: false, scheme: .graphite)),
            width: 600, height: 640)
        form.scrollToEnd()
        try await form.settle()
        return (store, form)
    }

    /// How blue a control is drawn: the average of its pixels, so that the
    /// snapshot's color space, which shifts every color a little, does not
    /// matter.
    private func blueness(of name: String, in form: WindowReader) throws -> Double {
        let picture = try form.picture()
        let scale = CGFloat(picture.pixelsWide) / (form.window.contentView?.bounds.width ?? 1)
        let frame = try form.control(name).frame
        var sum = 0.0, count = 0.0
        for y in stride(from: Int(frame.minY * scale), to: Int(frame.maxY * scale), by: 2) {
            for x in stride(from: Int(frame.minX * scale), to: Int(frame.maxX * scale), by: 2) {
                guard let color = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                sum += Double(color.blueComponent - color.redComponent)
                count += 1
            }
        }
        return sum / max(1, count)
    }

    /// Outside colored groups a session picks its own color.
    @Test func aSessionOutsideColoredGroupsTakesItsOwnColor() async throws {
        let (store, form) = try await openForm(groupColor: nil)
        defer { form.window.close() }
        #expect(try form.control("Server").isSelected)
        #expect(try !form.control("Blue").isSelected)
        let before = try blueness(of: "Server", in: form)

        try form.press("Blue")
        try await form.settle()
        #expect(try form.control("Blue").isSelected)
        let after = try blueness(of: "Server", in: form)
        #expect(after > before + 0.1, "picking Blue did not recolor the icon: \(before) to \(after)")

        try form.press("Save")
        try await form.settle()
        #expect(store.session("box")?.colorID == "blue")
        #expect(store.colorID(forSession: "box") == "blue")
    }

    /// In a colored group there is nothing to pick: the row says whose color
    /// it is, and saving leaves the session's own as it was.
    @Test func aSessionInAColoredGroupHasNoColorToPick() async throws {
        let (store, form) = try await openForm(groupColor: "red", sessionColor: "#E07BD8")
        defer { form.window.close() }
        #expect(!form.has("Blue"), "a blue swatch is on offer inside a red group")
        #expect(form.elements.contains { $0.value == "Web’s" }, "the row does not say where the color comes from")

        try form.press("Save")
        try await form.settle()
        #expect(store.session("box")?.colorID == "#E07BD8")
        #expect(store.colorID(forSession: "box") == "red")
    }
}
