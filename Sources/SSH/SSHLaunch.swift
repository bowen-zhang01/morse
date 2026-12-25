import Foundation

/// One machine on the way to a session: a jump host or the target itself,
/// with everything the generated ssh_config needs to say about it.
struct SSHEndpoint: Equatable, Sendable {
    enum Auth: Equatable, Sendable {
        /// Use this key and only this key.
        case key(String)
        /// Ask for a password first.
        case password
        /// Whatever ssh would do on its own: the agent, the default keys, and
        /// the user's `~/.ssh/config`.
        case automatic
    }

    /// The name used in `Host` and `ProxyJump`. Normally the host as typed, so
    /// the user's own config still matches it; see `SSHLaunch.plan`.
    var alias: String
    var host: String
    var user: String?
    var port: Int?
    var auth: Auth
    /// The Keychain account holding this endpoint's password, if it may have one.
    var passwordAccount: String?

    /// How ssh names this endpoint in a password prompt: `user@host`.
    var promptName: String? {
        guard let user else { return nil }
        return "\(user)@\(host)"
    }
}

/// What it takes to start one connection.
struct SSHLaunchPlan: Equatable, Sendable {
    var hops: [SSHEndpoint]
    var target: SSHEndpoint
    /// The contents of the ssh_config file the connection runs with.
    var config: String

    /// A closed tab can reconnect using this plan after the Keychain item has
    /// moved to a session's new name. The endpoint itself stays the same.
    mutating func renameSessionAccount(from oldID: String, to newID: String) {
        let old = SSHLaunch.sessionPasswordAccount(oldID)
        let new = SSHLaunch.sessionPasswordAccount(newID)
        for index in hops.indices where hops[index].passwordAccount == old {
            hops[index].passwordAccount = new
        }
        if target.passwordAccount == old { target.passwordAccount = new }
    }
    /// One of the session's tunnels as ssh is told it: `-L spec` and so on.
    struct Forward: Equatable, Sendable {
        var forward: PortForward
        var arguments: [String]

        var id: UUID { forward.id }
    }

    /// Opened once the terminal's ssh has logged in, one by one over its
    /// connection master (`ConnectionStore.openForwards`) — not on its
    /// command line, where a port already taken was only a warning in the
    /// terminal and every tunnel looked alike.
    var forwards: [Forward] = []

    /// Arguments for `/usr/bin/ssh`, given where `config` was written.
    ///
    /// With a `controlPath` the terminal's ssh becomes a connection master, and
    /// the Files panel's `sftp` runs over it: no second login, no second
    /// password, and the same jump chain. The path goes on the command line
    /// rather than into the config because ssh does not pass `-o` on to the ssh
    /// it starts for each `ProxyJump` hop.
    ///
    /// Whether it does become one is for the config to say, where the user's own
    /// `ControlMaster` comes before Termstead's: any program of theirs can join
    /// a master, and `ControlMaster no` is how they keep it from that. With
    /// `ControlMaster=auto` here their word was never asked for.
    ///
    /// `ClearAllForwardings` drops the tunnels a user's `~/.ssh/config`
    /// would open: Termstead could neither show nor stop them, and a second
    /// tab of the session failed on each one. Import puts them into the
    /// session instead (`SSHConfigImport.forwards`).
    ///
    /// `ServerAliveCountMax=2`: a connection gone quiet — a Mac woken from
    /// sleep on another network — ends after ninety seconds rather than ssh's
    /// default two minutes, and the tab can reconnect.
    ///
    /// `ForkAfterAuthentication=no`: a config that sends ssh to the background
    /// once it is logged in would leave it running there, out of the tab's reach.
    ///
    /// `tunnelOnly` is ssh's `-N`: the tunnels and no shell.
    func arguments(configPath: String, controlPath: String? = nil, tunnelOnly: Bool = false) -> [String] {
        var arguments = Self.options(configPath: configPath)
        if let controlPath {
            arguments += ["-o", "ControlPath=\(controlPath)", "-o", "ControlPersist=no"]
        }
        if tunnelOnly { arguments += ["-N", "-o", "RemoteCommand=none"] }
        return arguments + [target.alias]
    }

