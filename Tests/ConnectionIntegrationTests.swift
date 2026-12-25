import AppKit
import Foundation
import os
import Testing
@testable import Termstead

/// A real connection end to end: the app's own `SSHLaunch` plan, written to a
/// config file, run by `/usr/bin/ssh` in SwiftTerm's pseudo-terminal, against
/// an sshd this test starts on 127.0.0.1 as the current user.
///
/// A non-root sshd cannot check system passwords, so this covers key
/// authentication only. It goes through a jump host — the same server again,
/// which also exercises the alias given to a host that appears twice.
@MainActor
@Suite(.serialized)
final class ConnectionIntegrationTests {
    private let directory: URL
    private var sshd: Process?
    private var port = 0
    /// A Keychain service of this test's own, emptied afterwards.
    private let keychain = KeychainStore(service: "com.pavelkhorenyan.termstead.tests.\(UUID().uuidString)")
    private var keychainAccounts: [String] = []

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("termstead-sshd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    deinit {
        sshd?.terminate()
        for account in keychainAccounts { keychain.delete(account) }
        try? FileManager.default.removeItem(at: directory)
    }

    private func path(_ name: String) -> String { directory.appendingPathComponent(name).path }

    @discardableResult
    private func run(_ executable: String, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// - Parameter linux: it answers the scripts that read a server's load, for
    ///   as long as they are asked: this Mac has no /proc.
    private func startServer(passphrase: String = "", sftp: Bool = true, sftpOnly: Bool = false,
                             linux: Bool = false, maxSessions: Int = 10, banner: String? = nil,
                             terminals: Bool = true) async throws {
        try run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", path("hostkey")])
        try run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", passphrase, "-C", "termstead-test", "-f", path("clientkey")])
        try FileManager.default.copyItem(atPath: path("clientkey.pub"), toPath: path("authorized_keys"))
        try #"""
            case "$SSH_ORIGINAL_COMMAND" in
            */proc/mounts*) while :; do echo @end; sleep 1 || exit; done ;;
            */proc/stat*)
              while :; do
                printf '@stat\ncpu 100 0 0 100\n@mem\nMemTotal: 1024 kB\n@up\n10 0\n@end\n'
                sleep 1 || exit
              done ;;
            *) exec /bin/sh -c "$SSH_ORIGINAL_COMMAND" ;;
            esac
            """#.write(toFile: path("linux.sh"), atomically: true, encoding: .utf8)

        try banner?.write(toFile: path("banner"), atomically: true, encoding: .utf8)

        // Ports are tried until sshd stays up: another process may hold one.
        for candidate in (0..<20).map({ _ in Int.random(in: 30000...60000) }) {
            let config = """
            ListenAddress 127.0.0.1
            Port \(candidate)
            HostKey \(path("hostkey"))
            PidFile \(path("sshd.pid"))
            AuthorizedKeysFile \(path("authorized_keys"))
            UsePAM no
            StrictModes no
            PasswordAuthentication no
            KbdInteractiveAuthentication no
            MaxSessions \(maxSessions)
            \(sftp ? "Subsystem sftp /usr/libexec/sftp-server" : "")
            \(sftpOnly ? "ForceCommand internal-sftp\nPermitTTY no" : "")
            \(terminals ? "" : "PermitTTY no")
            \(linux ? "ForceCommand /bin/sh \(path("linux.sh"))" : "")
            \(banner == nil ? "" : "Banner \(path("banner"))")
            """
            try config.write(toFile: path("sshd_config"), atomically: true, encoding: .utf8)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/sshd")
            process.arguments = ["-D", "-f", path("sshd_config"), "-E", path("sshd.log")]
            try process.run()
            try? await Task.sleep(for: .seconds(1))
            if process.isRunning {
                sshd = process
                port = candidate
                return
            }
        }
        throw CocoaError(.featureUnsupported)
    }

    /// Waits by suspending, not by spinning the run loop: SwiftTerm delivers
    /// on the main queue, and a main-actor test that spins inside its own job
    /// never lets those blocks run.
    private func awaitCondition(timeout: TimeInterval, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// The test's trust settings, on top of the app's config. First values
    /// win, so these go first. The target runs a plain `/bin/sh`: the "remote"
    /// is this Mac's own account, and the user's interactive shell setup (a
    /// heavy zsh prompt, here) made typed commands depend on timing.
    ///
    /// - Parameter userConfig: what stands in for `~/.ssh/config`.
    private func testConfig(_ plan: SSHLaunchPlan, batch: Bool, confirmHostKey: Bool = false,
                            userConfig: String? = nil) throws -> SSHLaunchPlan {
        var plan = plan
        if let userConfig {
            try userConfig.write(toFile: path("user_config"), atomically: true, encoding: .utf8)
            plan.config = plan.config.replacingOccurrences(of: "Include ~/.ssh/config", with: "Include \(path("user_config"))")
            try #require(plan.config.contains(path("user_config")))
        }
        plan.config = """
        Host \(plan.target.alias)
          RemoteCommand /bin/sh -i
          RequestTTY yes

        Host *
          StrictHostKeyChecking \(confirmHostKey ? "ask" : "accept-new")
          UserKnownHostsFile \(path("known_hosts"))
          IdentityAgent none
          BatchMode \(batch ? "yes" : "no")

        """ + plan.config
        return plan
    }

    private func directSession() -> Session {
        Session(id: "itest", user: NSUserName(), host: "127.0.0.1", port: port, icon: .server,
                auth: .key, keyPath: path("clientkey"))
    }

    private func store(_ secret: String, for account: String) {
        keychain.set(secret, for: account)
        keychainAccounts.append(account)
    }

    /// Waits for `text` on screen and records the screen if it never comes.
    private func expectScreen(_ connection: Connection, contains text: String,
                              timeout: TimeInterval = 20,
                              sourceLocation: SourceLocation = #_sourceLocation) async -> Bool {
        do {
            try await awaitCondition(timeout: timeout) { screen(connection).contains(text) }
            return true
        } catch {
            Issue.record("“\(text)” never appeared. state=\(connection.state)\n\(screen(connection))",
                         sourceLocation: sourceLocation)
            return false
        }
    }

    /// Types `command` every couple of seconds until `marker` shows up. Input
    /// typed while ssh is still authenticating can be discarded — reading a
    /// passphrase flushes type-ahead, as ssh's own prompt does — so a single
    /// send would make the test depend on timing.
    private func run(_ command: String, in connection: Connection, until marker: String,
                     sourceLocation: SourceLocation = #_sourceLocation) async -> Bool {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            connection.terminalView.send(txt: command + "\r")
            if (try? await awaitCondition(timeout: 2, { screen(connection).contains(marker) })) != nil {
                return true
            }
        }
        Issue.record("“\(marker)” never appeared. state=\(connection.state)\n\(screen(connection))",
                     sourceLocation: sourceLocation)
        return false
    }

    private func screen(_ connection: Connection) -> String {
        String(decoding: connection.terminalView.getTerminal().getBufferAsData(), as: UTF8.self)
    }

    @Test func keySessionThroughAJumpHost() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer()

        let user = NSUserName()
        let hop = JumpHost(host: "\(user)@127.0.0.1:\(port)", auth: .key, keyPath: path("clientkey"))
        let session = Session(id: "itest", user: user, host: "127.0.0.1", port: port, icon: .server,
                              auth: .key, keyPath: path("clientkey"), jumps: [hop])
        let plan = try testConfig(SSHLaunch.plan(for: session, sessions: [:]), batch: true)
        #expect(plan.target.alias == "termstead-target")

        let connection = Connection(sessionID: session.id, title: session.id,
                                    address: session.statusAddress, keyDescription: "clientkey",
                                    keychain: keychain)
        connection.start(plan)
        defer { connection.close() }

        // The marker is computed remotely, so the echo of the typed command
        // cannot satisfy the check by itself.
        guard await run("echo TERMSTEAD_$((6*7))_OK", in: connection, until: "TERMSTEAD_42_OK") else { return }
        #expect(connection.state == .running)

        connection.terminalView.send(txt: "exit\r")
        guard await expectScreen(connection, contains: "Press Return to reconnect", timeout: 10) else { return }
        #expect(connection.state == .exited(code: 0))

        // Return on the closed tab starts it again.
        connection.terminalView.send(txt: "\r")
        #expect(connection.state.isRunning)
        _ = await run("echo TERMSTEAD_$((7*8))_AGAIN", in: connection, until: "TERMSTEAD_56_AGAIN")
    }

    /// A tab closed while ssh runs: its ssh is collected, not left a zombie
    /// until Termstead quits. A zombie still answers `kill(pid, 0)`.
    @Test func aClosedTabLeavesNoZombie() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer()
        let session = directSession()
        let plan = try testConfig(SSHLaunch.plan(for: session, sessions: [:]), batch: true)
        let connection = Connection(sessionID: session.id, title: session.id, address: "",
                                    keyDescription: "", keychain: keychain)
        connection.start(plan)
        guard await run("echo TERMSTEAD_$((6*7))_OK", in: connection, until: "TERMSTEAD_42_OK") else {
            connection.close()
            return
        }
        let pid = connection.terminalView.process.shellPid
        try #require(pid > 0)

        connection.close()
        let collected = (try? await awaitCondition(timeout: 10) { kill(pid, 0) == -1 && errno == ESRCH }) != nil
        #expect(collected)
    }

    /// As a tab closes, its ssh is told to go before the reaper watches it. macOS then
    /// reports the exit up to a quarter of a second too early to collect anything.
    @Test func aProcessOnItsWayOutIsCollectedToo() async throws {
        var pids: [pid_t] = []
        for pause in 0..<60 {
            var pid: pid_t = 0
            var arguments = [strdup("/bin/sleep"), strdup("30"), nil]
            defer { arguments.forEach { free($0) } }
            try #require(posix_spawn(&pid, "/bin/sleep", nil, nil, &arguments, environ) == 0)
            pids.append(pid)
            usleep(1500)
            kill(pid, SIGTERM)
            usleep(UInt32(pause * 10))
            ProcessReaper.shared.end(pid)
        }
        try? await awaitCondition(timeout: 3) { pids.allSatisfy(isGone) }
        #expect(pids.filter { !isGone($0) }.isEmpty)
    }

    @Test func passphraseComesFromTheKeychain() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer(passphrase: "correct horse")
        store("correct horse", for: SSHLaunch.passphraseAccount(forKey: path("clientkey")))

        let session = directSession()
        let plan = try testConfig(SSHLaunch.plan(for: session, sessions: [:]), batch: false)
        let connection = Connection(sessionID: session.id, title: session.id, address: "",
                                    keyDescription: "", keychain: keychain)
        connection.start(plan)
        defer { connection.close() }

        guard await run("echo TERMSTEAD_$((3*3))_KEYCHAIN", in: connection, until: "TERMSTEAD_9_KEYCHAIN") else { return }
        // Nothing was asked on the terminal.
        #expect(!screen(connection).contains("Enter passphrase"))
    }

    @Test func aRefusedStoredPassphraseFallsBackToTheTerminal() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer(passphrase: "correct horse")
        store("wrong horse", for: SSHLaunch.passphraseAccount(forKey: path("clientkey")))

        let session = directSession()
        let plan = try testConfig(SSHLaunch.plan(for: session, sessions: [:]), batch: false)
        let connection = Connection(sessionID: session.id, title: session.id, address: "",
                                    keyDescription: "", keychain: keychain)
        connection.start(plan)
        defer { connection.close() }

        // The stored value is tried once; the retry is asked on the terminal.
        guard await expectScreen(connection, contains: "Enter passphrase for key") else { return }
        connection.terminalView.send(txt: "correct horse\r")
        guard await run("echo TERMSTEAD_$((4*4))_TYPED", in: connection, until: "TERMSTEAD_16_TYPED") else { return }
        // Typed input is not echoed while a secret is asked for.
        #expect(!screen(connection).contains("correct horse"))
    }

    @Test func standaloneSFTPWaitsForTheHostKeyToBeConfirmed() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer(passphrase: "correct horse", sftpOnly: true)
        store("correct horse", for: SSHLaunch.passphraseAccount(forKey: path("clientkey")))
        var session = directSession()
        session.kind = .sftp
        let plan = try testConfig(SSHLaunch.plan(for: session, sessions: [:]), batch: false, confirmHostKey: true)
        let connection = Connection(sessionID: session.id, title: session.id, address: session.address,
                                    keyDescription: "", keychain: keychain, kind: session.kind)
        connection.start(plan)
        defer { connection.close() }

        guard await expectScreen(connection, contains: "Are you sure you want to continue connecting") else { return }
        #expect(!connection.isLoggedIn)
        connection.terminalView.send(txt: "yes\r")
        try await awaitCondition(timeout: 10) { connection.isLoggedIn }
        let client = try #require(connection.sftp)
        #expect(try await client.home().hasPrefix("/"))
        #expect(FileManager.default.fileExists(atPath: path("known_hosts")))
    }

    /// A tab in a store whose logins are reported, the way `MainView` wires
    /// them to the sidebar.
    private func loggingIn(_ session: Session, appState: AppState = AppState(), opensFilesAfterLogin: Bool = true,
                           userConfig: String? = nil) throws
        -> (Connection, AppState, ConnectionStore, LoginLog) {
        let plan = try testConfig(SSHLaunch.plan(for: session, sessions: [:]), batch: false, userConfig: userConfig)
        let connection = Connection(sessionID: session.id, title: session.id, address: "",
                                    keyDescription: "", keychain: keychain, kind: session.kind)
        let store = ConnectionStore()
        let log = LoginLog()
        store.onLogin = { connection in
            log.logins += 1
            Task {
                await appState.showFiles(afterLoginOf: connection, in: store, opensFilesAfterLogin: opensFilesAfterLogin)
                log.handled += 1
            }
        }
        store.add(connection)
        connection.start(plan)
        return (connection, appState, store, log)
    }

    @MainActor final class LoginLog {
        var logins = 0
        var handled = 0
    }

    /// The inspector turns to the files once ssh is in — not while it is still
    /// asking for a passphrase — and opens on a folder already loaded.
    @Test func theInspectorTurnsToFilesOnceLoggedIn() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer(passphrase: "correct horse")
        let (connection, appState, store, log) = try loggingIn(directSession())
        defer { connection.close() }
        _ = store

        guard await expectScreen(connection, contains: "Enter passphrase for key") else { return }
        try await Task.sleep(for: .seconds(1))
        #expect(log.logins == 0, "a passphrase prompt is not a login")
        #expect(appState.inspectorTab == .status)

        connection.terminalView.send(txt: "correct horse\r")
        try await awaitCondition(timeout: 20) { log.handled == 1 }
        #expect(log.logins == 1)
        #expect(appState.inspectorTab == .files)
        #expect(connection.fileBrowser.path != nil)
        #expect(connection.fileBrowser.problem == nil)
    }

    /// The load watch rides the terminal's connection. This server is the
    /// Mac itself, which has no /proc: the watch says so and stops, and the
    /// inspector hears of it, rather than go on waiting or show zeros.
    @Test func serverLoadOnAServerWithoutProcStops() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer()
        let (connection, _, store, log) = try loggingIn(directSession())
        defer { connection.close() }
        _ = store

        try await awaitCondition(timeout: 20) { log.logins == 1 }
        let heard = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking { _ = connection.loadIsUnsupported } onChange: { heard.withLock { $0 = true } }
        connection.watchesLoad = true
        try await awaitCondition(timeout: 10) { connection.loadIsUnsupported }
        #expect(connection.serverLoad == nil)
        #expect(heard.withLock { $0 })
    }

    /// How often this server refused a session. It says so in its log.
    private var refusals: Int {
        let log = (try? String(contentsOfFile: path("sshd.log"), encoding: .utf8)) ?? ""
        return log.components(separatedBy: "no more sessions").count - 1
    }

    /// With `MaxSessions 1` the terminal's session is all a connection gets.
    /// ssh writes a line into the terminal for each channel refused beside it.
    @Test func aServerWithOneSessionPerConnectionLeavesTheTerminalAlone() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer(maxSessions: 1)
        let (connection, appState, store, log) = try loggingIn(directSession())
        defer { connection.close() }
        _ = store
        connection.watchesLoad = true

        try await awaitCondition(timeout: 20) { log.handled == 1 && connection.loadProblem != nil }
        #expect(connection.loadProblem == .refused)
        #expect(appState.inspectorTab == .status)
        #expect(connection.fileBrowser.problem == SFTPError.noSession.description)
        #expect(await run("echo still-$((40 + 2))", in: connection, until: "still-42"))
        let refused = refusals
        #expect(refused > 0)
        #expect(!screen(connection).contains("open failed"))

        // Nothing that happens by itself asks again: a tab brought back to the
        // front, the files shown, a Return that may have changed the folder.
        connection.watchesLoad = false
        connection.watchesLoad = true
        connection.fileBrowser.isShown = true
        connection.fileBrowser.start()
        connection.fileBrowser.terminalMayHaveMoved()
        try await Task.sleep(for: .seconds(1))
        #expect(refusals == refused)
        #expect(connection.fileBrowser.problem == SFTPError.noSession.description)

        // "Try Again" does.
        connection.fileBrowser.refresh()
        try await awaitCondition(timeout: 5) { refusals > refused && !connection.fileBrowser.isLoading }
        #expect(await run("echo and-$((50 + 3))", in: connection, until: "and-53"))
        #expect(!screen(connection).contains("open failed"))
    }

    /// Its files take a connection of their own: an SFTP session, which has no
    /// terminal to share it with.
    @Test func anSFTPSessionNeedsOneSessionAtATime() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer(maxSessions: 1)
        var session = directSession()
        session.kind = .sftp
        let domain = "termstead-sftp-inspector-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let (connection, _, store, log) = try loggingIn(session, appState: AppState(defaults: defaults))
        defer { connection.close() }
        _ = store
        try await awaitCondition(timeout: 20) { log.handled == 1 }
        let browser = connection.fileBrowser
        await browser.load(directory.path)
        #expect(browser.problem == nil)
        #expect(browser.files.contains { $0.name == "hostkey" })

        let folder = directory.appendingPathComponent("incoming")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        await browser.load(folder.path)
        // Small ones, for the requests to follow each other closely, and one that
        // takes long enough for its progress to be asked for.
        var files = (0..<8).map { directory.appendingPathComponent("small-\($0).txt") }
        for file in files { try Data(file.lastPathComponent.utf8).write(to: file) }
        files.append(directory.appendingPathComponent("large.bin"))
        try Data(count: 200_000_000).write(to: files[8])
        browser.upload(files)
        let hasFailed = { browser.activities.contains { if case .failed = $0.state { true } else { false } } }
        try await awaitCondition(timeout: 60) { browser.visibleFiles.count == files.count || hasFailed() }
        #expect(!hasFailed())
        #expect(browser.problem == nil)
        for file in files {
            #expect(FileManager.default.contentsEqual(atPath: file.path,
                                                      andPath: folder.appendingPathComponent(file.lastPathComponent).path))
        }
    }

    /// Refused because the others were in use, a channel can be had later.
    @Test func aServerWithTwoSessionsShowsItsFiles() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer(maxSessions: 2)
        let (connection, _, store, log) = try loggingIn(directSession(), opensFilesAfterLogin: false)
        defer { connection.close() }
        _ = store
        try await awaitCondition(timeout: 20) { log.logins == 1 }
        let client = try #require(connection.sftp)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<6 { group.addTask { _ = try? await client.home() } }
        }
        #expect(refusals > 0, "six at once were to be too many")
        await connection.fileBrowser.load(nil)
        #expect(connection.fileBrowser.problem == nil)
        #expect(connection.fileBrowser.path != nil)
        #expect(!screen(connection).contains("open failed"))
    }

    /// The load as well: it is asked for again when it is next to be shown.
    @Test func aLoadRefusedOnceIsAskedForAgain() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer(maxSessions: 2)
        let (connection, _, store, log) = try loggingIn(directSession(), opensFilesAfterLogin: false)
        defer { connection.close() }
        _ = store
        try await awaitCondition(timeout: 20) { log.logins == 1 }
        let client = try #require(connection.sftp)
        _ = try await client.home()

        // The server counts a session until its command ends, which `cat` does
        // with its input.
        let other = Process(), input = Pipe()
        other.executableURL = URL(fileURLWithPath: SSHLaunch.executable)
        other.arguments = client.shellArguments("touch '\(path("in"))'; exec cat")
        other.standardInput = input
        try other.run()
        defer { if other.isRunning { other.terminate() } }
        try await awaitCondition(timeout: 5) { FileManager.default.fileExists(atPath: path("in")) }
        connection.watchesLoad = true
        try await awaitCondition(timeout: 5) { connection.loadProblem != nil }
        #expect(connection.loadProblem == .refused)

        try input.fileHandleForWriting.close()
        try await awaitCondition(timeout: 5) { !other.isRunning }
        connection.watchesLoad = false
        connection.watchesLoad = true
        // Let in, it finds a Mac.
        try await awaitCondition(timeout: 5) { connection.loadProblem != .refused }
        #expect(connection.loadProblem == .notLinux)
        #expect(!screen(connection).contains("open failed"))
    }

    /// With room for one of the two, the load is read and not the disks.
    @Test func theLoadGoesBeforeTheDisks() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer(linux: true, maxSessions: 2)
        let connection = try await openTab()
        defer { connection.close() }
        connection.watchesLoad = true
        try await awaitCondition(timeout: 10) { connection.serverLoad != nil && refusals > 0 }
        let read = connection.serverLoadHistory.count
        try await awaitCondition(timeout: 5) { connection.serverLoadHistory.count > read }
        #expect(connection.loadProblem == nil)
        #expect(refusals == 1)
        #expect(!screen(connection).contains("open failed"))
    }

    /// A command that says nothing on a server that lets it in: a restricted
    /// shell, a router. The inspector must not wait for it.
    @Test func aLoadThatCannotBeReadIsSaid() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer()
        let (connection, _, store, log) = try loggingIn(directSession())
        defer { connection.close() }
        _ = store
        try await awaitCondition(timeout: 20) { log.logins == 1 }
        let client = try #require(connection.sftp)
        for script in ["exit 3", "echo unknown command"] {
            var problems: [ServerLoadProblem] = []
            let watch = ServerLoadWatch(onLoad: { _ in }, onProblem: { problems.append($0) })
            watch.start(arguments: client.shellArguments(script), diskArguments: client.shellArguments("exec sleep 20"),
                        requests: client.requests)
            try await awaitCondition(timeout: 5) { !problems.isEmpty }
            #expect(problems == [.unreadable])
        }
    }

    // MARK: - Nobody answers

    /// ssh says nothing until it has reached its server, however long that takes.
    @Test func aTabSaysWhomItIsWaitingFor() async throws {
        try await startServer()
        let plan = try testConfig(SSHLaunch.plan(for: directSession(), sessions: [:]), batch: true, userConfig: """
            Host *
              ProxyCommand /bin/sh -c 'sleep 3; exec nc %h %p'
            """)
        let connection = Connection(sessionID: "itest", title: "itest", address: "", keyDescription: "", keychain: keychain)
        connection.start(plan)
        defer { connection.close() }
        guard await expectScreen(connection, contains: "Connecting to 127.0.0.1…") else { return }
        #expect(!connection.isLoggedIn)
        guard await run("echo TERMSTEAD_$((6*7))_OK", in: connection, until: "TERMSTEAD_42_OK") else { return }
        #expect(!screen(connection).contains("Connecting to"))
    }

    /// The local network has no answer to a name that nobody has, and Apple's ssh
    /// went on waiting for one: to a server, to a jump host, and to where a command
    /// was to open a desktop.
    @Test func aNameThatNobodyHasEndsTheAttempt() async throws {
        let nobody = Session(id: "itest", user: "me", host: "termstead-test-nobody.local", port: 22, icon: .server,
                             auth: .key, keyPath: "")
        var behind = nobody
        behind.host = "192.0.2.7"
        // Under `.local` too: a proxy's DNS may have an address for any other name.
        behind.jumps = [JumpHost(host: "termstead-test-nobody.local")]
        let shells = try [nobody, behind].map { session in
            let tab = Connection(sessionID: session.id, title: session.id, address: "", keyDescription: "", keychain: keychain)
            tab.start(try testConfig(SSHLaunch.plan(for: session, sessions: [:]), batch: true))
            return tab
        }
        defer { shells.forEach { $0.close() } }
        let (desktop, store) = try openDesktop(GuardedDesktop(in: directory), .plain, on: nobody)
        defer { store.closeAll() }

        // The system may take half a minute where DNS is asked too, and does not answer.
        for tab in shells {
            guard await expectScreen(tab, contains: "Press Return to reconnect", timeout: 45) else { return }
        }
        guard await expectScreen(desktop, contains: "Press Return to run this on “itest”: ", timeout: 45) else { return }
        for tab in shells + [desktop] {
            #expect(tab.state == .exited(code: 255))
            #expect(screen(tab).contains("Could not resolve hostname termstead-test-nobody"), "\(screen(tab))")
            #expect(!screen(tab).contains("Connecting to"))
        }
    }

    // MARK: - ControlMaster no

    /// Whether a program that has found the tab's control socket gets a session,
    /// or a way into the server's network, without a login.
    private func canBeBorrowed(_ connection: Connection) throws -> (session: Bool, tunnel: Bool) {
        let client = try #require(connection.sftp)
        // Not in the test's folder, whose name alone is too long for a socket's.
        let socket = FileManager.default.temporaryDirectory.appendingPathComponent("borrowed\(port)").path
        defer { try? FileManager.default.removeItem(atPath: socket) }
        return (session: try run(SSHLaunch.executable, client.shellArguments("true")) == 0,
                tunnel: try run(SSHLaunch.executable,
                                ["-F", "/dev/null", "-o", "ControlPath=\(client.controlPath)", "-O", "forward"]
                                    + SSHLaunch.socketForwardArguments(socket: socket, host: "127.0.0.1", port: port)
                                    + [client.alias]) == 0)
    }

    /// With `ControlMaster no` for its host a tab's connection is its terminal's
    /// alone. Another program finds no way onto it, and the app looks for none.
    @Test func aConnectionTheConfigDoesNotShareCannotBeBorrowed() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer(passphrase: "correct horse", linux: true)
        let (connection, appState, store, log) = try loggingIn(directSession(), userConfig: """
            Host 127.0.0.1
              ControlMaster no
            """)
        defer { connection.close() }
        _ = store
        connection.watchesLoad = true

        guard await expectScreen(connection, contains: "Enter passphrase for key") else { return }
        try await Task.sleep(for: .milliseconds(500))
        #expect(!connection.isLoggedIn, "a passphrase prompt is not a login")
        connection.terminalView.send(txt: "correct horse\r")
        try await awaitCondition(timeout: 20) { log.handled == 1 && connection.loadProblem != nil }
        #expect(log.logins == 1)
        #expect(connection.isUnshared)
        #expect(await run("echo TERMSTEAD_$((6*7))_OK", in: connection, until: "TERMSTEAD_42_OK"))

        let client = try #require(connection.sftp)
        let folder = URL(fileURLWithPath: client.controlPath).deletingLastPathComponent()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["ssh_config"])
        #expect(try canBeBorrowed(connection) == (session: false, tunnel: false))

        // The app does not try either, and says why.
        #expect(connection.loadProblem == .notShared)
        #expect(connection.fileBrowser.problem == SFTPError.notShared.description)
        #expect(appState.inspectorTab == .status)
        #expect(await client.terminalDirectory() == nil)
        await #expect(throws: SFTPError.notShared) { try await client.home() }
        #expect(refusals == 0)

        let ssh = connection.terminalView.process.shellPid
        connection.close()
        let ended = (try? await awaitCondition(timeout: 3) { isGone(ssh) && serverConnections.isEmpty }) != nil
        #expect(ended, "ssh outlived its tab")
    }

    /// Any other connection is shared as ever, and the same attempts succeed on it.
    /// If they did not, their failing above would mean nothing.
    @Test func anyOtherConnectionCanBeBorrowed() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer(linux: true)
        let (connection, _, store, log) = try loggingIn(directSession(), userConfig: """
            Host other
              ControlMaster no
            """)
        defer { connection.close() }
        _ = store
        connection.watchesLoad = true
        try await awaitCondition(timeout: 20) { log.handled == 1 && connection.serverLoad != nil }
        #expect(!connection.isUnshared)
        #expect(connection.fileBrowser.problem == nil)
        #expect(try canBeBorrowed(connection) == (session: true, tunnel: true))
    }

    /// Without a socket to go by, the login was noticed all the same: a tab that
    /// never logged in would not be connected again.
    @Test func aConnectionThatIsNotSharedComesBackWhenItDrops() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer()
        let (connection, _, store, log) = try loggingIn(directSession(), userConfig: "ControlMaster no")
        defer { connection.close() }
        _ = store
        connection.reconnectsAutomatically = true
        try await awaitCondition(timeout: 20) { log.logins == 1 }
        for pid in serverConnections.flatMap({ [$0] + children(of: $0) }) { kill(pid, SIGKILL) }
        try await awaitCondition(timeout: 5) { !connection.state.isRunning }
        #expect(connection.state == .exited(code: 255))
        #expect(!connection.isUnshared, "the Files page speaks of a connection that is gone")
        try await awaitCondition(timeout: 10) { log.logins == 2 }
        #expect(connection.isUnshared && connection.isLoggedIn)
        #expect(connection.reconnectAttempts == 0)
    }

    /// A proxy may ask for a code of its own and read it raw, as ssh reads the
    /// terminal during a session. It is no login, shared connection or not.
    @Test(arguments: ["no", "auto"])
    func aProxysQuestionIsNoLogin(controlMaster: String) async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer()
        try """
            stty raw -echo </dev/tty
            printf 'Code? ' >/dev/tty
            dd bs=1 count=1 </dev/tty >/dev/null 2>&1
            stty sane </dev/tty
            exec nc "$1" "$2"
            """.write(toFile: path("proxy.sh"), atomically: true, encoding: .utf8)
        let (connection, _, store, log) = try loggingIn(directSession(), userConfig: """
            ControlMaster \(controlMaster)
            ProxyCommand /bin/sh \(path("proxy.sh")) %h %p
            """)
        defer { connection.close() }
        _ = store
        guard await expectScreen(connection, contains: "Code?") else { return }
        try await Task.sleep(for: .milliseconds(300))
        #expect(log.logins == 0)
        connection.terminalView.send(txt: "1")
        try await awaitCondition(timeout: 20) { log.logins == 1 }
        #expect(connection.isUnshared == (controlMaster == "no"))
    }

    private var logins: Int {
        let log = (try? String(contentsOfFile: path("sshd.log"), encoding: .utf8)) ?? ""
        return log.components(separatedBy: "Accepted publickey").count - 1
    }

    /// Files and tunnels are all that such a connection is for. Shared against the
    /// user's word, it was the easiest to borrow: its session was still to be had.
    @Test func whatHasToBeSharedIsNotConnectedWhereTheConfigForbidsIt() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer()
        var session = directSession()
        session.kind = .sftp
        let (files, _, store, log) = try loggingIn(session, userConfig: "ControlMaster no")
        defer { files.close() }
        try await awaitCondition(timeout: 10) { !files.state.isRunning }
        #expect(files.state.problem?.contains("ControlMaster no") == true)
        #expect(screen(files).contains("Not connected."))

        session.kind = .ssh
        session.forwards = [PortForward(kind: .local, listenPort: 1024 + port % 20000, destinationHost: "127.0.0.1",
                                        destinationPort: port)]
        let id = session.forwards[0].id
        let plan = try testConfig(SSHLaunch.plan(for: session, sessions: [:]), batch: true, userConfig: "ControlMaster no")
        store.startTunnels(for: session, plan: plan, keychain: keychain)
        #expect(store.forwardStates[session.id]?[id] == .opening)
        try await awaitCondition(timeout: 10) { store.forwardStates[session.id]?[id] != .opening }
        #expect(store.forwardStates[session.id]?[id] == .failed(try #require(files.state.problem)))
        #expect(store.everyConnection.map(\.id) == [files.id], "a tunnel that was not even tried needs no tab")
        #expect(log.logins == 0)
        #expect(logins == 0)
    }

    /// Everywhere else they are, and nothing of them is left behind.
    @Test func aTunnelHasAConnectionOfItsOwn() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer()
        var session = directSession()
        let listen = 1024 + port % 20000
        session.forwards = [PortForward(kind: .local, listenPort: listen, destinationHost: "127.0.0.1", destinationPort: port)]
        let id = session.forwards[0].id
        let store = ConnectionStore()
        defer { store.closeAll() }
        store.startTunnels(for: session, plan: try testConfig(SSHLaunch.plan(for: session, sessions: [:]), batch: true),
                           keychain: keychain)
        try await awaitCondition(timeout: 10) { store.forwardStates[session.id]?[id] != .opening }
        #expect(store.forwardStates[session.id]?[id] == .running)
        #expect(logins == 1)
        #expect(try run("/usr/bin/ssh-keyscan", ["-T", "5", "-p", String(listen), "127.0.0.1"]) == 0,
                "the server does not answer through the tunnel")

        store.stopTunnels(sessionID: session.id)
        let ended = (try? await awaitCondition(timeout: 3) { serverConnections.isEmpty }) != nil
        #expect(ended, "a stopped tunnel is still connected")
        #expect(store.everyConnection.isEmpty)
    }

    /// The helper has the terminal here, and ssh is its child.
    @Test func telnetGoesThroughAJumpHost() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer()
        var session = directSession()
        session.kind = .telnet
        session.jumps = [JumpHost(host: "\(NSUserName())@127.0.0.1:\(port)", auth: .key, keyPath: path("clientkey"))]
        let plan = try testConfig(SSHLaunch.plan(tunnelFor: session, sessions: [:]), batch: true)
        let tab = Connection(sessionID: nil, title: "t", address: "", keyDescription: "", kind: .telnet)
        defer { tab.close() }
        // The server's greeting will do for a Telnet server's.
        tab.startTelnet(host: "127.0.0.1", port: port, tunnel: plan)
        guard await expectScreen(tab, contains: "SSH-2.0-OpenSSH") else { return }
        #expect(tab.isLoggedIn)
        tab.close()
        let ended = (try? await awaitCondition(timeout: 3) { serverConnections.isEmpty }) != nil
        #expect(ended, "still connected to the jump host")
    }

    @Test func aStalledDiskWatchDoesNotBlockOtherServerMetrics() async throws {
        try await startServer()
        let (connection, _, store, log) = try loggingIn(directSession())
        defer { connection.close() }
        _ = store
        try await awaitCondition(timeout: 20) { log.logins == 1 }
        let client = try #require(connection.sftp)
        var readings: [ServerLoad] = []
        let watch = ServerLoadWatch(onLoad: { readings.append($0) }, onProblem: { _ in })
        defer { watch.stop() }
        watch.start(arguments: client.shellArguments("""
            printf '@stat\ncpu 100 0 0 100\n@mem\nMemTotal: 1024 kB\n@up\n10 0\n@end\n'
            sleep 1
            printf '@stat\ncpu 150 0 0 150\n@mem\nMemTotal: 1024 kB\n@up\n11 0\n@end\n'
            """),
            diskArguments: client.shellArguments("exec sleep 20"))
        try await awaitCondition(timeout: 5) { readings.count == 2 }
        #expect(readings.last?.cpu == 0.5)
        #expect(readings.allSatisfy { $0.fileSystems.isEmpty })
    }

    /// A server without SFTP — a switch, a router — leaves the inspector on its
    /// status rather than turning it to an error.
    @Test func aServerWithoutSFTPLeavesTheInspectorAlone() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer(sftp: false)
        let (connection, appState, store, log) = try loggingIn(directSession())
        defer { connection.close() }
        _ = store

        try await awaitCondition(timeout: 20) { log.handled == 1 }
        #expect(log.logins == 1)
        #expect(appState.inspectorTab == .status)
        #expect(connection.fileBrowser.problem != nil)
    }

    @Test func standaloneSFTPSessionWorksWithShellAccessDisabled() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer(sftpOnly: true)
        var session = directSession()
        session.kind = .sftp
        let domain = "termstead-sftp-inspector-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let appState = AppState(defaults: defaults)
        appState.inspectorTab = .snippets
        appState.isInspectorShown = false
        let (connection, _, store, log) = try loggingIn(session, appState: appState, opensFilesAfterLogin: false)
        defer { connection.close() }
        try await awaitCondition(timeout: 10) { log.handled == 1 }
        #expect(store.active === connection)
        #expect(appState.inspectorTab == .files)
        #expect(appState.isInspectorShown)
        let browser = connection.fileBrowser
        let local = appState.localFiles
        #expect(!browser.canFollowTerminal)
        #expect(!browser.isLocal)
        #expect(local.isLocal)
        #expect(!local.canFollowTerminal)

        let client = try #require(connection.sftp)
        let listing = try await client.list(directory.path)
        let remote = RemotePath.join(listing.path, "sftp folder")
        let source = directory.appendingPathComponent("report.txt")
        try "hello".write(to: source, atomically: true, encoding: .utf8)
        try await client.makeDirectory(remote)
        let nested = RemotePath.join(remote, "nested")
        try await client.makeDirectory(nested)
        await browser.load(nested)
        await local.load(directory.path)
        let sourceFile = try #require(local.visibleFiles.first { $0.name == "report.txt" })
        browser.upload([URL(fileURLWithPath: sourceFile.path)])
        try await awaitCondition(timeout: 10) { browser.visibleFiles.contains { $0.name == "report.txt" } }
        let file = try #require(browser.visibleFiles.first { $0.name == "report.txt" })
        browser.nameFilter = "REPORT.TXT"
        #expect(browser.visibleFiles == [file])
        await browser.load(remote)
        browser.nameFilter = "REPORT.TXT"
        #expect(browser.visibleFiles.isEmpty)
        var matches: [RemoteFile] = []
        let search = try await RemoteFileSearch.run(query: browser.searchTerm, from: remote, using: client,
                                                     showHidden: browser.showHidden) {
            matches.append(contentsOf: $0)
        }
        #expect(matches.map(\.path) == [file.path])
        #expect(search.skippedFolders == 0)
        await browser.load(nested)
        #expect(browser.nameFilter.isEmpty)
        try "keep me".write(to: source, atomically: true, encoding: .utf8)
        browser.download([file], into: local)
        try await awaitCondition(timeout: 10) { browser.transfers.conflict != nil }
        let downloadConflict = try #require(browser.transfers.conflict)
        #expect(downloadConflict.canReplace)
        browser.transfers.resolve(downloadConflict.id, with: .keepBoth, forBatch: false)
        try await awaitCondition(timeout: 10) { local.visibleFiles.contains { $0.name == "report 2.txt" } }
        #expect(try String(contentsOf: directory.appendingPathComponent("report 2.txt"), encoding: .utf8) == "hello")
        #expect(try String(contentsOf: source, encoding: .utf8) == "keep me")

        let pasteboard = NSPasteboard.withUniqueName()
        browser.pasteboard = pasteboard
        defer { pasteboard.releaseGlobally() }
        await browser.copyToClipboard(file)
        let copied = try #require((pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL])?.first)
        defer { try? FileManager.default.removeItem(at: copied.deletingLastPathComponent()) }
        #expect(try String(contentsOf: copied, encoding: .utf8) == "hello")

        let another = directory.appendingPathComponent("other.txt")
        try "new other".write(to: another, atomically: true, encoding: .utf8)
        try "old other".write(toFile: RemotePath.join(nested, "other.txt"), atomically: true, encoding: .utf8)
        browser.upload([source, another])
        try await awaitCondition(timeout: 10) { browser.transfers.conflict != nil }
        let uploadConflict = try #require(browser.transfers.conflict)
        #expect(browser.activities.contains { $0.title.contains("other.txt") && $0.state == .queued })
        browser.transfers.resolve(uploadConflict.id, with: .replace, forBatch: true)
        try await awaitCondition(timeout: 10) {
            (try? String(contentsOfFile: RemotePath.join(nested, "other.txt"), encoding: .utf8)) == "new other"
        }
        #expect(try String(contentsOfFile: RemotePath.join(nested, "report.txt"), encoding: .utf8) == "keep me")

        let missing = ["missing-a.txt", "missing-b.txt"].map { directory.appendingPathComponent($0) }
        browser.upload(missing)
        try await awaitCondition(timeout: 10) { browser.activities.filter(browser.transfers.canRetry).count == 2 }
        for url in missing { try "retry".write(to: url, atomically: true, encoding: .utf8) }
        browser.transfers.retry(browser.activities.filter(browser.transfers.canRetry).map(\.id))
        try await awaitCondition(timeout: 10) { browser.visibleFiles.contains { $0.name == "missing-b.txt" } }
        #expect(try String(contentsOfFile: RemotePath.join(nested, "missing-a.txt"), encoding: .utf8) == "retry")

        browser.upload([source, another])
        try await awaitCondition(timeout: 10) { browser.transfers.conflict != nil }
        let skipConflict = try #require(browser.transfers.conflict)
        browser.transfers.resolve(skipConflict.id, with: .skip, forBatch: true)
        try await awaitCondition(timeout: 10) { browser.activities.filter { $0.state == .skipped }.count == 2 }

        let tree = directory.appendingPathComponent("documents", isDirectory: true)
        try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: false)
        try "inside".write(to: tree.appendingPathComponent("note"), atomically: true, encoding: .utf8)
        let secondTree = directory.appendingPathComponent("pictures", isDirectory: true)
        try FileManager.default.createDirectory(at: secondTree, withIntermediateDirectories: false)
        try "second folder".write(to: secondTree.appendingPathComponent("image"), atomically: true, encoding: .utf8)
        try "mixed drag".write(to: directory.appendingPathComponent("drag.txt"), atomically: true, encoding: .utf8)
        await local.load(directory.path)
        let folderRow = try #require(local.visibleFiles.first { $0.name == "documents" })
        let otherFolder = try #require(local.visibleFiles.first { $0.name == "pictures" })
        let fileRow = try #require(local.visibleFiles.first { $0.name == "drag.txt" })
        local.select(folderRow)
        local.select(otherFolder, modifiers: .command)
        local.select(fileRow, modifiers: .command)
        let dragView = FileDragView()
        dragView.file = otherFolder
        dragView.browser = local
        let press = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
                                                   timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1,
                                                   clickCount: 1, pressure: 1))
        dragView.mouseDown(with: press)
        #expect(local.selectedFiles.count == 3)
        let dragItems = dragView.prepareDrag(at: .zero)
        let dragBoard = NSPasteboard.withUniqueName()
        defer { dragBoard.releaseGlobally() }
        let localWriters = try dragItems.map { item in try #require(item.item as? NSURL) }
        #expect(dragBoard.writeObjects(localWriters))
        let ofLocalFiles = FileDropTargetView()
        ofLocalFiles.browser = browser
        ofLocalFiles.onDrop = { payload in
            guard case .local(let dropped) = payload else { return false }
            #expect(dropped.map(\.lastPathComponent) == ["documents", "pictures", "drag.txt"])
            browser.upload(dropped)
            return true
        }
        let localDrop = TestFileDrop(pasteboard: dragBoard, source: dragView)
        // Dropping across panels onto blank space copies into the open folder.
        #expect(ofLocalFiles.draggingEntered(localDrop) == .copy)
        #expect(ofLocalFiles.performDragOperation(localDrop))
        dragView.mouseUp(with: press)
        #expect(local.selectedFiles.map(\.name) == ["pictures"])
        try await awaitCondition(timeout: 10) { browser.visibleFiles.contains { $0.name == "drag.txt" } }
        #expect(try String(contentsOfFile: RemotePath.join(nested, "drag.txt"), encoding: .utf8) == "mixed drag")
        #expect(try String(contentsOfFile: RemotePath.join(nested, "pictures/image"), encoding: .utf8) == "second folder")
        let uploadedFile = try #require(browser.visibleFiles.first { $0.name == "drag.txt" })
        let otherFile = try #require(browser.visibleFiles.first { $0.name == "other.txt" })
        browser.select(uploadedFile)
        browser.select(otherFile, modifiers: .command)
        browser.selectForContextMenu(uploadedFile)
        let toDelete = browser.filesForAction(on: uploadedFile)
        #expect(Set(toDelete.map(\.name)) == ["drag.txt", "other.txt"])
        browser.delete(toDelete)
        try await awaitCondition(timeout: 10) {
            !browser.visibleFiles.contains { $0.name == "drag.txt" || $0.name == "other.txt" }
        }
        let deletions = browser.activities.filter { $0.title.hasPrefix("Delete ") && $0.state == .done }
        #expect(deletions.count == 2)
        #expect(deletions.allSatisfy { !$0.isTransfer })
        #expect(!FileManager.default.fileExists(atPath: uploadedFile.path))
        #expect(!FileManager.default.fileExists(atPath: otherFile.path))
        #expect(FileManager.default.fileExists(atPath: RemotePath.join(nested, "report.txt")))
        let remoteTree = try #require(browser.visibleFiles.first { $0.name == "documents" })
        browser.download([remoteTree], into: local)
        try await awaitCondition(timeout: 10) { browser.transfers.conflict != nil }
        let folderConflict = try #require(browser.transfers.conflict)
        #expect(!folderConflict.canReplace)
        browser.transfers.resolve(folderConflict.id, with: .keepBoth, forBatch: false)
        try await awaitCondition(timeout: 10) { local.visibleFiles.contains { $0.name == "documents 2" } }
        #expect(try String(contentsOf: directory.appendingPathComponent("documents 2/note"), encoding: .utf8) == "inside")

        let remoteFile = try #require(browser.visibleFiles.first { $0.name == "report.txt" })
        browser.select(remoteTree)
        browser.select(remoteFile, modifiers: .command)
        dragView.file = remoteFile
        dragView.browser = browser
        dragView.mouseDown(with: press)
        let remoteItems = dragView.prepareDrag(at: .zero)
        #expect(remoteItems.count == 2)
        let writer = try #require(remoteItems.first?.item as? NSFilePromiseProvider)
        dragBoard.clearContents()
        #expect(dragBoard.writeObjects([writer]))
        #expect(FileDrop.read(dragBoard) == dragView.draggedFiles)
        // The destination still copies the whole selection when the drag board
        // lacks the custom type and contains only an unreadable file URL.
        dragBoard.clearContents()
        #expect(dragBoard.setString("not a file URL", forType: .fileURL))
        let incoming = directory.appendingPathComponent("incoming", isDirectory: true)
        try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: false)
        let ofRemoteFiles = FileDropTargetView()
        ofRemoteFiles.browser = local
        ofRemoteFiles.folder = incoming.path
        ofRemoteFiles.onDrop = { payload in
            guard case .remote(let reference) = payload else { return false }
            return FileDrop.download(reference, into: local, directory: incoming.path, in: store)
        }
        let remoteDrop = TestFileDrop(pasteboard: dragBoard, source: dragView)
        #expect(ofRemoteFiles.draggingEntered(remoteDrop) == .copy)
        #expect(ofRemoteFiles.performDragOperation(remoteDrop))
        #expect(!ofRemoteFiles.performDragOperation(remoteDrop))
        try await awaitCondition(timeout: 10) {
            FileManager.default.fileExists(atPath: incoming.appendingPathComponent("report.txt").path)
        }
        #expect(try String(contentsOf: incoming.appendingPathComponent("documents/note"), encoding: .utf8) == "inside")
        #expect(try String(contentsOf: incoming.appendingPathComponent("report.txt"), encoding: .utf8) == "keep me")
        let promise = try #require(writer.delegate)
        let promised = incoming.appendingPathComponent("promised documents", isDirectory: true)
        try await withCheckedThrowingContinuation { (finished: CheckedContinuation<Void, any Error>) in
            promise.filePromiseProvider(writer, writePromiseTo: promised) { error in
                if let error { finished.resume(throwing: error) }
                else { finished.resume() }
            }
        }
        #expect(try String(contentsOf: promised.appendingPathComponent("note"), encoding: .utf8) == "inside")
        let remaining = try await client.list(nested).files
        #expect(!remaining.contains { $0.name.hasPrefix(".termstead-transfer-") })
        try FileManager.default.createSymbolicLink(atPath: RemotePath.join(remote, "link"),
                                                    withDestinationPath: source.path)
        try await client.removeDirectory(remote)
        #expect(!FileManager.default.fileExists(atPath: remote))
        #expect(FileManager.default.fileExists(atPath: source.path))

        for (index, panel) in [local, browser].enumerated() {
            let root = directory.appendingPathComponent("move-\(index)", isDirectory: true)
            let folder = root.appendingPathComponent("target", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let names = ["first.txt", "second.txt"]
            for name in names { try Data(name.utf8).write(to: root.appendingPathComponent(name)) }
            await panel.load(root.path)
            let first = try #require(panel.visibleFiles.first { $0.name == names[0] })
            let second = try #require(panel.visibleFiles.first { $0.name == names[1] })
            let target = try #require(panel.visibleFiles.first { $0.name == "target" })
            panel.select(first)
            panel.select(second, modifiers: .command)
            dragView.browser = panel
            dragView.file = first
            dragView.mouseDown(with: press)
            #expect(dragView.prepareDrag(at: .zero).count == 2)
            let drop = TestFileDrop(pasteboard: dragBoard, source: dragView)
            let destination = FileDropTargetView()
            destination.browser = panel
            #expect(destination.draggingEntered(drop).isEmpty)
            #expect(!destination.performDragOperation(drop))
            #expect(!panel.canMove([target], into: target.path))
            #expect(!panel.canMove([target], into: RemotePath.join(target.path, "child")))
            destination.folder = target.path
            #expect(destination.draggingEntered(drop) == .move)
            #expect(destination.performDragOperation(drop))
            try await awaitCondition(timeout: 10) { panel.visibleFiles.map(\.name) == ["target"] }
            for name in names {
                #expect(try Data(contentsOf: folder.appendingPathComponent(name)) == Data(name.utf8))
                #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path))
            }
        }
    }

    @Test func sftpKeepsTheQueueAndRetriesOnTheSameTabAfterDisconnect() async throws {
        try await startServer(sftpOnly: true)
        var session = directSession()
        session.kind = .sftp
        let plan = try testConfig(SSHLaunch.plan(for: session, sessions: [:]), batch: true)
        let connection = Connection(sessionID: session.id, title: session.id, address: "",
                                    keyDescription: "", keychain: keychain, kind: .sftp)
        connection.start(plan)
        defer { connection.close() }
        try await awaitCondition(timeout: 10) { connection.isLoggedIn }
        let browser = connection.fileBrowser
        let folders = try ["source", "remote", "downloads"].map { name in
            let url = directory.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            return url
        }
        let source = folders[0], remote = folders[1], downloads = folders[2]
        let fixtures = (1...50).map { index in
            ("file-\(index).bin", Data(repeating: UInt8(index), count: index * 1024))
        }
        let contents = Dictionary(uniqueKeysWithValues: fixtures)
        let files = try fixtures.map { name, data in
            let url = source.appendingPathComponent(name)
            try data.write(to: url)
            return url
        }

        func hasActiveTransfer() -> Bool {
            browser.activities.contains { activity in
                if case .running = activity.state { return true }
                return false
            }
        }

        func disconnectAndRetry(destination: URL, keepRecentResults: Bool = false,
                                enqueueRemaining: () -> Void) async throws {
            try await awaitCondition(timeout: 15) { browser.activities.contains { $0.state == .done } }
            let completed = Set(browser.activities.filter { $0.state == .done }.map(\.id))
            let pid = connection.terminalView.process.shellPid
            try #require(pid > 0)
            // Hold this test's SSH master before submitting the remaining files.
            // This guarantees a transfer is interrupted even on a fast loopback.
            try #require(kill(pid, SIGSTOP) == 0)
            defer { if connection.state.isRunning, connection.terminalView.process.shellPid == pid { _ = kill(pid, SIGCONT) } }
            enqueueRemaining()
            try await awaitCondition(timeout: 10, hasActiveTransfer)
            try #require(kill(pid, SIGKILL) == 0)
            try await awaitCondition(timeout: 10) {
                !connection.state.isRunning && !hasActiveTransfer() &&
                    browser.activities.contains(where: browser.transfers.canRetry)
            }
            if keepRecentResults { try await Task.sleep(for: .milliseconds(3200)) }
            #expect(browser.activities.contains { completed.contains($0.id) && $0.state == .done })
            let failed = browser.activities.filter(browser.transfers.canRetry).map(\.id)
            browser.transfers.retry(failed)
            #expect(browser.activities.filter { failed.contains($0.id) }.allSatisfy { $0.state == .queued })
            let terminalWasRunning = connection.terminalView.process.running
            connection.terminalView.send(txt: "\r")
            try #require(connection.state.isRunning, "Return must restart SSH (PTY still running: \(terminalWasRunning))")
            try await awaitCondition(timeout: 10) { connection.isLoggedIn }
            try await awaitCondition(timeout: 60) {
                if let conflict = browser.transfers.conflict,
                   (try? Data(contentsOf: destination.appendingPathComponent(conflict.name))) == contents[conflict.name] {
                    // The final rename can succeed before the lost SSH reply reaches the sender.
                    browser.transfers.resolve(conflict.id, with: .skip, forBatch: false)
                }
                return browser.activities.allSatisfy { $0.state == .done || $0.state == .skipped }
            }
            let names = try FileManager.default.contentsOfDirectory(atPath: destination.path)
            #expect(Set(names) == Set(contents.keys))
            for (name, expected) in contents {
                #expect(try Data(contentsOf: destination.appendingPathComponent(name)) == expected)
            }
            for item in browser.activities { browser.dismiss(item.id) }
        }

        let client = try #require(connection.sftp)
        let remotePath = try await client.list(remote.path).path
        browser.upload([try #require(files.first)], into: remotePath)
        try await disconnectAndRetry(destination: remote, keepRecentResults: true) {
            browser.upload(Array(files.dropFirst()), into: remotePath)
        }

        let reconnected = try #require(connection.sftp)
        let listing = try await reconnected.list(remotePath)
        let local = FileBrowser(localFiles: LocalFiles())
        browser.download([try #require(listing.files.first)], into: local, directory: downloads.path)
        try await disconnectAndRetry(destination: downloads) {
            browser.download(Array(listing.files.dropFirst()), into: local, directory: downloads.path)
        }
    }

    @Test func filePropertiesApplyPermissionsWithOnlySFTPAccess() async throws {
        try await startServer(sftpOnly: true)
        var session = directSession()
        session.kind = .sftp
        let plan = try testConfig(SSHLaunch.plan(for: session, sessions: [:]), batch: true)
        let connection = Connection(sessionID: session.id, title: session.id, address: "",
                                    keyDescription: "", keychain: keychain, kind: .sftp)
        connection.start(plan)
        defer { connection.close() }
        try await awaitCondition(timeout: 10) { connection.isLoggedIn }

        let url = directory.appendingPathComponent("config with spaces")
        try Data("test".utf8).write(to: url)
        let browser = connection.fileBrowser
        await browser.load(directory.path)
        let file = try #require(browser.files.first { $0.name == url.lastPathComponent })
        browser.changePermissions(of: file, to: 0o640)
        try await awaitCondition(timeout: 8) { browser.activities.contains { $0.state == .done } }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect(attributes[.posixPermissions] as? Int == 0o640)
    }

    @Test(arguments: [false, true])
    func offlineEditSurvivesDisconnect(serverChanged: Bool) async throws {
        try await startServer(sftpOnly: true)
        var session = directSession()
        session.kind = .sftp
        let plan = try testConfig(SSHLaunch.plan(for: session, sessions: [:]), batch: true)
        let connection = Connection(sessionID: session.id, title: session.id, address: "",
                                    keyDescription: "", keychain: keychain, kind: .sftp)
        connection.reconnectsAutomatically = false
        connection.start(plan)
        defer { connection.close() }
        try await awaitCondition(timeout: 10) { connection.isLoggedIn }
        let browser = connection.fileBrowser
        browser.editDirectory = directory.appendingPathComponent("edits")
        var opened: URL?
        browser.openDocument = { opened = $0 }
        let original = directory.appendingPathComponent("config.txt")
        try Data("before".utf8).write(to: original)
        await browser.load(directory.path)
        browser.open(try #require(browser.files.first { $0.name == "config.txt" }))
        try await awaitCondition(timeout: 10) { opened != nil }
        let local = try #require(opened)
        let pid = connection.terminalView.process.shellPid
        try #require(pid > 0)
        try #require(kill(pid, SIGTERM) == 0)
        try await awaitCondition(timeout: 10) { !connection.state.isRunning }
        try Data("offline".utf8).write(to: local, options: .atomic)
        try await awaitCondition(timeout: 5) { browser.activities.contains { $0.localURL == local } }
        if serverChanged { try Data("theirs".utf8).write(to: original) }
        connection.restart()
        try await awaitCondition(timeout: 10) { connection.isLoggedIn }
        try await awaitCondition(timeout: 10) {
            browser.activities.contains {
                guard $0.title.hasPrefix("Save") else { return false }
                if case .failed(let reason) = $0.state { return reason.contains("server changed") }
                return $0.state == .done
            }
        }
        #expect(try Data(contentsOf: original) == Data((serverChanged ? "theirs" : "offline").utf8))
        #expect(browser.activities.contains { $0.localURL == local } == serverChanged)
        connection.close()
        #expect(FileManager.default.fileExists(atPath: local.path) == serverChanged)
        if serverChanged { #expect(try Data(contentsOf: local) == Data("offline".utf8)) }
    }

    enum InterruptedTransfer: CaseIterable {
        case upload, changedUpload, changedSSHUpload, changedPartial, changedSSHPartial
        case download, sshDownload, changedSFTPDownload, changedSSHDownload
    }

    @Test(arguments: InterruptedTransfer.allCases)
    func sftpRetriesAnInterruptedFile(variant: InterruptedTransfer) async throws {
        let partialChanges = variant == .changedPartial || variant == .changedSSHPartial
        let uploading = partialChanges || [.upload, .changedUpload, .changedSSHUpload].contains(variant)
        let hasShell = [.sshDownload, .changedSSHDownload, .changedSSHUpload, .changedSSHPartial].contains(variant)
        let sourceChanges = [.changedSFTPDownload, .changedSSHDownload, .changedUpload, .changedSSHUpload].contains(variant)
        try await startServer(sftpOnly: !hasShell)
        var session = directSession()
        session.kind = hasShell ? .ssh : .sftp
        let plan = try testConfig(SSHLaunch.plan(for: session, sessions: [:]), batch: true)
        let connection = Connection(sessionID: session.id, title: session.id, address: "",
                                    keyDescription: "", keychain: keychain, kind: session.kind)
        connection.start(plan)
        defer { connection.close() }
        try await awaitCondition(timeout: 10) { connection.isLoggedIn }
        let browser = connection.fileBrowser
        let source = directory.appendingPathComponent("source.bin")
        let destination = directory.appendingPathComponent("destination", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let block = Data((0..<65536).map { UInt8(truncatingIfNeeded: $0 / 3) })
        let size = 96 * 1024 * 1024
        try block.write(to: source)
        let handle = try FileHandle(forWritingTo: source)
        for offset in stride(from: block.count, to: size, by: block.count) {
            try handle.seek(toOffset: UInt64(offset))
            try handle.write(contentsOf: block)
        }
        try handle.close()
        let modified = Date()
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: source.path)
        let client = try #require(connection.sftp)
        if uploading {
            let folder = try await client.list(destination.path).path
            browser.upload([source], into: folder)
        } else {
            let listing = try await client.list(directory.path)
            let file = try #require(listing.files.first { $0.name == source.lastPathComponent })
            browser.downloadsDirectory = destination
            browser.download(file)
        }
        let deadline = Date().addingTimeInterval(10)
        var checkpoint: URL?
        while checkpoint == nil, Date() < deadline {
            for name in try FileManager.default.contentsOfDirectory(atPath: destination.path)
                where name.hasPrefix(SFTPStageJournal.prefix) {
                let staged = destination.appendingPathComponent(name).appendingPathComponent(source.lastPathComponent)
                let bytes = (try? FileManager.default.attributesOfItem(atPath: staged.path)[.size] as? Int) ?? 0
                if bytes > 0, bytes < size { checkpoint = staged; break }
            }
            if checkpoint == nil { try await Task.sleep(for: .milliseconds(2)) }
        }
        let staged = try #require(checkpoint)
        try #require(kill(connection.terminalView.process.shellPid, SIGKILL) == 0)
        try await awaitCondition(timeout: 10) {
            !connection.state.isRunning && browser.activities.contains(where: browser.transfers.canRetry)
        }
        let retainedSize = try #require(FileManager.default.attributesOfItem(atPath: staged.path)[.size] as? Int)
        #expect(retainedSize > 0 && retainedSize < size)
        let final = destination.appendingPathComponent(source.lastPathComponent)
        #expect(!FileManager.default.fileExists(atPath: final.path))

        if partialChanges {
            let writer = try FileHandle(forWritingTo: staged)
            try writer.write(contentsOf: Data([255]))
            try writer.close()
        }
        if sourceChanges {
            let writer = try FileHandle(forWritingTo: source)
            try writer.write(contentsOf: Data([255]))
            try writer.seek(toOffset: UInt64(size - 1))
            try writer.write(contentsOf: Data([44]))
            try writer.close()
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: source.path)
        }
        browser.transfers.retry(browser.activities.filter(browser.transfers.canRetry).map(\.id))
        connection.terminalView.send(txt: "\r")
        if variant == .changedSSHDownload {
            try await awaitCondition(timeout: 15) {
                browser.activities.contains {
                    if case .failed(let reason) = $0.state { return reason.contains("checksum") }
                    return false
                }
            }
            #expect(!FileManager.default.fileExists(atPath: final.path))
            browser.transfers.retry(browser.activities.filter(browser.transfers.canRetry).map(\.id))
        }
        try await awaitCondition(timeout: 15) { browser.activities.contains { $0.state == .done } }
        let sourceDigest = try await SFTPClient.contentDigest(of: source)
        #expect(try await SFTPClient.contentDigest(of: final) == sourceDigest)
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path) == [source.lastPathComponent])
    }

    @Test func sftpRejectsIncompleteFoldersAndCleansAbandonedUploadsAfterReconnect() async throws {
        try await startServer(sftpOnly: true)
        var session = directSession()
        session.kind = .sftp
        let plan = try testConfig(SSHLaunch.plan(for: session, sessions: [:]), batch: true)
        func connection() -> Connection {
            let connection = Connection(sessionID: session.id, title: session.id, address: "",
                                        keyDescription: "", keychain: keychain, kind: .sftp)
            connection.start(plan)
            return connection
        }

        let original = connection()
        var originalClosed = false
        defer { if !originalClosed { original.close() } }
        try await awaitCondition(timeout: 10) { original.isLoggedIn }
        let client = try #require(original.sftp)
        let listing = try await client.list(directory.path)
        let remote = RemotePath.join(listing.path, "remote")
        try await client.makeDirectory(remote)
        let tree = directory.appendingPathComponent("tree", isDirectory: true)
        try FileManager.default.createDirectory(at: tree, withIntermediateDirectories: false)
        try Data("file".utf8).write(to: tree.appendingPathComponent("data"))
        try FileManager.default.createSymbolicLink(atPath: tree.appendingPathComponent("link").path,
                                                   withDestinationPath: "data")
        let browser = original.fileBrowser
        browser.upload([tree], into: remote)
        try await awaitCondition(timeout: 10) { browser.activities.contains(where: browser.transfers.canRetry) }
        #expect(try await client.list(remote).files.isEmpty)

        let treeEntry = try #require(try await client.list(listing.path).files.first { $0.name == "tree" })
        let downloads = directory.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: false)
        browser.downloadsDirectory = downloads
        browser.download(treeEntry)
        try await awaitCondition(timeout: 10) { browser.activities.filter(browser.transfers.canRetry).count == 2 }
        #expect(try FileManager.default.contentsOfDirectory(atPath: downloads.path).isEmpty)

        let journal = try #require(client.stageJournal)
        let stage = RemotePath.join(remote, SFTPStageJournal.prefix + UUID().uuidString.lowercased())
        let record = try journal.register(stage)
        defer { record.close() }
        try await client.makeTransferStage(stage)
        try Data("unfinished".utf8).write(to: URL(fileURLWithPath: RemotePath.join(stage, "data")))
        await journal.recover(using: client)
        #expect(FileManager.default.fileExists(atPath: stage))
        original.close()
        originalClosed = true
        record.close()

        let reopened = connection()
        defer { reopened.close() }
        try await awaitCondition(timeout: 10) { reopened.isLoggedIn && !FileManager.default.fileExists(atPath: record.url.path) }
        #expect(!FileManager.default.fileExists(atPath: stage))
        #expect(FileManager.default.fileExists(atPath: remote))
    }

    /// The Files panel rides on the terminal's connection. The key has a
    /// passphrase that only the terminal is given (from the Keychain), and
    /// `sftp` runs with `BatchMode=yes`, so each operation below can only work
    /// through the terminal's connection master — through a jump host, too.
    @Test func filesGoOverTheTerminalsConnection() async throws {
        try #require(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"))
        try await startServer(passphrase: "correct horse")
        store("correct horse", for: SSHLaunch.passphraseAccount(forKey: path("clientkey")))

        let user = NSUserName()
        let hop = JumpHost(host: "\(user)@127.0.0.1:\(port)", auth: .key, keyPath: path("clientkey"))
        let session = Session(id: "itest", user: user, host: "127.0.0.1", port: port, icon: .server,
                              auth: .key, keyPath: path("clientkey"), jumps: [hop])
        let plan = try testConfig(SSHLaunch.plan(for: session, sessions: [:]), batch: false)
        let connection = Connection(sessionID: session.id, title: session.id, address: "",
                                    keyDescription: "", keychain: keychain)
        connection.start(plan)
        defer { connection.close() }
        guard await run("echo TERMSTEAD_$((5*5))_FILES", in: connection, until: "TERMSTEAD_25_FILES") else { return }
        let client = try #require(connection.sftp)

        // The remote side is this Mac, so the "server" folder is a local one.
        let remote = directory.appendingPathComponent("remote folder", isDirectory: true)
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        let odd = "q\"uote [1] *.txt"
        try "hello".write(to: remote.appendingPathComponent(odd), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: remote.appendingPathComponent("sub/inner"),
                                                withIntermediateDirectories: true)
        try "x".write(to: remote.appendingPathComponent("sub/inner/f"), atomically: true, encoding: .utf8)

        let listing = try await client.list(remote.path)
        #expect(listing.path.hasSuffix("/remote folder"))
        #expect(Set(listing.files.map(\.name)) == [odd, "sub"])
        #expect(listing.files.first { $0.name == "sub" }?.kind == .directory)
        #expect(listing.files.first { $0.name == odd }?.size == 5)

        // Download, upload, rename, make and delete — names with quotes,
        // brackets and a star included.
        let local = directory.appendingPathComponent("local", isDirectory: true)
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        try await client.download(RemotePath.join(listing.path, odd), recursive: false, to: local, as: odd)
        #expect(try String(contentsOf: local.appendingPathComponent(odd), encoding: .utf8) == "hello")

        let upload = local.appendingPathComponent("up load.txt")
        try "up".write(to: upload, atomically: true, encoding: .utf8)
        try await client.upload(upload, to: listing.path)
        #expect(FileManager.default.fileExists(atPath: remote.appendingPathComponent("up load.txt").path))

        let resumeSource = local.appendingPathComponent("resume [1].bin")
        let resumeTarget = remote.appendingPathComponent("resume [1].bin")
        let resumedDownload = local.appendingPathComponent("resumed [1].bin")
        let resumeContents = Data((0..<65536).map { UInt8(truncatingIfNeeded: $0 / 3) })
        let prefix = Data(resumeContents.prefix(8193))
        try resumeContents.write(to: resumeSource)
        try prefix.write(to: resumeTarget)
        try prefix.write(to: resumedDownload)
        let resumePath = RemotePath.join(listing.path, resumeTarget.lastPathComponent)
        try await client.uploadWithCheckpoint(resumeSource, to: resumePath, resuming: true)
        #expect(try Data(contentsOf: resumeTarget) == resumeContents)
        try await client.downloadWithCheckpoint(resumePath, to: resumedDownload.path, resuming: true)
        #expect(try Data(contentsOf: resumedDownload) == resumeContents)
        try await client.removeFile(resumePath)

        await #expect(throws: SFTPError.self) {
            try await client.rename(RemotePath.join(listing.path, "up load.txt"),
                                    to: RemotePath.join(listing.path, odd))
        }
        #expect(try String(contentsOf: remote.appendingPathComponent(odd), encoding: .utf8) == "hello")
        #expect(try String(contentsOf: remote.appendingPathComponent("up load.txt"), encoding: .utf8) == "up")
        try await client.rename(RemotePath.join(listing.path, "up load.txt"),
                                to: RemotePath.join(listing.path, "renamed.txt"))
        try await client.makeDirectory(RemotePath.join(listing.path, "new dir"))
        try await client.removeFile(RemotePath.join(listing.path, "renamed.txt"))
        try await client.removeDirectory(RemotePath.join(listing.path, "sub"))
        let after = try await client.list(listing.path)
        #expect(Set(after.files.map(\.name)) == [odd, "new dir"])

        // Editing writes the local copy back over the remote file.
        let originalFile = remote.appendingPathComponent(odd)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: originalFile.path)
        let localEdit = local.appendingPathComponent(odd)
        let openedContents = try await SFTPClient.contentDigest(of: localEdit)
        try "edited".write(to: localEdit, atomically: true, encoding: .utf8)
        // A same-sized update can be invisible in the server's ls metadata.
        try "other".write(to: originalFile, atomically: false, encoding: .utf8)
        let remoteFile = RemotePath.join(listing.path, odd)
        await #expect(throws: SFTPError.self) {
            try await client.replace(remoteFile, with: localEdit, matching: openedContents)
        }
        #expect(try String(contentsOf: originalFile, encoding: .utf8) == "other")
        #expect(try String(contentsOf: localEdit, encoding: .utf8) == "edited")
        try "hello".write(to: originalFile, atomically: false, encoding: .utf8)
        try await client.replace(remoteFile, with: localEdit, matching: openedContents)
        #expect(try String(contentsOf: originalFile, encoding: .utf8) == "edited")
        let attributes = try FileManager.default.attributesOfItem(atPath: originalFile.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o640)
        try FileManager.default.setAttributes([.posixPermissions: 0o440], ofItemAtPath: originalFile.path)
        try "another version".write(to: local.appendingPathComponent(odd), atomically: true, encoding: .utf8)
        await #expect(throws: SFTPError.self) {
            try await client.replace(RemotePath.join(listing.path, odd), with: local.appendingPathComponent(odd))
        }
        #expect(try String(contentsOf: originalFile, encoding: .utf8) == "edited")

        // Once the terminal's ssh ends, sftp has nothing to ride on and does
        // not try to log in by itself.
        let stale = client
        connection.terminalView.send(txt: "exit\r")
        guard await expectScreen(connection, contains: "Press Return to reconnect", timeout: 10) else { return }
        #expect(connection.sftp == nil)
        await #expect(throws: SFTPError.self) { try await stale.list(remote.path) }
    }

    // MARK: - Nothing stays connected

    /// The connections the server has open: a process of its own for each.
    private var serverConnections: [pid_t] {
        sshd.map { children(of: $0.processIdentifier) } ?? []
    }

    private func children(of pid: pid_t) -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 64)
        _ = proc_listchildpids(pid, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return pids.filter { $0 > 0 }
    }

    private func isGone(_ pid: pid_t) -> Bool { kill(pid, 0) == -1 && errno == ESRCH }

    /// A tab on the test's own server, logged in and at its prompt.
    private func openTab(_ session: Session? = nil, config: String = "") async throws -> Connection {
        let session = session ?? directSession()
        var plan = try testConfig(SSHLaunch.plan(for: session, sessions: [:]), batch: true)
        plan.config += config
        let connection = Connection(sessionID: session.id, title: session.id, address: "",
                                    keyDescription: "", keychain: keychain)
        connection.start(plan)
        try #require(await run("echo TERMSTEAD_$((6*7))_OK", in: connection, until: "TERMSTEAD_42_OK"))
        return connection
    }

    /// ssh stays connected until its last channel closes, and the two that read
    /// the load never close by themselves.
    @Test func exitEndsAConnectionWhoseLoadIsWatched() async throws {
        try await startServer(linux: true)
        let connection = try await openTab()
        defer { connection.close() }
        connection.watchesLoad = true
        try await awaitCondition(timeout: 10) { connection.serverLoad != nil }

        connection.terminalView.send(txt: "exit\r")
        let ended = (try? await awaitCondition(timeout: 6) { !connection.state.isRunning }) != nil
        #expect(ended, "still connected after exit")
        #expect(connection.state == .exited(code: 0))
        #expect(serverConnections.isEmpty)
    }

    /// The server has stopped reading, as one does across a network that is
    /// gone, with files on their way to it: ssh waits to say goodbye until they
    /// are out, still connected. Several files, since one channel has no more
    /// on its way than the sockets between here and there can hold.
    @Test func aClosedTabEndsAnSSHThatIsStuck() async throws {
        try await startServer()
        let connection = try await openTab()
        let ssh = connection.terminalView.process.shellPid
        let client = try #require(connection.sftp)
        let uploads = (0..<8).map { _ in
            let upload = Process()
            upload.executableURL = URL(fileURLWithPath: SSHLaunch.executable)
            upload.arguments = client.shellArguments("exec cat >/dev/null")
            upload.standardInput = FileHandle(forReadingAtPath: "/dev/zero")
            upload.standardError = FileHandle.nullDevice
            return upload
        }
        defer { for upload in uploads where upload.isRunning { upload.terminate() } }
        for upload in uploads { try upload.run() }
        try await Task.sleep(for: .seconds(1))
        // The connection's own process is a child of the one sshd started.
        var server = serverConnections
        try #require(server.count == 1)
        server += server.flatMap(children)
        for pid in server { kill(pid, SIGSTOP) }
        defer { for pid in server { kill(pid, SIGCONT) } }
        try await Task.sleep(for: .seconds(1))

        connection.close()
        let ended = (try? await awaitCondition(timeout: 3) { isGone(ssh) }) != nil
        #expect(ended, "ssh outlived its tab")
        if !ended { kill(ssh, SIGKILL) }
    }

    /// A jump host is an ssh of its own that reads the user's config. Where
    /// that shares connections, as many do, it went to the background and kept
    /// the way to the jump host open for as long as it says there.
    @Test func aClosedTabLeavesNoJumpHostConnected() async throws {
        try await startServer()
        let user = NSUserName()
        let hop = JumpHost(host: "\(user)@127.0.0.1:\(port)", auth: .key, keyPath: path("clientkey"))
        let session = Session(id: "itest", user: user, host: "127.0.0.1", port: port, icon: .server,
                              auth: .key, keyPath: path("clientkey"), jumps: [hop])
        let shared = FileManager.default.temporaryDirectory.appendingPathComponent("hop\(port)").path
        let connection = try await openTab(session, config: """

            Host *
              ControlMaster auto
              ControlPath \(shared)
              ControlPersist 60

            """)
        #expect(serverConnections.count == 2, "one to the jump host, and through it one to the target")

        connection.close()
        let ended = (try? await awaitCondition(timeout: 3) { serverConnections.isEmpty }) != nil
        #expect(ended, "still connected to the jump host")
        if !ended { try run(SSHLaunch.executable, ["-F", "/dev/null", "-S", shared, "-O", "exit", "hop"]) }
    }

    /// What has no shell asks ssh first whether its connection may be shared, and
    /// that takes as long as the user's config does. Closed meanwhile, it must not
    /// connect after all.
    @Test func aTabClosedWhileItsConfigIsReadNeverConnects() async throws {
        try await startServer()
        var session = directSession()
        session.kind = .sftp
        let (tab, _, store, log) = try loggingIn(session, userConfig: """
            Match exec "sleep 1"
              Compression no
            """)
        _ = store
        try await Task.sleep(for: .milliseconds(200))
        #expect(tab.state == .running && tab.terminalView.process.shellPid == 0, "ssh was not to have started yet")

        tab.close()
        try await Task.sleep(for: .seconds(2))
        #expect(tab.terminalView.process.shellPid == 0)
        #expect(log.logins == 0 && logins == 0)
        #expect(serverConnections.isEmpty)
    }

    /// An ssh typed into a local terminal is the shell's and not the app's. It
    /// ends as the terminal hangs up.
    @Test func aClosedLocalTerminalEndsTheSSHTypedInIt() async throws {
        try await startServer()
        let plan = try testConfig(SSHLaunch.plan(for: directSession(), sessions: [:]), batch: true)
        try plan.config.write(toFile: path("typed"), atomically: true, encoding: .utf8)
        let tab = Connection(sessionID: nil, title: "Local", address: "", keyDescription: "", isLocalShell: true)
        tab.startLocalShell()
        try #require(await run("echo TERMSTEAD_$((6*7))_OK", in: tab, until: "TERMSTEAD_42_OK"))
        tab.terminalView.send(txt: "ssh -F '\(path("typed"))' \(plan.target.alias)\r")
        try await awaitCondition(timeout: 10) { serverConnections.count == 1 }
        // Only the server's shell knows where it was reached from.
        try #require(await run("echo FROM_${SSH_CONNECTION%% *}_OK", in: tab, until: "FROM_127.0.0.1_OK"))

        tab.close()
        let ended = (try? await awaitCondition(timeout: 3) { serverConnections.isEmpty }) != nil
        #expect(ended, "the ssh in it outlived the terminal")
    }

    /// `nohup` has the app ignore SIGHUP. Handed on to ssh, a tab's connection
    /// went on after the app had been killed.
    @Test func sshHearsItsTerminalHangUp() async throws {
        let before = signal(SIGHUP, SIG_IGN)
        defer { signal(SIGHUP, before) }
        try await startServer()
        let connection = try await openTab()
        defer { connection.close() }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, connection.terminalView.process.shellPid]
        try #require(sysctl(&name, 4, &info, &size, nil, 0) == 0 && size > 0)
        #expect(info.kp_proc.p_sigignore & (1 << (SIGHUP - 1)) == 0)
    }

    /// Quitting ends what no tab shows as well — another workspace's tabs, the
    /// tunnels — and does not leave it to the terminals hanging up.
    @Test func quittingLeavesNothingConnected() async throws {
        try await startServer()
        let store = ConnectionStore()
        let parked = try await openTab(), shown = try await openTab(), tunnel = try await openTab()
        store.add(parked)
        store.saveWorkspace(name: "Web", appearance: AppState().windowLayout)
        _ = store.switchWorkspace(nil, appearance: AppState().windowLayout, sessions: .sample())
        store.add(shown)
        store.tunnels.append(tunnel)
        #expect(store.everyConnection.count == 3 && store.connections.count == 1)
        let all = store.everyConnection.map(\.terminalView.process.shellPid)

        let delegate = AppDelegate()
        delegate.connectionStore = store
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        // The app is gone from here on.
        #expect(all.allSatisfy(isGone))
        try? await awaitCondition(timeout: 2) { serverConnections.isEmpty }
        #expect(serverConnections.isEmpty)
        for connection in store.everyConnection { connection.close() }
    }

    // MARK: - A desktop that a command opens

    /// A tab for the desktop of `computer`, whose command runs on the test's own
    /// server, unless told of another. The user's config does what it can to have
    /// the connection shared and other things run on it.
    private func openDesktop(_ computer: GuardedDesktop, _ command: GuardedDesktop.Command, on server: Session? = nil,
                             from mac: TravellingMac? = nil, asksForLogin: Bool = false,
                             closingTime: Duration = .seconds(10), checkingTime: Duration = .seconds(3)) throws
        -> (Connection, ConnectionStore) {
        var session = Session(id: "guarded", user: "", host: "127.0.0.1", port: computer.port, icon: .monitor, auth: .password)
        session.kind = .vnc
        session.vnc.allowNoAuth = !asksForLogin
        session.vnc.opening = VNCOpening(sshSessionID: UUID(), command: computer.command(command), readyText: "Ready:")
        let plan = try testConfig(SSHLaunch.plan(for: server ?? directSession(), sessions: [:]), batch: true, userConfig: """
            Host 127.0.0.1
              ControlMaster auto
              ControlPath \(path("shared"))
              ControlPersist yes
              ForkAfterAuthentication yes
            """)
        let tab = Connection(sessionID: session.id, title: session.id, address: "", keyDescription: "",
                             keychain: keychain, kind: .vnc)
        if let mac { tab.lookAtRoute = mac.look }
        let store = ConnectionStore()
        store.add(tab)
        tab.start(VNCLaunch(session: session, password: ""),
                  opening: VNCOpeningLaunch(sessionName: "itest", plan: plan, command: computer.command(command),
                                            readyText: "Ready:", closingTime: closingTime, checkingTime: checkingTime,
                                            silenceTime: checkingTime, settlingTime: .milliseconds(500)))
        tab.terminalView.bellMode = .off
        return (tab, store)
    }

    /// As if the network had gone. What the command does about it is its own affair.
    private func cutConnections() {
        for process in serverConnections {
            for child in children(of: process) { kill(child, SIGKILL) }
            kill(process, SIGKILL)
        }
    }

    /// Puts the tabs there are out of sight, in a workspace of their own.
    private func park(_ store: ConnectionStore) throws -> UUID {
        let appearance = ConnectionStore.WorkspaceLayout(sidebarWidth: 300, sidebarHidden: false, sidebarSide: "left",
                                                         sidebarTab: "sessions", columns: 0.6, rows: 0.5)
        store.saveWorkspace(name: "Elsewhere", appearance: appearance)
        let id = try #require(store.workspaceID)
        _ = store.switchWorkspace(nil, appearance: appearance,
                                  sessions: SessionStore(tree: [], sessions: [:], selectedID: nil, pinnedIDs: []))
        return id
    }

    @Test func aCommandOpensTheDesktopAndItsTabClosesItAgain() async throws {
        // The greeting is not the command's word that it is ready.
        try await startServer(banner: "Ready: for anything.\n")
        let computer = try GuardedDesktop(in: directory)
        let (tab, store) = try openDesktop(computer, .password)
        defer { store.closeAll() }
        guard await expectScreen(tab, contains: "Password:") else { return }
        #expect(screen(tab).contains("Ready: for anything.") && screen(tab).contains("Running on “itest”"))
        #expect(tab.access?.phase == .opening && tab.vnc?.phase == .ended("") && !computer.isOpen)
        #expect(tab.mayAskForPassword)

        tab.terminalView.send(txt: "swordfish\r")
        try await awaitCondition(timeout: 20) { tab.vnc?.phase == .showing }
        #expect(tab.access?.phase == .open && computer.desktops == 1)
        #expect(!screen(tab).contains("swordfish") && !tab.mayAskForPassword)
        // The way in is the command's alone, whatever the user's config says.
        let folder = URL(fileURLWithPath: try #require(tab.sftp).controlPath).deletingLastPathComponent()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["ssh_config"])
        #expect(!FileManager.default.fileExists(atPath: path("shared")))
        #expect(try canBeBorrowed(tab) == (session: false, tunnel: false))
        #expect(logins == 1)

        let ssh = tab.terminalView.process.shellPid
        #expect(store.needsCloseConfirmation(tab.id, setting: true))
        store.close(tab.id)
        #expect(store.connections.count == 1 && tab.isClosingAccess && tab.vnc?.phase == .ended(""))
        #expect(!store.needsCloseConfirmation(tab.id, setting: true), "it was asked about already")
        try await awaitCondition(timeout: 10) { store.connections.isEmpty }
        #expect(computer.endings == ["return"] && !computer.isOpen)
        #expect(screen(tab).contains("Shut.") && screen(tab).contains("Port \(computer.port) on 127.0.0.1 is closed."))
        #expect(isGone(ssh) && serverConnections.isEmpty)
    }

    /// On a slow line nothing moves after a password, and people type it again. The
    /// command does not hide it any longer by then, and takes its Return for the
    /// word to close the way.
    @Test func whatIsTypedAheadGoesNowhere() async throws {
        try await startServer()
        let computer = try GuardedDesktop(in: directory)
        let (tab, store) = try openDesktop(computer, .sluggish, asksForLogin: true)
        defer { store.closeAll() }
        // Nor before it asks for anything.
        tab.terminalView.send(txt: "swordfish\r")
        guard await expectScreen(tab, contains: "Password:") else { return }
        tab.terminalView.send(txt: "swordfish\r")
        tab.terminalView.sendPaste("swordfish\n")
        tab.terminalView.receiveBroadcast(Array("swordfish\r".utf8)[...])
        guard await expectScreen(tab, contains: "Waiting for “itest”…") else { return }
        #expect(screen(tab).contains("Password:"))
        // Somebody still types as the way opens. The login is not what that is for.
        try await awaitCondition(timeout: 10) {
            tab.terminalView.send(txt: "s")
            return tab.access?.phase == .open
        }
        for _ in 0..<6 {
            tab.terminalView.send(txt: "s")
            try await Task.sleep(for: .milliseconds(300))
            #expect(tab.vnc?.loginQuestion == nil)
        }
        tab.terminalView.send(txt: "\r")
        try await awaitCondition(timeout: 5) { tab.vnc?.loginQuestion != nil }
        #expect(tab.access?.phase == .open && computer.isOpen && computer.endings.isEmpty)
        #expect(!["swordfish", "sss", "Waiting"].contains { screen(tab).contains($0) }, "\(screen(tab))")
        // ⌃C still stops it.
        tab.terminalView.send(txt: "\u{3}")
        try await awaitCondition(timeout: 10) { !tab.state.isRunning }
        #expect(computer.endings == ["hangup"] && !computer.isOpen && tab.vnc?.loginQuestion == nil)
    }

    /// A network that is gone just as the way opens may be back a minute later.
    /// Until then the way stays open, or all would have to be done again.
    @Test func aDesktopThatDoesNotAnswerIsTriedAgain() async throws {
        try await startServer()
        let computer = try GuardedDesktop(in: directory)
        computer.keepSilent()
        let (tab, store) = try openDesktop(computer, .plain)
        defer { store.closeAll() }
        guard await expectScreen(tab, contains: "Trying again for up to 120 s…", timeout: 25) else { return }
        #expect(tab.access?.phase == .open && computer.isOpen && computer.endings.isEmpty)
        computer.speak()
        try await awaitCondition(timeout: 10) { tab.vnc?.phase == .showing }
        #expect(logins == 1 && computer.desktops == 1)
    }

    /// With Tailscale off, its addresses are anybody's who is on the same network, and
    /// whoever answers gets the password. It may be back in a moment.
    @Test func aDesktopIsNotLookedForOnAnotherNetwork() async throws {
        try await startServer()
        let computer = try GuardedDesktop(in: directory)
        let mac = TravellingMac([.tailscale])
        let (tab, store) = try openDesktop(computer, .password, from: mac)
        defer { store.closeAll() }
        guard await expectScreen(tab, contains: "Password:") else { return }
        mac.move(to: .astray)
        let looks = mac.looks
        tab.terminalView.send(txt: "swordfish\r")
        guard await expectScreen(tab, contains: "is a Tailscale address") else { return }
        try await awaitCondition(timeout: 10) { mac.looks >= looks + 2 }
        #expect(tab.access?.phase == .open && computer.isOpen && computer.callers == 0)
        mac.move(to: .tailscale)
        try await awaitCondition(timeout: 10) { tab.vnc?.phase == .showing }
        #expect(logins == 1 && computer.callers == 1 && computer.desktops == 1)
    }

    /// Its password is still known then, and is sent with nobody asked.
    @Test func aLostDesktopIsNotLookedForOnAnotherNetwork() async throws {
        try await startServer()
        let computer = try GuardedDesktop(in: directory)
        let mac = TravellingMac([.home])
        let (tab, store) = try openDesktop(computer, .plain, from: mac)
        defer { store.closeAll() }
        tab.vnc?.reconnectDelays = [1, 1, 1, 1, 1, 1, 1, 1]
        try await awaitCondition(timeout: 20) { tab.vnc?.phase == .showing }
        mac.move(to: .elsewhere)
        let looks = mac.looks
        computer.hangUp()
        try await awaitCondition(timeout: 10) { mac.looks >= looks + 2 }
        #expect(tab.vnc?.phase == .connecting && computer.isOpen && computer.callers == 1)
        mac.move(to: .home)
        try await awaitCondition(timeout: 10) { tab.vnc?.phase == .showing }
        #expect(logins == 1 && computer.callers == 2 && computer.desktops == 2)
    }

    /// Return is a request. Hanging up is what no command can overlook.
    @Test func aCommandThatDoesNotEndIsHungUpOn() async throws {
        try await startServer()
        let computer = try GuardedDesktop(in: directory)
        let (tab, store) = try openDesktop(computer, .stuck, closingTime: .seconds(1))
        defer { store.closeAll() }
        try await awaitCondition(timeout: 20) { tab.vnc?.phase == .showing }
        let ssh = tab.terminalView.process.shellPid
        store.close(tab.id)
        // Not while somebody types: it may have asked for a password again.
        guard await expectScreen(tab, contains: "Sure?") else { return }
        for _ in 0..<5 {
            #expect(tab.mayAskForPassword)
            tab.terminalView.send(txt: "x")
            try await Task.sleep(for: .milliseconds(400))
        }
        #expect(tab.access?.phase == .closing && !isGone(ssh))
        try await awaitCondition(timeout: 10) { store.connections.isEmpty }
        #expect(computer.endings == ["hangup"] && !computer.isOpen)
        #expect(screen(tab).contains("Hanging up."))
        #expect(isGone(ssh) && serverConnections.isEmpty)
    }

    /// The command says nothing about it, so the app has to.
    @Test func aDesktopLeftOpenIsNotLeftUnmentioned() async throws {
        try await startServer()
        let computer = try GuardedDesktop(in: directory)
        let (tab, store) = try openDesktop(computer, .careless, checkingTime: .seconds(1))
        defer { store.closeAll() }
        var problems: [String] = []
        store.onLeftOpen = { problems.append("\($0.title): \($1)") }
        try await awaitCondition(timeout: 20) { tab.vnc?.phase == .showing }
        let other = Connection(sessionID: "other", title: "other", address: "", keyDescription: "")
        store.add(other)
        store.close(tab.id)
        try await awaitCondition(timeout: 10) { !tab.state.isRunning }
        let problem = "Port \(computer.port) on 127.0.0.1 is still open. Turn screen sharing off there."
        #expect(tab.state == .failed(problem) && problems == ["guarded: \(problem)"])
        #expect(tab.statusLabel == "Access may still be open" && screen(tab).contains("Connection closed (exit code 0)."))
        #expect(computer.isOpen && store.connections.count == 2 && store.activeID == other.id)
        // First there is something to look after.
        tab.terminalView.send(txt: "\r")
        try await Task.sleep(for: .seconds(2))
        tab.terminalView.send(txt: "\r")
        #expect(!tab.state.isRunning && logins == 1 && !screen(tab).contains("Press Return"))
        store.close(tab.id)
        #expect(store.connections.count == 1, "it was said, and the tab can go")
    }

    /// There, the tab that would have said so is gone.
    @Test func aDesktopLeftOpenInADeletedWorkspaceIsMentionedToo() async throws {
        try await startServer()
        let computer = try GuardedDesktop(in: directory)
        let (tab, store) = try openDesktop(computer, .careless, checkingTime: .seconds(1))
        defer { store.closeAll() }
        var problems: [String] = []
        store.onLeftOpen = { problems.append("\($0.title): \($1)") }
        try await awaitCondition(timeout: 20) { tab.vnc?.phase == .showing }
        let ssh = tab.terminalView.process.shellPid
        store.deleteWorkspace(try park(store))
        #expect(store.allTabs.isEmpty)
        try await awaitCondition(timeout: 3) { isGone(ssh) && serverConnections.isEmpty }
        try await awaitCondition(timeout: 10) { !problems.isEmpty }
        #expect(problems == ["guarded: Port \(computer.port) on 127.0.0.1 is still open. Turn screen sharing off there."])
        #expect(computer.isOpen)
    }

    /// After a change to its session a tab is connected anew, but not over this.
    @Test func aDesktopLeftOpenIsNotOpenedOnceMore() async throws {
        try await startServer()
        let computer = try GuardedDesktop(in: directory)
        let (tab, store) = try openDesktop(computer, .careless, checkingTime: .seconds(1))
        defer { store.closeAll() }
        try await awaitCondition(timeout: 20) { tab.vnc?.phase == .showing }
        var session = Session(id: "guarded", user: "", host: "127.0.0.1", port: computer.port, icon: .monitor, auth: .password)
        session.kind = .vnc
        session.vnc.opening = VNCOpening(sshSessionID: UUID(), command: "open", readyText: "Ready:")
        let sessions = SessionStore(tree: [], sessions: [:], selectedID: nil, pinnedIDs: [])
        sessions.createSession(session, parentID: nil)
        store.reconnect(sessionID: session.id, in: sessions)
        #expect(tab.isClosingAccess)
        try await awaitCondition(timeout: 10) { !tab.state.isRunning }
        #expect(store.connections.count == 1 && store.connections.first === tab && tab.isLeftOpen)
        // By now it is known.
        store.reconnect(sessionID: session.id, in: sessions)
        #expect(store.connections.count == 1 && store.connections.first !== tab)
    }

    @Test(arguments: [false, true])
    func aPortThatClosesAMomentLaterIsWaitedFor(elsewhere: Bool) async throws {
        try await startServer()
        let computer = try GuardedDesktop(in: directory)
        let (tab, store) = try openDesktop(computer, .slow)
        defer { store.closeAll() }
        try await awaitCondition(timeout: 20) { tab.vnc?.phase == .showing }
        store.close(tab.id)
        if elsewhere { _ = try park(store) }
        #expect(store.allTabs.count == 1 && tab.isClosingAccess)
        try await awaitCondition(timeout: 10) { store.allTabs.isEmpty }
        #expect(!computer.isOpen)
        #expect(screen(tab).contains("is closed."))
    }

    @Test func aCommandThatFailsOpensNothingAndIsNotRunAgain() async throws {
        try await startServer()
        let computer = try GuardedDesktop(in: directory)
        let (tab, store) = try openDesktop(computer, .fails)
        defer { store.closeAll() }
        try await awaitCondition(timeout: 20) { !tab.state.isRunning }
        #expect(tab.state == .exited(code: 1) && screen(tab).contains("Not allowed."))
        #expect(computer.desktops == 0 && tab.vnc?.phase == .ended(""))
        try await Task.sleep(for: .seconds(3))
        #expect(logins == 1, "only a person runs it again")
        tab.terminalView.send(txt: "\r")
        try await awaitCondition(timeout: 10) { logins == 2 }
    }

    /// With the connection goes the command, which closes the way. Coming back by
    /// itself, as other desktops do, the tab would open it with nobody there.
    @Test(arguments: [GuardedDesktop.Command.plain, .password])
    func aLostConnectionIsNotMadeAgain(_ command: GuardedDesktop.Command) async throws {
        try await startServer()
        let computer = try GuardedDesktop(in: directory)
        let (tab, store) = try openDesktop(computer, command)
        defer { store.closeAll() }
        // On the desktop, or at the password.
        try await awaitCondition(timeout: 20) {
            command == .plain ? tab.vnc?.phase == .showing : screen(tab).contains("Password:")
        }
        cutConnections()
        try await awaitCondition(timeout: 10) { !tab.state.isRunning }
        #expect(tab.state == .exited(code: 255) && tab.vnc?.phase == .ended(""))
        #expect(screen(tab).contains("Connection closed (exit code 255). Port \(computer.port) on 127.0.0.1 is closed."),
                "\(screen(tab))")
        // Somebody at the desktop goes on typing for a moment.
        tab.terminalView.send(txt: "\r")
        try await Task.sleep(for: .milliseconds(500))
        tab.terminalView.send(txt: "\r")
        #expect(!screen(tab).contains("Press Return"))
        try await Task.sleep(for: .seconds(3))
        #expect(logins == 1 && !computer.isOpen && computer.endings == (command == .plain ? ["hangup"] : []))
        #expect(screen(tab).contains("Press Return to run this on “itest”: "))
        tab.terminalView.send(txt: "\r")
        try await awaitCondition(timeout: 10) { logins == 2 }
    }

    /// The desktop is what the way was opened for.
    @Test func theWayIsClosedWhenTheDesktopEnds() async throws {
        try await startServer()
        let computer = try GuardedDesktop(in: directory)
        let (tab, store) = try openDesktop(computer, .plain, asksForLogin: true)
        defer { store.closeAll() }
        try await awaitCondition(timeout: 20) { tab.vnc?.loginQuestion != nil }
        #expect(tab.vnc?.loginQuestion?.savesByDefault == false)
        tab.vnc?.cancelLogin()
        try await awaitCondition(timeout: 10) { !tab.state.isRunning }
        #expect(tab.state == .exited(code: 0) && computer.endings == ["return"] && !computer.isOpen)
        #expect(screen(tab).contains("Connection cancelled. Port \(computer.port) on 127.0.0.1 is closed."))
        #expect(store.connections.count == 1 && serverConnections.isEmpty)
    }

    /// At the password there is nobody to wait for. The way may still open for a
    /// moment, so the tab looks after ssh is gone.
    @Test func aTabClosedBeforeTheDesktopOpensHangsUp() async throws {
        try await startServer()
        let computer = try GuardedDesktop(in: directory)
        let (tab, store) = try openDesktop(computer, .password)
        defer { store.closeAll() }
        guard await expectScreen(tab, contains: "Password:") else { return }
        let ssh = tab.terminalView.process.shellPid
        store.close(tab.id)
        #expect(tab.isClosingAccess && !tab.mayAskForPassword)
        try await awaitCondition(timeout: 3) { isGone(ssh) && serverConnections.isEmpty }
        try await awaitCondition(timeout: 3) { store.connections.isEmpty }
        #expect(computer.desktops == 0 && !computer.isOpen)
    }

    /// Where nothing was heard of a command, less is asked of a port that says nothing.
    @Test func aCommandThatSaysNothingIsSeenToRun() async throws {
        try await startServer()
        let (tab, store) = try openDesktop(GuardedDesktop(in: directory), .silent)
        defer { store.closeAll() }
        try await awaitCondition(timeout: 20) { tab.didLogIn }
        #expect(tab.access?.phase == .opening)
    }

    /// A server may give no terminal, and then ssh gives up. By that time it has asked
    /// for the command, which runs with nobody there and no login to be seen.
    @Test func aCommandThatNobodySawIsLookedAfterToo() async throws {
        try await startServer(terminals: false)
        let computer = try GuardedDesktop(in: directory)
        let (tab, store) = try openDesktop(computer, .careless, checkingTime: .seconds(1))
        defer { store.closeAll() }
        try await awaitCondition(timeout: 20) { !tab.state.isRunning }
        #expect(computer.isOpen && computer.desktops == 0)
        #expect(tab.state == .failed("Port \(computer.port) on 127.0.0.1 is still open. Turn screen sharing off there."),
                "\(screen(tab))")
    }

    /// Nor does the second try to close a tab wait, or the app's end.
    @Test(arguments: [false, true])
    func aSecondCloseOrQuittingHangsUpAtOnce(quitting: Bool) async throws {
        try await startServer()
        let computer = try GuardedDesktop(in: directory)
        let (tab, store) = try openDesktop(computer, .stuck)
        defer { store.closeAll() }
        try await awaitCondition(timeout: 20) { tab.vnc?.phase == .showing }
        #expect(store.holdsDesktopOpen)
        let ssh = tab.terminalView.process.shellPid
        if quitting {
            store.endAll()
        } else {
            store.close(tab.id)
            #expect(tab.access?.phase == .closing)
            store.close(tab.id)
            #expect(tab.access?.phase == .checking)
        }
        try await awaitCondition(timeout: 3) { isGone(ssh) && serverConnections.isEmpty }
        try await awaitCondition(timeout: 3) { computer.endings == ["hangup"] && !computer.isOpen }
        if !quitting { try await awaitCondition(timeout: 5) { store.connections.isEmpty } }
    }
}

@MainActor
private final class TestFileDrop: NSObject, NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingSource: Any?
    let draggingDestinationWindow: NSWindow? = nil
    let draggingSourceOperationMask: NSDragOperation
    let draggingLocation: NSPoint = .zero
    let draggedImageLocation: NSPoint = .zero
    nonisolated var draggedImage: NSImage? { nil }
    let draggingSequenceNumber = 1
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    let springLoadingHighlight: NSSpringLoadingHighlight = .none

    init(pasteboard: NSPasteboard, source: FileDragView? = nil) {
        draggingPasteboard = pasteboard
        draggingSource = source
        draggingSourceOperationMask = source == nil ? .copy : [.copy, .move]
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}

    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?,
                                classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
