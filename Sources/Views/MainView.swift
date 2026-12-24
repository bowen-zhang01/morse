import SwiftUI

/// The main window: the machines on the left, the terminals in the middle, and
/// the inspector on the right with everything about the machine in front.
struct MainView: View {
    @Environment(\.theme) private var theme
    @Environment(\.openSettings) private var openSettings
    @Environment(ThemeStore.self) private var themeStore
    @Environment(SessionStore.self) private var sessionStore
    @Environment(SnippetStore.self) private var snippetStore
    @Environment(AppState.self) private var appState
    @Environment(SessionStorage.self) private var storage
    @Environment(ConnectionStore.self) private var connectionStore

    var body: some View {
        @Bindable var appState = appState

        NavigationSplitView(columnVisibility: columnVisibility) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: Metrics.sidebarMinimumWidth, ideal: appState.sidebarWidth,
                                                max: Metrics.sidebarMaximumWidth)
                .background(ColumnWidthLink(side: .leading, requested: $appState.requestedSidebarWidth) {
                    appState.sidebarWidth = $0
                })
        } detail: {
            // In a container that stays the same view whatever it holds. The
            // split view tells its columns apart by the views they are made
            // from, so going from one pane to four replaced this column and the
            // inspector beside it, which came back at its narrowest.
            ZStack { detail }
                .frame(minWidth: Metrics.minimumWorkspaceWidth, maxWidth: .infinity, maxHeight: .infinity)
                .inspector(isPresented: inspectorShown) {
                    InspectorView()
                        .inspectorColumnWidth(min: Metrics.inspectorMinimumWidth, ideal: appState.inspectorWidth,
                                              max: Metrics.inspectorMaximumWidth)
                        .background(ColumnWidthLink(side: .trailing, requested: $appState.requestedInspectorWidth) {
                            appState.inspectorWidth = $0
                        })
                }
                .navigationTitle(title)
                .navigationSubtitle(subtitle)
        }
        .toolbar {
            MainToolbar(workspaceMenu: workspaceMenu, inspectorShown: inspectorShown)
        }
        .toolbar(connectionStore.presentsDesktop ? .hidden : .automatic, for: .windowToolbar)
        .background(PaneSearchInput(onFind: { appState.openContextFind(in: connectionStore) }))
        .background(WindowConfigurator(theme: theme, frameAutosaveName: "MainWindow",
                                       onWindow: { appState.mainWindow = $0 }))
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
            connectionStore.presentsDesktop = false
        }
        .modifier(MainAlerts())
        .onChange(of: appState.workspaceAction) { _, request in
            guard let request else { return }
            appState.workspaceAction = nil
            perform(request)
        }
        .onChange(of: connectionStore.activeID) { _, _ in
            if connectionStore.presentsDesktop, connectionStore.active?.vnc == nil {
                connectionStore.presentsDesktop = false
                if let window = NSApp.keyWindow, window.styleMask.contains(.fullScreen) {
                    window.toggleFullScreen(nil)
                }
            }
            if let connection = connectionStore.active, !connection.preservesInspectorOnLogin,
               connection.kind.isFileBrowser, connection.isLoggedIn {
                appState.showLocalFiles()
            }
        }
        // A hidden sidebar or inspector takes the keyboard with it when a list
        // or field in it had it; the terminal in front gets it instead.
        .onChange(of: appState.isSidebarHidden) { if appState.isSidebarHidden { focusTerminal() } }
        .onChange(of: appState.isInspectorShown) { if !appState.isInspectorShown { focusTerminal() } }
        .onChange(of: themeStore.showServerLoad, initial: true) {
            connectionStore.watchesServerLoad = themeStore.showServerLoad
        }
        .onChange(of: themeStore.logFolderPath, initial: true) {
            connectionStore.logFolder = themeStore.logFolder
        }
        .onChange(of: themeStore.reconnectAutomatically, initial: true) {
            connectionStore.reconnectsAutomatically = themeStore.reconnectAutomatically
        }
        .onAppear(perform: start)
        // Not `.sheet`: a sheet is pinned to the parent window and cannot be
        // moved. The forms are windows of their own — see `FormWindowPresenter`.
        .background(
            FormWindowPresenter(route: $appState.route,
                                theme: theme,
                                themeStore: themeStore,
                                sessionStore: sessionStore,
                                connectionStore: connectionStore,
                                snippetStore: snippetStore)
        )
    }

    /// The panes, each with its own tabs, or — whenever no tab is open, saved
    /// machines or not — the welcome screen: its field is useful either way,
    /// and an empty tab strip over a blank terminal said nothing.
    @ViewBuilder
    private var detail: some View {
        if connectionStore.showsWelcome {
            EmptyStateView()
        } else {
            PaneLayoutView()
                // A tab dragged off its strip follows the pointer, inside the
                // panes only: not over the sidebar or the inspector.
                .overlay { TabGhostLayer() }
                .onChange(of: Set(connectionStore.terminalSearchTargets.map(\.id))) { appState.clearFindResults() }
        }
    }

    // MARK: - Title

    /// The machine in front, which is what tells one window, Space or Mission
    /// Control thumbnail from another. The app's name would say nothing.
    private var title: String { connectionStore.active?.title ?? "New Connection" }

    private var subtitle: String {
        // Typing that goes to several servers at once is said where it is
        // always in sight, whatever else is hidden.
        if connectionStore.isBroadcasting && connectionStore.canBroadcast {
            let panes = (0..<connectionStore.layout.paneCount).filter { connectionStore.receivesBroadcast(pane: $0) }.count
            return "Typing goes to \(panes) panes"
        }
        guard let tab = connectionStore.active else { return "" }
        return tab.address
    }

    // MARK: - Columns

    private var columnVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { appState.isSidebarHidden || connectionStore.presentsDesktop ? .detailOnly : .all },
            set: {
                // Full screen puts the sidebar away by itself; that is not a choice.
                guard !connectionStore.presentsDesktop else { return }
                let hidden = $0 == .detailOnly
                if hidden != appState.isSidebarHidden { appState.isSidebarHidden = hidden }
            })
    }

    private var inspectorShown: Binding<Bool> {
        Binding(
            get: { appState.showsInspector(in: connectionStore) },
            set: { if $0 != appState.showsInspector(in: connectionStore) { appState.setInspector(shown: $0, in: connectionStore) } })
    }

    private func focusTerminal() {
        guard let terminal = connectionStore.active?.terminalView, let window = terminal.window else { return }
        window.makeFirstResponder(terminal)
    }

    // MARK: - Workspaces

    private func perform(_ action: AppState.WorkspaceAction) {
        func workspace(_ id: UUID) -> ConnectionStore.Workspace? { connectionStore.workspaces.first { $0.id == id } }
        switch action {
        case .save: promptWorkspace()
        case .update: connectionStore.updateWorkspace(appearance: appState.windowLayout)
        case .select(let id): selectWorkspace(id)
        case .rename(let id): if let found = workspace(id) { promptWorkspace(existing: found) }
        case .delete(let id): if let found = workspace(id) { deleteWorkspace(found) }
        case .showTransfer(let id): showTransfer(id)
        }
    }

    private func selectWorkspace(_ id: UUID?) {
        guard let layout = connectionStore.switchWorkspace(id, appearance: appState.windowLayout,
                                                           sessions: sessionStore) else { return }
        apply(layout)
    }

    private func apply(_ layout: ConnectionStore.WorkspaceLayout) {
        for connection in connectionStore.connections {
            connection.preservesInspectorOnLogin = true
        }
        appState.apply(layout)
    }

    private func showTransfer(_ id: UUID) {
        guard connectionStore.allTabs.contains(where: { $0.id == id }) else { return }
        if let layout = connectionStore.switchToWorkspace(containing: id, appearance: appState.windowLayout,
                                                          sessions: sessionStore) {
            apply(layout)
        }
        connectionStore.presentsDesktop = false
        connectionStore.activeID = id
        appState.showLocalFiles()
    }

    private func promptWorkspace(existing: ConnectionStore.Workspace? = nil) {
        let alert = NSAlert()
        alert.messageText = existing == nil ? "Save Current Workspace" : "Rename Workspace"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: existing?.name ?? "")
        field.placeholderString = "Workspace name"
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        ask(alert) { response in
            guard response == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            if let existing { connectionStore.renameWorkspace(existing.id, name: name) }
            else { connectionStore.saveWorkspace(name: name, appearance: appState.windowLayout) }
        }
    }

    private func deleteWorkspace(_ workspace: ConnectionStore.Workspace) {
        let alert = NSAlert()
        alert.messageText = "Delete “\(workspace.name)”?"
        alert.informativeText = "Any connections kept in the background for this workspace will close."
        let delete = alert.addButton(withTitle: "Delete")
        delete.hasDestructiveAction = true
        // On no key, as with the app's other deletions: there is no undo.
        delete.keyEquivalent = ""
        alert.addButton(withTitle: "Cancel")
        ask(alert) { response in
            if response == .alertFirstButtonReturn { connectionStore.deleteWorkspace(workspace.id) }
        }
    }

    /// Over this window, wherever the command came from: the menu bar has it
    /// as well, with Settings in front or this window in the Dock.
    private func ask(_ alert: NSAlert, then answer: @escaping (NSApplication.ModalResponse) -> Void) {
        guard let window = appState.mainWindow, window.attachedSheet == nil else { return }
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
        alert.beginSheetModal(for: window, completionHandler: answer)
    }

    /// Others may still be able to reach a desktop. Its tab need not be in sight, nor
    /// this app, and there may be a question up already: a critical alert goes over
    /// that, where an ordinary one would wait.
    private static func warn(of problem: String, with title: String, over window: NSWindow?) {
        guard let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Access to “\(title)” may still be open"
        alert.informativeText = problem
        // On no key: what somebody is typing must not put it away unread.
        alert.addButton(withTitle: "OK").keyEquivalent = ""
        window.deminiaturize(nil)
        alert.beginSheetModal(for: window)
        NSApp.requestUserAttention(.criticalRequest)
    }

    private var workspaceMenu: WorkspaceMenu? {
        guard !connectionStore.workspaces.isEmpty else { return nil }
        return WorkspaceMenu(perform: perform)
    }

    // MARK: - Launch

    private func start() {
        connectionStore.onLogin = { [appState, themeStore, connectionStore] connection in
            Task {
                await appState.showFiles(afterLoginOf: connection, in: connectionStore,
                                         opensFilesAfterLogin: themeStore.showFilesAfterLogin)
            }
        }
        connectionStore.onLeftOpen = { [appState] tab, problem in
            Self.warn(of: problem, with: tab.title, over: appState.mainWindow)
        }
        if appState.applyLaunchRoute() == "appearance" { openSettings() }
        if !appState.didReopenTabs {
            connectionStore.loadWorkspaces(key: storage.tabMemoryKey, sessions: sessionStore)
            connectionStore.loadRecentSessions(key: storage.tabMemoryKey)
        }
        // Development hooks, like `-sb-route`: `-sb-connect a,b,c` opens
        // those sessions' tabs in order, the first one in front, and
        // `-sb-inspector status|files|snippets` shows that page, so both can
        // be looked at without clicking.
        let defaults = UserDefaults.standard
        // `-sb-layout sideBySide|stacked|grid` splits the window, and
        // `-sb-connect` then deals its tabs out to the panes in turn.
        if let raw = defaults.string(forKey: "sb-layout"), let layout = PaneLayout(rawValue: raw) {
            connectionStore.setLayout(layout)
        }
        if let names = defaults.string(forKey: "sb-connect") {
            let ids = names.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let panes = connectionStore.layout.paneCount
            for (index, id) in ids.enumerated() {
                if panes > 1 { connectionStore.focus(pane: index % panes) }
                // Any program can leave the flag in the app's settings, which is not
                // to run a command on the user's own servers.
                connectionStore.connect(sessionID: id, in: sessionStore, reopening: storage.isTheUsersOwn)
            }
            if let first = ids.first,
               let tab = connectionStore.connections.first(where: { $0.sessionID == first }) {
                connectionStore.activeID = tab.id
            }
        }
        // `-sb-tunnels a,b` starts those sessions' port forwarding.
        if let names = defaults.string(forKey: "sb-tunnels") {
            for id in names.split(separator: ",") {
                connectionStore.startTunnels(sessionID: id.trimmingCharacters(in: .whitespaces), in: sessionStore)
            }
        }
        // `-sb-broadcast YES` turns broadcast input on over those panes.
        if defaults.bool(forKey: "sb-broadcast"), !connectionStore.isBroadcasting {
            connectionStore.toggleBroadcast()
        }
        if let page = defaults.string(forKey: "sb-inspector").flatMap(AppState.InspectorTab.init) {
            appState.showInspector(page, in: connectionStore)
        }
        // The tabs open at the last quit, once per launch and only into an
        // empty strip — the window can appear again later in the run.
        if let key = storage.tabMemoryKey, themeStore.reopenTabsAtLaunch, !appState.didReopenTabs,
           connectionStore.connections.isEmpty, let memory = TabMemory.load(from: defaults, key: key) {
            connectionStore.restoreWorkspaceIdentity(memory.workspaceID)
            let layout = memory.workspaceAppearance
                ?? connectionStore.workspaces.first(where: { $0.id == memory.workspaceID })?.appearance
            memory.reopen(in: connectionStore, sessions: sessionStore, preservesInspector: layout != nil)
            if let layout { apply(layout) }
        }
        appState.didReopenTabs = true
        // `-sb-color-picker YES` opens the custom color dialog over the window.
        if defaults.bool(forKey: "sb-color-picker") {
            DispatchQueue.main.async {
                ColorPickerWindow.present(start: RGB(0xE07BD8), over: NSApp.windows.first { $0.isVisible },
                                          theme: theme) { _ in }
            }
        }
    }
}

