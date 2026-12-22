import Foundation
import Testing
@testable import Termstead

/// What ssh writes into the terminal about a channel the app asked for is left
/// out, and nothing else is.
struct ChannelRequestsTests {
    private static let line = "channel 3: open failed: connect failed: open failed\r\n"

    private func shown(_ output: String, _ requests: ChannelRequests) -> String {
        String(decoding: requests.withoutRefusals(ArraySlice(output.utf8)), as: UTF8.self)
    }

    /// As it came from a server with `MaxSessions 1`: over the prompt.
    @Test func theLineOfARefusedRequestIsLeftOut() throws {
        let requests = ChannelRequests()
        _ = try requests.ask()
        #expect(shown("~ % " + Self.line, requests) == "~ % ")
        #expect(shown("ls\r\n", requests) == "ls\r\n")
    }

    /// Which of the two comes first, the line or the news that the request was
    /// refused, is up to the main queue.
    @Test func theLineMayComeAfterTheAnswer() throws {
        let requests = ChannelRequests()
        let request = try requests.ask()
        requests.answer(request, .refused)
        #expect(shown(Self.line, requests).isEmpty)
    }

    @Test func eachRequestAccountsForOneLine() throws {
        let requests = ChannelRequests()
        _ = try requests.ask()
        _ = try requests.ask()
        let other = "channel 5: open failed: administratively prohibited: \r\r\n"
        #expect(shown("a" + Self.line + "b" + other + "c" + Self.line + "d", requests) == "abc" + Self.line + "d")
    }

    /// An ssh on the server says the same of its own tunnels.
    @Test func aLineNobodyHereAskedForStays() throws {
        let tunnel = "channel 2: open failed: connect failed: Connection refused\r\n"
        let requests = ChannelRequests()
        #expect(shown(tunnel, requests) == tunnel)
        requests.answer(try requests.ask(), .granted)
        #expect(shown(tunnel, requests) == tunnel)
        requests.answer(try requests.ask(), .none)
        #expect(shown(tunnel, requests) == tunnel)
    }

    @Test(arguments: ["channel ", "channel 3", "channel : open failed: no number\r\n", "channel 3: closed\r\n",
                      "channels\r\nchannel 3 is fine\r\n", ""])
    func whatOnlyLooksLikeItStays(_ output: String) throws {
        let requests = ChannelRequests()
        _ = try requests.ask()
        #expect(shown(output, requests) == output)
        #expect(shown(output + "\r\n" + Self.line, requests) == output + "\r\n")
    }

    /// Nothing the app has can ask over a connection that ssh keeps to itself.
    @Test func aConnectionThatIsNotSharedIsNotAsked() throws {
        let requests = ChannelRequests()
        requests.connectionIsShared(false)
        #expect(throws: SFTPError.notShared) { try requests.ask() }
        requests.forgetRefusals()
        #expect(throws: SFTPError.notShared) { try requests.ask() }
        #expect(shown(Self.line, requests) == Self.line)
    }

    @Test func aLineWithoutItsEndStays() throws {
        let requests = ChannelRequests()
        _ = try requests.ask()
        #expect(shown("channel 3: open failed: ", requests) == "channel 3: open failed: ")
    }

    /// A slice of a larger buffer, as the terminal's reads can be.
    @Test func aSliceKeepsItsOwnIndices() throws {
        let requests = ChannelRequests()
        _ = try requests.ask()
        let buffer = Array(("before" + Self.line + "after").utf8)
        let slice = requests.withoutRefusals(buffer[3...])
        #expect(String(decoding: slice, as: UTF8.self) == "oreafter")
    }

    @Test func aServerThatGrantsNoneIsNotAskedAgain() throws {
        let requests = ChannelRequests()
        let first = try requests.ask(), second = try requests.ask()
        #expect(requests.mayLetInLater)
        requests.answer(first, .refused)
        // The other may be let in, and have been in its way.
        #expect(requests.mayLetInLater)
        requests.answer(second, .refused)
        #expect(!requests.mayLetInLater)
        #expect(throws: SFTPError.noSession) { try requests.ask() }

        requests.forgetRefusals()
        let third = try requests.ask()
        requests.answer(third, .refused)
        #expect(throws: SFTPError.noSession) { try requests.ask() }
    }

    @Test func aServerThatHasLetOneInIsAskedAgain() throws {
        let requests = ChannelRequests()
        let first = try requests.ask(), second = try requests.ask()
        requests.answer(first, .granted)
        requests.answer(second, .refused)
        #expect(requests.mayLetInLater)
        _ = try requests.ask()
    }

    @Test func theAnswersOfSSHAreTold() {
        #expect(SFTPClient.error(from: """
            mux_client_request_session: session request failed: Session open refused by peer\r
            Connection closed by UNKNOWN port 65535\r
            Connection closed\r

            """) == .noSession)
        #expect(SFTPClient.error(from: "Connection closed\r\n") == .failed("Connection closed"))
    }
}
