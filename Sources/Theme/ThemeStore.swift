import AppKit
import SwiftUI

/// Holds the preferences, and resolves the ones about looks into the two themes
/// the app is drawn with: `current` for everything around the terminal,
/// `scheme` for the terminal itself. Persisted in `UserDefaults`.
@MainActor
@Observable
final class ThemeStore {
    private enum Key {
        static let mode = "appearance.mode"
        static let lightScheme = "appearance.scheme.light"
        static let darkScheme = "appearance.scheme.dark"
        /// What earlier versions kept: one theme for window and terminal, and
        /// whether to leave it for a light one when macOS is light. Read once,
        /// to carry the choice over; never written.
        static let oldTheme = "appearance.theme"
        static let oldFollowSystem = "appearance.followSystem"
        static let fontSize = "appearance.terminalFontSize"
        static let fontFamily = "appearance.terminalFontFamily"
        static let ligatures = "appearance.fontLigatures"
        static let copyOnSelect = "terminal.copyOnSelect"
        static let cursorShape = "terminal.cursorShape"
        static let cursorBlinks = "terminal.cursorBlinks"
        static let rightClickPastes = "terminal.rightClickPastes"
        static let scrollWithArrowKeys = "terminal.scrollWithArrowKeys"
        static let confirmMultilinePaste = "terminal.confirmMultilinePaste"
        static let bell = "terminal.bell"
        static let optionAsMeta = "terminal.optionAsMeta"
        static let confirmClosingConnection = "terminal.confirmClosingConnection"
        static let highlighting = "terminal.highlighting"
        static let scrollback = "terminal.scrollback"
        static let showFilesAfterLogin = "files.showAfterLogin"
        static let reopenTabs = "window.reopenTabs"
        static let showServerLoad = "window.showServerLoad"
        static let reconnect = "terminal.reconnect"
        static let logFolder = "terminal.logFolder"
    }

    /// Light, dark, or whichever macOS is in.
    enum Mode: String, CaseIterable, Identifiable, Sendable {
        case system, light, dark
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }

    /// What the terminal bell (BEL) does — a shell rings it for a Tab with
    /// nothing to complete, or a Backspace at the start of the line.
    enum BellMode: String, CaseIterable, Identifiable, Sendable {
        case sound, flash, off
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }

    enum CursorShape: String, CaseIterable, Identifiable, Sendable {
        case block, underline, bar
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
    }

    /// Bundled with the app, so it is always there — and what a family that
    /// has since been uninstalled falls back to.
    static let bundledFontFamily = "JetBrains Mono"
    /// macOS's own monospaced face. It has no public family name — the system
    /// lists it under a hidden dotted one — so it is chosen by this token.
    static let systemFontFamily = "SF Mono"

    static let fontSizeRange = 10...20
    /// ⌘+ / ⌘− go further than the Settings stepper: zooming one tab is for
    /// the moment — a shared screen, a dense log — not the everyday size.
    static let zoomRange = 8...36

