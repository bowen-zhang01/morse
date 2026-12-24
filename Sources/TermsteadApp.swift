import SwiftUI

@main
struct TermsteadApp: App {
    @State private var themeStore = ThemeStore()
    @State private var storage: SessionStorage
    @State private var sessionStore: SessionStore
    @State private var snippetStore: SnippetStore
    @State private var appState = AppState()
    @State private var connectionStore = ConnectionStore()
    @State private var updater = AppUpdater()
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    init() {
        // No AppKit window restoration. Window frames are kept by `FrameKeeper`,
        // and restored state did harm: a saved state with no windows in it
        // brought the app up with no window at all, and a restored Settings
        // window came back modal before anything else could be used.
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
        // The app's tabs are its own. macOS's window tabs added a second "Show
        // Tab Bar" to the View menu that had nothing to do with them.
        NSWindow.allowsAutomaticWindowTabbing = false
        SBFont.verifyBundledFonts()
        let storage = SessionStorage.forThisLaunch()
        _storage = State(initialValue: storage)
        _sessionStore = State(initialValue: storage.makeStore())
        _snippetStore = State(initialValue: SnippetStore.forThisLaunch(storage))
    }

    var body: some Scene {
        WindowGroup(appName) {
            MainView()
                .background(SessionAutosave(storage: storage))
                .onAppear {
                    TransferNotifications.shared.start()
                    let state = appState
                    TransferNotifications.shared.onOpen = { [weak state] id in
                        state?.workspaceAction = .showTransfer(id)
                        state?.mainWindow?.deminiaturize(nil)
                        state?.mainWindow?.makeKeyAndOrderFront(nil)
                    }
                    appDelegate.connectionStore = connectionStore
                    appDelegate.themeStore = themeStore
                    appDelegate.appState = appState
                    appDelegate.tabMemoryKey = storage.tabMemoryKey
                    appState.onMainWindow = appDelegate.quitWhenClosing
                }
                .environment(themeStore)
                .environment(sessionStore)
                .environment(snippetStore)
                .environment(storage)
                .environment(connectionStore)
                .environment(appState)
                .environment(\.theme, themeStore.current)
                .frame(minHeight: Metrics.minWindowHeight)
        }
        .defaultSize(width: Metrics.defaultWindowSize.width,
                     height: Metrics.defaultWindowSize.height)
        .commands {
            commands
            S3FileCommands()
        }

        Settings {
            SettingsView()
                .environment(themeStore)
                .environment(appState)
                .environment(\.theme, themeStore.current)
        }
    }

    /// A form is app-modal, but whether a SwiftUI menu command honours that is
    /// not documented, so everything that would reach past the form is
    /// switched off while one is up — and while Settings is the window in use.
    private var formIsOpen: Bool { appState.isModalOpen }

    /// Find searches a terminal's text; a remote desktop has none to search.
    private var activeIsTerminal: Bool { connectionStore.active?.kind.hasTerminal == true }

    /// The tab in front's remote desktop, while it is on screen.
    private var activeDesktop: RDPDesktop? {
        connectionStore.active?.desktop.flatMap { $0.phase == .showing ? $0 : nil }
    }

    private var activeVNC: VNCDesktop? {
        connectionStore.active?.vnc.flatMap { $0.phase == .showing ? $0 : nil }
    }

    private var canSendRemoteKeys: Bool { activeDesktop != nil || activeVNC?.viewOnly == false }

    /// Next and previous tab go round the focused pane's tabs only.
    private var focusedTabCount: Int { connectionStore.tabs(in: connectionStore.focusedPane).count }

