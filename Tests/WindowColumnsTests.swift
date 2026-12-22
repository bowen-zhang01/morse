import AppKit
import SwiftUI
import Testing
@testable import Termstead

/// The window's three columns: the machines, the terminals, and the inspector.
/// One at a time: each puts the main window's saved frame aside (`withWindow`).
@MainActor
@Suite(.serialized)
struct WindowColumnsTests {
    /// Preferences of the test's own: the app's hold whatever was last chosen.
    /// `again` is the state the next launch would start with.
    private func withState(_ body: @MainActor (_ state: AppState, _ again: @MainActor () -> AppState) async throws -> Void) async throws {
        let suite = "termstead-columns-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try await body(AppState(defaults: defaults)) { AppState(defaults: defaults) }
    }

    private func tab(_ title: String = "tab") -> Connection {
        Connection(sessionID: nil, title: title, address: "", keyDescription: "")
    }

    // MARK: - Room

    @Test func aListColumnsEdgeFollowsThePointer() {
        let range = 40.0...300.0
        #expect(ColumnResizeHandle.width(from: 120, dragged: 40, growsLeftward: false, range: range) == 160)
        #expect(ColumnResizeHandle.width(from: 120, dragged: -40, growsLeftward: true, range: range) == 160)
        #expect(ColumnResizeHandle.width(from: 120, dragged: 40, growsLeftward: true, range: range) == 80)
        #expect(ColumnResizeHandle.width(from: 120, dragged: -500, growsLeftward: true, range: range) == 300)
        #expect(ColumnResizeHandle.width(from: 120, dragged: -500, growsLeftward: false, range: range) == 40)
    }

    @Test func twoPanesAndTheWelcomeScreenFitTheNarrowestWorkspace() {
        let available = Metrics.minimumWorkspaceWidth - 1
        #expect(available == 480)
        #expect(PaneSplit<EmptyView, EmptyView>.horizontalRange(available: available) == 0.5...0.5)
        #expect(PaneSplit<EmptyView, EmptyView>.horizontalRange(available: 600) == 0.4...0.6)
        #expect(EmptyStateView.contentWidth <= Metrics.minimumWorkspaceWidth)
    }

    // MARK: - The sidebar

    /// ⌘B hides the sidebar from the View menu, and the choice outlives
    /// the launch.
    @Test func commandBHidesTheSidebar() async throws {
        let item = try menuItem("Hide Sidebar", "Show Sidebar")
        #expect(item.keyEquivalent == "b")
        #expect(modifiers(of: item) == .command)

        try await withState { state, again in
            state.isSidebarHidden = true
            #expect(again().isSidebarHidden)
            state.isSidebarHidden = false
            #expect(!again().isSidebarHidden)
        }
    }

    // MARK: - The inspector

    /// ⌥⌘I, the key for an inspector across the Mac.
    @Test func optionCommandIPutsTheInspectorAway() async throws {
        let item = try menuItem("Hide Inspector", "Show Inspector")
        #expect(item.keyEquivalent == "i")
        #expect(modifiers(of: item) == [.command, .option])

        try await withState { state, again in
            #expect(state.isInspectorShown, "it is out until put away")
            state.isInspectorShown = false
            #expect(!again().isInspectorShown)
        }
    }

    /// With nothing open there is nothing to inspect. Asking for it there — to
    /// edit a snippet — is not a choice about the tabs opened later.
    @Test func withNoTabOpenTheInspectorIsAwayUntilAskedFor() async throws {
        try await withState { state, _ in
            let store = ConnectionStore()
            defer { store.closeAll() }
            #expect(!state.showsInspector(in: store))
            state.showInspector(.snippets, in: store)
            #expect(state.showsInspector(in: store))
            #expect(state.inspectorTab == .snippets)

            state.setInspector(shown: false, in: store)
            #expect(state.isInspectorShown, "the choice for open tabs changed on the welcome screen")
            store.add(tab())
            #expect(state.showsInspector(in: store))
            state.setInspector(shown: false, in: store)
            #expect(!state.isInspectorShown)
        }
    }

    /// Splitting the window changed the view in the middle column, and SwiftUI
    /// then took both columns beside it for new ones: the inspector came back
    /// at its narrowest, whatever width it had been given.
    @Test func theInspectorKeepsItsWidthWhateverThePanesDo() async throws {
        try await withState { state, _ in
            state.inspectorWidth = 400
            let store = ConnectionStore()
            defer { store.closeAll() }
            store.add(tab("a"))
            store.add(tab("b"))
            try await withWindow(state, store) { window in
                #expect(await reaches(400) { width(.trailing, in: window) }, "it opened \(width(.trailing, in: window)) wide")
                for layout in [PaneLayout.sideBySide, .grid, .stacked, .single] {
                    store.setLayout(layout)
                    try await Task.sleep(for: .milliseconds(300))
                    #expect(abs(width(.trailing, in: window) - 400) <= 2, "\(layout)")
                }
            }
        }
    }

