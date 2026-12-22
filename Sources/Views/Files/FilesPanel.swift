import AppKit
import SwiftUI

private struct S3TransferKey: FocusedValueKey {
    typealias Value = @MainActor (Bool) -> Void
}

private extension FocusedValues {
    var s3Transfer: S3TransferKey.Value? {
        get { self[S3TransferKey.self] }
        set { self[S3TransferKey.self] = newValue }
    }
}

/// Keep server-only actions in File, scoped to the selected S3 pane.
struct S3FileCommands: Commands {
    @FocusedValue(\.s3Transfer) private var transfer

    var body: some Commands {
        CommandGroup(after: .newItem) {
            if let transfer {
                Divider()
                Button("Copy on S3…") { transfer(false) }
                Button("Move on S3…") { transfer(true) }
            }
        }
    }
}

/// The inspector's Files page: the server of the tab in front, browsed over
/// SFTP, or this Mac's disk for a local terminal. Beside a tab that is itself
/// a file browser it shows this Mac, to copy from one to the other.
struct FilesPanel: View {
    @Environment(ConnectionStore.self) private var connectionStore
    @Environment(AppState.self) private var appState

    var body: some View {
        if let connection = connectionStore.active {
            if connection.kind == .vnc {
                if let title = connection.fileAccessTitle, connection.fileAccessProblem == nil {
                    FileBrowserView(browser: connection.fileBrowser, title: title)
                        .id(connection.id)
                } else {
                    desktopFiles(of: connection)
                }
            } else if connection.kind.isFileBrowser {
                let remote = connection.fileBrowser
                FileBrowserView(browser: appState.localFiles, title: "This Mac",
                                transfer: .init(title: "Upload to Remote Folder", symbol: "arrow.left",
                                                available: connection.isLoggedIn && remote.canUpload) { files in
                    remote.upload(files.map { URL(fileURLWithPath: $0.path) })
                })
            } else if connection.kind == .rdp || connection.kind == .telnet {
                unavailable("No Files Here",
                            "Files are browsed over SFTP, which \(connection.kind == .rdp ? "a remote desktop" : "Telnet") does not have.")
            } else if connection.isUnshared {
                unavailable("No Files Here", SFTPError.notShared.description)
            } else if connection.state.isRunning {
                FileBrowserView(browser: connection.fileBrowser, title: connection.title)
                    .id(connection.id)
            } else {
                unavailable("Not Connected", "Press Return in the tab to connect again and browse its files.")
            }
        } else {
            unavailable("Nothing Connected", "The files of the machine in front appear here.")
        }
    }

    /// A VNC session reaches files over ssh, set up on its own.
    private func desktopFiles(of connection: Connection) -> some View {
        EmptyNotice("No File Access", symbol: "folder.badge.questionmark",
                    detail: connection.fileAccessProblem
                        ?? "To upload and download files, turn on file access over SSH in this session’s settings.") {
            if connection.fileAccessTitle != nil, connection.fileAccessProblem != nil {
                Button("Reconnect") { connection.reconnectFileAccess() }
            }
            if let id = connection.sessionID {
                Button("Session Settings…") { appState.route = .sessionSettings(id: id) }
            }
        }
    }

    private func unavailable(_ title: String, _ detail: String) -> some View {
        EmptyNotice(title, symbol: "folder", detail: detail)
    }
}

/// Track the active file panel and handle Find before native text fields.
struct PaneSearchInput: NSViewRepresentable {
    var onClick: (Bool) -> Void = { _ in }
    var onFind: () -> Bool = { false }

    func makeNSView(context: Context) -> InputView { InputView() }
    func updateNSView(_ view: InputView, context: Context) {
        view.onClick = onClick
        view.onFind = onFind
    }

    static func dismantleNSView(_ view: InputView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class InputView: NSView {
        var onClick: (Bool) -> Void = { _ in }
        var onFind: () -> Bool = { false }
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        static func isFindShortcut(_ event: NSEvent) -> Bool {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard modifiers == .command || modifiers == .option || modifiers == [.command, .option] else { return false }
            let key = event.characters(byApplyingModifiers: modifiers.subtracting(.option))?.lowercased()
            return key == "f" || (event.keyCode == 3 && key == "а")
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
                let handled = MainActor.assumeIsolated {
                    guard let self, let window = self.window, (event.window ?? NSApp.keyWindow) === window else {
                        return false
                    }
                    if event.type != .keyDown {
                        self.onClick(self.bounds.contains(self.convert(event.locationInWindow, from: nil)))
                        return false
                    }
                    guard window.attachedSheet == nil, Self.isFindShortcut(event) else { return false }
                    return self.onFind()
                }
                return handled ? nil : event
            }
        }
    }
}

struct FileBrowserView: View {
    struct Transfer {
        var title: String
        var symbol: String
        var available: Bool
        var run: ([RemoteFile]) -> Void
    }

    @Environment(\.theme) private var theme
    @Environment(ConnectionStore.self) private var connectionStore
    @Environment(AppState.self) private var appState
    @Bindable var browser: FileBrowser
    var title: String
    var transfer: Transfer? = nil
    var onFocus: () -> Void = {}
    var defaultListStyle: FileBrowser.ListStyle = .compact
    var searchShortcut = "⌘F"

    @State private var pathText = ""
    @State private var renaming: RemoteFile?
    @State private var serverItems: [RemoteFile] = []
    @State private var serverDestination = ""
    @State private var movingOnServer = false
    @State private var newName = ""
    @State private var creatingFolder = false
    @State private var creatingBucket = false
    @State private var deletingFolder: S3Deletion?
    @State private var pendingDeletion: [RemoteFile]?
    @State private var dropTargeted = false
    @State private var targetedFolder: String?
    @State private var transferConflict: FileTransferQueue.Conflict?
    @State private var showingSearch = false
    @State private var recursiveSearch: RemoteFileSearchView.Request?
    @State private var isRevealingSearchResult = false
    @State private var compactContentWidth: CGFloat = 0
    @FocusState private var listFocused: Bool
    @Environment(\.controlActiveState) private var windowState
    @FocusState private var searchFocused: Bool

