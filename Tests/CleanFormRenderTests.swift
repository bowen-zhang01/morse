import AppKit
import SwiftUI
import Testing
@testable import Termstead

/// The session form, mostly as a first launch shows it: no groups, no sessions.
@MainActor
struct CleanFormRenderTests {
    private func openForm(_ store: SessionStore, mode: SessionSheet.Mode = .create(parentGroupID: nil),
                          tabs: ConnectionStore = ConnectionStore(), dark: Bool = false) async throws -> WindowReader {
        try await WindowReader.open(
            SessionSheet(mode: mode)
                .environment(store).environment(tabs).environment(SnippetStore(url: nil))
                .environment(\.theme, .system(dark: dark, scheme: .graphite)),
            width: 600, height: 640)
    }

    @Test func newSessionFormOnAnEmptyTree() async throws {
        for dark in [false, true] {
            let form = try await openForm(SessionStore(tree: [], sessions: [:], selectedID: nil, pinnedIDs: []), dark: dark)
            defer { form.window.close() }
            try form.savePicture(as: "clean-session-form-\(dark ? "dark" : "light")")
            // Nothing to connect to yet, and it says so by not offering to.
            #expect(try !form.control("Save").isEnabled)
            #expect(try !form.control("Save & Connect").isEnabled)
        }
    }

    /// The first session saved on an empty tree lands in a new "Sessions"
    /// group, and the next one joins it.
    @Test func theFirstSessionGoesIntoANewSessionsGroup() async throws {
        let store = SessionStore(tree: [], sessions: [:], selectedID: nil, pinnedIDs: [])
        let form = try await openForm(store)
        defer { form.window.close() }
        #expect(form.elements.contains { $0.value.contains(SessionStore.firstGroupName) }, "the form does not say where it goes")

        try form.type("first-box", into: "Name")
        try form.type("10.0.0.9", into: "Host")
        try await form.settle()
        try form.press("Save")
        try await form.settle()

        #expect(store.tree.map(\.name) == [SessionStore.firstGroupName])
        #expect(store.tree.first?.children == [.session("first-box")])
        #expect(store.session("first-box")?.host == "10.0.0.9")

        // The next one, with no group chosen, joins it rather than making another.
        store.createSession(Session(id: "second-box", user: "u", host: "h", port: 22, icon: .server),
                            parentID: nil)
        #expect(store.tree.count == 1)
        #expect(store.tree.first?.children == [.session("first-box"), .session("second-box")])
    }

    /// The button says what it does: a session is only reconnected when it has
    /// a tab open.
    @Test func savingConnectsOrReconnects() async throws {
        let store = SessionStore.sample()
        let session = try #require(store.session("prod-web-02"))
        let tabs = ConnectionStore()
        defer { tabs.closeAll() }
        let form = try await openForm(store, mode: .edit(sessionID: session.id), tabs: tabs)
        defer { form.window.close() }
        #expect(form.has("Save & Connect") && !form.has("Save & Reconnect"))
        tabs.add(Connection(sessionID: session.id, title: session.id, address: "", keyDescription: ""))
        try await form.settle()
        #expect(form.has("Save & Reconnect") && !form.has("Save & Connect"))
    }
}
