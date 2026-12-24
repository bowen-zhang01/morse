import SwiftUI

/// Everything about the machine in front, on the right of its terminal: what
/// it is and how it is doing always in sight at the top, and below it one of
/// its status in full, its files, or the snippets to send it.
struct InspectorView: View {
    @Environment(\.theme) private var theme
    @Environment(AppState.self) private var appState
    @Environment(ConnectionStore.self) private var connectionStore

    var body: some View {
        @Bindable var appState = appState
        VStack(spacing: 0) {
            if let tab = connectionStore.active {
                MachineHeader(tab: tab)
                    .id(tab.id)
            }
            Picker("Inspector", selection: $appState.inspectorTab) {
                ForEach(AppState.InspectorTab.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.top, connectionStore.active == nil ? 12 : 0)
            .padding(.bottom, 10)

            Divider()

            Group {
                switch appState.inspectorTab {
                case .status: StatusPage()
                // Neither has margins of its own.
                case .files: FilesPanel().padding(10)
                case .snippets: SnippetsPanel().padding(10)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The machine's tile, name, state and — for a server that has them — its four
/// figures.
private struct MachineHeader: View {
    @Environment(\.theme) private var theme
    @Environment(SessionStore.self) private var sessionStore
    @Environment(ThemeStore.self) private var themeStore
    var tab: Connection

    var body: some View {
        let index = sessionStore.sessionIndex
        let session = tab.sessionID.flatMap(sessionStore.session)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                MachineTile(symbol: tab.symbolName(for: session),
                            color: GroupColor.rgb(for: tab.sessionID.flatMap { index.colorID[$0] }, on: theme),
                            status: tab.tileStatus, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tab.title)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(tab.title)
                    Text(statusLine(path: tab.sessionID.flatMap { index.path[$0] }))
                        .font(.subheadline)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            if themeStore.showServerLoad, let load = tab.serverLoad {
                LoadMeters(load: load)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func statusLine(path: String?) -> String {
        [tab.statusLabel, path].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
    }
}

extension Connection {
    var statusLabel: String {
        switch state {
        case .running where isClosingAccess: "Closing access…"
        case .running: tileStatus == .connected ? "Connected" : "Connecting…"
        case .exited: tileStatus == .failed ? "Connection lost" : "Disconnected"
        case .failed: isLeftOpen ? "Access may still be open" : "Could not connect"
        }
    }

    /// The saved session's icon; a connection made by address has none, and
    /// shows what kind of thing it is.
    func symbolName(for session: Session?) -> String {
        session?.icon.symbolName ?? (isLocalShell ? "apple.terminal" : kind.defaultIcon.symbolName)
    }
}

/// CPU, memory, the root disk and traffic, small enough to stay in sight over
/// whichever page is open. The bars are gray, so that the one that needs a
/// look — past 90% — is the only one with a color, and it has a sign as well.
private struct LoadMeters: View {
    @Environment(\.theme) private var theme
    var load: ServerLoad

    var body: some View {
        // The fullest disk when one is nearly full: its warning is why
        // anybody looks here. Otherwise the root's.
        let disk = load.fileSystems.first(where: \.isNearlyFull) ?? load.fileSystems.first { $0.path == "/" }
        HStack(alignment: .top, spacing: 12) {
            meter("CPU", share: load.cpu)
            meter("Memory", share: load.memoryShare)
            // The disks come over a channel of their own, seconds after the
            // rest: a dash until then keeps the others in their places.
            meter("Disk", share: disk.map { Double($0.percent) / 100 }, of: disk?.path)
            VStack(alignment: .leading, spacing: 3) {
                Text("Network").font(.caption).foregroundStyle(theme.textSecondary.color)
                VStack(alignment: .leading, spacing: 1) {
                    rate(load.receiveRate, symbol: "arrow.down", label: "Receiving")
                    rate(load.sendRate, symbol: "arrow.up", label: "Sending")
                }
            }
            .fixedSize()
        }
        .monospacedDigit()
    }

    /// - Parameter detail: which disk — a mount point is too long for the
    ///   meter's own title, and the page below lists them all.
    private func meter(_ title: String, share: Double?, of detail: String? = nil) -> some View {
        let warns = (share ?? 0) >= 0.9
        return VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(1)
            HStack(spacing: 3) {
                Text(share.map(ServerLoad.percent) ?? "–")
                    .font(.callout.weight(.medium))
                if warns {
                    Image(systemName: "exclamationmark.triangle.fill").font(.caption2)
                }
            }
            .foregroundStyle((warns ? theme.warning : theme.text).color)
            .lineLimit(1)
            GeometryReader { geometry in
                Capsule().fill(theme.selectedStrong.color)
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill((warns ? theme.warning : theme.textSecondary).color)
                            .frame(width: geometry.size.width * min(max(share ?? 0, 0), 1))
                    }
            }
            .frame(height: 3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(detail.map { "\(title) \($0)" } ?? "")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(detail.map { "\(title) \($0)" } ?? title)
        .accessibilityValue(share.map(ServerLoad.percent) ?? "Unknown")
    }

    private func rate(_ value: Double?, symbol: String, label: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 8, weight: .semibold))
                .foregroundStyle(theme.textSecondary.color)
            Text(ServerLoad.rate(value)).font(.caption)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(ServerLoad.rate(value))
    }
}