    private var browserContent: some View {
        VStack(spacing: 8) {
            toolbar
            HStack(spacing: 4) {
                pathField
                Toggle("Search Files", systemImage: "magnifyingglass", isOn: Binding(
                    get: { showingSearch },
                    set: { if $0 { openSearch() } else { onFocus(); closeSearch() } }
                ))
                .help("Search Files (\(searchShortcut))")
                .disabled(!browser.canSearchFiles)
                viewMenu
            }
            .modifier(FileBarStyle())
            if showingSearch {
                searchField
            }
            if let recursiveSearch {
                RemoteFileSearchView(browser: browser, request: recursiveSearch,
                                     onBack: { self.recursiveSearch = nil }, onReveal: revealSearchResult)
                    .id(recursiveSearch.id)
            } else {
                list
                    .opacity(isRevealingSearchResult ? 0 : 1)
                    .allowsHitTesting(!isRevealingSearchResult)
                    .overlay {
                        if isRevealingSearchResult { ProgressView().controlSize(.small) }
                    }
            }
            if let save = browser.pendingS3Save {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Replace the S3 object with your saved changes?")
                        .font(.callout.weight(.semibold))
                    Text(save.uri)
                        .font(.subheadline.monospaced())
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(save.uri)
                    HStack {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([save.local]) }
                        Spacer(minLength: 0)
                        Button("Keep Local") { browser.resolveS3Save(save, replace: false) }
                        Button("Replace", role: .destructive) { browser.resolveS3Save(save, replace: true) }
                    }
                    .controlSize(.small)
                }
                .padding(10)
                .background(theme.inset.color, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            // Its own view, so a progress tick re-renders the strip and not
            // the file list above it.
            FileActivityStrip(browser: browser, theme: theme) { transferConflict = browser.transfers.conflict }
        }
        .onChange(of: browser.searchFocusRequested, initial: true) { applySearchFocusRequest() }
    }

