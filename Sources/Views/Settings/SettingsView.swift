import SwiftUI

/// Settings, in the window macOS makes for them: a pane per tab of its
/// toolbar, the window named after the one in front. A change applies as it is
/// made; there is nothing to save or cancel.
struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case general, appearance, terminal, files
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
        var symbol: String {
            switch self {
            case .general: "gearshape"
            case .appearance: "paintpalette"
            case .terminal: "apple.terminal"
            case .files: "folder"
            }
        }
    }

    @Environment(AppState.self) private var appState
    /// The pane last looked at, remembered for next time.
    @AppStorage("settings.tab") private var pane: Pane = .general

    var body: some View {
        TabView(selection: $pane) {
            ForEach(Pane.allCases) { pane in
                content(of: pane)
                    .formStyle(.grouped)
                    // One width for all, so the window keeps its place when
                    // the pane changes; each is as tall as it needs, up to a
                    // height every Mac's screen has.
                    .frame(width: 560)
                    .frame(maxHeight: 640)
                    .fixedSize(horizontal: false, vertical: true)
                    .tabItem { Label(pane.label, systemImage: pane.symbol) }
                    .tag(pane)
            }
        }
        .background(KeyWindowProbe { appState.isSettingsInFront = $0 })
    }

    @ViewBuilder
    private func content(of pane: Pane) -> some View {
        switch pane {
        case .general: GeneralSettings()
        case .appearance: AppearanceSettings()
        case .terminal: TerminalSettings()
        case .files: FileSettings()
        }
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @Environment(ThemeStore.self) private var themeStore

    var body: some View {
        @Bindable var themeStore = themeStore
        Form {
            Section("Startup") {
                Toggle(isOn: $themeStore.reopenTabsAtLaunch) {
                    CaptionedLabel("Reopen tabs at launch",
                                 "The tabs open when \(appName) quits connect again the next time it starts.")
                }
            }
            Section("Connections") {
                Toggle(isOn: $themeStore.reconnectAutomatically) {
                    CaptionedLabel("Reconnect when the connection drops",
                                 "After sleep, a change of Wi-Fi or a VPN. Not after you type exit.")
                }
                Toggle(isOn: $themeStore.confirmClosingConnection) {
                    CaptionedLabel("Ask before closing a live connection",
                                 "Closing its tab or the window ends it at once.")
                }
            }
            Section("Monitoring") {
                Toggle(isOn: $themeStore.showServerLoad) {
                    CaptionedLabel("Show server load",
                                 "CPU, memory, disk and network of the machine in front, in the inspector. Linux servers.")
                }
            }
        }
    }
}

// MARK: - Appearance

private struct AppearanceSettings: View {
    @Environment(\.theme) private var theme
    @Environment(ThemeStore.self) private var themeStore
    /// Read each time the pane opens, so a font installed meanwhile shows up.
    /// Filled in `onAppear`, not here: a `@State` initial value is evaluated
    /// every time the view is re-created, and the full scan builds an `NSFont`
    /// for every fixed-pitch face installed.
    @State private var fontFamilies: [String] = [ThemeStore.bundledFontFamily, ThemeStore.systemFontFamily]

