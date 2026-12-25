import Foundation
import Observation

/// What a tab needs to run a session's `VNCOpening`.
struct VNCOpeningLaunch: Equatable, Sendable {
    /// The SSH session the command runs on, to say so before it does.
    var sessionName: String
    var plan: SSHLaunchPlan
    var command: String
    var readyText: String
    /// How long the desktop is tried for once the way is open. Getting there took
    /// somebody's password, and a poor network can be gone for a minute and a half.
    var reachingTime: Duration = .seconds(120)
    /// How long the command may take to end once it was asked to.
    var closingTime: Duration = .seconds(30)
    /// How long the port may go on answering after that. Hung up on, a command has
    /// its closing still to do.
    var checkingTime: Duration = .seconds(15)
    /// How long to wait for a word from the port where silence says nothing: it
    /// may be the network that is gone.
    var silenceTime: Duration = .seconds(60)
    /// How long a command that was cut off while it was opening the way may need to
    /// get there after all.
    var settlingTime: Duration = .seconds(2)

    mutating func renameSession(from oldID: String, to newID: String) {
        plan.renameSessionAccount(from: oldID, to: newID)
        if sessionName == oldID { sessionName = newID }
    }
}

/// Why a command that opens a desktop is not run. The desktop is then left alone
/// too: a session that names a command is not to be reached without it.
enum VNCOpeningError: Error, Equatable, CustomStringConvertible {
    case unusable(String)
    case missingSession
    case jumpHosts

    var description: String {
        switch self {
        case .unusable(let problem):
            "The desktop cannot be opened. \(problem) See the session’s settings."
        case .missingSession:
            "The SSH session that opens this desktop is no longer there. Choose another in the session’s settings."
        case .jumpHosts:
            "A desktop that a command opens cannot be reached through jump hosts. Remove one or the other in the session’s settings."
        }
    }
}

/// The way to a VNC desktop that a command holds open: from the moment it runs
/// until the way is known to be closed again.
///
/// Closing it is the command's job; seeing that it was done is this one's. The
/// command is asked to end, and hung up on if it does not. How it ended says
/// little, though: it may have been cut off, or have failed at the last step. So
/// the desktop's port has the last word.
@MainActor
@Observable
final class VNCAccess {
    enum Phase: Equatable {
        /// The command runs, and has not said yet that the desktop can be reached.
        case opening
        case open
        /// It has been asked to end.
        case closing
        /// It has ended, and the port is being looked at.
        case checking
    }

    /// How the command's connection ended, which decides what the port's word is
    /// worth.
    enum Ending: Equatable {
        /// Nobody saw it log in, so most likely there was no command. There was if
        /// the server gives no terminal: ssh asks for both at once, and then gives up.
        case beforeLogin
        /// The command ran to its end, and the connection held until then.
        case finished
        /// This app hung up.
        case hungUp
        /// The connection was lost, or nobody knows.
        case lost

        /// 255 is what ssh says of a connection that it lost or never had, and
        /// signals come above 127.
        init(exitCode: Int32?, didLogIn: Bool, isHungUp: Bool) {
            if let exitCode, (0..<128).contains(exitCode) {
                self = .finished
            } else if !didLogIn {
                self = .beforeLogin
            } else {
                self = isHungUp ? .hungUp : .lost
            }
        }
    }

    enum Verdict: Equatable {
        /// With what shows it.
        case closed(String)
        /// The desktop may still be there for others to reach.
        case doubtful(String)
    }

    /// What came of knocking at the port.
    enum Answer: Equatable, Sendable {
        case accepted
        /// Its computer says that nobody listens there.
        case refused
        case silent(String)
    }

    private(set) var phase: Phase = .opening
    @ObservationIgnored let host: String
    @ObservationIgnored let port: Int
    @ObservationIgnored let opening: VNCOpeningLaunch
    @ObservationIgnored private var search: OutputSearch
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The command has written nothing that can be seen since it was run, or since
    /// Return was last sent to it.
    @ObservationIgnored private(set) var owesAnswer = true
    /// When something typed was last kept from the command.
    @ObservationIgnored private var lastRefusal: ContinuousClock.Instant?
    /// Where this Mac was when the command was run.
    @ObservationIgnored private let origins: Task<Set<[UInt8]>, Never>
    @ObservationIgnored private let knock: Knock
    @ObservationIgnored private let findOrigins: FindOrigins

    typealias Knock = @Sendable (_ host: String, _ port: Int) async -> Answer
    typealias FindOrigins = @Sendable (_ host: String, _ port: Int) async -> Set<[UInt8]>

