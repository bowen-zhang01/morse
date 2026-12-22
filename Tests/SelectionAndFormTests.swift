import AppKit
import SwiftUI
import Testing
@testable import Termstead

@MainActor
struct SidebarSelectionTests {
    @Test func aGroupAndASessionAreNeverSelectedTogether() {
        let store = SessionStore.sample()
        store.select(session: "nas")
        store.select(group: "web")
        #expect(store.selectedID == nil)
        #expect(store.selectedGroupID == "web")

        store.select(session: "nas")
        #expect(store.selectedGroupID == nil)
        #expect(store.selectedID == "nas")
    }

    @Test func aPinnedRowAndItsTreeRowAreSeparatePlaces() {
        let store = SessionStore.sample()
        store.select(session: "prod-web-01", inPinned: true)
        #expect(store.selection == .session("prod-web-01", inPinned: true))
        #expect(store.selection != .session("prod-web-01", inPinned: false))
        // Commands still know which session it is.
        #expect(store.selectedID == "prod-web-01")
    }

    @Test func renamingKeepsTheSelectionWhereItWas() {
        let store = SessionStore.sample()
        store.select(session: "nas", inPinned: true)
        var edited = store.session("nas")!
        edited.id = "nas-2"
        store.applySessionEdits(originalID: "nas", updated: edited, parentID: nil)
        #expect(store.selection == .session("nas-2", inPinned: true))
    }
}

/// The form runs app-modal without starving the main queue: terminal output
/// and SwiftUI updates both arrive through it.
@MainActor
@Suite(.serialized)
struct FormModalityTests {
    /// A plain window for a test. Created from Swift, an NSWindow is released
    /// on close by default on top of ARC's own release, and its close animation
    /// then touches freed memory — a crash that looks like the code under test.
    private func testWindow(_ rect: NSRect, _ style: NSWindow.StyleMask) -> NSWindow {
        let window = NSWindow(contentRect: rect, styleMask: style, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        return window
    }

    private func settle(until condition: () -> Bool) async throws {
        for _ in 0..<60 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
    }

    @Test func snippetFormsKeepTheFooterInsideTheWindow() async throws {
        let snippet = Snippet(name: "Find large files", text: "du -ah . | sort -rh | head -20", pressReturn: false)
        let store = SnippetStore(url: nil, snippets: [snippet])
        for id in [nil, snippet.id] {
            let host = FormWindowHost()
            defer { host.dismiss() }
            host.present(route: .snippet(id: id), theme: .graphite, themeStore: ThemeStore(),
                         sessionStore: .sample(), connectionStore: ConnectionStore(), snippetStore: store)
            // By name: the form before it is modal until its loop has returned.
            let title = id == nil ? "New Snippet" : "Edit Snippet"
            try await settle { NSApp.modalWindow?.title == title }
            let window = try #require(NSApp.modalWindow)
            let form = WindowReader(window: window)
            try await form.settle()
            let content = try #require(window.contentView).bounds.size
            for name in ["Cancel", "Save"] {
                let button = try form.control(name).frame
                #expect(content.height - button.maxY >= 12 && content.width - button.maxX >= 16,
                        "\(name) at \(button) in \(content)")
            }
        }
    }

    @Test func filePropertiesCanMoveAndCloseWhenTheSourceChanges() async throws {
        let parent = testWindow(NSRect(x: 200, y: 200, width: 900, height: 600), [.titled])
        parent.orderFront(nil)
        defer { parent.close() }
        let browser = FileBrowser(connection: nil)
        let file = RemoteFile(name: "report", path: "/report", kind: .file, size: 12, modified: nil,
                              permissions: "", owner: "", group: "")
        let host = FormWindowHost()
        host.parent = parent
        defer { host.dismiss() }
        var closed = false
        host.onClose = { closed = true }
        host.present(route: .fileProperties(file: file, browser: browser, revision: browser.sourceRevision),
                     theme: .graphite, themeStore: ThemeStore(), sessionStore: .sample(), connectionStore: ConnectionStore())
        try await settle { NSApp.modalWindow?.title == "Properties" }
        let window = try #require(NSApp.modalWindow)
        #expect(window.parent === parent)
        #expect(!window.isSheet && window.isMovable)
        #expect(window.styleMask.contains(.titled) && !window.styleMask.contains(.fullSizeContentView))
        #expect(!window.isMovableByWindowBackground)
        #expect(window.contentLayoutRect.height < window.frame.height)
        browser.sourceChanged()
        try await settle { closed && NSApp.modalWindow == nil && parent.isMovable }
        #expect(closed && NSApp.modalWindow == nil && parent.isMovable)
    }

