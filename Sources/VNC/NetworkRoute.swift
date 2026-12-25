import Foundation

/// The way a connection takes to its other end, as the system has it at the moment.
/// That changes with the network, and with a VPN that comes or goes.
struct NetworkRoute: Equatable, Sendable {
    /// The address at the other end and this Mac's own, 4 bytes each or 16.
    var target: [UInt8]
    var own: [UInt8]
    /// The interface it leaves by.
    var interface: UInt32
    /// As a VPN's is: between two ends, with nobody else on it.
    var isTunnel: Bool

    /// Reads the way of a connected socket.
    typealias Look = @Sendable (_ descriptor: Int32) throws -> NetworkRoute

    /// What tells a way from those on other networks. A network can hand out any
    /// address, also the one that this Mac has in a VPN, but not a tunnel.
    struct Origin: Hashable, Sendable {
        var own: [UInt8]
        var isTunnel: Bool
    }

    /// None where that cannot be told, and for an address of Tailscale's that is not
    /// reached through Tailscale.
    var origin: Origin? {
        if Self.isTailscale(target) {
            // Whole, since a computer keeps the one it was given.
            return isTunnel && Self.isTailscale(own) ? Origin(own: own, isTunnel: true) : nil
        }
        // The same on every network.
        if own.starts(with: [0xfe, 0x80]) { return nil }
        // Of an IPv6 address the first half is the network's. The second changes by
        // itself from time to time.
        return Origin(own: own.count == 4 ? own : Array(own.prefix(8)), isTunnel: isTunnel)
    }

    /// Whether the computer at the other end is the one that was there from
    /// `origins`. Tailscale vouches for that by itself, also if it was off then.
    func leadsWhereItDid(from origins: Set<Origin>) -> Bool {
        guard let origin else { return false }
        return origins.contains(origin) || (origins.isEmpty && Self.isTailscale(target))
    }

    /// 100.64.0.0/10 and fd7a:115c:a1e0::/48. Through Tailscale, nobody but the
    /// computer that was given such an address can answer there. Without it the same
    /// address goes out into whatever network this Mac is in, where anybody can.
    static func isTailscale(_ address: [UInt8]) -> Bool {
        address.count == 4 ? address[0] == 100 && address[1] & 0xc0 == 64
            : address.starts(with: [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0])
    }
}

extension NetworkRoute {
    init(of descriptor: Int32) throws {
        target = try Self.address(of: descriptor, by: getpeername)
        own = try Self.address(of: descriptor, by: getsockname)
        // To the system, interface 0 is none in particular.
        guard let (index, isTunnel) = try Self.interface(with: own), index != 0 else {
            throw RDPSocket.Failure.connect(String(cString: strerror(EADDRNOTAVAIL)))
        }
        interface = index
        self.isTunnel = isTunnel
    }

    /// The way to an address. No packet is sent to find out: connecting a datagram
    /// socket only looks it up.
    static func find(to address: UnsafePointer<sockaddr>, length: socklen_t, by look: Look) throws -> NetworkRoute {
        let descriptor = socket(Int32(address.pointee.sa_family), SOCK_DGRAM, 0)
        guard descriptor >= 0 else { throw RDPSocket.Failure.system() }
        defer { close(descriptor) }
        guard Darwin.connect(descriptor, address, length) == 0 else { throw RDPSocket.Failure.system() }
        return try look(descriptor)
    }

    private static func interface(with own: [UInt8]) throws -> (index: UInt32, isTunnel: Bool)? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let list else { throw RDPSocket.Failure.system() }
        defer { freeifaddrs(list) }
        var found: (index: UInt32, isTunnel: Bool)?
        for entry in sequence(first: list, next: { $0.pointee.ifa_next }) {
            guard let address = entry.pointee.ifa_addr,
                  [AF_INET, AF_INET6].contains(Int32(address.pointee.sa_family)),
                  bytes(of: address) == own else { continue }
            let isTunnel = entry.pointee.ifa_flags & UInt32(IFF_POINTOPOINT) != 0
            // Where another one has a tunnel's address too, the connection gets tied to
            // the tunnel.
            if found == nil || isTunnel { found = (if_nametoindex(entry.pointee.ifa_name), isTunnel) }
        }
        return found
    }

    private static func address(
        of descriptor: Int32,
        by ask: (Int32, UnsafeMutablePointer<sockaddr>?, UnsafeMutablePointer<socklen_t>?) -> Int32
    ) throws -> [UInt8] {
        var storage = sockaddr_storage()
        var size = socklen_t(MemoryLayout<sockaddr_storage>.size)
        return try withUnsafeMutablePointer(to: &storage) {
            try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                guard ask(descriptor, $0, &size) == 0 else { throw RDPSocket.Failure.system() }
                return bytes(of: $0)
            }
        }
    }

    /// The address alone, without its port.
    private static func bytes(of address: UnsafePointer<sockaddr>) -> [UInt8] {
        let start = UnsafeRawPointer(address)
        guard Int32(address.pointee.sa_family) == AF_INET6 else {
            return [UInt8](UnsafeRawBufferPointer(start: start + 4, count: 4))
        }
        let bytes = [UInt8](UnsafeRawBufferPointer(start: start + 8, count: 16))
        // ::ffff:192.0.2.7 is an IPv4 address.
        return bytes.starts(with: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff]) ? Array(bytes.suffix(4)) : bytes
    }
}
