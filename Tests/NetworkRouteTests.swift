import Foundation
import Testing
@testable import Termstead

/// Whether a connection leads to the computer that it led to before. That decides
/// who gets a desktop's password.
@Suite struct NetworkRouteTests {
    private static let vpn = NetworkRoute(target: [10, 1, 0, 7], own: [10, 8, 0, 2], interface: 9, isTunnel: true)
    private static let ipv6 = NetworkRoute(target: address("2001:db8:0:1::7"), own: address("2001:db8:0:1::2"),
                                           interface: 4, isTunnel: false)
    private static let tailscale6 = NetworkRoute(target: address("fd7a:115c:a1e0::7"), own: address("fd7a:115c:a1e0::2"),
                                                 interface: 9, isTunnel: true)

    private static func address(_ text: String) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 16)
        precondition(inet_pton(AF_INET6, text, &bytes) == 1)
        return bytes
    }

    @Test func aWayIsKnownByWhereItStarts() {
        func now(_ route: NetworkRoute, own: [UInt8], isTunnel: Bool? = nil) -> NetworkRoute {
            var route = route
            route.own = own
            route.isTunnel = isTunnel ?? route.isTunnel
            return route
        }
        let cases: [(then: NetworkRoute?, now: NetworkRoute, leadsThere: Bool)] = [
            (.home, .home, true),
            (.home, .elsewhere, false),
            (nil, .home, false),
            (Self.vpn, Self.vpn, true),
            // Without the VPN, even if the network gives this Mac its address there.
            (Self.vpn, now(Self.vpn, own: [198, 51, 100, 9], isTunnel: false), false),
            (Self.vpn, now(Self.vpn, own: Self.vpn.own, isTunnel: false), false),

            (.tailscale, .tailscale, true),
            (.tailscale, .astray, false),
            (.tailscale, now(.tailscale, own: NetworkRoute.tailscale.own, isTunnel: false), false),
            // Another VPN that takes everything, and another tailnet.
            (.tailscale, now(.tailscale, own: [10, 8, 0, 2]), false),
            (.tailscale, now(.tailscale, own: [100, 64, 0, 3]), false),
            // It was off to begin with. The same again is no better, and it does not
            // take the other for being there when it is on.
            (.astray, .astray, false),
            (.astray, .tailscale, true),
            (nil, .tailscale, true),

            // Only the first half is the network's.
            (Self.ipv6, now(Self.ipv6, own: Self.address("2001:db8:0:1:1234::5")), true),
            (Self.ipv6, now(Self.ipv6, own: Self.address("2001:db8:0:2::2")), false),
            // There on every network.
            (now(Self.ipv6, own: Self.address("fe80::2")), now(Self.ipv6, own: Self.address("fe80::2")), false),
            (Self.tailscale6, Self.tailscale6, true),
            (Self.tailscale6, now(Self.tailscale6, own: Self.address("fd7a:115c:a1e0::3")), false),
            (Self.tailscale6, now(Self.tailscale6, own: Self.ipv6.own, isTunnel: false), false)
        ]
        for (then, now, leadsThere) in cases {
            let origins = Set([then?.origin].compactMap { $0 })
            #expect(now.leadsWhereItDid(from: origins) == leadsThere, "\(String(describing: then)) → \(now)")
        }
    }

    @Test func tailscaleHasItsOwnAddresses() {
        for own in [[100, 64, 0, 0], [100, 127, 255, 255], Self.tailscale6.own] as [[UInt8]] {
            #expect(NetworkRoute.isTailscale(own), "\(own)")
        }
        for other in [[100, 63, 255, 255], [100, 128, 0, 0], [101, 64, 0, 1], [64, 100, 0, 1],
                      Self.ipv6.own, Self.address("fd7a:115c:a1e1::2")] as [[UInt8]] {
            #expect(!NetworkRoute.isTailscale(other), "\(other)")
        }
    }

    private func way(to host: String) throws -> NetworkRoute {
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST
        hints.ai_socktype = SOCK_DGRAM
        var found: UnsafeMutablePointer<addrinfo>?
        try #require(getaddrinfo(host, "5900", &hints, &found) == 0)
        defer { freeaddrinfo(found) }
        let info = try #require(found).pointee
        return try NetworkRoute.find(to: info.ai_addr, length: info.ai_addrlen, by: NetworkRoute.init(of:))
    }

    @Test func theSystemKnowsTheWay() throws {
        let loopback = NetworkRoute(target: [127, 0, 0, 1], own: [127, 0, 0, 1], interface: if_nametoindex("lo0"), isTunnel: false)
        #expect(try way(to: "127.0.0.1") == loopback)
        #expect(try way(to: "::ffff:127.0.0.1") == loopback, "an IPv4 address too")
        let one = Self.address("::1")
        #expect(try way(to: "::1") == NetworkRoute(target: one, own: one, interface: loopback.interface, isTunnel: false))
        #expect((try? way(to: "fe80::1%lo0"))?.origin == nil)
    }

    /// Whatever becomes of the system's routes, it does not go another way.
    @Test(arguments: ["127.0.0.1", "::1"])
    func aConnectionIsTiedToItsInterface(host: String) async throws {
        let isIPv6 = host.contains(":")
        let listener = socket(isIPv6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        defer { close(listener) }
        // Any free port.
        try #require(Darwin.listen(listener, 1) == 0)
        var name = sockaddr_in6()
        var size = socklen_t(MemoryLayout<sockaddr_in6>.size)
        withUnsafeMutablePointer(to: &name) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = getsockname(listener, $0, &size) }
        }
        // In the same place for both kinds.
        let port = Int(in_port_t(bigEndian: name.sin6_port))
        let loopback = if_nametoindex("lo0")
        let connection = try await RDPSocket.connect(host: host, port: port) { _, _ in loopback }
        var bound: UInt32 = 0
        size = socklen_t(MemoryLayout<UInt32>.size)
        #expect(getsockopt(connection.fileDescriptor, isIPv6 ? IPPROTO_IPV6 : IPPROTO_IP,
                           isIPv6 ? IPV6_BOUND_IF : IP_BOUND_IF, &bound, &size) == 0)
        #expect(bound == loopback)
        #expect(try NetworkRoute(of: connection.fileDescriptor).interface == loopback)
    }

    /// A name can have several addresses. What one that was tried has to say counts
    /// for more than why another was not.
    @Test func anAnswerCountsForMoreThanAnObjection() async throws {
        let (probe, port) = try GuardedDesktop.listen(on: 0)
        close(probe)
        let objection = RDPSocket.Failure.connect("not that one")
        // localhost is 127.0.0.1 and ::1, in whatever order.
        for objects in [[false, true], [true, false], [true, true]] {
            let row = Row(objects)
            await #expect(throws: objects.contains(false) ? RDPSocket.Failure.refused : objection) {
                _ = try await RDPSocket.connect(host: "localhost", port: port) { _, _ in
                    if row.next() { throw objection }
                    return if_nametoindex("lo0")
                }
            }
        }
    }
}