    var mode: Mode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: Key.mode) }
    }

    /// The terminal's color scheme while the app is light, and while it is
    /// dark. Any scheme can take either place: a dark terminal in a light
    /// window is what Terminal's own users often have.
    private(set) var lightSchemeID: String {
        didSet { UserDefaults.standard.set(lightSchemeID, forKey: Key.lightScheme) }
    }
    private(set) var darkSchemeID: String {
        didSet { UserDefaults.standard.set(darkSchemeID, forKey: Key.darkScheme) }
    }

    var terminalFontSize: Int {
        didSet { UserDefaults.standard.set(terminalFontSize, forKey: Key.fontSize) }
    }

    /// The terminal's font family, by the name the font menu shows.
    /// The font's ligatures (`->`, `!=` drawn as one sign). Off unless turned
    /// on, as in iTerm2: shaping them is most of the cost of redrawing fast
    /// output (see CLAUDE.md, Performance).
    var fontLigatures: Bool {
        didSet { UserDefaults.standard.set(fontLigatures, forKey: Key.ligatures) }
    }

    var terminalFontFamily: String {
        didSet { UserDefaults.standard.set(terminalFontFamily, forKey: Key.fontFamily) }
    }

    /// Selecting text in a terminal copies it, as in most terminal apps. On
    /// unless turned off.
    var copyOnSelect: Bool {
        didSet { UserDefaults.standard.set(copyOnSelect, forKey: Key.copyOnSelect) }
    }

    var cursorShape: CursorShape {
        didSet { UserDefaults.standard.set(cursorShape.rawValue, forKey: Key.cursorShape) }
    }

    var cursorBlinks: Bool {
        didSet { UserDefaults.standard.set(cursorBlinks, forKey: Key.cursorBlinks) }
    }

    /// Right-click pastes, as in MobaXterm and PuTTY, instead of opening the
    /// menu; ⌃-click still opens it.
    var rightClickPastes: Bool {
        didSet { UserDefaults.standard.set(rightClickPastes, forKey: Key.rightClickPastes) }
    }

    /// Wheel input sends cursor keys in full-screen apps without mouse reporting.
    var scrollWithArrowKeys: Bool {
        didSet { UserDefaults.standard.set(scrollWithArrowKeys, forKey: Key.scrollWithArrowKeys) }
    }

    /// A paste of several lines asks first: each line would otherwise reach the
    /// shell as a command the moment it lands.
    var confirmMultilinePaste: Bool {
        didSet { UserDefaults.standard.set(confirmMultilinePaste, forKey: Key.confirmMultilinePaste) }
    }

    var bell: BellMode {
        didSet { UserDefaults.standard.set(bell.rawValue, forKey: Key.bell) }
    }

    /// ⌥ sends Meta (Esc-prefixed) for Alt shortcuts in the shell, Emacs or mc.
    /// Off, ⌥ types the characters macOS puts on it — `@`, `€`, `ё`, `#`.
    var optionAsMeta: Bool {
        didSet { UserDefaults.standard.set(optionAsMeta, forKey: Key.optionAsMeta) }
    }

    /// Keyword highlighting of what the server sends, MobaXterm style.
    var highlighting: KeywordHighlighter.Mode {
        didSet { UserDefaults.standard.set(highlighting.rawValue, forKey: Key.highlighting) }
    }

    /// Lines of history each tab keeps above the screen. SwiftTerm's own
    /// default is 500, which a single `journalctl` or build log overruns.
    var scrollbackLines: Int {
        didSet { UserDefaults.standard.set(scrollbackLines, forKey: Key.scrollback) }
    }
    static let scrollbackChoices = [1_000, 10_000, 50_000, 100_000]

    /// The inspector turns to the server's files once a new connection has
    /// logged in, as MobaXterm's sidebar does. On unless turned off.
    var showFilesAfterLogin: Bool {
        didSet { UserDefaults.standard.set(showFilesAfterLogin, forKey: Key.showFilesAfterLogin) }
    }

    /// Where tabs write their logs, `~` abbreviated.
    var logFolderPath: String {
        didSet { UserDefaults.standard.set(logFolderPath, forKey: Key.logFolder) }
    }
    var logFolder: URL {
        URL(fileURLWithPath: (logFolderPath as NSString).expandingTildeInPath, isDirectory: true)
    }
    nonisolated static let defaultLogFolderPath = "~/Documents/\(appName) Logs"
    nonisolated static var defaultLogFolder: URL {
        URL(fileURLWithPath: (defaultLogFolderPath as NSString).expandingTildeInPath, isDirectory: true)
    }

    /// A tab whose connection dropped after login — sleep, Wi-Fi, VPN —
    /// connects again by itself (`Connection.shouldReconnect`). On unless
    /// turned off.
    var reconnectAutomatically: Bool {
        didSet { UserDefaults.standard.set(reconnectAutomatically, forKey: Key.reconnect) }
    }

    /// The tabs open at quit connect again at the next launch (`TabMemory`).
    /// Off unless turned on: a launch that dials every server, with whatever
    /// prompts that brings, should be asked for.
    var reopenTabsAtLaunch: Bool {
        didSet { UserDefaults.standard.set(reopenTabsAtLaunch, forKey: Key.reopenTabs) }
    }

    /// The inspector shows the CPU, memory, disk and network of the server
    /// in front (`ServerLoadWatch`). On unless turned off.
    var showServerLoad: Bool {
        didSet { UserDefaults.standard.set(showServerLoad, forKey: Key.showServerLoad) }
    }

    var transferNotifications: TransferNotifications.Mode {
        didSet { UserDefaults.standard.set(transferNotifications.rawValue, forKey: TransferNotifications.preferenceKey) }
    }

    /// Closing a tab, or quitting, with a live ssh session asks first.
    var confirmClosingConnection: Bool {
        didSet { UserDefaults.standard.set(confirmClosingConnection, forKey: Key.confirmClosingConnection) }
    }

    /// Stored so that views redraw when macOS turns light or dark, when the
    /// accent color changes, and when Increase Contrast is switched.
    private(set) var systemIsDark: Bool
    private(set) var increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    private var systemColorChanges = 0
    /// `current` is read by the root of every window on each update, and
    /// building it resolves some twenty colors.
    @ObservationIgnored private var builtTheme: (key: [String], theme: Theme)?

    /// Written once in `init` and read once in `deinit`, which is nonisolated.
    @ObservationIgnored
    nonisolated(unsafe) private var observations: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

    /// A new user gets what macOS is set to, and so does someone who had asked
    /// earlier versions to follow it. Someone who had picked one theme for good
    /// keeps its colors in the terminal and its light or dark around it.
    init(defaults: UserDefaults = .standard) {
        transferNotifications = defaults.string(forKey: TransferNotifications.preferenceKey).flatMap(TransferNotifications.Mode.init) ?? .errors
        let oldTheme = defaults.string(forKey: Key.oldTheme).map(Theme.named)
        let followed = Self.bool(defaults, Key.oldFollowSystem, default: oldTheme == nil)
        mode = defaults.string(forKey: Key.mode).flatMap(Mode.init)
            ?? (followed ? .system : oldTheme?.isDark == false ? .light : .dark)
        lightSchemeID = defaults.string(forKey: Key.lightScheme)
            ?? (oldTheme?.isDark == false ? oldTheme : nil)?.id ?? Theme.defaultScheme(dark: false).id
        darkSchemeID = defaults.string(forKey: Key.darkScheme)
            ?? (oldTheme?.isDark == true ? oldTheme : nil)?.id ?? Theme.defaultScheme(dark: true).id
        let storedSize = defaults.integer(forKey: Key.fontSize)
        terminalFontSize = Self.fontSizeRange.contains(storedSize) ? storedSize : 13
        let storedFamily = defaults.string(forKey: Key.fontFamily) ?? Self.bundledFontFamily
        terminalFontFamily = Self.font(family: storedFamily, size: 13) == nil
            ? Self.bundledFontFamily : storedFamily
        copyOnSelect = Self.bool(defaults, Key.copyOnSelect, default: true)
        cursorShape = defaults.string(forKey: Key.cursorShape).flatMap(CursorShape.init) ?? .block
        cursorBlinks = Self.bool(defaults, Key.cursorBlinks, default: true)
        rightClickPastes = Self.bool(defaults, Key.rightClickPastes, default: false)
        scrollWithArrowKeys = Self.bool(defaults, Key.scrollWithArrowKeys, default: true)
        confirmMultilinePaste = Self.bool(defaults, Key.confirmMultilinePaste, default: true)
        bell = defaults.string(forKey: Key.bell).flatMap(BellMode.init) ?? .sound
        optionAsMeta = Self.bool(defaults, Key.optionAsMeta, default: true)
        confirmClosingConnection = Self.bool(defaults, Key.confirmClosingConnection, default: true)
        highlighting = defaults.string(forKey: Key.highlighting).flatMap(KeywordHighlighter.Mode.init) ?? .standard
        let storedScrollback = defaults.integer(forKey: Key.scrollback)
        scrollbackLines = Self.scrollbackChoices.contains(storedScrollback) ? storedScrollback : 10_000
        showFilesAfterLogin = Self.bool(defaults, Key.showFilesAfterLogin, default: true)
        reopenTabsAtLaunch = Self.bool(defaults, Key.reopenTabs, default: false)
        showServerLoad = Self.bool(defaults, Key.showServerLoad, default: true)
        reconnectAutomatically = Self.bool(defaults, Key.reconnect, default: true)
        logFolderPath = defaults.string(forKey: Key.logFolder) ?? Self.defaultLogFolderPath
        fontLigatures = Self.bool(defaults, Key.ligatures, default: false)
        systemIsDark = Self.readSystemIsDark()

        observe(DistributedNotificationCenter.default(), "AppleInterfaceThemeChangedNotification") {
            $0.systemIsDark = Self.readSystemIsDark()
        }
        observe(.default, NSColor.systemColorsDidChangeNotification.rawValue) {
            $0.systemColorChanges += 1
        }
        observe(NSWorkspace.shared.notificationCenter,
                NSWorkspace.accessibilityDisplayOptionsDidChangeNotification.rawValue) {
            $0.increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        }
    }

    private func observe(_ center: NotificationCenter, _ name: String,
                         _ change: @escaping @MainActor (ThemeStore) -> Void) {
        let token = center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { change(self) } }
        }
        observations.append((center, token))
    }

    deinit {
        for (center, token) in observations { center.removeObserver(token) }
    }

    /// Asks macOS, not AppKit. The app sets `NSApp.appearance` so that its
    /// panels and popovers are light or dark with it, which means
    /// `effectiveAppearance` would only hand back what it was just told — and
    /// "System" would latch on whatever it started as.
    private static func readSystemIsDark() -> Bool {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle")?
            .lowercased().hasPrefix("dark") ?? false
    }

    var isDark: Bool {
        switch mode {
        case .system: systemIsDark
        case .light: false
        case .dark: true
        }
    }

    /// The terminal's colors.
    var scheme: Theme { scheme(dark: isDark) }

    func scheme(dark: Bool) -> Theme { .named(dark ? darkSchemeID : lightSchemeID) }

    func setScheme(_ scheme: Theme, dark: Bool) {
        if dark { darkSchemeID = scheme.id } else { lightSchemeID = scheme.id }
    }

    /// The colors of everything around the terminal.
    var current: Theme {
        let scheme = scheme
        let key = [scheme.id, "\(isDark)", "\(increaseContrast)", "\(systemColorChanges)"]
        if let builtTheme, builtTheme.key == key { return builtTheme.theme }
        let made = Theme.system(dark: isDark, increaseContrast: increaseContrast, scheme: scheme)
        builtTheme = (key, made)
        return made
    }

    /// A tab's size after ⌘+ / ⌘−, from its own size (`nil`: the Settings
    /// one). Landing back on the Settings size gives `nil`, so the tab follows
    /// Settings again rather than holding a copy of it.
    func zoomedSize(from size: Int?, by delta: Int) -> Int? {
        let zoomed = min(Self.zoomRange.upperBound,
                         max(Self.zoomRange.lowerBound, (size ?? terminalFontSize) + delta))
        return zoomed == terminalFontSize ? nil : zoomed
    }

}