    // MARK: - Workspaces

    @Test func aWorkspaceBringsBothColumnsBack() async throws {
        try await withState { state, again in
            let store = ConnectionStore()
            defer { store.closeAll() }
            store.add(tab())
            try await withWindow(state, store) { window in
                #expect(await reaches(Metrics.inspectorWidth) { width(.trailing, in: window) })

                var layout = state.windowLayout
                layout.sidebarWidth = 320
                layout.inspectorWidth = 360
                layout.sidebarTab = "snippets"
                state.apply(layout)
                #expect(await reaches(320) { width(.leading, in: window) })
                #expect(await reaches(360) { width(.trailing, in: window) })
                #expect(state.inspectorTab == .snippets)
                #expect(again().inspectorWidth == 360, "the next launch starts from it")

                layout.inspectorShown = false
                state.apply(layout)
                #expect(!state.isInspectorShown)
                #expect(state.windowLayout.inspectorShown == false)
            }
        }
    }

    /// Earlier versions kept files and snippets in the sidebar, on whichever
    /// side of the window it was.
    @Test func aLayoutSavedByAnEarlierVersionOpensThePageItsSidebarShowed() async throws {
        func layout(tab: String, hidden: Bool) throws -> ConnectionStore.WorkspaceLayout {
            let json = #"{"sidebarWidth":300,"sidebarHidden":\#(hidden),"sidebarSide":"right","sidebarTab":"\#(tab)","columns":0.6,"rows":0.5}"#
            return try JSONDecoder().decode(ConnectionStore.WorkspaceLayout.self, from: Data(json.utf8))
        }
        try await withState { state, _ in
            state.isInspectorShown = false
            try state.apply(layout(tab: "files", hidden: false))
            #expect(state.inspectorTab == .files && state.isInspectorShown)
            #expect(state.sidebarWidth == 300)

            try state.apply(layout(tab: "snippets", hidden: true))
            #expect(state.inspectorTab == .snippets && !state.isInspectorShown)

            // It showed the tree: nothing is said about an inspector.
            state.isInspectorShown = true
            try state.apply(layout(tab: "sessions", hidden: true))
            #expect(state.inspectorTab == .status && state.isInspectorShown && state.isSidebarHidden)
        }
    }

    // MARK: - Helpers

    private func menuItem(_ titles: String...) throws -> NSMenuItem {
        let items = (NSApp.mainMenu?.items ?? []).compactMap { $0.submenu }.flatMap { $0.items }
        return try #require(items.first { titles.contains($0.title) }, "no \(titles.joined(separator: " or ")) in the menus")
    }

    private func modifiers(of item: NSMenuItem) -> NSEvent.ModifierFlags {
        item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control])
    }

    /// The main window's content in a window of the test's own. `FrameKeeper`
    /// would give it the frame the app's was last saved with, which may be
    /// narrower than the columns under test, and save this one's over it: the
    /// app's is put aside meanwhile.
    private func withWindow(_ state: AppState, _ connections: ConnectionStore,
                            _ body: @MainActor (NSWindow) async throws -> Void) async throws {
        let key = FrameKeeper.key("MainWindow")
        let saved = UserDefaults.standard.string(forKey: key)
        UserDefaults.standard.removeObject(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }

        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1280, height: 700),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        defer { window.close() }
        window.contentView = NSHostingView(rootView: MainView()
            .environment(ThemeStore())
            .environment(SessionStore.sample())
            .environment(SessionStorage.forThisLaunch())
            .environment(connections)
            .environment(SnippetStore(url: nil))
            .environment(state)
            .environment(\.theme, .graphite))
        window.setContentSize(NSSize(width: 1280, height: 700))
        window.orderFront(nil)
        try await body(window)
    }

    private func width(_ side: ColumnWidthLink.Side, in window: NSWindow) -> CGFloat {
        func link(in view: NSView) -> NSView? {
            if let link = view as? ColumnWidthLink.LinkView, link.side == side { return link }
            for sub in view.subviews { if let found = link(in: sub) { return found } }
            return nil
        }
        return window.contentView.flatMap(link(in:))?.frame.width ?? 0
    }

    /// The columns slide into place; a width is right once it has settled there.
    private func reaches(_ wanted: CGFloat, _ width: () -> CGFloat) async -> Bool {
        for _ in 0..<100 where abs(width() - wanted) > 2 { try? await Task.sleep(for: .milliseconds(30)) }
        return abs(width() - wanted) <= 2
    }
}