    var body: some View {
        browserContent
        .background(PaneSearchInput(onClick: { inside in
            guard !appState.isModalOpen else { return }
            if inside {
                onFocus()
                appState.focusedFileBrowser = browser
            } else if appState.focusedFileBrowser === browser {
                appState.focusedFileBrowser = nil
            }
        }))
        .onAppear {
            browser.isShown = true
            browser.start()
            pathText = browser.displayedPath ?? ""
        }
        .onDisappear {
            if appState.focusedFileBrowser === browser { appState.focusedFileBrowser = nil }
            browser.isShown = false
            isRevealingSearchResult = false
            closeSearch()
        }
        .onChange(of: browser.displayedPath) {
            pathText = browser.displayedPath ?? ""
            closeSearch()
            applySearchFocusRequest()
        }
        .onChange(of: browser.sourceRevision) {
            closeSearch()
            renaming = nil
            serverItems = []
            creatingFolder = false
            creatingBucket = false
            deletingFolder = nil
            pendingDeletion = nil
        }
        .onChange(of: listFocused || searchFocused) { _, focused in
            if focused {
                onFocus()
                appState.focusedFileBrowser = browser
            }
        }
        .onChange(of: browser.nameFilter) { recursiveSearch = nil }
        .onChange(of: browser.visibleFiles, initial: true) { updateCompactContentWidth() }
        .onChange(of: browser.horizontalScrolling) { updateCompactContentWidth() }
        .onChange(of: listStyle) { updateCompactContentWidth() }
        .onChange(of: browser.showHidden) { recursiveSearch = nil }
        .onChange(of: browser.transfers.conflict?.id, initial: true) {
            transferConflict = browser.transfers.conflict
        }
        .sheet(isPresented: $creatingBucket) {
            NewBucketSheet(browser: browser)
        }
        .sheet(item: $deletingFolder) { request in
            S3DeletionSheet(browser: browser, request: request)
        }
        .sheet(item: $browser.linkBatch) { batch in
            PresignedLinkSheet(browser: browser, batch: batch)
        }
        .alert("Transfer through this Mac?", isPresented: Binding(
            get: { browser.pendingRelay != nil },
            set: { if !$0 { browser.pendingRelay = nil } }
        ), presenting: browser.pendingRelay) { request in
            Button("Cancel", role: .cancel) {}
            Button("Copy") { browser.transfers.paste(request, relay: true) }
        } message: { request in
            Text(request.message(for: browser))
        }
        .sheet(item: $transferConflict) { conflict in
            TransferConflictSheet(conflict: conflict, queue: browser.transfers)
                .interactiveDismissDisabled()
        }
        .alert("Rename “\(renaming?.name ?? "")”", isPresented: Binding(
            get: { renaming != nil }, set: { if !$0 { renaming = nil } }
        )) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let renaming { browser.rename(renaming, to: newName) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .alert(movingOnServer ? "Move on S3" : "Copy on S3", isPresented: Binding(
            get: { !serverItems.isEmpty }, set: { if !$0 { serverItems = [] } }
        )) {
            TextField("Destination path", text: $serverDestination)
            Button(movingOnServer ? "Move" : "Copy") {
                browser.copyOnServer(serverItems, to: serverDestination, move: movingOnServer)
                serverItems = []
            }
            .disabled(!serverDestination.hasPrefix("/"))
            Button("Cancel", role: .cancel) { serverItems = [] }
        } message: {
            Text(serverItems.count == 1 ? "Enter a path including the new name, or end with / to keep the name. Existing items are kept."
                                        : "Enter a destination folder for these items. Existing items are kept.")
        }
        .alert("New Folder", isPresented: $creatingFolder) {
            TextField("Name", text: $newName)
            Button("Create") { browser.makeDirectory(named: newName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("In \(browser.path ?? "the current folder")")
        }
        .alert(deleteTitle, isPresented: Binding(
            get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }
        ), presenting: pendingDeletion) { files in
            Button("Delete", role: .destructive) {
                browser.delete(files)
                pendingDeletion = nil
            }
            Button("Cancel", role: .cancel) { pendingDeletion = nil }
        } message: { files in
            let includesFolders = files.contains { $0.kind == .directory }
            if browser.isS3 {
                Text("Delete the selected objects from \(title)? \(appName) can’t undo this action.")
            } else if browser.isLocal {
                Text(includesFolders
                     ? "The selected items, including the contents of any folders, will be moved to the Trash."
                     : "The selected files will be moved to the Trash.")
            } else {
                Text(includesFolders
                     ? "The selected items, including the contents of any folders, will be permanently deleted from \(title)."
                     : "The selected files will be permanently deleted from \(title).")
            }
        }
    }

    // MARK: - Toolbar and path

    private var toolbar: some View {
        HStack(spacing: 2) {
            Button("Enclosing Folder", systemImage: "arrow.up") { browser.goUp() }
                .help("Enclosing Folder")
                .disabled(browser.path == nil || browser.path == "/")
            Button("Home Folder", systemImage: "house") { browser.goHome() }
                .help("Home Folder")
            Button("Refresh", systemImage: "arrow.clockwise") { browser.refresh() }
                .help("Refresh")
            if browser.canFollowTerminal {
                Toggle("Follow the Terminal’s Folder", systemImage: "link", isOn: $browser.followsTerminal)
                    .help(browser.followsTerminal ? "Following the terminal’s folder: click to stop"
                                                  : "Follow the terminal’s folder")
            }
            Spacer(minLength: 4)
            if browser.atBucketList {
                Button("New Bucket…", systemImage: "externaldrive.badge.plus") { creatingBucket = true }
                    .help("New Bucket")
                    .disabled(browser.transferClient == nil || browser.isLoading)
            } else {
                Button("New Folder…", systemImage: "folder.badge.plus") {
                    newName = ""
                    creatingFolder = true
                }
                .help("New Folder")
                .disabled(!browser.canUpload)
            }
            Button(browser.isLocal ? "Copy Files Here…" : "Upload Files…", systemImage: "square.and.arrow.up") {
                chooseUploads()
            }
            .help(browser.isLocal ? "Copy files or folders here" : "Upload files or folders")
            .disabled(!browser.canUpload)
            if let transfer {
                Button(transfer.title, systemImage: transfer.symbol) { transfer.run(browser.selectedFiles) }
                    .help(transfer.title)
                    .disabled(recursiveSearch != nil || !transfer.available || !browser.hasSelectedFiles || browser.atBucketList)
            }
        }
        .modifier(FileBarStyle())
    }

    private var pathField: some View {
        TextField("", text: $pathText, prompt: Text(verbatim: "/path"))
            .textFieldStyle(.roundedBorder)
            .font(.callout.monospaced())
            // The folder's own name is at the end.
            .truncationMode(.head)
            .onSubmit { browser.go(to: pathText) }
            .accessibilityLabel(browser.isLocal ? "Local folder" : "Remote folder")
    }

    private var searchField: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                searchInput.frame(minWidth: 180)
                searchSubfoldersButton
            }
            VStack(alignment: .leading, spacing: 4) {
                searchInput
                searchSubfoldersButton
            }
        }
        .controlSize(.small)
    }

    private var searchInput: some View {
        HStack(spacing: 6) {
            TextField("Filter this folder by name", text: $browser.nameFilter)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .task {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    searchFocused = true
                }
                .onSubmit(searchSubfolders)
                .onExitCommand { closeSearch() }
            Button("Close Search", systemImage: "xmark") { closeSearch() }
                .borderlessIcons()
                .help("Close Search")
        }
    }

    private var searchSubfoldersButton: some View {
        Button("Search Subfolders", action: searchSubfolders)
            .fixedSize()
            .help("Search this folder and its subfolders (Return)")
            .disabled(!browser.isFilteringByName || browser.transferClient == nil)
    }

    private func searchSubfolders() {
        guard let root = browser.path, browser.isFilteringByName, browser.transferClient != nil else { return }
        recursiveSearch = .init(root: root, query: browser.searchTerm, showHidden: browser.showHidden)
    }

    private func revealSearchResult(_ file: RemoteFile) {
        isRevealingSearchResult = true
        closeSearch()
        Task {
            await browser.revealSearchResult(file)
            // Folders and failed or superseded requests have no row to scroll to.
            if browser.searchReveal == nil { isRevealingSearchResult = false }
        }
    }

    private func openSearch() {
        guard browser.canSearchFiles else { return }
        onFocus()
        appState.focusedFileBrowser = browser
        if showingSearch {
            searchFocused = true
        } else {
            showingSearch = true
        }
    }

    private func applySearchFocusRequest() {
        guard browser.searchFocusRequested, browser.canSearchFiles else { return }
        browser.searchFocusRequested = false
        openSearch()
    }

    private func closeSearch() {
        guard showingSearch else { return }
        recursiveSearch = nil
        showingSearch = false
        searchFocused = false
        if !browser.nameFilter.isEmpty { browser.nameFilter = "" }
    }

    // MARK: - List

    private var listStyle: FileBrowser.ListStyle { browser.listStyle ?? defaultListStyle }

    private var viewMenu: some View {
        Menu {
            Picker("View as", selection: Binding(
                get: { listStyle },
                set: { browser.listStyle = $0 }
            )) {
                ForEach(FileBrowser.ListStyle.allCases) { style in
                    Text(style.rawValue).tag(style)
                }
            }
            .pickerStyle(.inline)
            if listStyle == .detailed && browser.isS3 {
                Divider()
                Button("Reset Column Widths") { browser.columnWidths.removeAll() }
                    .disabled(browser.columnWidths.isEmpty)
            } else if listStyle == .detailed {
                Divider()
                Menu("Columns") {
                    ForEach(FileBrowser.SortField.metadata) { field in
                        Toggle(field.rawValue, isOn: Binding(
                            get: { browser.metadataColumns.contains(field) },
                            set: { shown in
                                if shown { browser.metadataColumns.insert(field) }
                                else { browser.metadataColumns.remove(field) }
                            }
                        ))
                    }
                    Divider()
                    Button("Reset Column Widths") { browser.columnWidths.removeAll() }
                        .disabled(browser.columnWidths.isEmpty)
                }
            }
            Toggle("Horizontal Scrolling", isOn: $browser.horizontalScrolling)
            Toggle("Show Hidden Files", isOn: $browser.showHidden)
            if browser.isS3, !browser.atBucketList, let path = browser.path {
                Divider()
                Button("Show Deleted Objects…") {
                    appState.route = .s3Versions(path: path, deletedOnly: true, browser: browser, revision: browser.sourceRevision)
                }
                .disabled(browser.transferClient == nil)
            }
            Divider()
            Picker("Sort by", selection: $browser.sortField) {
                ForEach(FileBrowser.SortField.allCases.filter { !browser.isS3 || !FileBrowser.SortField.metadata.contains($0) }) { field in
                    Text(field.rawValue).tag(field)
                }
            }
            Picker("Sort order", selection: $browser.sortAscending) {
                Text("Ascending").tag(true)
                Text("Descending").tag(false)
            }
        } label: {
            Label("File View Options", systemImage: listStyle == .compact ? "list.bullet" : "list.bullet.rectangle")
        }
        .fixedSize()
        .help("File View Options")
        .accessibilityValue(listStyle.rawValue)
    }

    private func updateCompactContentWidth() {
        guard browser.horizontalScrolling, listStyle == .compact else {
            compactContentWidth = 0
            return
        }
        let nameAttributes: [NSAttributedString.Key: Any] = [.font: NSFont.preferredFont(forTextStyle: .body)]
        let sizeAttributes: [NSAttributedString.Key: Any] = [.font: NSFont.preferredFont(forTextStyle: .subheadline)]
        compactContentWidth = browser.visibleFiles.reduce(CGFloat.zero) { widest, file in
            let nameWidth = (file.name as NSString).size(withAttributes: nameAttributes).width
            let size = file.kind == .file
                ? ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file) : ""
            let sizeWidth = (size as NSString).size(withAttributes: sizeAttributes).width
            let padding = 2 * FileListColumns.inset + 16 + 7 + FileListColumns.spacing
            return max(widest, ceil(nameWidth + sizeWidth + padding))
        }
    }

    private var list: some View {
        GeometryReader { viewport in
            let scrollsHorizontally = listStyle == .detailed && browser.horizontalScrolling
            let columns = listStyle == .detailed
                ? FileListColumns(width: viewport.size.width, requestedMetadata: browser.isS3 ? [] : browser.metadataColumns,
                                  preferredWidths: browser.columnWidths, scrollsHorizontally: scrollsHorizontally) : nil
            let visibleWidth = max(0, viewport.size.width - SlimScroller.lane)
            let contentWidth = max(visibleWidth, columns?.contentWidth ?? compactContentWidth)
            let needsHorizontalScroller = browser.horizontalScrolling && contentWidth > visibleWidth + 0.5
            ScrollViewReader { proxy in
                // Keep the axes stable as column resizing creates or removes overflow.
                ScrollView(browser.horizontalScrolling ? [.vertical, .horizontal] : .vertical) {
                    VStack(spacing: 0) {
                        LazyVStack(alignment: .leading, spacing: 1, pinnedViews: .sectionHeaders) {
                            Section {
                                ForEach(browser.visibleFiles) { file in
                                    row(file, columns: columns).id(file.path)
                                }
                            } header: {
                                if let columns { columnHeaders(columns) }
                            }
                        }
                        Spacer(minLength: 0)
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                browser.clearSelection()
                                listFocused = true
                            }
                            .overlay {
                                if !browser.visibleFiles.isEmpty { dropTarget() }
                            }
                    }
                    .frame(maxWidth: .infinity,
                           minHeight: max(0, viewport.size.height - (needsHorizontalScroller ? SlimScroller.lane : 0)),
                           alignment: .topLeading)
                    .frame(width: contentWidth, alignment: .leading)
                    .frame(width: browser.horizontalScrolling ? contentWidth : visibleWidth, alignment: .leading)
                    .clipped()
                    .background(ThinScroller(isDark: theme.isDark, alwaysVisible: true,
                                             includesHorizontal: needsHorizontalScroller))
                }
                .id(browser.horizontalScrolling)
                .task(id: browser.searchReveal?.id) {
                    guard let reveal = browser.searchReveal else { return }
                    await Task.yield()
                    guard !Task.isCancelled, browser.searchReveal == reveal else { return }
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        proxy.scrollTo(reveal.path, anchor: UnitPoint(x: 0, y: 0.5))
                    }
                    // Keep the list hidden until its new scroll position is applied.
                    await Task.yield()
                    guard !Task.isCancelled, browser.searchReveal == reveal else { return }
                    isRevealingSearchResult = false
                }
            }
        }
        .frame(maxHeight: .infinity)
        .focusable()
        .focusEffectDisabled()
        .focused($listFocused)
        .focusedValue(\.s3Transfer, browser.isS3 && !browser.isReadOnly && !browser.atBucketList && browser.hasSelectedFiles
                      ? chooseServerDestination : nil)
        .onKeyPress(phases: .down) { press in
            guard listFocused, !appState.isModalOpen else { return .ignored }
            if !browser.isLocal, !browser.atBucketList {
                if press.key == .escape, press.modifiers.isEmpty, browser.cancelCut() { return .handled }
                if !browser.isReadOnly, Self.isDeleteShortcut(press.key, modifiers: press.modifiers) {
                    let files = browser.selectedFiles
                    guard !files.isEmpty, browser.transferClient != nil, !browser.isLoading else { return .ignored }
                    requestDeletion(files)
                    return .handled
                }
            }
            let alternate = press.modifiers == [.command, .option]
            guard press.modifiers == .command || alternate else { return .ignored }
            let key = alternate ? NSApp.currentEvent?.characters(byApplyingModifiers: .command)?.lowercased() : nil
            switch key ?? String(press.key.character) {
            case "x" where !alternate && !browser.isLocal && !browser.atBucketList:
                guard browser.hasSelectedFiles else { return .ignored }
                browser.cutSelected()
                return .handled
            case "c":
                guard browser.hasSelectedFiles else { return .ignored }
                browser.copySelected(forFinder: alternate)
                return .handled
            case "v":
                browser.paste(move: alternate)
                return .handled
            default: return .ignored
            }
        }
        .overlay { listOverlay }
        .overlay {
            if browser.visibleFiles.isEmpty { dropTarget() }
        }
        .overlay {
            // Where a drop would land. Which list has the keyboard shows on
            // its selected rows, as in the Finder.
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(theme.accent.color, lineWidth: 2)
                .opacity(dropTargeted ? 1 : 0)
                .allowsHitTesting(false)
        }
        .contextMenu {
            if browser.atBucketList {
                Button("New Bucket…") { creatingBucket = true }
                    .disabled(browser.transferClient == nil || browser.isLoading)
            } else if !browser.isReadOnly {
                Button("New Folder…") { newName = ""; creatingFolder = true }
                Button(browser.isLocal ? "Copy Here…" : "Upload…") { chooseUploads() }
                Button("Paste") { browser.paste() }
                    .optionAlternate(enabled: !browser.isLocal) {
                        Button("Move Here") { browser.paste(move: true) }
                    }
            }
            Divider()
            Button("Refresh") { browser.refresh() }
        }
    }

    private func columnHeaders(_ columns: FileListColumns) -> some View {
        HStack(spacing: FileListColumns.spacing) {
            ForEach(columns.fields) { field in
                let width = columns[field]
                sortHeader(field, title: field == .modified ? "Date" : field.rawValue,
                           alignment: field == .size ? .trailing : .leading)
                    .frame(width: width)
                    .overlay(alignment: .trailing) {
                        ColumnResizeHandle(width: Binding(
                            get: { Double(width) },
                            set: { browser.columnWidths[field] = CGFloat($0) }
                        ), range: columns.resizeRange(for: field), defaultWidth: Double(width),
                        onReset: { browser.columnWidths[field] = nil })
                            .frame(width: ColumnResizeHandle.grabWidth)
                            .resizeCursor()
                            .background {
                                Rectangle().fill(theme.borderStrong.color)
                                    .frame(width: 1, height: 12)
                                    .allowsHitTesting(false)
                            }
                            .offset(x: FileListColumns.spacing / 2 + ColumnResizeHandle.grabWidth / 2)
                    }
            }
        }
        .padding(.horizontal, FileListColumns.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 24)
        .background(theme.window.color)
        .overlay(alignment: .bottom) { Divider1(theme.border).allowsHitTesting(false) }
    }

    private func sortHeader(_ field: FileBrowser.SortField, title: String, alignment: Alignment) -> some View {
        let isActive = browser.sortField == field
        return Button {
            browser.sort(by: field)
        } label: {
            HStack(spacing: 4) {
                Text(title).font(.subheadline.weight(isActive ? .semibold : .regular)).lineLimit(1)
                if isActive {
                    Image(systemName: browser.sortAscending ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                }
            }
            .foregroundStyle((isActive ? theme.text : theme.textSecondary).color)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Sort by \(field.rawValue.lowercased())")
        .accessibilityLabel(field.rawValue)
        .accessibilityValue(isActive ? (browser.sortAscending ? "Ascending" : "Descending") : "")
    }

    @ViewBuilder
    private var listOverlay: some View {
        if browser.isLoading && browser.files.isEmpty {
            ProgressView().controlSize(.small)
        } else if let problem = browser.problem {
            EmptyNotice("Can’t Show This Folder", symbol: "exclamationmark.triangle", detail: problem) {
                Button("Try Again") { browser.refresh() }
            }
            .textSelection(.enabled)
            .background(theme.window.color)
        } else if browser.visibleFiles.isEmpty && browser.isFilteringByName {
            Text("No matching files or folders")
                .foregroundStyle(theme.textSecondary.color)
        } else if browser.visibleFiles.isEmpty && browser.path != nil {
            VStack(spacing: 8) {
                Text(browser.hasHiddenContents ? "Only hidden files here" : "Empty folder")
                    .foregroundStyle(theme.textSecondary.color)
                if browser.hasHiddenContents {
                    Button("Show Hidden Files") { browser.showHidden = true }
                        .controlSize(.small)
                }
            }
        }
    }

    private func row(_ file: RemoteFile, columns: FileListColumns?) -> some View {
        FileRow(file: file, isSelected: browser.selectedPaths.contains(file.path),
                hasKeyboard: listFocused && windowState == .key, theme: theme, columns: columns)
            .overlay {
                if targetedFolder == file.path {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(theme.accent.color, lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
            .overlay(FileDrag(file: file, browser: browser, onFocus: focusList))
            .overlay(ContextClickDetector { browser.selectForContextMenu(file); focusList() })
            .overlay {
                if file.kind == .directory { dropTarget(into: file.path) }
            }
            .contextMenu {
                Button(file.kind == .directory ? "Open" : "Open in Mac App") { browser.open(file) }
                if !browser.atBucketList {
                    if browser.isLocal, let transfer {
                        Button(transfer.title) { transfer.run(browser.selectedFiles) }
                            .disabled(!transfer.available)
                    }
                    Button(browser.isLocal ? "Copy to Downloads" : "Download to Downloads") {
                        browser.downloadToDownloads(browser.filesForAction(on: file), refresh: appState.localFiles)
                    }
                    if !browser.isLocal && !browser.isReadOnly {
                        Button("Cut") { browser.cutSelected() }
                            .disabled(file.kind == .symlink || browser.transferClient == nil)
                    }
                    Button("Copy") { browser.copySelected() }
                        .optionAlternate(enabled: !browser.isLocal) {
                            Button("Copy for Finder") {
                                browser.copySelected(forFinder: true)
                            }
                        }
                        .disabled(file.kind == .symlink)
                }
                if file.kind == .directory && !browser.isReadOnly {
                    Button("Paste Into Folder") { browser.paste(into: file.path) }
                        .optionAlternate(enabled: !browser.isLocal) {
                            Button("Move Into Folder") { browser.paste(into: file.path, move: true) }
                        }
                }
                if !browser.atBucketList && !browser.isReadOnly {
                    Divider()
                    Button("Rename…") {
                        newName = file.name
                        renaming = file
                    }
                    Button("Delete…", role: .destructive) { requestDeletion(browser.filesForAction(on: file)) }
                }
                Divider()
                if browser.isS3, !browser.atBucketList {
                    let files = browser.filesForAction(on: file)
                    Menu(files.count == 1 && file.kind == .file ? "Copy Presigned URL" : "Copy Presigned URLs") {
                        ForEach(FileBrowser.LinkLifetime.allCases, id: \.self) { lifetime in
                            Button(lifetime.rawValue) { browser.copyPresignedURLs(for: files, lifetime: lifetime) }
                        }
                    }
                    .disabled(browser.transferClient == nil || browser.isReadOnly)
                    if files.count == 1, file.kind == .file {
                        Button("Version History…") {
                            appState.route = .s3Versions(path: file.path, deletedOnly: false, browser: browser, revision: browser.sourceRevision)
                        }
                        .disabled(browser.transferClient == nil)
                    }
                }
                Button("Properties…") {
                    appState.route = .fileProperties(file: file, browser: browser, revision: browser.sourceRevision)
                }
                Button("Copy Path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(file.path, forType: .string)
                }
            }
    }

    private func chooseServerDestination(move: Bool) {
        let items = browser.selectedFiles
        guard let file = items.first, !browser.atBucketList, browser.transferClient != nil else { return }
        movingOnServer = move
        let folder = browser.path ?? "/"
        serverDestination = items.count == 1 ? RemotePath.join(folder, file.name) : folder
        serverItems = items
    }

    static func isDeleteShortcut(_ key: KeyEquivalent, modifiers: EventModifiers) -> Bool {
        // Fn-Delete is forward delete on a MacBook keyboard.
        let flags = modifiers.intersection([.command, .option, .control, .shift])
        return (flags.isEmpty || flags == .command) && (key == .delete || key == .deleteForward || key.character == "\u{7f}")
    }

    private func requestDeletion(_ files: [RemoteFile]) {
        guard !browser.isReadOnly, !browser.atBucketList, !files.isEmpty else { return }
        if browser.isS3, files.contains(where: { $0.kind == .directory }) {
            deletingFolder = S3Deletion(files: files, browser: browser)
        } else {
            pendingDeletion = files
        }
    }

    private var deleteTitle: String {
        guard let files = pendingDeletion, let first = files.first else { return "Delete Items?" }
        return files.count == 1 ? "Delete “\(first.name)”?" : "Delete \(files.count) items?"
    }

    private func focusList() {
        listFocused = true
        onFocus()
        appState.focusedFileBrowser = browser
    }

    private func dropTarget(into folder: String? = nil) -> some View {
        FileDropTarget(browser: browser, folder: folder, onTargeted: { targeted in
            if let folder {
                if targeted { targetedFolder = folder }
                else if targetedFolder == folder { targetedFolder = nil }
            } else {
                dropTargeted = targeted
            }
        }) { payload in
            guard !browser.isReadOnly, let destination = folder ?? browser.path else { return false }
            switch payload {
            case .local(let urls):
                browser.upload(urls, into: destination)
                return true
            case .remote(let reference):
                if FileDrop.download(reference, into: browser, directory: destination, in: connectionStore) {
                    return true
                }
                _ = browser.addActivity("Drop Files", state: .failed("The dragged files are no longer available."))
                return false
            }
        }
    }

    private func chooseUploads() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = browser.isLocal ? "Copy" : "Upload"
        panel.message = "\(browser.isLocal ? "Copy" : "Upload") to \(browser.path ?? "the server")"
        guard panel.runModal() == .OK else { return }
        browser.upload(panel.urls)
    }

}

/// Standard file URLs from Finder and the local browser use the same drop path.
@MainActor
enum FileDrop {
    enum Payload: Equatable {
        case local([URL])
        case remote(RemoteFileDragReference)
    }

    static func read(_ pasteboard: NSPasteboard) -> Payload? {
        if let data = pasteboard.data(forType: RemoteFileDragReference.pasteboardType),
           let reference = try? JSONDecoder().decode(RemoteFileDragReference.self, from: data) {
            return .remote(reference)
        }
        let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                          options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.isEmpty ? nil : .local(urls)
    }

    static func download(_ reference: RemoteFileDragReference, into local: FileBrowser,
                         directory: String, in store: ConnectionStore) -> Bool {
        guard let connection = store.connections.first(where: { $0.id == reference.connectionID }) else { return false }
        return connection.fileBrowser.downloadDrag(reference, into: local, directory: directory)
    }
}

/// Transfers in progress and their outcomes, under the list.
private struct TransferConflictSheet: View {
    let conflict: FileTransferQueue.Conflict
    let queue: FileTransferQueue
    @Environment(\.theme) private var theme
    @State private var applyToBatch = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if conflict.offerRelay {
                Text("Transfer through this Mac?").font(.headline)
                Text("The server rejected the direct copy of “\(conflict.name)”. Data will pass through this Mac without saving a local copy.")
                HStack {
                    Button("Cancel", role: .cancel) { queue.cancel(conflict.id) }
                    Spacer()
                    Button("Copy") { queue.acceptRelay(conflict.id) }.keyboardShortcut(.defaultAction)
                }
            } else {
                nameConflict
            }
        }
        .padding(22)
        .frame(width: 480)
    }

    @ViewBuilder private var nameConflict: some View {
        Text("“\(conflict.name)” already exists")
            .font(.headline)
        Text(conflict.folder)
            .font(.system(.body, design: .monospaced))
            .foregroundStyle(theme.textSecondary.color)
            .textSelection(.enabled)
        Toggle("Apply to the remaining conflicts in this group", isOn: $applyToBatch)
        HStack {
            Button("Cancel Transfer", role: .cancel) { queue.cancel(conflict.id) }
            Spacer()
            action("Skip", .skip)
            if conflict.canReplace { action("Replace", .replace) }
            action("Keep Both", .keepBoth).keyboardShortcut(.defaultAction)
        }
    }

    private func action(_ title: String, _ choice: FileTransferQueue.Choice) -> some View {
        Button(title) { queue.resolve(conflict.id, with: choice, forBatch: applyToBatch) }
    }
}

struct FileActivityStrip: View {
    var browser: FileBrowser
    var theme: Theme
    var onResolve: (() -> Void)? = nil

    var body: some View {
        if !browser.activities.isEmpty {
            let queue = browser.transfers
            let failed = browser.activities.lazy.filter(queue.canRetry)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(browser.activities.allSatisfy(\.isTransfer) ? "Transfers" : "File Operations")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if failed.dropFirst().first != nil {
                        Button("Retry Failed") { queue.retry(browser.activities.filter(queue.canRetry).map(\.id)) }
                            .controlSize(.small)
                    }
                }
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(browser.activities) { activity in
                            ActivityRow(activity: activity, theme: theme, queue: queue, onResolve: onResolve,
                                        onDismiss: { browser.dismiss(activity.id) })
                        }
                    }
                }
                .frame(maxHeight: min(160, CGFloat(browser.activities.count) * 68))
            }
        }
    }
}

