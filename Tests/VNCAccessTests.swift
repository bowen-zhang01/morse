import AppKit
import SwiftUI
import Testing
@testable import Termstead

/// A command that opens the way to a VNC desktop, short of running it: that is in
/// `ConnectionIntegrationTests`, with a server to run it on.
@MainActor @Suite(.serialized)
struct VNCAccessTests {
    private let opening = VNCOpening(sshSessionID: UUID(), command: "sudo /usr/local/bin/open-screen", readyText: "Ready")

    /// The sample sessions, `lab-vnc` opened by a command on `nas`.
    private func guardedStore(_ edit: (inout Session) -> Void = { _ in }) throws -> SessionStore {
        // Loaded, as from a file: that is when sessions get their identities.
        let store = SessionStore(snapshot: SessionStore.sample().snapshot)
        var session = try #require(store.session("lab-vnc"))
        session.vnc.opening = opening
        session.vnc.opening?.sshSessionID = try #require(store.session("nas")?.persistentID)
        edit(&session)
        store.applySessionEdits(originalID: session.id, updated: session,
                                parentID: store.currentGroupID(ofSession: session.id))
        return store
    }

    /// The same, with a server that lets ssh connect and never says a word, so that
    /// the command stays what it is waiting for. The desktop's port is closed.
    private func waitingStore() throws -> (SessionStore, server: Int32) {
        let (server, sshPort) = try GuardedDesktop.listen(on: 0)
        let (probe, desktopPort) = try GuardedDesktop.listen(on: 0)
        close(probe)
        let store = try guardedStore { $0.host = "127.0.0.1"; $0.port = desktopPort }
        var ssh = try #require(store.session("nas"))
        ssh.host = "127.0.0.1"
        ssh.port = sshPort
        ssh.jumps = []
        store.applySessionEdits(originalID: ssh.id, updated: ssh, parentID: store.currentGroupID(ofSession: ssh.id))
        return (store, server)
    }

    private func shown(_ tab: Connection) -> String {
        String(decoding: tab.terminalView.getTerminal().getBufferAsData(), as: UTF8.self)
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
        try #require(condition())
    }

    private func launch(in store: SessionStore) throws -> VNCOpeningLaunch {
        let session = try #require(store.session("lab-vnc"))
        return try #require(try ConnectionStore.openingLaunch(for: session, in: store))
    }

    // MARK: - What is saved

    @Test func aCommandIsSavedWithItsSession() throws {
        var options = VNCOptions()
        options.opening = opening
        let data = try JSONEncoder().encode(options)
        #expect(try JSONDecoder().decode(VNCOptions.self, from: data) == options)
        #expect(try JSONDecoder().decode(VNCOptions.self, from: Data("{}".utf8)).opening == nil)
        #expect(!String(decoding: try JSONEncoder().encode(VNCOptions()), as: UTF8.self).contains("opening"))
    }

    @Test func whatDoesNotShowCannotBeRun() {
        #expect(opening.problem == nil)
        for command in ["", "  ", "open\nrm -rf x", "open\r", "open\u{1b}[8m; x", "open \u{202e}x", "open\u{2028}x", "open\u{0}"] {
            var other = opening
            other.command = command
            #expect(other.problem != nil, "\(command.debugDescription)")
        }
        for text in ["", " ", "Rea\ndy", "\u{7}"] {
            var other = opening
            other.readyText = text
            #expect(other.problem != nil, "\(text.debugDescription)")
        }
    }

    /// What somebody else wrote into a file must never run on a server of the
    /// user's, however the file came by it. Nor is the user's own put into one.
    @Test func sessionFilesCarryNoCommands() throws {
        let store = try guardedStore()
        let snapshot = store.snapshot
        #expect(snapshot.sessions.contains { $0.vnc.opening != nil })
        let document = try SessionArchive.document(snapshot)
        let written = String(decoding: try JSONEncoder().encode(document), as: UTF8.self)
        #expect(!written.contains("open-screen") && !written.contains("opening"))
        #expect(written.contains("lab-vnc"))

        // As a file made by hand would have it.
        var planted = document
        let session = try #require(snapshot.sessions.first { $0.vnc.opening != nil })
        let settings = try JSONDecoder().decode(SessionArchive.JSON.self, from: JSONEncoder().encode(session))
        let place = try #require(snapshot.sessions.firstIndex { $0.id == session.id })
        planted.sessions[place] = SessionArchive.Record(type: session.kind.rawValue, settings: settings)
        #expect(String(decoding: try JSONEncoder().encode(planted), as: UTF8.self).contains("open-screen"))
        let read = try SessionArchive.contents(planted).snapshot.sessions
        #expect(read.count == snapshot.sessions.count && read.contains { $0.id == session.id })
        #expect(read.allSatisfy { $0.vncOptions?.opening == nil })
    }