    /// The same, to run `command` in the terminal instead of a shell.
    ///
    /// It gets a connection to itself. Nobody else has anything to do on it, so
    /// unlike a shell's it is not shared whatever the user's config says, nor
    /// does it join one that is. After `--` ssh takes nothing for an option of
    /// its own, however the command begins.
    ///
    /// It bears with a silent server for three minutes. No reconnecting brings the
    /// command back, and once a network that was gone returns, TCP may let another
    /// minute pass before it tries again.
    func arguments(configPath: String, running command: String) -> [String] {
        Self.options(configPath: configPath, misses: 5)
            + ["-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "RemoteCommand=none",
               "-t", "--", target.alias, command]
    }

    /// ssh gives up at the next interval after `misses` questions without an answer.
    private static func options(configPath: String, misses: Int = 2) -> [String] {
        ["-F", configPath, "-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=\(misses)",
         "-o", "ClearAllForwardings=yes", "-o", "ForkAfterAuthentication=no"]
    }
}

enum SSHLaunchError: Error, Equatable, CustomStringConvertible {
    case invalid(field: String, value: String)
    case emptyHop(index: Int)
    case jumpLoop(String)
    case forward(index: Int, problem: String)
    /// A hop named after a saved RDP session: it has no ssh to jump through.
    case notSSH(String)
    case missingSavedSession(String)

    var description: String {
        switch self {
        case .invalid(let field, let value):
            "The \(field) “\(value)” cannot be used. It must not be empty or contain spaces, quotes or any of # * ? ! ,"
        case .emptyHop(let index):
            "Jump host \(index + 1) has no address."
        case .jumpLoop(let name):
            "The jump chain goes through “\(name)” itself."
        case .forward(let index, let problem):
            "Port forward \(index + 1) \(problem)."
        case .notSSH(let name):
            "“\(name)” is not an SSH session and cannot be a jump host."
        case .missingSavedSession(let name):
            "The saved jump host “\(name)” was deleted. Choose another jump host in the session settings."
        }
    }
}

/// Turns a saved session into an ssh invocation.
///
/// Everything goes through a generated ssh_config rather than command-line
/// flags: `-J` cannot give each hop its own key, and a config can. The user's
/// `~/.ssh/config` and the system one are included at the end, so their
/// settings still apply to anything this file does not set — and because ssh
/// takes the *first* value it finds, the settings made in Termstead win.
enum SSHLaunch {
    static let executable = "/usr/bin/ssh"

    /// Keychain accounts. A key's passphrase belongs to the key, not to a
    /// session: the same key usually opens many servers.
    static func sessionPasswordAccount(_ sessionID: String) -> String { "session:\(sessionID):password" }
    static func vncFilePasswordAccount(_ identity: UUID) -> String { "vnc:\(identity.uuidString):file-password" }
    static func hopPasswordAccount(_ hopID: UUID) -> String { "hop:\(hopID.uuidString):password" }
    static func passphraseAccount(forKey path: String) -> String {
        "key:\((path as NSString).expandingTildeInPath):passphrase"
    }

    /// - Parameter keyExists: whether a key file is there. A session that still
    ///   carries the default key path, pointing at a key the user does not have,
    ///   falls back to ssh's own choice instead of pinning a missing file.
    static func plan(
        for session: Session,
        sessions: [String: Session],
        keyExists: (String) -> Bool = { FileManager.default.fileExists(atPath: ($0 as NSString).expandingTildeInPath) },
        reuseTargetAuthForJumps: Bool = true
    ) throws -> SSHLaunchPlan {
        let targetAuth = try auth(session.auth, keyPath: session.keyPath, keyExists: keyExists)
        let targetPassword = sessionPasswordAccount(session.id)
        let hops = try hopEndpoints(of: session, sessions: sessions,
                                    sameAsSession: reuseTargetAuthForJumps
                                        ? (targetAuth, targetPassword) : (.automatic, nil),
                                    keyExists: keyExists)

        let target = try endpoint(user: session.user.isEmpty ? nil : session.user,
                                  host: session.host, port: session.port,
                                  auth: targetAuth, passwordAccount: targetPassword)
        var plan = assemble(hops: hops, target: target)
        plan.forwards = try session.forwards.enumerated().map { index, forward in
            SSHLaunchPlan.Forward(forward: forward, arguments: try forwardArguments(forward, index: index))
        }
        return plan
    }