    @Test func formIsModalAndTheMainQueueKeepsRunning() async throws {
        let parent = testWindow(NSRect(x: 200, y: 200, width: 900, height: 600), [.titled])
        parent.orderFront(nil)
        defer { parent.close() }

        let host = FormWindowHost()
        host.parent = parent
        var closedByForm = false
        host.onClose = { closedByForm = true }
        host.present(route: .newGroup(parentGroupID: nil), theme: .graphite, themeStore: ThemeStore(),
                     sessionStore: .sample(), connectionStore: ConnectionStore())

        try await settle { NSApp.modalWindow != nil }
        #expect(NSApp.modalWindow?.title == "New Group")
        #expect(parent.childWindows?.contains { $0 === NSApp.modalWindow } == true)
        #expect(!parent.isMovable, "the window under a form must not be draggable")

        var delivered = false
        DispatchQueue.main.async { delivered = true }
        try await settle { delivered }
        #expect(delivered, "the main queue stalled while the form was modal")

        host.dismiss()
        try await settle { NSApp.modalWindow == nil && parent.isMovable }
        #expect(NSApp.modalWindow == nil)
        #expect(parent.isMovable)
        #expect(!closedByForm, "an outside dismissal must not report itself as the user closing")
    }

    @Test func escapeEndsTheModalLoopAndClearsTheRoute() async throws {
        let parent = testWindow(NSRect(x: 200, y: 200, width: 900, height: 600), [.titled])
        parent.orderFront(nil)
        defer { parent.close() }

        let host = FormWindowHost()
        host.parent = parent
        var closedByForm = false
        host.onClose = { closedByForm = true }
        host.present(route: .newGroup(parentGroupID: nil), theme: .graphite, themeStore: ThemeStore(),
                     sessionStore: .sample(), connectionStore: ConnectionStore())
        try await settle { NSApp.modalWindow != nil }

        // What Escape does. Nothing here updates SwiftUI, so this also shows the
        // loop ends without waiting for the route change to be applied.
        NSApp.modalWindow?.cancelOperation(nil)
        try await settle { NSApp.modalWindow == nil }
        #expect(NSApp.modalWindow == nil)
        #expect(closedByForm)
        #expect(parent.childWindows?.isEmpty ?? true)
    }

    /// Stands in for `FormWindowPresenter`: the route, and a sync that
    /// presents or dismisses for it, as an update of the presenter does.
    @MainActor private final class Presenter {
        let host = FormWindowHost()
        var route: AppState.Route?
        let themeStore = ThemeStore()
        let sessionStore = SessionStore.sample()
        let connectionStore = ConnectionStore()

        func sync() {
            guard let route else {
                host.dismiss()
                return
            }
            host.present(route: route, theme: .graphite, themeStore: themeStore,
                         sessionStore: sessionStore, connectionStore: connectionStore)
        }
    }

    /// Escape over Session settings closed the form and opened it again: closing
    /// it handed the keyboard back to the main window, SwiftUI updated the
    /// presenter right there, inside the close, and the route was still set.
    /// The second window was modal and no longer the host's, so nothing could
    /// close it.
    @Test func anUpdateDuringTheCloseDoesNotOpenTheFormAgain() async throws {
        let parent = testWindow(NSRect(x: 200, y: 200, width: 900, height: 600), [.titled])
        parent.orderFront(nil)
        defer { parent.close() }

        let presenter = Presenter()
        presenter.host.parent = parent
        presenter.route = .sessionSettings(id: "staging-app")
        presenter.host.onClose = { presenter.route = nil }
        presenter.sync()
        try await settle { NSApp.modalWindow != nil }
        let form = try #require(NSApp.modalWindow)

        let observer = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: form, queue: nil
        ) { _ in
            MainActor.assumeIsolated { presenter.sync() }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        form.cancelOperation(nil)
        try await settle { NSApp.modalWindow == nil }
        try await Task.sleep(for: .milliseconds(300))

        let open = NSApp.windows.filter { $0.isVisible && $0.title == "Session Settings" }
        for window in open { AppModal.end(window); window.close() }
        #expect(open.isEmpty, "the form came back")
        #expect(NSApp.modalWindow == nil)
        #expect(presenter.route == nil)
    }
}

@MainActor
struct WindowDraggingTests {
    /// Only the titlebar moves a window. Dragging the background did too, and
    /// a drag begun on a quiet part of the sidebar carried the window away.
    @Test func windowsMoveByTheirTitlebarOnly() async throws {
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 600, height: 400),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.isMovableByWindowBackground = true
        window.contentView = NSHostingView(rootView: Color.clear.background(WindowConfigurator(theme: .graphite)))
        window.orderFront(nil)
        defer { window.close() }

        for _ in 0..<40 where window.isMovableByWindowBackground {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!window.isMovableByWindowBackground)
    }
}