    // MARK: - How it is run

    @Test func theCommandHasAConnectionToItself() throws {
        let launch = try launch(in: guardedStore())
        #expect(launch.sessionName == "nas" && launch.readyText == "Ready")
        let arguments = launch.plan.arguments(configPath: "/tmp/config", running: launch.command)
        #expect(arguments.suffix(4) == ["-t", "--", launch.plan.target.alias, "sudo /usr/local/bin/open-screen"])
        for option in ["ControlMaster=no", "ControlPath=none", "RemoteCommand=none", "ClearAllForwardings=yes",
                       "ForkAfterAuthentication=no"] {
            #expect(arguments.contains(option))
        }
        // Three minutes, so longer than the desktop is waited for.
        #expect(arguments.contains("ServerAliveInterval=30") && arguments.contains("ServerAliveCountMax=5"))
        #expect(launch.reachingTime < .seconds(180))
    }

    /// The user's config has its say about everything else, but does not get the
    /// connection shared or kept, or something else run on it.
    @Test func noConfigOverrulesHowTheCommandRuns() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vnc-access-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var session = Session(id: "guarded", user: "admin", host: "192.0.2.7", port: 22, icon: .server, auth: .password)
        session.persistentID = UUID()
        var plan = try SSHLaunch.plan(for: session, sessions: [:])
        plan.config = """
            Host *
              ControlMaster auto
              ControlPath /tmp/shared-%C
              ControlPersist yes
              ForkAfterAuthentication yes
              RemoteCommand echo something else
              RequestTTY no
              LocalForward 18080 localhost:80
              Compression yes

            """ + plan.config
        let config = folder.appendingPathComponent("config")
        try plan.config.write(to: config, atomically: true, encoding: .utf8)
        // `-o` in the command would be ssh's, had it not said that no more come.
        let command = "-o ProxyCommand=evil"
        let arguments = plan.arguments(configPath: config.path, running: command)
        #expect(arguments.last == command)
        let read = try Self.ssh(["-G"] + arguments)
        #expect(read.contains("controlmaster false") && read.contains("requesttty true"))
        #expect(read.contains("forkafterauthentication no") && read.contains("clearallforwardings yes"))
        #expect(read.contains("compression yes") && read.contains("hostname 192.0.2.7"))
        for unwanted in ["controlpath", "remotecommand", "localforward", "proxycommand"] {
            #expect(!read.contains { $0.hasPrefix(unwanted) }, "\(unwanted)")
        }
    }

    private static func ssh(_ arguments: [String]) throws -> [String] {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: SSHLaunch.executable)
        process.arguments = arguments
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).lowercased().split(separator: "\n").map(String.init)
    }

    /// By identity, so that a session named like the old one is not run on.
    @Test func theCommandFollowsItsSessionAndNoOther() throws {
        let store = try guardedStore()
        let guarded = try #require(store.session("lab-vnc"))
        var ssh = try #require(store.session("nas"))
        ssh.id = "gate"
        store.applySessionEdits(originalID: "nas", updated: ssh, parentID: store.currentGroupID(ofSession: "nas"))
        #expect(try ConnectionStore.openingLaunch(for: guarded, in: store)?.sessionName == "gate")

        _ = store.delete([SidebarDragItem(kind: .session, id: "gate")])
        #expect(store.session("gate") == nil)
        var impostor = Session(id: "gate", user: "x", host: "192.0.2.9", port: 22, icon: .server, auth: .password)
        impostor.persistentID = UUID()
        _ = store.createSession(impostor, parentID: store.groupOptions().first?.id)
        #expect(throws: VNCOpeningError.missingSession) { try ConnectionStore.openingLaunch(for: guarded, in: store) }
    }

    /// A desktop that names a command is not reached without it.
    @Test func whatCannotBeRunIsSaidAndNothingConnects() async throws {
        let hop = JumpHost(host: "admin@192.0.2.1")
        let broken: [(edit: (inout Session) -> Void, says: VNCOpeningError)] = [
            ({ $0.vnc.opening?.sshSessionID = UUID() }, .missingSession),
            ({ $0.jumps = [hop] }, .jumpHosts),
            ({ $0.vnc.opening?.command = "open\nmore" }, .unusable(VNCOpening(sshSessionID: UUID(), command: "a\nb", readyText: "c").problem!))
        ]
        for (edit, error) in broken {
            let store = try guardedStore(edit), connections = ConnectionStore()
            connections.connect(sessionID: "lab-vnc", in: store)
            let tab = try #require(connections.connections.first)
            #expect(tab.state == .failed(error.description))
            #expect(tab.vnc?.phase == .ended("") && tab.access == nil)
            #expect(tab.terminalView.process.shellPid == 0)
            connections.closeAll()
        }
    }

    /// Tabs come back when the app starts, and with their workspace. That is no word
    /// from anybody that a computer is to be opened.
    @Test func aTabThatComesBackWaitsToBeAsked() async throws {
        let (store, server) = try waitingStore(), connections = ConnectionStore()
        defer { connections.closeAll(); close(server) }
        TabMemory(tabs: [.init(sessionID: "lab-vnc")], active: 0).reopen(in: connections, sessions: store)
        let tab = try #require(connections.connections.first)
        let offer = "Press Return to run this on “nas”: sudo /usr/local/bin/open-screen"
        func offers() -> Int { shown(tab).components(separatedBy: offer).count - 1 }
        #expect(tab.state == .exited(code: nil) && !tab.holdsAccess && tab.vnc?.phase == .ended(""))
        #expect(!connections.needsCloseConfirmation(tab.id, setting: true))

        // Typed before it was asked for, Return is meant for something else, and so
        // it is among other keys.
        tab.terminalView.send(txt: "\r")
        #expect(offers() == 0)
        try await wait { offers() == 1 }
        tab.terminalView.send(txt: "ls")
        tab.terminalView.send(txt: "\r")
        try await wait { offers() == 2 }
        #expect(tab.state == .exited(code: nil) && tab.terminalView.process.shellPid == 0)

        tab.terminalView.send(txt: "\r")
        #expect(tab.holdsAccess && tab.terminalView.process.shellPid > 0)
        #expect(shown(tab).contains("Running on “nas”: sudo /usr/local/bin/open-screen"))
    }

    /// Every tab of a session is connected anew after a change to it. The command is
    /// run in one, where it can be seen, and not before its last run is over.
    @Test(arguments: [false, true])
    func aReconnectedSessionRunsItsCommandInOneTab(isInFront: Bool) async throws {
        let (store, server) = try waitingStore(), connections = ConnectionStore()
        defer { connections.closeAll(); close(server) }
        let appearance = ConnectionStore.WorkspaceLayout(sidebarWidth: 300, sidebarHidden: false, sidebarSide: "left",
                                                         sidebarTab: "sessions", columns: 0.6, rows: 0.5)
        connections.connect(sessionID: "lab-vnc", in: store, newTab: true, reopening: true)
        connections.saveWorkspace(name: "Elsewhere", appearance: appearance)
        _ = connections.switchWorkspace(nil, appearance: appearance, sessions: store)
        for reopening in [true, false, true] {
            connections.connect(sessionID: "lab-vnc", in: store, newTab: true, reopening: reopening)
        }
        let old = connections.allTabs, running = connections.connections[1]
        #expect(old.count == 4 && old.filter(\.holdsAccess).map(\.id) == [running.id])
        if !isInFront {
            connections.add(Connection(sessionID: "other", title: "other", address: "", keyDescription: ""))
        }
        let ssh = running.terminalView.process.shellPid

        connections.reconnect(sessionID: "lab-vnc", in: store)
        #expect(old.allSatisfy { tab in connections.allTabs.contains { $0 === tab } }, "not before it is closed")
        #expect(running.isClosingAccess)
        try await wait { !connections.allTabs.contains { tab in old.contains { $0 === tab } } }
        #expect(kill(ssh, 0) == -1)
        let fresh = connections.allTabs.filter { $0.sessionID == "lab-vnc" }
        #expect(fresh.count == 4)
        #expect(fresh.filter(\.holdsAccess).map(\.id) == [connections.connections[isInFront ? 2 : 1].id])
        #expect(isInFront == (connections.active?.holdsAccess == true))
    }

    /// Nor does it go on in a workspace that is gone.
    @Test func aDeletedWorkspaceTakesTheCommandAlong() async throws {
        let (store, server) = try waitingStore(), connections = ConnectionStore()
        defer { connections.closeAll(); close(server) }
        var problems: [String] = []
        connections.onLeftOpen = { problems.append($1) }
        let appearance = ConnectionStore.WorkspaceLayout(sidebarWidth: 300, sidebarHidden: false, sidebarSide: "left",
                                                         sidebarTab: "sessions", columns: 0.6, rows: 0.5)
        connections.connect(sessionID: "lab-vnc", in: store)
        let ssh = try #require(connections.active).terminalView.process.shellPid
        try #require(ssh > 0 && connections.holdsDesktopOpen)
        connections.saveWorkspace(name: "Elsewhere", appearance: appearance)
        let id = try #require(connections.workspaceID)
        _ = connections.switchWorkspace(nil, appearance: appearance, sessions: store)
        #expect(connections.holdsDesktopOpen)
        connections.deleteWorkspace(id)
        #expect(connections.allTabs.isEmpty && !connections.holdsDesktopOpen)
        try await wait { kill(ssh, 0) == -1 }
        #expect(problems.isEmpty)
    }

    /// The command may be asking for a password in one pane while typing goes to
    /// all of them, and it takes a Return for the end.
    @Test func whatIsTypedStaysWithTheCommand() {
        let connections = ConnectionStore()
        connections.setLayout(.grid)
        func add(_ name: String, to pane: Int, _ kind: SessionKind) -> Connection {
            connections.focus(pane: pane)
            let tab = Connection(sessionID: name, title: name, address: "", keyDescription: "", kind: kind)
            connections.add(tab)
            return tab
        }
        let shell = add("shell", to: 0, .ssh), other = add("other", to: 1, .ssh), desktop = add("desktop", to: 2, .vnc)
        connections.toggleBroadcast()
        #expect(connections.broadcastTargets(from: shell).map(\.title) == [other.title])
        #expect(connections.broadcastTargets(from: desktop).isEmpty)
    }

    // MARK: - What gets to the command

    /// What it has asked for, and nothing typed ahead of that. The Return that
    /// closes the way is the app's to send.
    @Test func onlyAnAnswerGetsToTheCommand() throws {
        let access = try access { .refused }
        func type(_ text: String) -> Bool { access.accepts(Array(text.utf8)[...]) }
        func hear(_ text: String) { access.hears(Array(text.utf8)[...]) }
        #expect(!type("secret") && !type("\r"), "it has not asked for anything")
        for nothing in ["\r\n", " \t", "\u{1b}[0;1m\u{1b}(B\u{1b}[m", "\u{1b}]0;a title\u{7}\u{1b}]2;b\u{1b}\\\u{1b}M", "\u{7f}"] {
            hear(nothing)
            #expect(access.owesAnswer, "\(nothing.debugDescription) is nothing to be seen")
        }
        hear("\u{1b}[1mPassword:")
        #expect(type("s") && type("ecret") && type("\r"))
        #expect(!type("secret\r"), "that was the answer")
        hear("\r\n")
        #expect(!type("s"), "the line's end is not one")
        hear("\r\nSorry, try again.\r\nPassword:")
        #expect(type("secret\r"))
        hear("\r\nReady.")
        #expect(access.opens(with: Array("Ready.".utf8)[...]))
        #expect(!type("\r") && !type("secret") && !type("\u{4}"))
        #expect(type("\u{3}"), "⌃C stops it at any time")

        access.returnWasSent()
        access.awaitEnd {}
        #expect(!type("y"))
        hear("Password:")
        #expect(type("secret\r") && !type("secret\r"))
        access.cancel()
    }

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
        try await wait { (pane.window.firstResponder as? NSTextView)?.delegate is NSSecureTextField }
    }

    // MARK: - Whether the way is open

    @Test func theTextIsFoundWhereverTheOutputBreaks() {
        let output = Array("sudo: REA\r\nREREADY. é Go on".utf8)
        for text in ["READY.", "é", "s", "Go on", "sudo: REA\r\nREREADY. é Go on"] {
            for size in 1...output.count {
                var search = OutputSearch(text), found = 0
                for start in stride(from: 0, to: output.count, by: size) {
                    // A slice of something longer, as they come from the terminal.
                    if search.finds(in: output[start..<min(start + size, output.count)]) { found += 1 }
                }
                #expect(found >= 1, "\(text) in pieces of \(size)")
            }
        }
        for text in ["", "READY!", "ready.", "Go on!"] {
            var search = OutputSearch(text)
            #expect(!output.contains { search.finds(in: [$0]) }, "\(text)")
        }
    }

    private static let here: Set<[UInt8]> = [[192, 168, 1, 2], [10, 0, 0, 2]]

    /// - Parameter places: where this Mac is when the command is run, and after it.
    private func access(places: [Set<[UInt8]>] = [here], silenceTime: Duration = .milliseconds(900),
                        knock: @escaping @Sendable () -> VNCAccess.Answer) throws -> VNCAccess {
        var launch = try launch(in: guardedStore())
        launch.checkingTime = .milliseconds(900)
        launch.silenceTime = silenceTime
        launch.settlingTime = .milliseconds(300)
        let places = Row(places)
        return VNCAccess(launch, host: "192.0.2.7", port: 5900, knock: { host, port in
            #expect(host == "192.0.2.7" && port == 5900)
            return knock()
        }, findOrigins: { _, _ in places.next() })
    }

    /// The last one is given for ever.
    private final class Row<Element: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var left: [Element]
        init(_ elements: [Element]) { left = elements }
        func next() -> Element { lock.withLock { left.count > 1 ? left.removeFirst() : left[0] } }
    }

    private func verdict(of access: VNCAccess, after ending: VNCAccess.Ending, wasOpen: Bool) async throws -> VNCAccess.Verdict {
        // Where this Mac is has been looked up by now.
        try await Task.sleep(for: .milliseconds(20))
        if wasOpen {
            #expect(access.opens(with: Array("Ready.".utf8)[...]))
            #expect(!access.opens(with: Array("Ready.".utf8)[...]), "it opens once")
        }
        let verdict = await withCheckedContinuation { reply in
            access.check(after: ending) { reply.resume(returning: $0) }
        }
        #expect(access.phase == .checking)
        return verdict
    }

    /// ssh's own failures are 255, whatever went before.
    @Test func whatACommandsEndIsWorth() {
        typealias Ending = VNCAccess.Ending
        for didLogIn in [false, true] {
            for code: Int32 in [0, 1, 127] {
                #expect(Ending(exitCode: code, didLogIn: didLogIn, isHungUp: false) == .finished)
            }
            for code: Int32? in [255, 143, nil] {
                #expect(Ending(exitCode: code, didLogIn: didLogIn, isHungUp: false) == (didLogIn ? .lost : .beforeLogin))
                #expect(Ending(exitCode: code, didLogIn: didLogIn, isHungUp: true) == (didLogIn ? .hungUp : .beforeLogin))
            }
        }
    }

    @Test func thePortHasTheLastWord() async throws {
        let silent = VNCAccess.Answer.silent("Timed out.")
        let cases: [(answers: [VNCAccess.Answer], ending: VNCAccess.Ending, wasOpen: Bool, isClosed: Bool)] = [
            ([.refused], .finished, true, true),
            ([.refused], .hungUp, true, true),
            ([.refused], .lost, true, true),
            ([.refused], .lost, false, true),
            ([.accepted, .accepted, .refused], .finished, true, true),
            ([.accepted], .finished, true, false),
            ([.accepted], .finished, false, false),
            ([.accepted], .beforeLogin, false, false),
            // Behind a firewall a closed port says nothing. So does a computer that
            // is out of reach, and there the command may never have got to the end.
            ([silent], .finished, true, true),
            ([silent], .finished, false, true),
            ([silent], .beforeLogin, false, true),
            ([silent], .hungUp, false, true),
            ([silent], .hungUp, true, false),
            ([silent], .lost, true, false),
            ([silent], .lost, false, false),
            ([silent, .refused], .lost, true, true)
        ]
        for (answers, ending, wasOpen, isClosed) in cases {
            let answers = Row(answers)
            let verdict = try await verdict(of: access { answers.next() }, after: ending, wasOpen: wasOpen)
            let name = "\(cases.count) cases: \(ending), open \(wasOpen)"
            switch verdict {
            case .closed(let proof):
                #expect(isClosed && proof.contains("ort 5900 on 192.0.2.7"), "\(name): \(proof)")
            case .doubtful(let problem):
                #expect(!isClosed && problem.contains("Port 5900 on 192.0.2.7"), "\(name): \(problem)")
            }
        }
    }

    /// It may be the network that says nothing, and be back in a moment. A port that
    /// answers is open, and that is not to be kept from anybody.
    @Test func silenceIsWaitedOutAndAnOpenPortIsNot() async throws {
        let answers = Row<VNCAccess.Answer>([.silent("Timed out."), .silent("Timed out."), .silent("Timed out."), .refused])
        let closed = try await verdict(of: access(silenceTime: .seconds(4)) { answers.next() }, after: .lost, wasOpen: true)
        #expect(closed == .closed("Port 5900 on 192.0.2.7 is closed."))

        let start = ContinuousClock.now
        let open = try await verdict(of: access(silenceTime: .seconds(4)) { .accepted }, after: .lost, wasOpen: true)
        #expect(open == .doubtful("Port 5900 on 192.0.2.7 is still open. Turn screen sharing off there."))
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    /// Elsewhere the address can be another computer's, which has nothing to close.
    @Test func whatIsClosedOnAnotherNetworkProvesNothing() async throws {
        let elsewhere: Set<[UInt8]> = [[192, 168, 1, 3]]
        let cases: [(now: Set<[UInt8]>, ending: VNCAccess.Ending, isClosed: Bool)] = [
            // One of two ways is enough to be in the same place.
            ([[10, 0, 0, 2]], .lost, true),
            (elsewhere, .lost, false),
            (elsewhere, .hungUp, false),
            ([], .lost, false),
            // The connection held to the end, and so did the network.
            (elsewhere, .finished, true),
            (elsewhere, .beforeLogin, true)
        ]
        for (now, ending, isClosed) in cases {
            let verdict = try await verdict(of: access(places: [Self.here, now]) { .refused }, after: ending,
                                            wasOpen: ending != .beforeLogin)
            if case .doubtful(let problem) = verdict {
                #expect(!isClosed && problem.contains("network has changed"), "\(ending): \(problem)")
            } else {
                #expect(isClosed, "\(ending), \(now)")
            }
        }
        // Not known where it was, it cannot be known to be there still.
        let lost = try await verdict(of: access(places: [[]]) { .refused }, after: .lost, wasOpen: true)
        guard case .doubtful = lost else { Issue.record("\(lost)"); return }
    }

    /// Cut off as it is opening the way, the command may get there after all.
    @Test func aPortThatIsNotOpenYetIsNotTakenForClosed() async throws {
        for (ending, isClosed) in [(VNCAccess.Ending.hungUp, false), (.lost, false), (.beforeLogin, false), (.finished, true)] {
            let clock = ContinuousClock(), opened = clock.now + .milliseconds(150)
            let access = try access { clock.now < opened ? .refused : .accepted }
            let verdict = try await verdict(of: access, after: ending, wasOpen: false)
            if case .closed = verdict { #expect(isClosed, "\(ending)") } else { #expect(!isClosed, "\(ending)") }
        }
    }

    @Test func thisMacsPlaceIsItsOwnAddress() async {
        #expect(await VNCAccess.findOrigins(host: "127.0.0.1", port: 5900) == [[127, 0, 0, 1]])
        // The same on every network, so it does not tell one from another.
        #expect(await VNCAccess.findOrigins(host: "fe80::1%lo0", port: 5900).isEmpty)
        #expect(await VNCAccess.findOrigins(host: "nowhere.invalid", port: 5900).isEmpty)
    }

    // MARK: - Secrets

    /// Who has the keyboard, who asks for something, and what macOS was told.
    @MainActor private final class Desk {
        var focused: NSView?
        var asking: Set<ObjectIdentifier> = []
        var turns: [Bool] = []
        lazy var typing = SecureTyping(hasKeyboard: { [unowned self] in $0 === focused },
                                       turn: { [unowned self] in turns.append($0) })

        func protect(_ view: NSView) {
            let id = ObjectIdentifier(view)
            asking.insert(id)
            typing.protect(view) { [unowned self] in asking.contains(id) }
        }
        func focus(_ view: NSView?) {
            focused = view
            // Any number of looks at the same state are one.
            typing.update(); typing.update()
        }
        func answered(_ view: NSView) {
            asking.remove(ObjectIdentifier(view))
            typing.update()
        }
    }

    /// macOS counts how often it was turned on, for the whole computer.
    @Test func typingIsKeptFromOthersOnlyWhileATerminalAsks() {
        let one = NSView(), two = NSView(), desk = Desk()
        desk.protect(one); desk.protect(two)
        #expect(desk.turns.isEmpty && !desk.typing.isOn, "neither has the keyboard")
        desk.focus(one); desk.focus(two)
        #expect(desk.turns == [true], "from one to the other it stays on")
        desk.focus(nil)
        #expect(desk.turns == [true, false])
        desk.focus(two)
        desk.answered(two)
        #expect(desk.turns == [true, false, true, false])
        desk.asking.insert(ObjectIdentifier(two))
        desk.focus(two)
        #expect(!desk.typing.isOn, "what has ended does not come back by itself")
        desk.focus(one)
        desk.answered(one)
        #expect(desk.turns == [true, false, true, false, true, false])
    }

    @Test func aTerminalThatIsGoneTurnsItOff() async throws {
        let desk = Desk()
        var view: NSView? = NSView()
        desk.focused = view
        desk.protect(view!)
        #expect(desk.turns == [true])
        desk.focused = nil
        view = nil
        // Without being told to look: the main thread has only to come to rest.
        for _ in 0..<40 where desk.typing.isOn { try await Task.sleep(for: .milliseconds(25)) }
        #expect(desk.turns == [true, false])
    }

    /// The desktop's password can be the one the command asks for.
    @Test(arguments: [false, true])
    func aGuardedDesktopsPasswordIsKeptOnlyIfAsked(guarded: Bool) async throws {
        var session = Session(id: "desk", user: "me", host: "192.0.2.7", port: 5900, icon: .monitor, auth: .password)
        session.kind = .vnc
        if guarded { session.vnc.opening = opening }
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
        let store = try guardedStore { $0.vnc.opening?.sshSessionID = UUID() }
        let form = try await openForm("lab-vnc", in: store)
        defer { form.window.close() }
        #expect(try form.control("Command").value == opening.command)
        #expect(try form.control("Run on").value == "None")
        #expect(form.elements.contains { ($0.name + $0.value).contains("Choose the SSH session to run it on.") })
        #expect(try !form.control("Save").isEnabled)
        // Switched off it is in nobody's way, and is gone once saved.
        try form.press("Run a command over SSH first")
        try await form.settle()
        try form.press("Save")
        try await form.settle()
        #expect(store.session("lab-vnc")?.vnc.opening == nil)

        let routed = try guardedStore { $0.jumps = [JumpHost(host: "admin@192.0.2.1")] }
        let other = try await openForm("lab-vnc", in: routed)
        defer { other.window.close() }
        #expect(other.elements.contains { ($0.name + $0.value).contains("jump hosts below") })
        #expect(try !other.control("Save").isEnabled)
    }
}