    /// The jump chain as endpoints. A hop set to "Same as session" takes
    /// `sameAsSession`; one named after a saved session connects the way that
    /// session does.
    private static func hopEndpoints(
        of session: Session, sessions: [String: Session],
        sameAsSession: (auth: SSHEndpoint.Auth, account: String?),
        keyExists: (String) -> Bool
    ) throws -> [SSHEndpoint] {
        var hops: [SSHEndpoint] = []
        for (index, hop) in session.jumps.enumerated() {
            let typed = hop.host.trimmingCharacters(in: .whitespaces)
            guard !typed.isEmpty else { throw SSHLaunchError.emptyHop(index: index) }
            // Filled-in fields win over a saved session's values and over
            // anything pasted into the host field as `user@host:port`.
            let typedUser = hop.user.trimmingCharacters(in: .whitespaces)
            let explicitUser = typedUser.isEmpty ? nil : typedUser

            if let saved = try SessionReferences.savedSession(for: hop, in: sessions) {
                // A hop named after a saved session connects the way that
                // session does, unless the hop says otherwise.
                guard saved.id != session.id else { throw SSHLaunchError.jumpLoop(saved.id) }
                if let id = session.persistentID, id == saved.persistentID {
                    throw SSHLaunchError.jumpLoop(saved.id)
                }
                guard saved.kind == .ssh else { throw SSHLaunchError.notSSH(saved.id) }
                let hopAuth: SSHEndpoint.Auth
                let account: String
                switch hop.auth {
                case .session:
                    hopAuth = try auth(saved.auth, keyPath: saved.keyPath, keyExists: keyExists)
                    account = sessionPasswordAccount(saved.id)
                case .key:
                    hopAuth = try auth(.key, keyPath: hop.keyPath, keyExists: keyExists)
                    account = hopPasswordAccount(hop.id)
                case .password:
                    hopAuth = .password
                    account = hopPasswordAccount(hop.id)
                }
                hops.append(try endpoint(user: explicitUser ?? saved.user, host: saved.host,
                                         port: hop.port ?? saved.port,
                                         auth: hopAuth, passwordAccount: account))
                continue
            }

            let parsed = try parseAddress(typed)
            let hopAuth: SSHEndpoint.Auth
            let account: String?
            switch hop.auth {
            case .session:
                hopAuth = sameAsSession.auth
                account = sameAsSession.account
            case .key:
                hopAuth = try auth(.key, keyPath: hop.keyPath, keyExists: keyExists)
                account = hopPasswordAccount(hop.id)
            case .password:
                hopAuth = .password
                account = hopPasswordAccount(hop.id)
            }
            hops.append(try endpoint(user: explicitUser ?? parsed.user, host: parsed.host,
                                     port: hop.port ?? parsed.port,
                                     auth: hopAuth, passwordAccount: account))
        }
        return hops
    }

    /// The ssh that carries an RDP or Telnet session through its jump hosts:
    /// the last hop is its target, and the server is reached from there
    /// (`socketForwardArguments`). The session's own login means nothing to
    /// ssh, so a hop left at "Default" logs in however ssh would.
    static func plan(
        tunnelFor session: Session,
        sessions: [String: Session],
        keyExists: (String) -> Bool = { FileManager.default.fileExists(atPath: ($0 as NSString).expandingTildeInPath) }
    ) throws -> SSHLaunchPlan {
        var hops = try hopEndpoints(of: session, sessions: sessions,
                                    sameAsSession: (.automatic, nil), keyExists: keyExists)
        guard let target = hops.popLast() else { throw SSHLaunchError.emptyHop(index: 0) }
        return assemble(hops: hops, target: target)
    }

    /// `-L` for a desktop or a Telnet server, from the last hop: a Unix
    /// socket in the connection's private folder rather than a port others
    /// on this Mac could reach.
    static func socketForwardArguments(socket: String, host: String, port: Int) throws -> [String] {
        try validate(host, field: "host")
        let target = host.contains(":") ? "[\(host)]" : host
        return ["-L", "\(socket):\(target):\(port)"]
    }