    /// The last two are for tests: a port that says nothing, a Mac on the move.
    init(_ opening: VNCOpeningLaunch, host: String, port: Int,
         knock: @escaping Knock = VNCAccess.knock, findOrigins: @escaping FindOrigins = VNCAccess.findOrigins) {
        self.opening = opening
        self.host = host
        self.port = port
        self.knock = knock
        self.findOrigins = findOrigins
        origins = Task { await findOrigins(host, port) }
        search = OutputSearch(opening.readyText)
    }

    /// Asks now and then whether the command's login shows by now, until it does. A
    /// command may print nothing for a while, and a login that nobody saw counts as
    /// none.
    func watchForLogin(_ isSeen: @escaping @MainActor () -> Bool) {
        task = Task {
            while !Task.isCancelled, !isSeen() { try? await Task.sleep(for: .milliseconds(500)) }
        }
    }

    /// Whether what somebody types may go to the command: only what it has asked
    /// for. Where the line is slow and nothing moves, people type their password
    /// again. By then the command no longer hides it, so it would stand on the
    /// screen, and Return is what the command waits for to close the way again.
    func accepts(_ input: ArraySlice<UInt8>) -> Bool {
        // ⌃C is how to stop it, at any time.
        if input.elementsEqual([3]) { return true }
        guard phase != .open, !owesAnswer else {
            lastRefusal = .now
            return false
        }
        if input.contains(13) { returnWasSent() }
        return true
    }

    /// Nothing more goes to the command before it has said something to that.
    func returnWasSent() { owesAnswer = true }

    /// The next piece of the output. The end of a line alone is what comes back at
    /// once for a password, long before its answer.
    func hears(_ output: ArraySlice<UInt8>) {
        if owesAnswer, OutputSearch.showsText(output) { owesAnswer = false }
    }

    /// Returns when nobody has typed for a moment. What is still being typed is
    /// not meant for the question that comes next, the desktop's login.
    func untilNobodyTypes() async {
        while !Task.isCancelled, let lastRefusal {
            let rest = .seconds(1) - (ContinuousClock.now - lastRefusal)
            guard rest > .zero else { return }
            try? await Task.sleep(for: rest)
        }
    }

    /// Whether the command's output, which this is the next piece of, has just
    /// said that the desktop can be reached. True once.
    func opens(with output: ArraySlice<UInt8>) -> Bool {
        guard phase == .opening, search.finds(in: output) else { return false }
        phase = .open
        return true
    }

    /// The command has been asked to end. `giveUp` is called if it does not. Asked
    /// again, it gets the whole time once more.
    func awaitEnd(orElse giveUp: @escaping @MainActor () -> Void) {
        phase = .closing
        task?.cancel()
        task = Task { [weak self, opening] in
            try? await Task.sleep(for: opening.closingTime)
            guard !Task.isCancelled, self?.phase == .closing else { return }
            giveUp()
        }
    }

    /// Looks whether the way is closed, now that the command's connection is gone.
    func check(after ending: Ending, done: @escaping @MainActor (Verdict) -> Void) {
        let wasCut = ending == .hungUp || ending == .lost
        let wasOpening = phase == .opening
        // The port of a computer that is out of reach says nothing, and neither does
        // one closed by a firewall. After a command that ran to its end, or was cut
        // off here before it said that the way was open, that is a closed port.
        let silenceWillDo = !wasCut || (ending == .hungUp && wasOpening)
        phase = .checking
        task?.cancel()
        task = Task { [weak self, host, port, opening, knock, findOrigins, origins] in
            // A port that is not open yet looks closed too.
            if wasOpening, ending != .finished { try? await Task.sleep(for: opening.settlingTime) }
            // Stands still while this Mac sleeps, when no port has an answer.
            let clock = SuspendingClock()
            let start = clock.now
            var pause = Duration.milliseconds(250)
            var answer = await knock(host, port)
            while !Task.isCancelled, answer != .refused, !(silenceWillDo && answer.isSilent),
                  clock.now + pause < start + (answer.isSilent ? opening.silenceTime : opening.checkingTime) {
                try? await Task.sleep(for: pause)
                pause = min(pause * 2, .seconds(2))
                answer = await knock(host, port)
            }
            // On another network that address may be another computer's, which knows
            // nothing of the desktop and says so.
            var hasMoved = false
            if wasCut {
                let now = await findOrigins(host, port)
                hasMoved = await origins.value.isDisjoint(with: now)
            }
            guard !Task.isCancelled, self != nil else { return }
            let place = "Port \(port) on \(host)"
            let verdict: Verdict = switch answer {
            case .accepted:
                .doubtful("\(place) is still open. Turn screen sharing off there.")
            case .silent(let reason) where !silenceWillDo:
                .doubtful("\(place) may still be open. \(reason) Check there.")
            case _ where hasMoved:
                .doubtful("\(place) may still be open. This Mac’s network has changed. Check there.")
            case .refused:
                .closed("\(place) is closed.")
            case .silent:
                .closed("Access is closed: port \(port) on \(host) does not answer.")
            }
            done(verdict)
        }
    }