@MainActor
struct FileListColumns {
    typealias Field = FileBrowser.SortField
    static let spacing: CGFloat = 7
    static let inset: CGFloat = 7
    let fields: [Field]
    private let visibleWidth: CGFloat
    private let widths: [Field: CGFloat]
    private let minimumWidths: [Field: CGFloat]
    private let scrollsHorizontally: Bool

    var contentWidth: CGFloat {
        fields.reduce(2 * Self.inset) { $0 + self[$1] } + CGFloat(fields.count - 1) * Self.spacing
    }

    subscript(field: Field) -> CGFloat { widths[field, default: 0] }

    init(width: CGFloat, requestedMetadata: Set<Field>, preferredWidths: [Field: CGFloat],
         scrollsHorizontally: Bool = false) {
        self.scrollsHorizontally = scrollsHorizontally
        visibleWidth = max(0, width - SlimScroller.lane)
        if scrollsHorizontally {
            fields = [.name, .size, .modified] + Field.metadata.filter { requestedMetadata.contains($0) }
            let minimums: [Field: CGFloat] = [.name: 64, .size: 55, .modified: 58,
                                              .permissions: 68, .owner: 44, .group: 44]
            minimumWidths = minimums
            let defaults: [Field: CGFloat] = [.name: 160, .size: 84, .modified: 164,
                                              .permissions: 84, .owner: 96, .group: 96]
            var widths: [Field: CGFloat] = [:]
            for field in fields {
                widths[field] = max(minimums[field, default: 0], preferredWidths[field] ?? defaults[field, default: 0])
            }
            if preferredWidths[.name] == nil {
                let otherWidths = fields.dropFirst().reduce(CGFloat.zero) { $0 + widths[$1, default: 0] }
                let gaps = 2 * Self.inset + CGFloat(fields.count - 1) * Self.spacing
                widths[.name] = max(widths[.name, default: 0], visibleWidth - otherWidths - gaps)
            }
            self.widths = widths
            return
        }
        let size = min(84, width * 0.21)
        let date = min(164, width * 0.34, 58 + max(0, width - 270) * 0.5)
        var defaults: [Field: CGFloat] = [.size: size, .modified: date]
        var minimums: [Field: CGFloat] = [.name: 64, .size: min(size, 55), .modified: min(date, 58)]
        var fields: [Field] = [.name, .size, .modified]
        let contentWidth = max(0, width - 2 * Self.inset - SlimScroller.lane)
        // Fit columns at their readable minimums before spending space on
        // preferred widths, including the longer date format.
        var spare = contentWidth - 100 - minimums[.size, default: 0]
            - minimums[.modified, default: 0] - 2 * Self.spacing
        // Keep the set of displayed columns stable during a drag.
        for field in Field.metadata where requestedMetadata.contains(field) {
            let minimum: CGFloat = field == .permissions ? 68 : 44
            guard spare >= minimum + Self.spacing else { continue }
            fields.append(field)
            defaults[field] = field == .permissions ? 84 : 96
            minimums[field] = minimum
            spare -= minimum + Self.spacing
        }
        self.fields = fields
        let budget = max(0, contentWidth - CGFloat(fields.count - 1) * Self.spacing)
        let minimumTotal = minimums.values.reduce(0, +)
        let scale = minimumTotal > 0 ? min(1, budget / minimumTotal) : 1
        let minimumWidths = minimums.mapValues { $0 * scale }
        self.minimumWidths = minimumWidths
        var widths = minimumWidths
        var remaining = max(0, budget - minimumTotal * scale)
        for field in fields.dropFirst() {
            let extra = min(remaining, max(0, defaults[field, default: 0] - widths[field, default: 0]))
            widths[field, default: 0] += extra
            remaining -= extra
        }
        widths[.name, default: 0] += remaining
        // Keep the preferred width for wider panels. In a narrow panel an
        // oversized column shrinks just enough to keep its divider reachable.
        let limit = Self.dividerLimit(visibleWidth: visibleWidth, start: Self.inset)
        for field in fields {
            if let preferred = preferredWidths[field] {
                let minimum = minimumWidths[field, default: 0]
                widths[field] = min(max(minimum, preferred), max(minimum, limit))
            }
        }
        self.widths = widths
    }