    /// `-L [bind:]port:host:hostport`, `-R` the same way round from the
    /// server, `-D [bind:]port`. IPv6 addresses go in brackets, since the
    /// colon is the separator.
    static func forwardArguments(_ forward: PortForward, index: Int) throws -> [String] {
        func fail(_ problem: String) -> SSHLaunchError { .forward(index: index, problem: problem) }
        func bracketed(_ host: String) -> String { host.contains(":") ? "[\(host)]" : host }

        guard let listen = forward.listenPort, (1...65535).contains(listen) else {
            throw fail("needs a port to listen on")
        }
        var spec = String(listen)
        let bind = forward.bindAddress.trimmingCharacters(in: .whitespaces)
        if !bind.isEmpty {
            // `*` means every interface; anything else must read as a host.
            if bind != "*" {
                do { try validate(bind, field: "address") } catch { throw fail("has an unusable listen address “\(bind)”") }
            }
            spec = "\(bracketed(bind)):\(spec)"
        }

        switch forward.kind {
        case .dynamic:
            return ["-D", spec]
        case .local, .remote:
            let host = forward.destinationHost.trimmingCharacters(in: .whitespaces)
            do { try validate(host, field: "host") } catch {
                throw fail(host.isEmpty ? "needs a destination host" : "has an unusable destination “\(host)”")
            }
            guard let port = forward.destinationPort, (1...65535).contains(port) else {
                throw fail("needs a destination port")
            }
            return [forward.kind == .local ? "-L" : "-R", "\(spec):\(bracketed(host)):\(port)"]
        }
    }

    /// A one-off connection typed into quick connect: nothing but an address,
    /// authenticated however ssh would on its own.
    static func plan(forAddress address: String) throws -> SSHLaunchPlan {
        let parsed = try parseAddress(address.trimmingCharacters(in: .whitespaces))
        let target = try endpoint(user: parsed.user, host: parsed.host, port: parsed.port,
                                  auth: .automatic, passwordAccount: nil)
        return assemble(hops: [], target: target)
    }

    // MARK: - Parsing

    /// `[user@]host[:port]`, with IPv6 literals in brackets: `[::1]:2222`.
    static func parseAddress(_ address: String) throws -> (user: String?, host: String, port: Int?) {
        var rest = Substring(address)
        var user: String?
        if let at = rest.lastIndex(of: "@") {
            user = String(rest[..<at])
            rest = rest[rest.index(after: at)...]
        }

        var host: String
        var port: Int?
        if rest.hasPrefix("[") {
            guard let close = rest.firstIndex(of: "]") else { throw SSHLaunchError.invalid(field: "host", value: String(rest)) }
            host = String(rest[rest.index(after: rest.startIndex)..<close])
            let after = rest[rest.index(after: close)...]
            if after.hasPrefix(":") { port = try parsePort(after.dropFirst()) }
            else if !after.isEmpty { throw SSHLaunchError.invalid(field: "host", value: String(rest)) }
        } else if rest.filter({ $0 == ":" }).count == 1, let colon = rest.firstIndex(of: ":") {
            host = String(rest[..<colon])
            port = try parsePort(rest[rest.index(after: colon)...])
        } else {
            // No colon, or a bare IPv6 address with several.
            host = String(rest)
        }
        try validate(host, field: "host")
        if let user { try validate(user, field: "user") }
        return (user, host, port)
    }

    private static func parsePort(_ text: Substring) throws -> Int {
        guard let port = Int(text), (1...65535).contains(port) else {
            throw SSHLaunchError.invalid(field: "port", value: String(text))
        }
        return port
    }

    // MARK: - Asking ssh

    /// Whether ssh, started with `arguments`, lets others join its connection:
    /// not with `ControlMaster no` in the user's config. Blocks.
    static func sharesConnection(_ arguments: [String]) -> Bool {
        settings(for: arguments)?["controlmaster"] != ["false"]
    }

    /// The settings ssh would run with, by name in lower case (`ssh -G`). `nil` when
    /// it finds fault with them. Blocks: a config may run commands of its own.
    static func settings(for arguments: [String]) -> [String: [String]]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-G"] + arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }

