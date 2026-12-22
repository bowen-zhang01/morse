import AppKit
import ApplicationServices
import SwiftUI
import Testing
@testable import Termstead

/// VoiceOver reads a control's name, and Voice Control is told it: a button
/// with only a symbol on it, or a field whose label is a picture beside it,
/// has none unless it is given one.
@MainActor
struct ControlNameTests {
    private func expectNames(in window: WindowReader, _ place: String, atLeast count: Int) {
        let controls = window.controls
        #expect(controls.count >= count, "\(place) shows \(controls.map(\.name))")
        let nameless = controls.filter { $0.name.trimmingCharacters(in: .whitespaces).isEmpty }
        #expect(nameless.isEmpty, "\(place): no name for \(nameless.map { "\($0.role) at \($0.frame)" })")
    }

    @Test func everyControlOfTheFormsHasAName() async throws {
        let store = SessionStore.sample()
        let snippets = SnippetStore(url: nil, snippets: SnippetStore.sample)
        var forms: [(String, AnyView, Int)] = ["prod-web-02", "lab-rdp", "lab-vnc", "lab-s3", "lab-telnet"].map {
            ("settings of \($0)", AnyView(SessionSheet(mode: .edit(sessionID: $0))), 12)
        }
        forms += [
            ("new session", AnyView(SessionSheet(mode: .create(parentGroupID: "web"))), 20),
            ("port forwarding", AnyView(PortForwardingSheet(sessionID: "lab-app-tunnels")), 8),
            ("new group", AnyView(GroupSheet(mode: .create(parentGroupID: "web"))), 10),
            ("group settings", AnyView(GroupSheet(mode: .edit(groupID: "canary"))), 10),
            ("address", AnyView(QuickConnectSheet()), 3),
            ("snippet", AnyView(SnippetSheet(snippetID: nil)), 4),
            ("export", AnyView(SessionTransferSheet(mode: .export(groupID: nil))), 4),
            ("import", AnyView(SessionTransferSheet(mode: .importFile(groupID: nil))), 2)
        ]
        for (name, form, count) in forms {
            let window = try await WindowReader.open(
                form.environment(store).environment(ConnectionStore()).environment(snippets)
                    .environment(AppState()).environment(ThemeStore())
                    .environment(\.theme, .system(dark: false, scheme: .graphite)),
                width: 600, height: 640)
            defer { window.window.close() }
            expectNames(in: window, name, atLeast: count)
        }
    }

    @Test func everyControlOfSettingsHasAName() async throws {
        // The pane last looked at, which is the app's own preference.
        let key = "settings.tab"
        let last = UserDefaults.standard.string(forKey: key)
        defer { UserDefaults.standard.set(last, forKey: key) }
        for pane in SettingsView.Pane.allCases {
            UserDefaults.standard.set(pane.rawValue, forKey: key)
            let window = try await WindowReader.open(
                SettingsView().environment(AppState()).environment(ThemeStore())
                    .environment(\.theme, .system(dark: false, scheme: .graphite)),
                width: 560, height: 600)
            defer { window.window.close() }
            expectNames(in: window, "\(pane)", atLeast: 3)
        }
    }

    /// Selection is a color to the eye, so VoiceOver has to be told of it.
    @Test func theSelectedSnippetIsReadAsSelected() async throws {
        let snippets = SnippetStore(url: nil, snippets: SnippetStore.sample)
        let window = try await WindowReader.open(
            SnippetsPanel().environment(snippets).environment(ConnectionStore()).environment(AppState())
                .environment(\.theme, .system(dark: false, scheme: .graphite)),
            width: 300, height: 500)
        defer { window.window.close() }
        let name = try #require(snippets.snippets.dropFirst().first?.name)
        func row() throws -> WindowReader.Element {
            try #require(window.elements.first { $0.name.contains(name) && $0.actions.contains(kAXPressAction) },
                         "no row for \(name): \(window.elements.map(\.name))")
        }
        #expect(try !row().isSelected)
        try row().press()
        try await window.settle()
        #expect(try row().isSelected)
    }

    /// The main window with nothing open, then with tabs, on each page of the
    /// inspector.
    @Test func everyControlOfTheMainWindowHasAName() async throws {
        let suite = "termstead-names-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        let connections = ConnectionStore()
        defer { connections.closeAll() }
        let window = try await WindowReader.open(
            MainView()
                .environment(ThemeStore()).environment(SessionStore.sample()).environment(connections)
                .environment(SnippetStore(url: nil, snippets: SnippetStore.sample)).environment(state)
                .environment(SessionStorage.forThisLaunch())
                .environment(\.theme, .system(dark: false, scheme: .graphite)),
            width: 1280, height: 700)
        defer { window.window.close() }
        expectNames(in: window, "the welcome page", atLeast: 12)
        #expect(window.controls.contains { $0.name == "Address" })

        for name in ["one", "two"] {
            connections.add(Connection(sessionID: nil, title: name, address: "\(name).example.com", keyDescription: ""))
        }
        for page in AppState.InspectorTab.allCases {
            state.inspectorTab = page
            try await window.settle()
            expectNames(in: window, "\(page)", atLeast: 12)
        }
        state.openFind()
        connections.setLayout(.grid)
        try await window.settle()
        expectNames(in: window, "four panes and Find", atLeast: 16)
    }
}
