import AppKit
import SwiftUI
import Testing
@testable import Termstead

/// One at a time: two windows that ask at once get in each other's way, and the app
/// has but one that does.
@MainActor @Suite(.serialized)
struct CloseConfirmationTests {
    /// A connection that was never started still counts as running — which is
    /// the state a live ssh tab is in.
    private func storeWithOneTab() -> (ConnectionStore, Connection) {
        let store = ConnectionStore()
        let tab = Connection(sessionID: "nas", title: "nas", address: "", keyDescription: "")
        store.add(tab)
        return (store, tab)
    }

    @Test func aLiveTabAsksFirst() {
        let (store, tab) = storeWithOneTab()
        let state = AppState()
        state.requestClose(tab.id, in: store, confirm: true)
        #expect(state.pendingClose == tab.id)
        #expect(store.connections.count == 1, "nothing closes before the answer")
    }

    @Test func withTheSettingOffItClosesAtOnce() {
        let (store, tab) = storeWithOneTab()
        let state = AppState()
        state.requestClose(tab.id, in: store, confirm: false)
        #expect(state.pendingClose == nil)
        #expect(store.connections.isEmpty)
    }

    @Test func liveTabsAreCountedForQuitting() {
        let (store, _) = storeWithOneTab()
        #expect(store.liveCount == 1)
        store.closeAll()
        #expect(store.liveCount == 0)
    }

    // MARK: - The questions themselves

    private func mainWindow(_ store: ConnectionStore, _ state: AppState) async throws -> WindowReader {
        try await WindowReader.open(
            MainView()
                .environment(ThemeStore()).environment(SessionStore.sample()).environment(store)
                .environment(SnippetStore(url: nil)).environment(state)
                .environment(SessionStorage.forThisLaunch()),
            width: 1100, height: 700)
    }

    private func question(over window: NSWindow) async throws -> NSWindow {
        for _ in 0..<80 where window.attachedSheet == nil { try await Task.sleep(for: .milliseconds(25)) }
        return try #require(window.attachedSheet)
    }

    private func answered(over window: NSWindow) async throws {
        for _ in 0..<80 where window.attachedSheet != nil { try await Task.sleep(for: .milliseconds(25)) }
        #expect(window.attachedSheet == nil)
    }

    private func pressReturn(in window: NSWindow) throws {
        window.sendEvent(try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36)))
    }

    private func button(_ title: String, in window: NSWindow) throws -> NSButton {
        func buttons(in view: NSView) -> [NSButton] {
            ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons(in:))
        }
        return try #require(window.contentView.map(buttons(in:))?.first { $0.title == title })
    }

    /// Closing is what was asked for.
    @Test func returnClosesTheTab() async throws {
        let (store, tab) = storeWithOneTab()
        defer { store.closeAll() }
        let state = AppState()
        let window = try await mainWindow(store, state).window
        defer { window.close() }
        state.requestClose(tab.id, in: store, confirm: true)
        let question = try await question(over: window)
        #expect(try !button("Close", in: question).hasDestructiveAction)
        try pressReturn(in: question)
        try await answered(over: window)
        #expect(store.connections.isEmpty)
    }

    /// Wherever its tab is, and whatever else is asked just then. What somebody is
    /// typing does not put it away.
    @Test(arguments: [false, true])
    func aDesktopLeftOpenIsSaidOverEverythingElse(overAQuestion: Bool) async throws {
        let (store, tab) = storeWithOneTab()
        defer { store.closeAll() }
        let state = AppState()
        let window = try await mainWindow(store, state).window
        defer { window.close() }
        if overAQuestion {
            state.requestClose(tab.id, in: store, confirm: true)
            _ = try await question(over: window)
        }
        let before = window.sheets
        store.onLeftOpen?(tab, "Port 5900 on 192.0.2.7 is still open.")
        for _ in 0..<80 where window.sheets == before { try await Task.sleep(for: .milliseconds(25)) }
        let warning = try #require(window.sheets.first { !before.contains($0) })
        #expect(window.attachedSheet === warning && warning.isVisible)
        let words = try #require(warning.contentView).texts
        #expect(words.contains("Access to “nas” may still be open"))
        #expect(words.contains("Port 5900 on 192.0.2.7 is still open."))
        try pressReturn(in: warning)
        try await Task.sleep(for: .milliseconds(300))
        #expect(window.sheets.contains(warning))
        try button("OK", in: warning).performClick(nil)
        for _ in 0..<80 where window.sheets.contains(warning) { try await Task.sleep(for: .milliseconds(25)) }
        #expect(window.sheets == before)
        #expect(store.connections.count == 1)
    }

    /// Nothing brings a workspace back, so it takes a click. The test's window
    /// has not got the keyboard, as when the command comes from the menu bar
    /// with Settings in front.
    @Test func noKeyDeletesAWorkspace() async throws {
        let (store, _) = storeWithOneTab()
        defer { store.closeAll() }
        let state = AppState()
        let window = try await mainWindow(store, state).window
        defer { window.close() }
        store.saveWorkspace(name: "Web", appearance: state.windowLayout)
        state.workspaceAction = .delete(try #require(store.workspaceID))
        let question = try await question(over: window)
        let delete = try button("Delete", in: question)
        #expect(delete.hasDestructiveAction)
        try pressReturn(in: question)
        try await Task.sleep(for: .milliseconds(300))
        #expect(window.attachedSheet === question && store.workspaces.count == 1)
        delete.performClick(nil)
        try await answered(over: window)
        #expect(store.workspaces.isEmpty)
        #expect(store.connections.count == 1, "its tabs stay open")
    }
}

private extension NSView {
    var texts: [String] { ((self as? NSTextField).map { [$0.stringValue] } ?? []) + subviews.flatMap(\.texts) }
}