        var values: [String: [String]] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2 else { continue }
            values[String(parts[0]), default: []].append(String(parts[1]))
        }
        return values
    }

    // MARK: - Building

    private static func auth(_ auth: SessionAuth, keyPath: String,
                             keyExists: (String) -> Bool) throws -> SSHEndpoint.Auth {
        switch auth {
        case .password:
            return .password
        case .key:
            let path = keyPath.trimmingCharacters(in: .whitespaces)
            if path.isEmpty || (path == Session.defaultKeyPath && !keyExists(path)) { return .automatic }
            guard !path.contains("\""), !path.contains(where: \.isNewline) else {
                throw SSHLaunchError.invalid(field: "key file", value: path)
            }
            return .key(path)
        }
    }

    private static func endpoint(user: String?, host: String, port: Int?,
                                 auth: SSHEndpoint.Auth, passwordAccount: String?) throws -> SSHEndpoint {
        try validate(host, field: "host")
        if let user { try validate(user, field: "user") }
        if let port, !(1...65535).contains(port) {
            throw SSHLaunchError.invalid(field: "port", value: String(port))
        }
        return SSHEndpoint(alias: host, host: host, user: user, port: port,
                           auth: auth, passwordAccount: passwordAccount)
    }

    /// Characters that would change the meaning of a line in ssh_config, turn a
    /// value into a pattern, or read as a command-line option.
    static func validate(_ value: String, field: String) throws {
        let forbidden = CharacterSet(charactersIn: "\"'#*?!,\\")
            .union(.whitespacesAndNewlines)
            .union(.controlCharacters)
        guard !value.isEmpty, !value.hasPrefix("-"),
              value.unicodeScalars.allSatisfy({ !forbidden.contains($0) }) else {
            throw SSHLaunchError.invalid(field: field, value: value)
        }
    }

    /// Picks each endpoint's `Host` name and writes the file.
    ///
    /// The host as typed is used wherever possible, because that is what the
    /// user's own `Host` blocks match: a hop typed as `bastion-01` must still
    /// pick up the `HostName` their config gives it. When a host comes up a
    /// second time in one chain — the same machine on another port, say — the
    /// later one gets a private alias and an explicit `HostName`: ssh applies
    /// the first matching block, so sharing a name would give both its settings
    /// and point the chain's `ProxyJump` back at itself.
    private static func assemble(hops: [SSHEndpoint], target: SSHEndpoint) -> SSHLaunchPlan {
        var all = hops + [target]
        var used: Set<String> = []
        for index in all.indices {
            if used.contains(all[index].alias) {
                all[index].alias = index == all.count - 1 ? "termstead-target" : "termstead-hop-\(index)"
            }
            used.insert(all[index].alias)
        }

        var lines = ["# Written by \(appName) for one connection and deleted when it closes."]
        for (index, endpoint) in all.enumerated() {
            lines.append("")
            lines.append("Host \(endpoint.alias)")
            if endpoint.alias != endpoint.host { lines.append("  HostName \(endpoint.host)") }
            if let user = endpoint.user { lines.append("  User \(user)") }
            if let port = endpoint.port { lines.append("  Port \(port)") }
            switch endpoint.auth {
            case .key(let path):
                lines.append("  IdentityFile \"\(path)\"")
                // Without this ssh offers every key in the agent first, and a
                // server that allows five attempts may never see this one.
                lines.append("  IdentitiesOnly yes")
            case .password:
                lines.append("  PreferredAuthentications password,keyboard-interactive")
            case .automatic:
                break
            }
            if index > 0 { lines.append("  ProxyJump \(all[index - 1].alias)") }
        }
        let alias = all[all.count - 1].alias
        lines.append("")
        // Never the jump hosts. With `ControlPersist` in the user's config, each
        // left an ssh in the background, still connected after its tab was closed.
        lines.append("Host * !\(alias)")
        lines.append("  ControlMaster no")
        lines.append("")
        lines.append("Host *")
        lines.append("  Include ~/.ssh/config")
        lines.append("  Include /etc/ssh/ssh_config")
        lines.append("")
        // ssh takes the first value it finds, so the rest is what holds unless the
        // user's config says otherwise.
        lines.append("Host \(alias)")
        lines.append("  ControlMaster auto")
        // Names that are asked for on the local network, where silence is all the
        // answer there is to one that nobody has. Apple's ssh, as of macOS 27, leaves
        // the lookup to its connection, which then waits without end and without a
        // word. Where there is a rule about CNAMEs, ssh asks the system beforehand:
        // that gives up after five seconds, and ssh says so. This rule is for no name
        // at all, so nothing else comes of it, and names that are for a proxy to look
        // up are left to the proxy.
        for names in ["Match host *.local", "Match !host *.*"] {
            lines.append("")
            lines.append(names)
            lines.append("  CanonicalizePermittedCNAMEs !*:!*")
        }
        lines.append("")

        return SSHLaunchPlan(hops: Array(all.dropLast()), target: all[all.count - 1],
                             config: lines.joined(separator: "\n"))
    }
}
