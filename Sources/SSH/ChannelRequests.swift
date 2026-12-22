import Foundation

/// What Termstead asks of a tab's ssh beside the terminal: a channel for each
/// look at the files, two for the load, and so on.
///
/// A server may allow none of them. With `MaxSessions 1` the terminal's session
/// is the only one a connection gets, and for each of the others ssh writes
/// "channel 3: open failed: connect failed: open failed" to its terminal, across
/// the prompt and whatever is being typed, though nobody there had asked for
/// anything. The terminal leaves that line out, and the inspector says what is
/// missing and why.
///
/// It leaves out one line for each request, and only while the server owes an
/// answer: an ssh that runs on the server says the same of a tunnel it cannot
/// open, and that is for the user to read.
final class ChannelRequests: Equatable, @unchecked Sendable {
    enum Answer {
        case granted, refused
        /// Never asked: ssh was not logged in yet.
        case none
    }

    /// What the ssh that asked says when the server refuses.
    static let refusal = "Session open refused by peer"
    /// A server answers at once. What runs for longer was let in.
    private static let patience: Duration = .seconds(10)

    private struct Request {
        /// Until when a line about a refusal is put down to it.
        let deadline: ContinuousClock.Instant
        var isRefused = false
    }

    private let lock = NSLock()
    private var waiting: [UUID: Request] = [:]
    private var refused = false
    private var granted = false
    private var isShared = true

    static func == (lhs: ChannelRequests, rhs: ChannelRequests) -> Bool { lhs === rhs }

    /// Whether the server has let none in, nor may be about to. How many sessions
    /// it allows is settled when the connection begins.
    private var letsNoneIn: Bool {
        refused && !granted && !waiting.values.contains { !$0.isRefused && $0.deadline > .now }
    }

    /// One that was refused may be let in once those in its way are gone.
    var mayLetInLater: Bool { lock.withLock { !letsNoneIn } }

    /// To be called before each request, and `answer` with what came of it.
    ///
    /// Throws where there is no point: each try is an error in the server's log.
    func ask() throws -> UUID {
        try lock.withLock {
            guard isShared else { throw SFTPError.notShared }
            if letsNoneIn { throw SFTPError.noSession }
            let request = UUID()
            waiting[request] = Request(deadline: .now + Self.patience)
            return request
        }
    }

    func answer(_ request: UUID, _ answer: Answer) {
        lock.withLock {
            switch answer {
            case .granted: granted = true
            // The line in the terminal may still be on its way.
            case .refused:
                refused = true
                waiting[request]?.isRefused = true
                return
            case .none: break
            }
            waiting[request] = nil
        }
    }

    /// Whether ssh shares the connection at all, known once it is logged in.
    func connectionIsShared(_ isShared: Bool) { lock.withLock { self.isShared = isShared } }

    /// Somebody pressed "Try Again", so the server is asked again.
    func forgetRefusals() { lock.withLock { refused = false } }

    /// The terminal's output without what ssh wrote about refused requests.
    ///
    /// ssh writes the line in one go, and so it is read, unless other output has
    /// filled the terminal's buffer. Half a line stays: it is lost in that flood,
    /// and holding back what may be one would hold back somebody's typing.
    func withoutRefusals(_ output: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        lock.withLock {
            guard !waiting.isEmpty else { return output }
            waiting = waiting.filter { $0.value.deadline > .now }
            var output = output
            while let oldest = waiting.min(by: { $0.value.deadline < $1.value.deadline }),
                  let line = Self.refusal(in: output) {
                output.removeSubrange(line)
                waiting[oldest.key] = nil
            }
            return output
        }
    }

    private static func refusal(in output: ArraySlice<UInt8>) -> Range<Int>? {
        var rest = output
        while let start = rest.firstRange(of: Array("channel ".utf8)) {
            rest = output[start.upperBound...]
            let reason = rest.drop { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
            if reason.startIndex > rest.startIndex, reason.starts(with: Array(": open failed: ".utf8)),
               let end = reason.firstIndex(of: UInt8(ascii: "\n")) {
                return start.lowerBound..<(end + 1)
            }
        }
        return nil
    }
}
