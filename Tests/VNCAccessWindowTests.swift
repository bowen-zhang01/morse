import AppKit
import SwiftUI
import Testing
@testable import Termstead

/// What of `VNCAccessTests` needs a window. It is in a file of its own so that the
/// rest runs with QUIET.
@MainActor @Suite(.serialized)
struct VNCAccessWindowTests {
    private let samples = VNCAccessTests()

    /// The terminal has it until then, since the command asks there.
    @Test func theLoginTakesTheKeyboard() async throws {
        let store = ConnectionStore()
        let tab = Connection(sessionID: "desk", title: "desk", address: "", keyDescription: "", kind: .vnc)
        store.add(tab)
        defer { store.closeAll() }
        let themes = ThemeStore()
        let pane = try await WindowReader.open(
            PaneLayoutView().environment(store).environment(themes).environment(SessionStore.sample())
                .environment(AppState()).environment(\.theme, themes.current),
            width: 800, height: 480)
        defer { pane.window.close() }
        #expect(pane.window.firstResponder === tab.terminalView)
        var session = Session(id: "desk", user: "me", host: "192.0.2.7", port: 5900, icon: .monitor, auth: .password)
        session.kind = .vnc
        tab.vnc?.start(VNCLaunch(session: session, password: "")) { throw CancellationError() }
        try await samples.wait { (pane.window.firstResponder as? NSTextView)?.delegate is NSSecureTextField }
    }

    /// The desktop's password can be the one the command asks for.
    @Test(arguments: [false, true])
    func aGuardedDesktopsPasswordIsKeptOnlyIfAsked(guarded: Bool) async throws {
        var session = Session(id: "desk", user: "me", host: "192.0.2.7", port: 5900, icon: .monitor, auth: .password)
        session.kind = .vnc
        if guarded { session.vnc.opening = samples.opening }
        let desktop = VNCDesktop()
        defer { desktop.stop() }
        desktop.start(VNCLaunch(session: session, password: "")) { throw CancellationError() }
        let card = try await WindowReader.open(
            VNCQuestionView(desktop: desktop).environment(\.theme, .system(dark: false, scheme: .graphite)),
            width: 560, height: 400)
        defer { card.window.close() }
        #expect(try card.control("Save to Keychain").value == (guarded ? "0" : "1"))
        try card.press("Save to Keychain")
        try await card.settle()
        #expect(try card.control("Save to Keychain").value == (guarded ? "1" : "0"))
    }

    // MARK: - The form

    private func openForm(_ id: String, in store: SessionStore, onClose: @escaping () -> Void = {}) async throws -> WindowReader {
        try await WindowReader.open(
            SessionSheet(mode: .edit(sessionID: id))
                .environment(store).environment(ConnectionStore()).environment(SnippetStore(url: nil))
                .environment(\.theme, .system(dark: false, scheme: .graphite))
                .environment(\.closeForm, onClose),
            width: 600, height: 640)
    }

    @Test func theFormTakesACommand() async throws {
        let store = SessionStore.sample()
        // The same computer's session is offered.
        var ssh = Session(id: "desk-ssh", user: "me", host: "LOCALHOST", port: 22, icon: .server, auth: .password)
        ssh.persistentID = UUID()
        let host = try #require(store.session("lab-vnc")).host
        ssh.host = host.uppercased()
        _ = store.createSession(ssh, parentID: store.groupOptions().first?.id)
        let before = try #require(store.session("lab-vnc"))
        var didClose = false
        let form = try await openForm("lab-vnc", in: store) { didClose = true }
        defer { form.window.close() }
        #expect(!form.has("Command"))

        try form.press("Run a command over SSH first")
        try await form.settle()
        #expect(try form.control("Run on").value == "desk-ssh")
        #expect(form.elements.contains { $0.value == "The command is missing." || $0.name == "The command is missing." })
        #expect(try !form.control("Save").isEnabled)
        try form.type("  sudo open-it  ", into: "Command")
        try await form.settle()
        #expect(try !form.control("Save").isEnabled)
        try form.type("It is open", into: "Ready when it prints")
        try await form.settle()
        try form.savePicture(as: "vnc-access-form")
        try form.press("Save")
        try await form.settle()
        #expect(didClose)
        let saved = try #require(store.session("lab-vnc"))
        #expect(saved.vnc.opening == VNCOpening(sshSessionID: ssh.persistentID!, command: "sudo open-it", readyText: "It is open"))
        var rest = saved
        rest.vnc.opening = nil
        #expect(rest == before, "nothing else changed")
    }

    @Test func theFormSaysWhyACommandCannotBeRun() async throws {
        // Deleted since: another is to be chosen, not taken.
        let store = try samples.guardedStore { $0.vnc.opening?.sshSessionID = UUID() }
        let form = try await openForm("lab-vnc", in: store)
        defer { form.window.close() }
        #expect(try form.control("Command").value == samples.opening.command)
        #expect(try form.control("Run on").value == "None")
        #expect(form.elements.contains { ($0.name + $0.value).contains("Choose the SSH session to run it on.") })
        #expect(try !form.control("Save").isEnabled)
        // Switched off it is in nobody's way, and is gone once saved.
        try form.press("Run a command over SSH first")
        try await form.settle()
        try form.press("Save")
        try await form.settle()
        #expect(store.session("lab-vnc")?.vnc.opening == nil)

        let routed = try samples.guardedStore { $0.jumps = [JumpHost(host: "admin@192.0.2.1")] }
        let other = try await openForm("lab-vnc", in: routed)
        defer { other.window.close() }
        #expect(other.elements.contains { ($0.name + $0.value).contains("jump hosts below") })
        #expect(try !other.control("Save").isEnabled)
    }
}
