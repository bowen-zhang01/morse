import SwiftUI

/// A machine's tile: its icon in its group's color, filled while it is
/// connected and an outline while it is not.
///
/// The one mark this app has of its own. The sidebar, the tabs and the
/// inspector all say which machines are live with it, and say it by shape:
/// the color is the group's and says only whose machine it is, so the two
/// never have to be told apart by hue.
struct MachineTile: View {
    enum Status: Equatable {
        case idle, connecting, connected, failed

        var label: String {
            switch self {
            case .idle: "Not connected"
            case .connecting: "Connecting"
            case .connected: "Connected"
            case .failed: "Connection failed"
            }
        }
    }

    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.backgroundProminence) private var background
    var symbol: String
    /// Already chosen for the theme (`GroupColor.rgb(for:on:)`); gray without one.
    var color: RGB?
    var status: Status
    var size: CGFloat = 20

    var body: some View {
        // On the accent a group's color would drown; the shape still tells.
        let onAccent = background == .increased
        let tint = onAccent ? theme.text : color ?? theme.textSecondary
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .medium))
            .foregroundStyle((status != .connected ? tint : onAccent ? theme.window : tint.onTop).color)
            .frame(width: size, height: size)
            .background { shape.fill(tint.color).opacity(fill) }
            .overlay { shape.strokeBorder(tint.color, lineWidth: max(1, size / 20)).opacity(status == .connected ? 0 : 0.6) }
            .overlay(alignment: .bottomTrailing) {
                if status == .failed {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: size * 0.45, weight: .bold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(theme.window.color, theme.danger.color)
                        .offset(x: size * 0.18, y: size * 0.18)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: status)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(status.label)
    }

    /// Half lit on the way in: the tile fills as the login succeeds.
    private var fill: Double {
        switch status {
        case .connected: 1
        case .connecting: 0.25
        case .idle, .failed: 0
        }
    }
}

extension Connection {
    /// ssh's process being alive is not yet a connection: it may be waiting
    /// for a password, or for a server that never answers.
    var tileStatus: MachineTile.Status {
        switch state {
        case .failed: return .failed
        // 255 is ssh's own: the connection was lost or never made. Any other
        // code is what the shell ended with, after an ordinary `exit`.
        case .exited(let code): return code == 255 ? .failed : .idle
        case .running:
            if let desktop { return desktop.phase == .showing ? .connected : .connecting }
            if let vnc { return vnc.phase == .showing ? .connected : .connecting }
            // Neither has a login of its own to wait for.
            if isLocalShell || kind == .telnet { return .connected }
            return isLoggedIn ? .connected : .connecting
        }
    }
}
