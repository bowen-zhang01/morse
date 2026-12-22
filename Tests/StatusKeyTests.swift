import Testing
@testable import Termstead

/// The inspector says what the login uses, in words that stand after "Login".
@MainActor
struct StatusKeyTests {
    @Test func theLoginIsNamed() {
        var session = Session(id: "s", user: "u", host: "h", port: 22, icon: .server,
                              auth: .key, keyPath: "~/.ssh/termstead-lab")
        #expect(ConnectionStore.keyDescription(for: session) == "Key termstead-lab")
        session.keyPath = ""
        #expect(ConnectionStore.keyDescription(for: session) == ConnectionStore.defaultKeyDescription)
        session.auth = .password
        #expect(ConnectionStore.keyDescription(for: session) == "Password")
        session.kind = .telnet
        #expect(ConnectionStore.keyDescription(for: session).isEmpty, "Telnet has no login of its own")
    }
}