    func resizeRange(for field: Field) -> ClosedRange<Double> {
        let minimum = Double(minimumWidths[field, default: 0])
        if scrollsHorizontally { return minimum ... Double.greatestFiniteMagnitude }
        let start = fields.prefix { $0 != field }.reduce(Self.inset) { $0 + self[$1] + Self.spacing }
        // Keep the dragged divider in reach so that its column can shrink again.
        let limit = Self.dividerLimit(visibleWidth: visibleWidth, start: start)
        return minimum ... Double(max(self[field], limit))
    }

    private static func dividerLimit(visibleWidth: CGFloat, start: CGFloat) -> CGFloat {
        visibleWidth - start - spacing / 2 - ColumnResizeHandle.grabWidth
    }
}

private struct FileRow: View {
    var file: RemoteFile
    var isSelected: Bool
    var hasKeyboard: Bool
    var theme: Theme
    var columns: FileListColumns?

    private var colors: Theme { isSelected ? theme.selectedRow(hasKeyboard: hasKeyboard) : theme }

    var body: some View {
        HStack(spacing: FileListColumns.spacing) {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                    .foregroundStyle((file.kind == .directory ? colors.accent : colors.textSecondary).color)
                    .frame(width: 16)
                Text(file.name)
                    .foregroundStyle((file.isHidden ? colors.textSecondary : colors.text).color)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(width: columns?[.name], alignment: .leading)
            .frame(maxWidth: columns == nil ? .infinity : nil, alignment: .leading)
            Group {
                if let columns {
                    fileSize
                        .minimumScaleFactor(0.8)
                        .frame(width: columns[.size], alignment: .trailing)
                    modificationDate
                        .frame(width: columns[.modified], alignment: .leading)
                    ForEach(columns.fields.dropFirst(3)) { field in
                        let value = field.metadataValue(for: file)
                        Text(value.isEmpty ? "–" : value)
                            .font(field == .permissions ? .subheadline.monospaced() : .subheadline)
                            .lineLimit(1)
                            .frame(width: columns[field], alignment: .leading)
                    }
                } else if file.kind == .file {
                    fileSize.fixedSize()
                }
            }
            .foregroundStyle(colors.textSecondary.color)
        }
        .padding(.horizontal, FileListColumns.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 24)
        .modifier(RowSelection(isSelected: isSelected, hasKeyboard: hasKeyboard))
        .contentShape(Rectangle())
        .help(details)
    }