    @CommandsBuilder
    private var commands: some Commands {
        // The stock item, with the source and the original added to the panel.
        CommandGroup(replacing: .appInfo) {
            Button("About \(appName)") { AboutPanel.show() }
        }
        CommandGroup(after: .appInfo) {
            if AppUpdater.isAvailable {
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.isActive || formIsOpen)
            }
        }
        CommandGroup(replacing: .newItem) {
            Button("New Session…") { appState.route = .newSession(parentGroupID: nil) }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(formIsOpen)
            Button("New Group…") { appState.route = .newGroup(parentGroupID: nil) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(formIsOpen)
            Divider()
            Menu("Workspaces") {
                Button("Save Current Workspace…") { appState.workspaceAction = .save }
                if !connectionStore.workspaces.isEmpty {
                    if connectionStore.workspaceID != nil {
                        Button("Update Workspace") { appState.workspaceAction = .update }
                    }
                    Divider()
                    Button("Default") { appState.workspaceAction = .select(nil) }
                        .disabled(connectionStore.workspaceID == nil)
                    ForEach(connectionStore.workspaces) { workspace in
                        Button(workspace.name) { appState.workspaceAction = .select(workspace.id) }
                            .disabled(connectionStore.workspaceID == workspace.id)
                    }
                    Divider()
                    Menu("Manage Workspaces") {
                        ForEach(connectionStore.workspaces) { workspace in
                            Menu(workspace.name) {
                                Button("Rename…") { appState.workspaceAction = .rename(workspace.id) }
                                Button("Delete…") { appState.workspaceAction = .delete(workspace.id) }
                            }
                        }
                    }
                    ForEach(connectionStore.fileConflictTabs) { tab in
                        Button("Resolve File Conflict: \(connectionStore.workspaceLabel(for: tab.id)) / \(tab.title)") {
                            appState.workspaceAction = .showTransfer(tab.id)
                        }
                    }
                }
            }
            .disabled(formIsOpen)
            Divider()
            Button("Import Sessions…") { appState.route = .sessionTransfer(.importFile(groupID: sessionStore.selectedGroupID)) }
                .disabled(formIsOpen || appState.isImporting)
            Button("Export Sessions…") { appState.route = .sessionTransfer(.export(groupID: nil)) }
                .disabled(formIsOpen || sessionStore.sessions.isEmpty)
            Button("Import from ~/.ssh/config") {
                Task { await appState.importSSHConfig(into: sessionStore) }
            }
            .disabled(formIsOpen || appState.isImporting)
            Divider()
            Button("Show Local Edits in Finder") {
                do {
                    try FileManager.default.createDirectory(at: FileBrowser.editsDirectory,
                        withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    NSWorkspace.shared.open(FileBrowser.editsDirectory)
                } catch {
                    NSApp.presentError(error)
                }
            }
            .disabled(formIsOpen)
        }
        // Replace the stock Find submenu, which drives SwiftTerm's own find bar.
        // Next goes up, into older output, as in iTerm2.
        CommandGroup(replacing: .textEditing) {
            Button(appState.searchBrowser(in: connectionStore) == nil ? "Find…" : "Find Files…") {
                appState.openContextFind(in: connectionStore)
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(formIsOpen || (appState.searchBrowser(in: connectionStore) == nil && !activeIsTerminal))
            let searchesGroup = appState.searchBrowser(in: connectionStore) == nil
                && connectionStore.terminalSearchTargets.count > 1
            Button(searchesGroup ? "Find in Broadcast Panes…" : "Find in Active Pane…") {
                appState.openContextFind(in: connectionStore)
            }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(formIsOpen || (appState.searchBrowser(in: connectionStore) == nil && !activeIsTerminal))
            Button("Find Next") { appState.find(in: connectionStore.terminalSearchTargets.map(\.terminalView), upward: true) }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(!activeIsTerminal || appState.findQuery.isEmpty || formIsOpen)
            Button("Find Previous") { appState.find(in: connectionStore.terminalSearchTargets.map(\.terminalView), upward: false) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(!activeIsTerminal || appState.findQuery.isEmpty || formIsOpen)
        }
        // The active tab only, as in Terminal and iTerm2; the size every tab
        // starts at is in Settings. ⌘= reaches "Bigger" through
        // `AppDelegate.plusForEquals`.
        CommandGroup(after: .toolbar) {
            // ⌘B toggles the sidebar without consuming the terminal's ⌃B.
            Button(appState.isSidebarHidden ? "Show Sidebar" : "Hide Sidebar") {
                appState.isSidebarHidden.toggle()
            }
            .keyboardShortcut("b", modifiers: .command)
            .disabled(formIsOpen)
            // ⌥⌘I is macOS's own shortcut for an inspector.
            let inspectorShown = appState.showsInspector(in: connectionStore)
            Button(inspectorShown ? "Hide Inspector" : "Show Inspector") {
                appState.setInspector(shown: !inspectorShown, in: connectionStore)
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
            .disabled(formIsOpen || connectionStore.presentsDesktop)
            Picker("Inspector", selection: Binding(get: { appState.inspectorTab },
                                                   set: { appState.showInspector($0, in: connectionStore) })) {
                ForEach(AppState.InspectorTab.allCases) { Text($0.label).tag($0) }
            }
            .disabled(formIsOpen || connectionStore.presentsDesktop)
            Divider()
            Button("Bigger") { zoom(by: 1) }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(!canZoom(by: 1))
            Button("Smaller") { zoom(by: -1) }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(!canZoom(by: -1))
            // In a remote desktop the same keys zoom it (`RDPDesktop.zoom`).
            if let desktop = connectionStore.active?.desktop {
                Button("Default Zoom") { desktop.resetZoom() }
                    .keyboardShortcut("0", modifiers: .command)
                    .disabled(desktop.zoomOverride == 0 || formIsOpen)
            } else if let desktop = connectionStore.active?.vnc {
                Button("Fit Desktop to Tab") { desktop.setZoom(0) }
                    .keyboardShortcut("0", modifiers: .command).disabled(formIsOpen)
                Menu("Desktop Scale") {
                    ForEach(VNCDesktop.zoomSteps, id: \.self) { percent in
                        Button("\(percent)%") { desktop.setZoom(percent) }
                    }
                    Divider()
                    Button("Custom Scale…") { desktop.asksScale = true }
                }.disabled(formIsOpen)
                Menu("Server Resolution…") {
                    Text("Changes the shared server desktop for all viewers.")
                    ForEach([800, 900, 1080, 1440], id: \.self) { height in
                        let width = [800: 1280, 900: 1440, 1080: 1920, 1440: 2560][height]!
                        Button("\(width) × \(height)") {
                            desktop.requestResolution(width: width, height: height)
                        }
                    }
                    if let message = desktop.resizeMessage { Text(message) }
                }.disabled(!desktop.supportsResize || desktop.viewOnly || formIsOpen)
            } else {
                Button("Default Font Size") { connectionStore.active?.fontSize = nil }
                    .keyboardShortcut("0", modifiers: .command)
                    .disabled(!activeIsTerminal || connectionStore.active?.fontSize == nil || formIsOpen)
            }
            Divider()
            Button(connectionStore.presentsDesktop ? "Exit Full Screen Tab" : "Full Screen Tab") {
                let presenting = connectionStore.presentsDesktop
                connectionStore.presentsDesktop.toggle()
                if let window = NSApp.keyWindow,
                   window.styleMask.contains(.fullScreen) == presenting { window.toggleFullScreen(nil) }
            }
            .keyboardShortcut("f", modifiers: [.command, .control, .option])
            .disabled(formIsOpen || (!connectionStore.presentsDesktop && connectionStore.active?.vnc == nil))
            // ⌘D and ⇧⌘D as in iTerm2.
            ForEach(PaneLayout.allCases, id: \.self) { layout in
                let button = Button(layout.title) { connectionStore.setLayout(layout) }
                    .disabled(formIsOpen || connectionStore.layout == layout)
                switch layout {
                case .sideBySide: button.keyboardShortcut("d", modifiers: .command)
                case .stacked: button.keyboardShortcut("d", modifiers: [.command, .shift])
                default: button
                }
            }
            // Beside ⌥⌘I, which iTerm2 broadcasts with: on a Mac that is the
            // inspector's, and pressed by habit it must not start typing into
            // every server at once.
            Button(connectionStore.isBroadcasting ? "Stop Broadcasting Input" : "Broadcast Input") {
                connectionStore.toggleBroadcast()
            }
            .keyboardShortcut("i", modifiers: [.command, .shift])
            .disabled((!connectionStore.canBroadcast && !connectionStore.isBroadcasting) || formIsOpen)
            // ⌘] and ⌘[, as iTerm2 moves between its split panes.
            Button("Next Pane") { connectionStore.focusPane(offset: 1) }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(connectionStore.layout == .single || formIsOpen)
            Button("Previous Pane") { connectionStore.focusPane(offset: -1) }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(connectionStore.layout == .single || formIsOpen)
            Divider()
        }
        // No help book, so no "Termstead Help": the stock item only says help
        // isn't available. The Help menu keeps macOS's own menu search.
        CommandGroup(replacing: .help) {}
        // The stock File ▸ Close took ⌘W, and SwiftUI quietly dropped the
        // shortcut from Close Tab: ⌘W closed the main window, leaving the app
        // running with no window. The forms close on ⌘W by themselves
        // (`FormWindow`), and Settings through Close Tab's own item.
        CommandGroup(replacing: .saveItem) {}
        CommandMenu("Session") {
            // No bare Return shortcut: the terminal needs that key.
            Button("Connect") { connectSelected() }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(sessionStore.selectedID == nil || formIsOpen)
            Button("Session Settings…") {
                if let id = sessionStore.selectedID { appState.route = .sessionSettings(id: id) }
            }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(sessionStore.selectedID == nil || formIsOpen)
            Divider()
            Button("Connect to Address…") {
                // The first-launch screen has the field inline; otherwise the form.
                if connectionStore.connections.isEmpty {
                    appState.focusQuickConnect()
                } else {
                    appState.route = .quickConnect
                }
            }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(formIsOpen)
            Button("New Tab…") { appState.route = .quickConnect }
            .keyboardShortcut("t", modifiers: .command)
            .disabled(formIsOpen)
            Button("New Local Terminal") { connectionStore.openLocalTerminal() }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(formIsOpen)
            // One item for ⌘W, which closes whatever is in front.
            Button(appState.isSettingsInFront ? "Close Window" : "Close Tab") {
                if appState.isSettingsInFront {
                    NSApp.keyWindow?.performClose(nil)
                } else if let id = connectionStore.active?.id {
                    appState.requestClose(id, in: connectionStore,
                                          confirm: themeStore.confirmClosingConnection)
                }
            }
                .keyboardShortcut("w", modifiers: .command)
                .disabled(!appState.isSettingsInFront && (connectionStore.active == nil || formIsOpen))
            Divider()
            Menu("Snippets") {
                // ⌃⌥1 to ⌃⌥9 for the first nine: ⌘1… are left free, as tabs'
                // numbers in other terminals, and ⌃2 or ⌃6 alone are keys
                // for the program in the terminal (⌃6 is nvim's last file).
                ForEach(Array(snippetStore.snippets.prefix(9).enumerated()), id: \.element.id) { index, snippet in
                    Button(snippet.name) { connectionStore.send(snippet) }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [.control, .option])
                        .disabled(connectionStore.snippetTarget == nil || formIsOpen)
                }
                ForEach(snippetStore.snippets.dropFirst(9)) { snippet in
                    Button(snippet.name) { connectionStore.send(snippet) }
                        .disabled(connectionStore.snippetTarget == nil || formIsOpen)
                }
                if !snippetStore.snippets.isEmpty { Divider() }
                Button("New Snippet…") { appState.route = .snippet(id: nil) }
                    .disabled(formIsOpen)
                Button("Show Snippets") { appState.showInspector(.snippets, in: connectionStore) }
                    .disabled(formIsOpen || connectionStore.presentsDesktop)
            }
            if connectionStore.active == nil || activeIsTerminal {
                Button(connectionStore.active?.isLogging == true ? "Stop Logging" : "Start Logging") {
                    guard let tab = connectionStore.active else { return }
                    if tab.isLogging { tab.stopLog() } else { connectionStore.startLog(tab) }
                }
                    .disabled(connectionStore.active == nil || formIsOpen)
                Button("Show Log in Finder") {
                    if let url = connectionStore.active.flatMap({ $0.log?.url ?? $0.lastLogURL }) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
                    .disabled(connectionStore.active.flatMap({ $0.log?.url ?? $0.lastLogURL }) == nil || formIsOpen)
            }
            Divider()
            // Keys a Mac keeps for itself, for the remote desktop in front.
            if let desktop = activeVNC {
                VNCSpecialKeysMenu(desktop: desktop)
                    .disabled(desktop.viewOnly || formIsOpen)
            }
            Button("Send Ctrl+Alt+Del") {
                activeDesktop?.sendControlAltDelete()
                activeVNC?.sendControlAltDelete()
            }
                .disabled(!canSendRemoteKeys || formIsOpen)
            Button("Send Windows Key") {
                activeDesktop?.sendWindowsKey()
                activeVNC?.sendWindowsKey()
            }
                .disabled(!canSendRemoteKeys || formIsOpen)
            Divider()
            // ⇧⌘[ and ⇧⌘], as in Safari, Terminal and Xcode. Declared as the
            // characters those keys type, "{" and "}" with ⌘, the way Terminal
            // does: a menu matches by character, and "[" with ⇧⌘ never sees
            // the "}" the keyboard sends (see `TabKeysTests`).
            Button("Show Previous Tab") { connectionStore.showTab(offset: -1) }
                .keyboardShortcut("{", modifiers: .command)
                .disabled(focusedTabCount < 2 || formIsOpen)
            Button("Show Next Tab") { connectionStore.showTab(offset: 1) }
                .keyboardShortcut("}", modifiers: .command)
                .disabled(focusedTabCount < 2 || formIsOpen)
        }
        if DevelopmentLaunch.isActive {
            CommandMenu("Debug") {
                Button("Load Sample Data") { sessionStore.loadSample() }
                    .disabled(formIsOpen)
                // The Docker lab in TestLab/: real servers to connect to.
                Button("Add Test Lab Sessions") { sessionStore.addTestLab() }
                    .disabled(formIsOpen)
                Button("Clear All Sessions") { sessionStore.clearAll() }
                    .disabled(formIsOpen)
            }
        }
    }

    private func connectSelected() {
        guard let id = sessionStore.selectedID else { return }
        connectionStore.connect(sessionID: id, in: sessionStore)
    }

    private func zoom(by delta: Int) {
        guard let connection = connectionStore.active else { return }
        if let desktop = connection.desktop { return desktop.zoom(by: delta) }
        if let desktop = connection.vnc { return desktop.zoom(by: delta) }
        guard connection.kind.hasTerminal else { return }
        connection.fontSize = themeStore.zoomedSize(from: connection.fontSize, by: delta)
    }

    /// False at either end of the range, so the menu shows there is no further to go.
    private func canZoom(by delta: Int) -> Bool {
        guard let connection = connectionStore.active, !formIsOpen else { return false }
        if let desktop = connection.desktop { return desktop.zoomed(by: delta) != nil }
        if let desktop = connection.vnc { return desktop.zoomed(by: delta) != nil }
        guard connection.kind.hasTerminal else { return false }
        let size = connection.fontSize ?? themeStore.terminalFontSize
        return (themeStore.zoomedSize(from: connection.fontSize, by: delta) ?? themeStore.terminalFontSize) != size
    }
}

/// The window's geometry.
enum Metrics {
    static let sidebarWidth: CGFloat = 250
    static let sidebarMinimumWidth: CGFloat = 200
    static let sidebarMaximumWidth: CGFloat = 420
    static let inspectorWidth: CGFloat = 300
    /// The file list's toolbar and three columns still fit.
    static let inspectorMinimumWidth: CGFloat = 270
    static let inspectorMaximumWidth: CGFloat = 560
    static let minimumPaneWidth: CGFloat = 240
    /// Two panes side by side, whatever the layout. When it followed the
    /// layout, each split had the columns laid out anew, and the inspector
    /// came out of it at its narrowest.
    static let minimumWorkspaceWidth = 2 * minimumPaneWidth + 1
    static let tabBarHeight: CGFloat = 36
    /// The longest a tab's title gets before it is shortened in the middle,
    /// where a host name and a port both stay readable.
    static let tabTitleMaxWidth: CGFloat = 180
    static let defaultWindowSize = CGSize(width: 1280, height: 800)
    static let minWindowHeight: CGFloat = 440
}

/// Asks before quitting ends live connections, and sees that it does. AppKit's
/// quit path, since SwiftUI has no hook of its own that can cancel termination.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var connectionStore: ConnectionStore?
    weak var themeStore: ThemeStore?
    weak var appState: AppState?
    var tabMemoryKey: String?
    private var mainWindowClosing: MainWindowClosing?
    /// It is the main window's close button that quits, for the question to say.
    private var isClosingWindow = false
    private var didEndConnections = false

    /// See `MainWindowClosing`.
    func quitWhenClosing(_ window: NSWindow) {
        guard mainWindowClosing?.window !== window else { return }
        mainWindowClosing = MainWindowClosing(window, buttonPressed: { [weak self] in
            self?.isClosingWindow = true
            NSApp.terminate(nil)
            // Still here: the user chose Cancel.
            self?.isClosingWindow = false
        }, closed: { [weak self] in
            self?.endConnections()
            DispatchQueue.main.async { NSApp.terminate(nil) }
        })
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                MainActor.assumeIsolated { Self.traceEscape(event) }
            }
            return Self.plusForEquals(event) ?? event
        }
    }

    /// Where Escape is headed, for the modal log: which window has the
    /// keyboard and what inside it will see the key first.
    private static func traceEscape(_ event: NSEvent) {
        let responder = NSApp.keyWindow?.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
        modalLog.debug("escape: key window \(NSApp.keyWindow?.title ?? "none", privacy: .public), responder \(responder, privacy: .public), modal \(NSApp.modalWindow?.title ?? "none", privacy: .public), event window \(event.window?.title ?? "none", privacy: .public)")
    }

    /// ⌘= as ⌘+. "Bigger" is ⌘+, which takes Shift on most layouts, and AppKit
    /// matches a menu's key equivalent by character, so ⌘= alone — the key
    /// people press to zoom — matched nothing. Rewritten, it reaches the menu
    /// item, which still decides whether it is enabled.
    nonisolated static func plusForEquals(_ event: NSEvent) -> NSEvent? {
        guard event.type == .keyDown,
              event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
              event.charactersIgnoringModifiers == "=" else { return nil }
        return NSEvent.keyEvent(with: .keyDown, location: event.locationInWindow,
                                modifierFlags: event.modifierFlags.union(.shift),
                                timestamp: event.timestamp, windowNumber: event.windowNumber,
                                context: nil, characters: "+", charactersIgnoringModifiers: "+",
                                isARepeat: event.isARepeat, keyCode: event.keyCode)
    }

    /// Info.plist must not declare sudden or automatic termination: with them
    /// the app was ended straight after `applicationShouldTerminate`, and this
    /// never ran.
    func applicationWillTerminate(_ notification: Notification) {
        endConnections()
    }

    /// Ends every connection, in whatever tab, workspace or tunnel, and waits
    /// until it is gone. The terminals hang up as the app ends, but that alone
    /// left ssh to finish in its own time, with nobody to see that it did.
    private func endConnections() {
        guard !didEndConnections else { return }
        didEndConnections = true
        FileBrowser.cleanClipboardFiles()
        // Quitting bypasses tab closure, including in windows without tab memory.
        // Leave the tabs in place for the snapshot below.
        for tab in connectionStore?.allTabs ?? [] { tab.stopFileBrowser() }
        rememberTabs()
        connectionStore?.endAll()
        ProcessReaper.shared.waitForEnd()
    }

    /// Written on the way out, quit or update alike, so the list is the one the
    /// user last saw. With the option off nothing is kept, and turning it on
    /// later does not bring back an old set of tabs.
    private func rememberTabs() {
        guard let tabMemoryKey, let connectionStore, let themeStore else { return }
        if themeStore.reopenTabsAtLaunch {
            var memory = TabMemory(connectionStore)
            memory.workspaceAppearance = appState?.windowLayout
            memory.save(to: .standard, key: tabMemoryKey)
        } else {
            UserDefaults.standard.removeObject(forKey: tabMemoryKey)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !didEndConnections, let connectionStore, let themeStore, themeStore.confirmClosingConnection else {
            return .terminateNow
        }
        let live = connectionStore.liveCount
        guard live > 0 else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = isClosingWindow ? "Close the window and quit \(appName)?" : "Quit \(appName)?"
        alert.informativeText = live == 1
            ? "A connection is still open. Quitting ends it."
            : "\(live) connections are still open. Quitting ends them."
        if connectionStore.holdsDesktopOpen {
            alert.informativeText += "\n\nA command keeps a desktop open. Close its tab first if you want \(appName) to check that the desktop is closed again."
        }
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }
}
