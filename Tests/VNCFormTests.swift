import AppKit
import SwiftUI
import Testing
@testable import Termstead

@MainActor @Suite(.serialized)
struct VNCFormTests {
    @Test func savedVNCOptionsSurviveEditingInBothAppearances() async throws {
        for dark in [true, false] {
            let store = SessionStore.sample()
            var session = try #require(store.session("lab-vnc"))
            session.vnc.viewOnly = true
            session.vnc.clipboard = false
            store.applySessionEdits(originalID: session.id, updated: session,
                                    parentID: store.currentGroupID(ofSession: session.id))
            var didClose = false
            let form = try await WindowReader.open(
                SessionSheet(mode: .edit(sessionID: session.id))
                    .environment(store).environment(ConnectionStore()).environment(SnippetStore(url: nil))
                    .environment(\.theme, .system(dark: dark, scheme: .graphite))
                    .environment(\.closeForm, { didClose = true }),
                width: 600, height: 640)
            defer { form.window.close() }
            #expect(form.window.contentView?.fittingSize == CGSize(width: 600, height: 640))
            #expect(try form.control("VNC").value == "1")
            try form.savePicture(as: "vnc-form-\(dark ? "dark" : "light")")

            try form.press("Save")
            try await form.settle()
            let saved = try #require(store.session(session.id))
            #expect(didClose)
            #expect(saved.kind == .vnc && saved.auth == .password)
            #expect(saved.vnc == session.vnc)
            #expect(saved.port == 5901)
        }
    }
}
