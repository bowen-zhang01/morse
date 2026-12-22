import SwiftUI

/// The main window's toolbar: what acts on the window as a whole. Everything
/// here is also in the menu bar, and an item that could do nothing right now
/// is not shown.
struct MainToolbar: ToolbarContent {
    @Environment(\.theme) private var theme
    @Environment(AppState.self) private var appState
    @Environment(ConnectionStore.self) private var connectionStore
    @Environment(SessionStorage.self) private var storage
    @Environment(SnippetStore.self) private var snippetStore
    var workspaceMenu: WorkspaceMenu?
    @Binding var inspectorShown: Bool

    var body: some ToolbarContent {
        if let workspaceMenu {
            ToolbarItem(placement: .navigation) { workspaceMenu }
        }
        if storage.hasUnsavedChanges || snippetStore.hasUnsavedChanges {
            ToolbarItem(placement: .primaryAction) { unsavedButton }
        } else if storage.url == nil {
            sampleDataNote
        }
        ToolbarItem(placement: .primaryAction) { TransferItem() }
        ToolbarItemGroup(placement: .primaryAction) {
            if connectionStore.layout != .single { broadcastToggle }
            layoutMenu
        }
        ToolbarItem(placement: .primaryAction) { inspectorButton }
    }

    /// Sessions and snippets that could not be written are still in memory,
    /// and quitting would lose them, so this stays until they are saved.
    private var unsavedButton: some View {
        Button {
            storage.retrySave()
            snippetStore.retrySave()
        } label: {
            Label("Not Saved — Retry", systemImage: "exclamationmark.triangle.fill")
                .labelStyle(.titleAndIcon)
        }
        .tint(.orange)
        .help("The changes are still in memory. Click to try saving again before quitting.")
    }