private struct ThemeKey: EnvironmentKey {
    static let defaultValue: Theme = .graphite
}

extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

extension ThemeStore {
    /// A stored switch, or `fallback` when it was never set. `bool(forKey:)`
    /// rather than `as? Bool`: a launch argument such as `-appearance.followSystem NO`
    /// arrives as the string "NO", which `as? Bool` does not read.
    static func bool(_ defaults: UserDefaults, _ key: String, default fallback: Bool) -> Bool {
        defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
    }
}

extension ThemeStore {
    /// The terminal's font at the chosen size, as AppKit draws it.
    var terminalFont: NSFont { terminalFont(size: nil) }

    /// The terminal's font at a tab's own size; `nil` is the chosen one.
    func terminalFont(size: Int?) -> NSFont {
        let points = CGFloat(size ?? terminalFontSize)
        let font = Self.font(family: terminalFontFamily, size: points)
            ?? Self.font(family: Self.bundledFontFamily, size: points)
            ?? .monospacedSystemFont(ofSize: points, weight: .regular)
        let symbols = Self.withSymbols(font)
        return fontLigatures ? symbols : Self.withoutLigatures(symbols)
    }

    /// Nerd Font symbols for the glyphs the font lacks: prompts such as
    /// powerlevel10k's draw their icons from there, and without it each
    /// showed as a box. The text keeps its own font.
    static func withSymbols(_ font: NSFont) -> NSFont {
        guard let name = symbolFontName else { return font }
        let fallback = NSFontDescriptor(fontAttributes: [.name: name])
        let descriptor = font.fontDescriptor.addingAttributes([.cascadeList: [fallback]])
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
    }