    private var fileSize: some View {
        Text(file.kind == .file ? ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file) : "")
            .font(.subheadline.monospacedDigit())
            .lineLimit(1)
    }

    @ViewBuilder
    private var modificationDate: some View {
        if let modified = file.modified {
            ViewThatFits(in: .horizontal) {
                Text(modified, format: .dateTime.day().month(.abbreviated).year().hour().minute())
                    .fixedSize(horizontal: true, vertical: false)
                Text(modified, format: .dateTime.day().month(.twoDigits).year(.twoDigits))
                    .minimumScaleFactor(0.8)
            }
            .font(.subheadline.monospacedDigit())
            .lineLimit(1)
        } else {
            Text("")
        }
    }

    private var symbol: String {
        switch file.kind {
        case .directory: "folder.fill"
        case .symlink: "arrow.up.right.square"
        case .file: "doc"
        }
    }

    private var details: String {
        var parts = file.permissions.isEmpty ? [] : ["\(file.permissions)  \(file.owner):\(file.group)"]
        if let modified = file.modified {
            parts.append(modified.formatted(date: .abbreviated, time: .shortened))
        }
        return file.name + "\n" + parts.joined(separator: "\n")
    }
}

private struct ActivityRow: View {
    var activity: FileBrowser.Activity
    var theme: Theme
    var queue: FileTransferQueue
    var onResolve: (() -> Void)?
    var onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            status
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(activity.title)
                    .font(.callout)
                    .foregroundStyle(theme.text.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if case .failed(let message) = activity.state {
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(theme.danger.color)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if case .running(let progress?) = activity.state {
                    if let rate = activity.transferRate {
                        Text(ServerLoad.rate(rate) + (activity.transferETA.map { ", \(estimatedTime($0)) left" } ?? ""))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                        .controlSize(.mini)
                }
            }
            Spacer(minLength: 0)
            Group {
                if let url = activity.localURL {
                    Button("Show in Finder", systemImage: "magnifyingglass.circle") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .help("Show in Finder")
                }
                if queue.canRetry(activity) {
                    Button("Retry Transfer", systemImage: "arrow.clockwise.circle") { queue.retry([activity.id]) }
                        .help("Retry Transfer")
                }
                if activity.state == .waitingForChoice, let onResolve {
                    Button("Resolve Name Conflict", systemImage: "ellipsis.circle", action: onResolve)
                        .help("Resolve Name Conflict")
                }
                if canCancel || isFinished {
                    let label = canCancel ? "Cancel Transfer" : "Dismiss"
                    Button(label, systemImage: "xmark.circle") {
                        if canCancel { queue.cancel(activity.id) } else { onDismiss() }
                    }
                    .help(label)
                }
            }
            .borderlessIcons()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(theme.inset.color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private var canCancel: Bool { queue.finishing != activity.id && queue.canCancel(activity) }

    private var isFinished: Bool {
        switch activity.state {
        case .queued, .waitingForChoice, .running: false
        default: true
        }
    }

    private func estimatedTime(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return "\(Int(seconds)) sec" }
        return ServerLoad.duration(seconds)
    }

    @ViewBuilder
    private var status: some View {
        switch activity.state {
        case .queued:
            Image(systemName: "clock").help("Queued")
        case .waitingForChoice:
            Image(systemName: "questionmark.circle").help("Waiting for a choice")
        case .running: ProgressView().controlSize(.mini)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(theme.success.color)
                .help("Done")
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(theme.danger.color)
                .help("Failed")
        case .cancelled:
            Image(systemName: "xmark.circle").help("Cancelled")
        case .skipped:
            Image(systemName: "forward.circle").help("Skipped")
        }
    }
}

struct FilePropertiesSheet: View {
    var file: RemoteFile
    var location: String
    var isBucket: Bool
    var canEdit: Bool
    var theme: Theme
    var storage: S3Client? = nil
    var apply: (UInt16) -> Void
    @Environment(\.closeForm) private var dismiss
    @State private var mode = ""

    private var originalMode: UInt16? { file.permissionMode }

    private var editedMode: UInt16? {
        guard (3...4).contains(mode.count), mode.utf8.allSatisfy({ (48...55).contains($0) }) else { return nil }
        return UInt16(mode, radix: 8)
    }

    private var editable: Bool { canEdit && file.kind != .symlink && file.path != "/" && originalMode != nil }

    private var kind: (name: String, icon: String) {
        if isBucket { return ("Bucket", "externaldrive") }
        switch file.kind {
        case .file: return ("File", "doc")
        case .directory: return ("Folder", "folder.fill")
        case .symlink: return ("Symbolic link", "arrow.up.right.square")
        }
    }

    var body: some View {
        FormScaffold(width: 420) {
            Section {
                LabeledContent {
                    CopyButton(value: location, label: location.hasPrefix("s3://") ? "Copy S3 URI" : "Copy Path")
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: kind.icon)
                            .font(.title)
                            .foregroundStyle((file.kind == .directory ? theme.accent : theme.textSecondary).color)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.name).font(.headline).help(file.name)
                            Text(location)
                                .font(.subheadline.monospaced())
                                .foregroundStyle(theme.textSecondary.color)
                                .help(location)
                        }
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    }
                }
            }
            Section {
                ValueRow("Kind", kind.name)
                if file.kind == .file {
                    ValueRow("Size", ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file))
                        .help("\(file.size.formatted()) bytes")
                }
                if let date = file.modified {
                    ValueRow("Modified", date.formatted(date: .abbreviated, time: .shortened))
                }
                if let tag = file.eTag { CopyableRow(label: "ETag", value: tag) }
            }
            if let storage, file.kind == .file, !isBucket {
                S3PropertyRows(file: file, storage: storage, theme: theme)
            }
            if !file.permissions.isEmpty {
                Section("Permissions") {
                    ValueRow("Owner", file.owner.isEmpty ? "–" : file.owner)
                    ValueRow("Group", file.group.isEmpty ? "–" : file.group)
                    LabeledContent("Access") {
                        Text(file.permissions)
                            .monospaced()
                            .textSelection(.enabled)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    if editable {
                        FormRow(label: "Octal", width: 74) {
                            SBTextField(text: $mode, placeholder: "644", label: "Octal permissions", isMono: true)
                        }
                    }
                }
            }
        } actions: {
            Spacer(minLength: 0)
            if editable {
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Apply") {
                    if let editedMode { apply(editedMode); dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(editedMode == nil || editedMode == originalMode)
            } else {
                // Escape closes any form window (`FormWindow`).
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { if let originalMode { mode = String(format: "%03o", originalMode) } }
    }
}

/// A long value of a file's, cut in the middle, and a button that copies it.
struct CopyableRow: View {
    @Environment(\.theme) private var theme
    var label: String
    var value: String

    var body: some View {
        LabeledContent {
            HStack(spacing: 4) {
                Text(value)
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .foregroundStyle(theme.textSecondary.color)
                    .help(value)
                CopyButton(value: value, label: "Copy " + label)
            }
        } label: {
            Text(label).lineLimit(1).help(label)
        }
    }
}

struct CopyButton: View {
    let value: String
    let label: String
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied" : label, systemImage: copied ? "checkmark" : "doc.on.doc") {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(value, forType: .string)
        }
        .borderlessIcons()
        .contentTransition(.symbolEffect(.replace))
        .help(copied ? "Copied" : label)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { copied = false }
        }
    }
}

/// The bars above a file list: symbols that show their button under the
/// pointer, and stay pressed in while what they switch is on.
private struct FileBarStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .labelStyle(FileBarLabelStyle())
            .buttonStyle(.accessoryBar)
            .toggleStyle(.button)
            .menuStyle(.button)
    }
}

/// One color for the whole bar, the one the window's toolbar has. By itself a
/// button's symbol comes out gray, beside a menu's in the full text color,
/// which a menu keeps whatever its label asks for.
private struct FileBarLabelStyle: LabelStyle {
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    /// Through `.iconOnly`, which keeps the title for VoiceOver.
    func makeBody(configuration: Configuration) -> some View {
        Label(configuration)
            .labelStyle(.iconOnly)
            .foregroundStyle(theme.text.color.opacity(isEnabled ? 1 : 0.3))
    }
}

private extension View {
    @ViewBuilder
    func optionAlternate<Alternate: View>(enabled: Bool, @ViewBuilder _ alternate: () -> Alternate) -> some View {
        if !enabled {
            self
        } else if #available(macOS 15, *) {
            modifierKeyAlternate(.option, alternate)
        } else {
            self
            alternate()
        }
    }
}