/// Gives one after the other, and the last one for ever.
final class Row<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var left: [Element]
    init(_ elements: [Element]) { left = elements }
    func next() -> Element { lock.withLock { left.count > 1 ? left.removeFirst() : left[0] } }
}

extension NetworkRoute {
    static let home = Self(target: [192, 0, 2, 7], own: [192, 0, 2, 2], interface: 4, isTunnel: false)
    static let elsewhere = Self(target: [192, 0, 2, 7], own: [198, 51, 100, 9], interface: 4, isTunnel: false)
    static let tailscale = Self(target: [100, 64, 0, 7], own: [100, 64, 0, 2], interface: 9, isTunnel: true)
    /// To the same address with Tailscale off.
    static let astray = Self(target: [100, 64, 0, 7], own: [198, 51, 100, 9], interface: 4, isTunnel: false)
}

/// Stands in for a Mac on the move. Its connections stay on this computer, and only
/// look as if they led somewhere.
final class TravellingMac: @unchecked Sendable {
    private let lock = NSLock()
    private var ways: [NetworkRoute?]
    private var count = 0

    /// What is seen of a connection, one look after the other. `nil` is no network.
    init(_ ways: [NetworkRoute?]) { self.ways = ways }

    var looks: Int { lock.withLock { count } }
    func move(to way: NetworkRoute?) { lock.withLock { ways = [way] } }

    @Sendable func look(_ descriptor: Int32) throws -> NetworkRoute {
        let way = lock.withLock {
            count += 1
            return ways.count > 1 ? ways.removeFirst() : ways[0]
        }
        guard var way else { throw RDPSocket.Failure.connect(String(cString: strerror(ENETUNREACH))) }
        way.interface = try NetworkRoute(of: descriptor).interface
        return way
    }
}
