import Foundation
import Testing
@testable import Termstead

/// The machines the welcome screen offers: the ones connected to last.
@MainActor
struct RecentSessionsTests {
    /// Port 1 on this Mac refuses at once: a connection is started, none made.
    private func machines(_ count: Int) -> SessionStore {
        let sessions = (1...count).map { Session(id: "box-\($0)", user: "u", host: "127.0.0.1", port: 1, icon: .server) }
        let group = SessionGroup(id: "g", name: "G", colorID: nil, children: sessions.map { .session($0.id) })
        return SessionStore(tree: [group], sessions: Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) }),
                            selectedID: nil, pinnedIDs: [])
    }

    @Test func theLastOneUsedComesFirstAndSixAreKept() {
        let sessions = machines(8)
        let tabs = ConnectionStore()
        defer { tabs.closeAll() }
        #expect(tabs.recentSessions(in: sessions).isEmpty)
        for n in 1...8 { tabs.connect(sessionID: "box-\(n)", in: sessions) }
        #expect(tabs.recentSessions(in: sessions).map(\.id) == ["box-8", "box-7", "box-6", "box-5", "box-4", "box-3"])
        #expect(ConnectionStore.recentLimit == 6)

        // Coming back to a tab that is open counts as using the machine.
        tabs.connect(sessionID: "box-5", in: sessions)
        #expect(tabs.recentSessions(in: sessions).map(\.id) == ["box-5", "box-8", "box-7", "box-6", "box-4", "box-3"])
    }

    @Test func aRenamedMachineStaysAndADeletedOneIsLeftOut() throws {
        let sessions = machines(3)
        let tabs = ConnectionStore()
        defer { tabs.closeAll() }
        for n in 1...3 { tabs.connect(sessionID: "box-\(n)", in: sessions) }
        #expect(sessions.renameSession("box-2", to: "renamed"))
        _ = sessions.delete([SidebarDragItem(kind: .session, id: "box-3")])
        #expect(tabs.recentSessions(in: sessions).map(\.id) == ["renamed", "box-1"])
    }

    /// Kept for the next launch only under the key of the user's own tree: a
    /// sample tree has none, and its machines must not turn up among theirs.
    @Test func theyAreRememberedOnlyForTheUsersOwnTree() {
        let sessions = machines(2)
        let key = "test.recent.\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: key + ".recent") }

        let sample = ConnectionStore()
        defer { sample.closeAll() }
        sample.loadRecentSessions(key: nil)
        sample.connect(sessionID: "box-1", in: sessions)

        let own = ConnectionStore()
        defer { own.closeAll() }
        own.loadRecentSessions(key: key)
        #expect(own.recentSessions(in: sessions).isEmpty)
        own.connect(sessionID: "box-2", in: sessions)

        let next = ConnectionStore()
        next.loadRecentSessions(key: key)
        #expect(next.recentSessions(in: sessions).map(\.id) == ["box-2"])
    }
}