/// The questions and reports the main window puts up over itself.
private struct MainAlerts: ViewModifier {
    @Environment(SnippetStore.self) private var snippetStore
    @Environment(AppState.self) private var appState
    @Environment(SessionStorage.self) private var storage
    @Environment(ConnectionStore.self) private var connectionStore

    func body(content: Content) -> some View {
        content
            .alert(appState.importReport?.title ?? "",
                   isPresented: Binding(get: { appState.importReport != nil },
                                        set: { if !$0 { appState.importReport = nil } })) {
                Button("OK", role: .cancel) { appState.importReport = nil }
            } message: {
                Text(appState.importReport?.detail ?? "")
            }
            .alert(closeTitle,
                   isPresented: Binding(get: { appState.pendingClose != nil },
                                        set: { if !$0 { appState.pendingClose = nil } })) {
                // Closing is what was asked for: an ordinary button, on Return.
                Button("Close") {
                    if let id = appState.pendingClose { connectionStore.close(id) }
                    appState.pendingClose = nil
                }
                .keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) { appState.pendingClose = nil }
            } message: {
                Text("Its ssh session ends, and anything running in it that is not under tmux or nohup stops.")
            }
            .alert(groupCloseTitle,
                   isPresented: Binding(get: { appState.pendingCloseGroup != nil },
                                        set: { if !$0 { appState.pendingCloseGroup = nil } })) {
                Button("Close") {
                    appState.pendingCloseGroup?.forEach(connectionStore.close)
                    appState.pendingCloseGroup = nil
                }
                .keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) { appState.pendingCloseGroup = nil }
            } message: {
                Text("Their ssh sessions end, and anything running in them that is not under tmux or nohup stops.")
            }
            .alert("Saved data could not be read",
                   isPresented: Binding(get: { storage.loadProblem != nil || snippetStore.loadProblem != nil },
                                        set: {
                                            if !$0 { storage.loadProblem = nil; snippetStore.loadProblem = nil }
                                        })) {
                Button("OK") { storage.loadProblem = nil; snippetStore.loadProblem = nil }
            } message: {
                Text([storage.loadProblem, snippetStore.loadProblem].compactMap { $0 }.joined(separator: "\n\n"))
            }
            .alert("Changes could not be saved",
                   isPresented: Binding(get: { storage.saveProblem != nil || snippetStore.saveProblem != nil },
                                        set: {
                                            if !$0 { storage.saveProblem = nil; snippetStore.saveProblem = nil }
                                        })) {
                Button("Retry") {
                    // Let the alert finish dismissing before a failed retry can
                    // present its error again.
                    DispatchQueue.main.async { storage.retrySave(); snippetStore.retrySave() }
                }
                Button("Keep Editing", role: .cancel) {}
            } message: {
                Text([storage.saveProblem, snippetStore.saveProblem].compactMap { $0 }.joined(separator: "\n\n")
                     + "\n\nThe changes are still in memory. Try saving again before quitting \(appName).")
            }
    }

    private var groupCloseTitle: String {
        let count = appState.pendingCloseGroup?.count ?? 0
        return count == 1 ? "Close 1 tab?" : "Close \(count) tabs?"
    }

    private var closeTitle: String {
        let title = connectionStore.connections.first { $0.id == appState.pendingClose }?.title
        return title.map { "Close the connection to \($0)?" } ?? "Close the connection?"
    }
}

/// A one-pixel separator that stays one pixel on Retina.
struct Divider1: View {
    private let color: RGB
    private let vertical: Bool

    init(_ color: RGB, vertical: Bool = false) {
        self.color = color
        self.vertical = vertical
    }

    var body: some View {
        Rectangle()
            .fill(color.color)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}