    /// Bundled (Resources/Fonts, Nerd Fonts 3.4.0), so the icons show for
    /// everyone: it once came only from a copy the user had installed, and
    /// most have none. By PostScript name, as the other bundled faces are.
    /// `nil` only if the bundle's copy failed to register.
    nonisolated static let symbolFontName: String? = {
        let name = "SymbolsNFM"
        let found = CTFontCopyPostScriptName(CTFontCreateWithName(name as CFString, 12, nil)) as String
        return found == name ? name : nil
    }()

    /// Common ligatures and contextual alternates off — JetBrains Mono keeps
    /// its code ligatures in the latter.
    static func withoutLigatures(_ font: NSFont) -> NSFont {
        let settings: [[NSFontDescriptor.FeatureKey: Int]] = [
            [.typeIdentifier: kLigaturesType, .selectorIdentifier: kCommonLigaturesOffSelector],
            [.typeIdentifier: kContextualAlternatesType, .selectorIdentifier: kContextualAlternatesOffSelector],
        ]
        let descriptor = font.fontDescriptor.addingAttributes([.featureSettings: settings])
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
    }

    /// `nil` when the family is not installed (any more).
    static func font(family: String, size: CGFloat) -> NSFont? {
        switch family {
        case bundledFontFamily:
            // By PostScript name: asking for the family by name can pick up a
            // system-installed copy of a different version.
            return NSFont(name: SBFont.MonoWeight.regular.postScriptName, size: size)
        case systemFontFamily:
            return .monospacedSystemFont(ofSize: size, weight: .regular)
        default:
            let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size)
            return font?.familyName == family ? font : nil
        }
    }

    /// Every monospaced family the terminal can use: the bundled one, the
    /// system's, then whatever fixed-pitch families are installed, by name.
    /// Proportional fonts are left out on purpose — a terminal lays text out on
    /// a grid of equal cells, and anything else overlaps or leaves gaps.
    static func monospacedFamilies() -> [String] {
        let manager = NSFontManager.shared
        let installed = Set(
            manager.availableFontFamilies
                .filter { !$0.hasPrefix(".") && $0 != bundledFontFamily && $0 != systemFontFamily }
                .filter { family in
                    guard let face = manager.availableMembers(ofFontFamily: family)?.first,
                          let name = face.first as? String,
                          let font = NSFont(name: name, size: 12) else { return false }
                    return canSetText(font) && hasEvenLetters(font)
                }
        )
        return [bundledFontFamily, systemFontFamily]
            + installed.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Measured, as the font's own fixed-pitch flag is wrong both ways. A Nerd
    /// Font's plain variant (not "Mono") keeps its icons double width and is
    /// not flagged, yet its letters are even, and it is what people install for
    /// a prompt. A Chinese font such as Lantinghei TC is flagged for its even
    /// characters, while its Latin letters are proportional.
    private static func hasEvenLetters(_ font: NSFont) -> Bool {
        let widths = ["i", "W", "m", "0", "."].map {
            ($0 as NSString).size(withAttributes: [.font: font]).width
        }
        return widths.allSatisfy { abs($0 - widths[0]) < 0.01 }
    }

    /// Icon fonts are fixed-pitch too — Nerd Fonts ships a "Symbols" one with
    /// no letters at all — and a terminal set in one has nothing to write with.
    private static func canSetText(_ font: NSFont) -> Bool {
        let needed = CharacterSet(charactersIn: "AZaz09$~/")
        return needed.isSubset(of: font.coveredCharacterSet)
    }
}