    /// A launch route or `-sb-sample` keeps the tree in memory. Without a sign
    /// of it, sessions created in such a window look saved and are not — which
    /// is how a debug launch once passed for the real app.
    @ToolbarContentBuilder
    private var sampleDataNote: some ToolbarContent {
        let note = Text("Sample Data")
            .font(.subheadline)
            .foregroundStyle(theme.textSecondary.color)
            .padding(.trailing, 6)
            .help("In memory only: nothing in this window is saved")
            .accessibilityLabel("Sessions in this window are not saved")
        if #available(macOS 26, *) {
            // Glass would make it look like something to press.
            ToolbarItem(placement: .primaryAction) { note }.sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .primaryAction) { note }
        }
    }

    private var broadcastToggle: some View {
        let isOn = connectionStore.isBroadcasting && connectionStore.canBroadcast
        return Toggle(isOn: Binding(get: { isOn }, set: { _ in connectionStore.toggleBroadcast() })) {
            Label("Broadcast Input", systemImage: "antenna.radiowaves.left.and.right")
        }
        .tint(.orange)
        .disabled(!connectionStore.canBroadcast)
        .help(connectionStore.canBroadcast
              ? (isOn ? "Stop typing into every pane (⇧⌘I)" : "Type into every visible pane at once (⇧⌘I)")
              : "Open terminals in at least two panes to type into them together")
    }

    private var layoutMenu: some View {
        let layout = Binding(get: { connectionStore.layout }, set: { connectionStore.setLayout($0) })
        return Menu {
            Picker("Panes", selection: layout) {
                ForEach(PaneLayout.allCases, id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label("Panes", systemImage: connectionStore.layout.symbol)
        }
        .help("Split the window into panes")
    }

    private var inspectorButton: some View {
        Button { inspectorShown.toggle() } label: {
            Label("Inspector", systemImage: "sidebar.trailing")
        }
        .help(inspectorShown ? "Hide the inspector (⌥⌘I)" : "Show the machine’s status, files and snippets (⌥⌘I)")
    }
}

/// The saved arrangements of tabs and panes, named for the one in use.
struct WorkspaceMenu: View {
    @Environment(ConnectionStore.self) private var connectionStore
    var perform: (AppState.WorkspaceAction) -> Void

    var body: some View {
        let workspaces = connectionStore.workspaces
        let active = workspaces.first { $0.id == connectionStore.workspaceID }
        let conflicts = connectionStore.fileConflictTabs
        Menu {
            Picker("Workspace", selection: Binding(get: { connectionStore.workspaceID },
                                                   set: { perform(.select($0)) })) {
                Text("Default").tag(UUID?.none)
                ForEach(workspaces) { workspace in
                    Label("\(workspace.name) (\(workspace.memory.tabs.count))",
                          systemImage: (workspace.memory.layout ?? .single).symbol)
                        .tag(UUID?.some(workspace.id))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Save Current Workspace…") { perform(.save) }
            if active != nil { Button("Update Workspace") { perform(.update) } }
            Menu("Manage Workspaces") {
                ForEach(workspaces) { workspace in
                    Menu(workspace.name) {
                        Button("Rename…") { perform(.rename(workspace.id)) }
                        Button("Delete…", role: .destructive) { perform(.delete(workspace.id)) }
                    }
                }
            }
            if !conflicts.isEmpty {
                Divider()
                ForEach(conflicts) { tab in
                    Button("Resolve File Conflict: \(connectionStore.workspaceLabel(for: tab.id)) / \(tab.title)",
                           systemImage: "exclamationmark.triangle") {
                        perform(.showTransfer(tab.id))
                    }
                }
            }
        } label: {
            Label(active?.name ?? "Default",
                  systemImage: conflicts.isEmpty ? "square.stack.3d.up" : "exclamationmark.triangle.fill")
                .labelStyle(.titleAndIcon)
        }
        .help(conflicts.isEmpty ? "Switch between saved arrangements of tabs and panes"
                                : "A file changed on both sides needs an answer")
    }
}

extension PaneLayout {
    var symbol: String {
        switch self {
        case .single: "rectangle"
        case .sideBySide: "rectangle.split.2x1"
        case .stacked: "rectangle.split.1x2"
        case .grid: "rectangle.split.2x2"
        }
    }

    /// The View menu's names.
    var title: String {
        switch self {
        case .single: "Single Pane"
        case .sideBySide: "Split Vertically"
        case .stacked: "Split Horizontally"
        case .grid: "Four Panes"
        }
    }
}

/// Files on their way between a remote desktop and the Mac's clipboard — from
/// any tab, since a copy is fetched once the user has gone elsewhere, often to
/// another tab.
private struct TransferItem: View {
    @Environment(\.theme) private var theme
    @Environment(ConnectionStore.self) private var connectionStore

    private struct Transfer {
        var title: String
        var symbol: String
        var help: String
        var share: Double?
        var isRunning = false
        var hasFailed = false
        /// `nil` when it will go away by itself.
        var dismiss: (() -> Void)?
    }

    var body: some View {
        if let transfer = connectionStore.connections.lazy.compactMap(transfer(of:)).first {
            HStack(spacing: 6) {
                if transfer.isRunning {
                    if let share = transfer.share {
                        ProgressView(value: share).progressViewStyle(.circular)
                    } else {
                        ProgressView()
                    }
                } else {
                    Image(systemName: transfer.symbol)
                        .foregroundStyle((transfer.hasFailed ? theme.danger : theme.success).color)
                }
                Text(transfer.title).font(.subheadline)
                if let dismiss = transfer.dismiss {
                    Button(transfer.isRunning ? "Stop Copying" : "Dismiss", systemImage: "xmark.circle.fill",
                           action: dismiss)
                        .borderlessIcons()
                }
            }
            .controlSize(.small)
            .padding(.horizontal, 8)
            .fixedSize()
            .help(transfer.help)
        }
    }

    private func transfer(of tab: Connection) -> Transfer? {
        if let desktop = tab.desktop, let download = desktop.download {
            let files = download.fileCount == 1 ? "1 file" : "\(download.fileCount) files"
            switch download.state {
            case .copying:
                let share = download.total > 0 ? min(1, Double(download.copied) / Double(download.total)) : nil
                return Transfer(title: "Copying \(files)…", symbol: "arrow.down.doc",
                                help: "Copying files from \(tab.title) to the Mac’s clipboard",
                                share: share, isRunning: true, dismiss: desktop.dismissDownload)
            case .done:
                return Transfer(title: download.fileCount == 1 ? "File ready to paste" : "Files ready to paste",
                                symbol: "checkmark.circle.fill", help: "Copied from \(tab.title)")
            case .failed(let reason):
                return Transfer(title: "Copying files failed", symbol: "exclamationmark.triangle.fill", help: reason,
                                hasFailed: true, dismiss: desktop.dismissDownload)
            case .cancelled:
                return nil
            }
        }
        if let desktop = tab.vnc, let copy = desktop.fileCopy {
            let isRunning = !copy.done && copy.error == nil
            return Transfer(title: label(copy), symbol: copy.error == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                            help: copy.error ?? (copy.sending ? "Copying files to the remote desktop"
                                                              : "Copying files to the Mac’s clipboard"),
                            isRunning: isRunning, hasFailed: copy.error != nil, dismiss: desktop.dismissFileCopy)
        }
        return nil
    }

    private func label(_ copy: VNCDesktop.FileCopy) -> String {
        if copy.error != nil { return "Copying files failed" }
        if copy.done {
            if !copy.sending { return "Files ready to paste" }
            switch copy.paste {
            case .ready: return "Files ready to paste"
            case .waiting: return "Files uploaded · sending Paste…"
            case .sent: return "Files uploaded · Paste sent"
            case .cancelled, nil: return "Files uploaded · Paste cancelled"
            }
        }
        return "Copying files… \(ByteCountFormatter.string(fromByteCount: copy.copied, countStyle: .file))"
    }
}