    var body: some View {
        @Bindable var themeStore = themeStore
        Form {
            Section {
                Picker("Appearance", selection: $themeStore.mode) {
                    ForEach(ThemeStore.Mode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Section {
                TerminalPreview(scheme: themeStore.scheme)
                    .listRowInsets(EdgeInsets())
                schemePicker(dark: false)
                schemePicker(dark: true)
            } header: {
                Text("Terminal Colors")
            } footer: {
                FormNote("Everything around the terminal follows macOS, with your accent color.")
            }
            Section("Terminal Text") {
                LabeledContent("Font") {
                    FontPopUp(families: fontFamilies, selection: themeStore.terminalFontFamily,
                              onSelect: { themeStore.terminalFontFamily = $0 })
                        .frame(width: 220)
                }
                LabeledContent("Size") {
                    Text("\(themeStore.terminalFontSize) pt")
                        .monospacedDigit()
                        .foregroundStyle(theme.textSecondary.color)
                    Stepper("Size", value: $themeStore.terminalFontSize, in: ThemeStore.fontSizeRange)
                        .labelsHidden()
                }
                Toggle(isOn: $themeStore.fontLigatures) {
                    CaptionedLabel("Ligatures", "Draws pairs such as -> and != as one sign. Off, fast output redraws more cheaply.")
                }
            }
            Section("Cursor") {
                Picker("Shape", selection: $themeStore.cursorShape) {
                    ForEach(ThemeStore.CursorShape.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Blinking", isOn: $themeStore.cursorBlinks)
            }
        }
        .onAppear { fontFamilies = ThemeStore.monospacedFamilies() }
    }

    /// Any scheme can go with either: a dark terminal in a light window is
    /// what many keep.
    private func schemePicker(dark: Bool) -> some View {
        Picker(dark ? "In dark mode" : "In light mode", selection: Binding(
            get: { themeStore.scheme(dark: dark).id },
            set: { themeStore.setScheme(.named($0), dark: dark) }
        )) {
            ForEach(Theme.all) { scheme in
                Label {
                    Text(scheme.name)
                } icon: {
                    Image(nsImage: SchemeSwatch.image(of: scheme))
                }
                .tag(scheme.id)
            }
        }
    }
}

/// A scheme's background with three of its colors on it, for the menu.
@MainActor
private enum SchemeSwatch {
    private static var cache: [String: NSImage] = [:]

    static func image(of scheme: Theme) -> NSImage {
        if let cached = cache[scheme.id] { return cached }
        let image = NSImage(size: NSSize(width: 28, height: 14), flipped: false) { rect in
            let frame = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 3.5, yRadius: 3.5)
            scheme.terminal.nsColor.setFill()
            frame.fill()
            NSColor.separatorColor.setStroke()
            frame.stroke()
            for (index, color) in [scheme.ansiGreen, scheme.ansiBlue, scheme.ansiYellow].enumerated() {
                color.nsColor.setFill()
                NSBezierPath(ovalIn: NSRect(x: 5 + CGFloat(index) * 7, y: 5, width: 4, height: 4)).fill()
            }
            return true
        }
        cache[scheme.id] = image
        return image
    }
}

/// Three lines of terminal in a scheme, in the chosen font, size and cursor.
private struct TerminalPreview: View {
    @Environment(ThemeStore.self) private var themeStore
    var scheme: Theme

    var body: some View {
        let size = CGFloat(themeStore.terminalFontSize)
        VStack(alignment: .leading, spacing: 0) {
            line([("deploy@prod-web-01", scheme.ansiGreen), (":", scheme.ansiText),
                  ("/var/www/app", scheme.ansiBlue), ("$ ls", scheme.ansiText)], size: size)
            line([("config  logs  public  src", scheme.ansiBlue),
                  ("  README.md", scheme.ansiText)], size: size)
            HStack(spacing: 0) {
                line([("deploy@prod-web-01", scheme.ansiGreen), (":", scheme.ansiText),
                      ("/var/www/app", scheme.ansiBlue), ("$ ", scheme.ansiText)], size: size)
                cursor(size: size)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(scheme.terminal.color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview of \(scheme.name)")
    }

    /// The cursor as the terminal will draw it, in the chosen shape.
    private func cursor(size: CGFloat) -> some View {
        let cell = CGSize(width: size * 0.6, height: size * 1.1)
        return ZStack(alignment: .bottomLeading) {
            Color.clear.frame(width: cell.width, height: cell.height)
            switch themeStore.cursorShape {
            case .block: Rectangle().frame(width: cell.width, height: cell.height)
            case .underline: Rectangle().frame(width: cell.width, height: 2)
            case .bar: Rectangle().frame(width: 2, height: cell.height)
            }
        }
        .foregroundStyle(scheme.accent.color)
    }

    private func line(_ runs: [(String, RGB)], size: CGFloat) -> some View {
        runs.reduce(Text("")) { $0 + Text($1.0).foregroundColor($1.1.color) }
            .font(Font(themeStore.terminalFont as CTFont))
            .lineLimit(1)
            .frame(height: size * 1.55, alignment: .leading)
    }
}

// MARK: - Terminal

private struct TerminalSettings: View {
    @Environment(ThemeStore.self) private var themeStore

    var body: some View {
        @Bindable var themeStore = themeStore
        Form {
            Section("Scrolling") {
                Picker(selection: $themeStore.scrollbackLines) {
                    ForEach(ThemeStore.scrollbackChoices, id: \.self) { Text($0.formatted()).tag($0) }
                } label: {
                    CaptionedLabel("Scrollback", "Lines each tab keeps above the screen.")
                }
                Toggle(isOn: $themeStore.scrollWithArrowKeys) {
                    CaptionedLabel("Scroll full-screen apps with arrow keys",
                                 "For apps without mouse support. Scrolling may move the cursor.")
                }
            }
            Section("Mouse and Clipboard") {
                Picker(selection: $themeStore.rightClickPastes) {
                    Text("Opens Menu").tag(false)
                    Text("Pastes").tag(true)
                } label: {
                    CaptionedLabel("Right click", themeStore.rightClickPastes
                                 ? "⌃-click still opens the menu." : "Copy, Paste and Select All.")
                }
                Toggle("Copy text when selected", isOn: $themeStore.copyOnSelect)
                Toggle(isOn: $themeStore.confirmMultilinePaste) {
                    CaptionedLabel("Ask before pasting several lines", "Each pasted line may otherwise run as a command.")
                }
            }
            Section("Keyboard and Bell") {
                Toggle(isOn: $themeStore.optionAsMeta) {
                    CaptionedLabel("Option key as Meta", themeStore.optionAsMeta
                                 ? "⌥ sends Alt shortcuts to the shell, Emacs or mc."
                                 : "⌥ types characters such as @, € and #.")
                }
                Picker(selection: $themeStore.bell) {
                    ForEach(ThemeStore.BellMode.allCases) { Text($0.label).tag($0) }
                } label: {
                    CaptionedLabel("Bell", "When a program rings — say, Tab with nothing to complete.")
                }
            }
            Section("Output") {
                Picker(selection: $themeStore.highlighting) {
                    ForEach(KeywordHighlighter.Mode.allCases) { Text($0.label).tag($0) }
                } label: {
                    CaptionedLabel("Highlight keywords", highlightCaption)
                }
                LabeledContent {
                    Button("Choose…") {
                        if let path = FolderPicker.choose(startingAt: themeStore.logFolderPath, prompt: "Choose",
                                                          message: "Choose where tabs write their logs") {
                            themeStore.logFolderPath = path
                        }
                    }
                } label: {
                    CaptionedLabel("Log folder", themeStore.logFolderPath)
                }
            }
        }
    }

    private var highlightCaption: String {
        switch themeStore.highlighting {
        case .off: "Output is shown as the server sends it."
        case .standard: "Errors, warnings, success, IP addresses and URLs — where the server sent no color."
        case .network: "The standard set plus interface names, up/down and MAC addresses."
        }
    }
}

// MARK: - Files

private struct FileSettings: View {
    @Environment(ThemeStore.self) private var themeStore

    var body: some View {
        @Bindable var themeStore = themeStore
        Form {
            Section("Browsing") {
                Toggle(isOn: $themeStore.showFilesAfterLogin) {
                    CaptionedLabel("Show files after login",
                                 "The inspector turns to the server’s files once a new connection is in.")
                }
            }
            Section("Notifications") {
                Picker(selection: $themeStore.transferNotifications) {
                    ForEach(TransferNotifications.Mode.allCases) { Text($0.label).tag($0) }
                } label: {
                    CaptionedLabel("File transfers", "One notification per batch, while \(appName) is in the background.")
                }
                .onChange(of: themeStore.transferNotifications) { _, mode in
                    if mode != .off { Task { await TransferNotifications.shared.requestAuthorization() } }
                }
                if themeStore.transferNotifications != .off { permission }
            }
        }
        .task { await TransferNotifications.shared.refreshAuthorization() }
    }

    /// Only while macOS stands in the way.
    @ViewBuilder
    private var permission: some View {
        let notifications = TransferNotifications.shared
        if notifications.authorization == .notDetermined || notifications.authorization == .denied
            || notifications.authorizationError != nil {
            LabeledContent {
                if notifications.authorization != .denied {
                    Button("Allow Notifications…") { Task { await notifications.requestAuthorization() } }
                }
            } label: {
                CaptionedLabel("macOS permission", notifications.authorizationError
                             ?? (notifications.authorization == .denied
                                 ? "Allow \(appName) in System Settings → Notifications."
                                 : "Allow macOS to show transfer notifications."))
            }
        }
    }
}

/// Says whether the window it sits in has the keyboard.
private struct KeyWindowProbe: NSViewRepresentable {
    var onChange: (Bool) -> Void

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.onChange = onChange }

    final class Probe: NSView {
        var onChange: (Bool) -> Void = { _ in }
        private var observers: [any NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else {
                onChange(false)
                return
            }
            for (name, isKey) in [(NSWindow.didBecomeKeyNotification, true), (NSWindow.didResignKeyNotification, false),
                                  (NSWindow.willCloseNotification, false)] {
                observers.append(NotificationCenter.default.addObserver(
                    forName: name, object: window, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.onChange(isKey) }
                    })
            }
            onChange(window.isKeyWindow)
        }
    }
}