    /// The tab goes, and there is nobody left to tell.
    func cancel() { task?.cancel() }

    nonisolated static func knock(host: String, port: Int) async -> Answer {
        do {
            try await RDPSocket.connect(host: host, port: port, timeout: 3).close()
            return .accepted
        } catch let failure as RDPSocket.Failure where failure == .refused {
            return .refused
        } catch {
            return .silent(String(describing: error))
        }
    }

    /// This Mac's own addresses on the ways to `host`, which tell one network from
    /// another. No packet is sent to find out: connecting a datagram socket only
    /// looks up the way.
    nonisolated static func findOrigins(host: String, port: Int) async -> Set<[UInt8]> {
        await BlockingWork.wait {
            var hints = addrinfo()
            hints.ai_socktype = SOCK_DGRAM
            var found: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, String(port), &hints, &found) == 0, let found else { return [] }
            defer { freeaddrinfo(found) }
            var origins: Set<[UInt8]> = []
            for candidate in sequence(first: found, next: { $0.pointee.ai_next }) {
                let info = candidate.pointee
                let descriptor = socket(info.ai_family, SOCK_DGRAM, 0)
                guard descriptor >= 0 else { continue }
                defer { close(descriptor) }
                var own = sockaddr_storage()
                var size = socklen_t(MemoryLayout<sockaddr_storage>.size)
                let isKnown = withUnsafeMutablePointer(to: &own) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.connect(descriptor, info.ai_addr, info.ai_addrlen) == 0
                            && getsockname(descriptor, $0, &size) == 0
                    }
                }
                guard isKnown else { continue }
                // Of an IPv6 address the first half is the network's. The second
                // changes by itself from time to time.
                let origin = withUnsafeBytes(of: own) { Array(info.ai_family == AF_INET6 ? $0[8..<16] : $0[4..<8]) }
                // fe80:: and 169.254.0.0 are the same everywhere.
                if ![[0xfe, 0x80], [0xa9, 0xfe]].contains(origin.prefix(2)) { origins.insert(origin) }
            }
            return origins
        }
    }

    /// Connects to a port that was opened a moment ago: the command may have said
    /// so just before it was.
    nonisolated static func connect(host: String, port: Int) async throws -> FileHandle {
        for pause in [0.3, 0.5, 1, 2] {
            do {
                return try await RDPSocket.connect(host: host, port: port, responsiveKeepalive: true)
            } catch let failure as RDPSocket.Failure where failure == .refused {
                try await Task.sleep(for: .seconds(pause))
            }
        }
        return try await RDPSocket.connect(host: host, port: port, responsiveKeepalive: true)
    }
}

extension VNCAccess.Answer {
    var isSilent: Bool { if case .silent = self { true } else { false } }
}

extension RDPSocket.Failure {
    static let refused = Self.connect(String(cString: strerror(ECONNREFUSED)))
}

/// Looks for a text in output that comes in pieces, which may end anywhere.
struct OutputSearch {
    private let text: [UInt8]
    /// The end of what came before, as long as it may hold the beginning.
    private var rest: [UInt8] = []

    init(_ text: String) { self.text = Array(text.utf8) }

    /// Whether there is anything in it to be seen, and not just the end of a line
    /// or a color.
    static func showsText(_ output: ArraySlice<UInt8>) -> Bool {
        var rest = output
        while let byte = rest.popFirst() {
            guard byte == 0x1b else {
                if byte > 0x20, byte != 0x7f { return true }
                continue
            }
            switch rest.popFirst() {
            case 0x5b: // [, a color or the cursor's place, up to a letter
                while let next = rest.popFirst(), !(0x40...0x7e).contains(next) {}
            case 0x5d: // ], a title, up to BEL or to ESC and one more
                while let next = rest.popFirst(), next != 7 {
                    if next == 0x1b { rest = rest.dropFirst(); break }
                }
            case let next? where (0x20...0x2f).contains(next): // a character set, by its name
                rest = rest.dropFirst()
            default:
                break
            }
        }
        return false
    }

    mutating func finds(in output: ArraySlice<UInt8>) -> Bool {
        guard !text.isEmpty else { return false }
        let seen = rest + output
        if Data(seen).range(of: Data(text)) != nil { return true }
        rest = seen.suffix(text.count - 1)
        return false
    }
}
