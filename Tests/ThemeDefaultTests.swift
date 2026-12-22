import Foundation
import Testing
@testable import Termstead

/// What the window and the terminal look like before anything is chosen, and
/// after an update from a version that had one theme for both.
@MainActor
struct ThemeDefaultTests {
    private func store(_ settings: [String: Any] = [:]) throws -> ThemeStore {
        let suite = "termstead-theme-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for (key, value) in settings { defaults.set(value, forKey: key) }
        return ThemeStore(defaults: defaults)
    }

    @Test func aNewUserGetsWhatMacOSIsSetTo() throws {
        let store = try store()
        #expect(store.mode == .system)
        #expect(store.isDark == store.systemIsDark)
        #expect(store.current.isDark == store.isDark)
        // A light terminal in a light window, a dark one in a dark window.
        #expect(!store.scheme(dark: false).isDark)
        #expect(store.scheme(dark: true).isDark)
        #expect(store.current.terminal == store.scheme.terminal)
    }

    /// Someone who had picked a theme keeps its colors in the terminal, and
    /// its light or dark around it.
    @Test func aThemePickedInAnEarlierVersionBecomesTheTerminalsScheme() throws {
        for theme in Theme.all {
            let store = try store(["appearance.theme": theme.id])
            #expect(store.mode == (theme.isDark ? .dark : .light), "\(theme.id)")
            #expect(store.scheme.id == theme.id)
            let other = Theme.defaultScheme(dark: !theme.isDark)
            #expect(store.scheme(dark: !theme.isDark).id == other.id, "the other half is left at its default")
        }
    }

    @Test func followingMacOSIsKeptForThoseWhoChoseIt() throws {
        let store = try store(["appearance.theme": "nord", "appearance.followSystem": true])
        #expect(store.mode == .system)
        #expect(store.scheme(dark: true).id == "nord")
    }

    @Test func aChoiceMadeSinceWinsOverTheOldOne() throws {
        let store = try store(["appearance.theme": "nord", "appearance.mode": "light",
                               "appearance.scheme.dark": "ember"])
        #expect(store.mode == .light)
        #expect(!store.isDark)
        #expect(store.scheme(dark: true).id == "ember")
    }

    /// Any scheme can go with either: a dark terminal in a light window is
    /// what many are used to.
    @Test func theTerminalsSchemeIsApartFromTheWindow() throws {
        let store = try store(["appearance.mode": "light", "appearance.scheme.light": "midnight"])
        #expect(!store.current.isDark)
        #expect(store.scheme.id == "midnight")
        #expect(store.current.terminal == Theme.named("midnight").terminal)
        #expect(store.current.window != Theme.named("midnight").window)
    }

    /// Everything around the terminal is in macOS's colors, two of which do
    /// not carry text as they come (`Theme.system`). WCAG asks 4.5:1 of text
    /// this size, and 7:1 is what Increase Contrast is held to.
    @Test func theWindowsTextReadsOnEverythingItLiesOn() {
        for dark in [false, true] {
            for increased in [false, true] {
                let theme = Theme.system(dark: dark, increaseContrast: increased, scheme: .graphite)
                // A selected row hands what it holds colors of its own.
                let places: [(String, RGB, Theme)] = [
                    ("window", theme.window, theme), ("sidebar", theme.sidebar, theme), ("field", theme.field, theme),
                    // As they come out on screen, on the inspector's glass.
                    ("a row of the inspector's", RGB(dark ? 0x2E2D2B : 0xE6E6E6), theme),
                    ("a selected row", theme.selected, theme.selectedRow(hasKeyboard: false)),
                    ("a selected row with the keyboard", theme.selectedInFocus, theme.selectedRow(hasKeyboard: true))
                ]
                for (place, ground, colors) in places {
                    let texts: [(String, RGB)] = [
                        ("text", colors.text), ("secondary", colors.textSecondary), ("accent", colors.accentText),
                        ("danger", colors.danger), ("warning", colors.warning), ("success", colors.success)
                    ]
                    for (name, text) in texts {
                        let ratio = text.contrast(with: ground)
                        #expect(ratio >= (increased ? 7 : 4.5),
                                "\(name) on \(place), \(dark ? "dark" : "light")\(increased ? ", increased" : ""): \(ratio)")
                    }
                }
                if increased {
                    #expect(theme.border.contrast(with: theme.window) >= 3, "an edge that cannot be seen")
                }
            }
        }
    }

    /// On for a new user; `-files.showAfterLogin NO` (the screenshot kit's)
    /// arrives as a string and still turns it off.
    @Test func sftpOpensAfterLoginUnlessTurnedOff() throws {
        #expect(try store().showFilesAfterLogin)
        #expect(try !store(["files.showAfterLogin": "NO"]).showFilesAfterLogin)
    }

    @Test func tabsAreReopenedOnlyWhenAskedFor() throws {
        #expect(try !store().reopenTabsAtLaunch)
        #expect(try store(["window.reopenTabs": true]).reopenTabsAtLaunch)
    }
}
