import Foundation
@testable import Termstead

/// Stands in for a computer that keeps screen sharing off until a command turns
/// it on. The command is for the test's own sshd to run. It has the port opened
/// and closed by leaving files here, and behind the port is `VNCFakeServer`.
final class GuardedDesktop: @unchecked Sendable {
    enum Command: String {
        /// Opens at once, closes on Return or when its terminal goes.
        case plain
        /// Asks for a password first, as `sudo` does: "swordfish".
        case password
        /// Asks for one too, and is in no hurry then.
        case sluggish
        case fails
        /// Says nothing, and is never done.
        case silent
        /// Asks something on Return, again and again, and does not end.
        case stuck
        /// Ends and leaves the port open.
        case careless
        /// Ends, and the port closes a moment later.
        case slow
    }

    let port: Int
    private let directory: URL
    private let queue = DispatchQueue(label: "guarded-desktop")
    private let timer: any DispatchSourceTimer
    private var listener: (any DispatchSourceRead)?
    private var servers: [VNCFakeServer] = []
    private var isSilent = false
    private var crowd: [Int32] = []

    init(in parent: URL) throws {
        directory = parent.appendingPathComponent("guarded", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try #"""
            cd "$(dirname "$0")" || exit 1
            port() {
              rm -f "$1.done"; : > "$1"
              # Without the test there is nobody to do it.
              while [ ! -e "$1.done" ] && [ -e command.sh ]; do sleep 0.02; done
            }
            how=hangup
            trap 'exit 1' HUP INT TERM
            if [ "$1" = fails ]; then echo "Not allowed."; exit 1; fi
            if [ "$1" = silent ]; then while :; do sleep 0.1; done; fi
            if [ "$1" = password ] || [ "$1" = sluggish ]; then
              stty -echo; printf 'Password:'; read -r secret; stty echo; echo
              [ "$secret" = swordfish ] || { echo "Sorry."; exit 1; }
            fi
            if [ "$1" = sluggish ]; then sleep 2.5; fi
            case "$1" in
              careless) ;;
              slow) trap '(trap "" HUP; sleep 0.8; port close) >/dev/null 2>&1 & echo "$how" >> ended' EXIT ;;
              *) trap 'port close; echo "$how" >> ended; echo "Shut."' EXIT ;;
            esac
            port open
            echo "Ready: Return ends it."
            if [ "$1" = stuck ]; then while :; do read -r _ || sleep 0.1; printf 'Sure? '; done; fi
            read -r _ && how=return
            exit 0
            """#.write(to: directory.appendingPathComponent("command.sh"), atomically: true, encoding: .utf8)

        // Any port that is free, and closed again until the command asks for it.
        let (probe, number) = try Self.listen(on: 0)
        close(probe)
        port = number
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.look() }
        timer.schedule(deadline: .now(), repeating: .milliseconds(20))
        timer.resume()
    }

    deinit {
        timer.cancel()
        answer()
        listener?.cancel()
    }

    func command(_ command: Command) -> String {
        "/bin/sh \(directory.appendingPathComponent("command.sh").path) \(command.rawValue)"
    }

    /// How the command ended, each time it had opened the port.
    var endings: [String] {
        let text = try? String(contentsOf: directory.appendingPathComponent("ended"), encoding: .utf8)
        return text?.split(separator: "\n").map(String.init) ?? []
    }

    var isOpen: Bool { queue.sync { listener != nil } }
    /// The desktops shown, not those who only knocked.
    var desktops: Int { queue.sync { servers.count { $0.receivedClientInit } } }
    /// Everybody who got through to the port.
    var callers: Int { queue.sync { servers.count } }
    /// The desktops shown are lost, and the port stays open.
    func hangUp() { queue.sync { servers.forEach { $0.hangUp() } } }

    private func look() {
        for request in ["open", "close"] {
            let file = directory.appendingPathComponent(request)
            guard (try? FileManager.default.removeItem(at: file)) != nil else { continue }
            if request == "open" { open() } else { answer(); listener?.cancel(); listener = nil }
            FileManager.default.createFile(atPath: file.path + ".done", contents: nil)
        }
    }

    private func open() {
        guard listener == nil, let (descriptor, _) = try? Self.listen(on: port, room: isSilent ? 1 : 8) else { return }
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [weak self] in
            let client = accept(descriptor, nil, nil)
            guard client >= 0, let server = try? VNCFakeServer(.rawFrame, on: client, patience: 60) else { return }
            self?.servers.append(server)
        }
        source.setCancelHandler { close(descriptor) }
        listener = source
        guard isSilent else { return source.resume() }
        crowd = (0..<2).map { _ in
            let descriptor = socket(AF_INET, SOCK_STREAM, 0)
            _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
            var address = Self.address(of: port)
            _ = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            return descriptor
        }
    }

    /// The port is to be open and say nothing, as if the network had just gone,
    /// until `speak`. The system leaves people without an answer where there is no
    /// room for more to wait, and these see to that.
    func keepSilent() { queue.sync { isSilent = true } }
    func speak() { queue.sync { answer() } }

    private func answer() {
        guard isSilent else { return }
        isSilent = false
        listener?.resume()
        crowd.forEach { close($0) }
        crowd = []
    }

    private static func address(of port: Int) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return address
    }

    /// Any free port for 0. Those who connect are not let in before somebody asks.
    static func listen(on port: Int, room: Int32 = 8) throws -> (descriptor: Int32, port: Int) {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = address(of: port)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let isListening = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, size) == 0 && Darwin.listen(descriptor, room) == 0
                    && getsockname(descriptor, $0, &size) == 0
            }
        }
        guard isListening else {
            close(descriptor)
            throw CocoaError(.fileReadUnknown)
        }
        return (descriptor, Int(in_port_t(bigEndian: address.sin_port)))
    }
}
