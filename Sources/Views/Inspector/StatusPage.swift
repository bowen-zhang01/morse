import SwiftUI

/// The inspector's first page: the server's load, disks, traffic and
/// processes, the tunnels through it, and how this Mac is connected to it.
struct StatusPage: View {
    @Environment(\.theme) private var theme
    @Environment(ConnectionStore.self) private var connectionStore
    @Environment(SessionStore.self) private var sessionStore
    @Environment(ThemeStore.self) private var themeStore

    var body: some View {
        let tab = connectionStore.active
        Form {
            if let tab {
                if tab.kind == .ssh, !tab.isLocalShell, tab.state.isRunning {
                    if themeStore.showServerLoad {
                        ServerSections(tab: tab).id(tab.id)
                    } else {
                        Section {
                            LabeledContent("Server load is off") {
                                SettingsLink { Text("Settings…") }
                            }
                        }
                    }
                }
            }
            TunnelSections(active: tab?.sessionID)
            if let tab { ConnectionSection(tab: tab) }
        }
        .formStyle(.grouped)
        .controlSize(.small)
        .font(.callout)
        .overlay {
            if tab == nil, connectionStore.sessionsWithTunnels.isEmpty {
                EmptyNotice("Nothing Connected", symbol: "gauge.with.dots.needle.33percent",
                            detail: "The status of the machine in front appears here.")
            }
        }
    }
}

/// A section and its title, which is in the app's secondary text: the form's
/// own is 3.4:1 on the inspector's glass.
private struct PageSection<Content: View>: View {
    @Environment(\.theme) private var theme
    private let title: String
    private let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        Section { content } header: { Text(title).foregroundStyle(theme.textSecondary.color) }
    }
}

// MARK: - The server

/// What `ServerLoadWatch` reads every few seconds, and what is asked for only
/// while this page is open: the processes and the network interfaces.
private struct ServerSections: View {
    @Environment(\.theme) private var theme
    var tab: Connection
    @State private var processes: String?
    @State private var network: ServerNetworkDetails?
    @State private var loadedNetwork = false
    @State private var showsAllInterfaces = false

    var body: some View {
        if let load = tab.serverLoad {
            let history = tab.serverLoadHistory
            let end = history.last?.time ?? Date()
            PageSection(ServerLoadPreview.isRequested ? "Load (test data)" : "Load, Last Minute") {
                LoadChart(title: "CPU", value: load.cpu.map(ServerLoad.percent) ?? "–",
                          samples: history.map { ($0.time, $0.cpu) }, end: end)
                LoadChart(title: "Memory",
                          value: "\(ServerLoad.gigabytes(load.memoryUsed)) of \(ServerLoad.gigabytes(load.memoryTotal)) GB",
                          samples: history.map { ($0.time, $0.memory) }, end: end)
                if let swap = load.swap {
                    ValueRow("Swap", swap.total == 0 ? "Off"
                             : "\(ServerLoad.bytes(swap.used)) of \(ServerLoad.bytes(swap.total))")
                }
                if load.loadAverage.count == 3 {
                    ValueRow("Load average", load.loadAverage.map { String(format: "%.2f", $0) }.joined(separator: "  "))
                        .help(load.logicalCPUs.map { "Over 1, 5 and 15 minutes, for \($0) logical CPUs" }
                              ?? "Over 1, 5 and 15 minutes")
                }
                if let ioWait = load.ioWait {
                    ValueRow("I/O wait", ServerLoad.percent(ioWait))
                        .help("Share of CPU time spent waiting for disks")
                }
                if load.uptime > 0 { ValueRow("Uptime", ServerLoad.duration(load.uptime)) }
            }
            .monospacedDigit()

            if !load.fileSystems.isEmpty {
                PageSection("Disks") {
                    ForEach(load.fileSystems) { DiskRow(mount: $0) }
                }
            }

            PageSection("Network") {
                let scale = max(1, history.flatMap { [$0.receive ?? 0, $0.send ?? 0] }.max() ?? 1)
                LoadChart(title: "Receiving", value: ServerLoad.rate(load.receiveRate),
                          samples: history.map { ($0.time, $0.receive) }, end: end, scale: scale)
                LoadChart(title: "Sending", value: ServerLoad.rate(load.sendRate),
                          samples: history.map { ($0.time, $0.send) }, end: end, scale: scale)
                interfaces
            }
            .monospacedDigit()
            .task { await refreshNetwork() }

            PageSection("Busiest Processes") {
                Text(processes ?? "Reading…")
                    .font(.caption.monospaced())
                    .lineLimit(7, reservesSpace: true)
                    .foregroundStyle((processes == nil ? theme.textSecondary : theme.text).color)
                    .textSelection(.enabled)
            }
            .task { await refreshProcesses() }
        } else {
            PageSection("Load") {
                if tab.loadIsUnsupported {
                    Text("Load is shown for Linux servers only.")
                        .foregroundStyle(theme.textSecondary.color)
                } else {
                    LabeledContent(tab.isLoggedIn ? "Reading…" : "Waiting for the login…") {
                        ProgressView().controlSize(.mini)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var interfaces: some View {
        if let network, let primary = network.primaryInterface {
            let all = network.interfaces
            ForEach(showsAllInterfaces ? all : [primary]) { InterfaceRow(interface: $0) }
            if all.count > 1 {
                Button(showsAllInterfaces ? "Show Fewer Interfaces" : "Show All \(all.count) Interfaces") {
                    showsAllInterfaces.toggle()
                }
            }
        } else {
            Text(loadedNetwork ? (network == nil ? "Interfaces unavailable" : "No active interfaces")
                               : "Reading interfaces…")
                .foregroundStyle(theme.textSecondary.color)
        }
    }

    private func refreshProcesses() async {
        if ServerLoadPreview.isRequested {
            processes = ServerLoadPreview.processes
            return
        }
        while !Task.isCancelled {
            let output = try? await tab.sftp?.serverProcessSummary()
            guard !Task.isCancelled else { return }
            let clean = output?.split(whereSeparator: \.isNewline).prefix(7).map { line in
                line.filter { $0.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) } }
            }.joined(separator: "\n") ?? ""
            processes = clean.split(whereSeparator: \.isNewline).count > 1 ? clean : "Process list unavailable"
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
        }
    }

    private func refreshNetwork() async {
        if ServerLoadPreview.isRequested {
            network = ServerLoadPreview.network
            loadedNetwork = true
            return
        }
        while !Task.isCancelled {
            let details = try? await tab.sftp?.serverNetworkDetails()
            guard !Task.isCancelled else { return }
            network = details
            loadedNetwork = true
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
        }
    }
}

/// The last minute of one figure, with the figure itself beside its name.
private struct LoadChart: View {
    @Environment(\.theme) private var theme
    var title: String
    var value: String
    var samples: [ServerLoad.ChartSample]
    var end: Date
    var scale = 1.0

    var body: some View {
        let visible = ServerLoad.chartSamples(samples, endingAt: end)
        VStack(alignment: .leading, spacing: 5) {
            ValueRow(title, value)
            GeometryReader { geometry in
                line(visible, in: geometry.size)
                    .stroke(theme.accent.color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
            .frame(height: 28)
            .clipped()
            .background(theme.inset.color, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .accessibilityHidden(true)
        }
        .padding(.vertical, 2)
    }

    private func line(_ samples: [ServerLoad.ChartSample], in size: CGSize) -> Path {
        Path { path in
            var previous: Date?
            for (time, value) in samples {
                guard let value else { previous = nil; continue }
                let x = min(max(1 - end.timeIntervalSince(time) / ServerLoad.historyDuration, 0), 1)
                let point = CGPoint(x: x * size.width,
                                    y: (1 - min(max(value / scale, 0), 1)) * (size.height - 4) + 2)
                // A gap in the readings is a gap in the line, not a slope
                // across it.
                if let previous, time.timeIntervalSince(previous) < ServerLoad.chartGap {
                    path.addLine(to: point)
                } else {
                    path.move(to: point)
                    path.addLine(to: CGPoint(x: point.x - 0.1, y: point.y))
                }
                previous = time
            }
        }
    }
}

private struct DiskRow: View {
    @Environment(\.theme) private var theme
    var mount: MountedFileSystem

    var body: some View {
        let noInodes = !mount.isReadOnly && mount.freeInodes == 0
        let warns = mount.isNearlyFull || noInodes
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent {
                HStack(spacing: 4) {
                    if warns { Image(systemName: "exclamationmark.triangle.fill").imageScale(.small) }
                    Text(noInodes ? "No free inodes" : "\(ServerLoad.bytes(mount.available)) free")
                }
                .foregroundStyle((warns ? theme.warning : theme.textSecondary).color)
            } label: {
                Text(mount.path).lineLimit(1).truncationMode(.middle)
            }
            ProgressView(value: min(Double(mount.percent), 100), total: 100)
                .progressViewStyle(.linear)
                .tint((warns ? theme.warning : theme.textSecondary).color)
                .accessibilityLabel("\(mount.path), \(mount.percent)% used")
        }
        .monospacedDigit()
        .help(details)
    }

    private var details: String {
        var parts = ["\(mount.path)\(mount.isReadOnly ? " (read-only)" : "")",
                     "\(ServerLoad.bytes(mount.used)) used, \(mount.percent)%"]
        if let inodes = mount.freeInodes { parts.append("\(inodes.formatted()) free inodes") }
        return parts.joined(separator: "\n")
    }
}

private struct InterfaceRow: View {
    @Environment(\.theme) private var theme
    var interface: ServerNetworkDetails.Interface

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            LabeledContent {
                Text(interface.linkSpeed ?? "")
                    .foregroundStyle(theme.textSecondary.color)
                    .help("Link speed reported by the interface")
            } label: {
                HStack(spacing: 6) {
                    Text(interface.name)
                    if interface.isDefault {
                        Text("Default")
                            .font(.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .help("Interface used by the default route")
                    }
                }
            }
            Group {
                Text(interface.addresses.isEmpty ? "No IPv4 address" : interface.addresses.joined(separator: "\n"))
                if let address = interface.macAddress {
                    Text(address).help("MAC address")
                }
            }
            .font(.caption.monospaced())
            .foregroundStyle(theme.textSecondary.color)
            .textSelection(.enabled)
        }
    }
}

// MARK: - Port forwarding

/// Every session's tunnels, the machine in front's first: they outlive its
/// tab, and one started for a server nobody has open still holds a port.
private struct TunnelSections: View {
    @Environment(\.theme) private var theme
    @Environment(ConnectionStore.self) private var connectionStore
    @Environment(SessionStore.self) private var sessionStore
    @Environment(AppState.self) private var appState
    /// The session in front.
    var active: String?

    var body: some View {
        let running = connectionStore.sessionsWithTunnels
        ForEach(running.filter { $0 == active } + running.filter { $0 != active }, id: \.self) { id in
            Section {
                ForEach(connectionStore.launchedForwards(of: id)) { TunnelRow(forward: $0, sessionID: id) }
            } header: {
                HStack {
                    Text(id == active ? "Port Forwarding" : "Port Forwarding on \(id)")
                        .foregroundStyle(theme.textSecondary.color)
                    Spacer()
                    Menu("Port Forwarding Actions", systemImage: "ellipsis.circle") {
                        Button("Stop All") { connectionStore.stopTunnels(sessionID: id) }
                        Button("Edit…") { appState.route = .portForwarding(sessionID: id) }
                    }
                    .labelStyle(.iconOnly)
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
        }
        // Configured but not started: one press away, as it is in its menu.
        if let active, !running.contains(active), let session = sessionStore.session(active), !session.forwards.isEmpty {
            PageSection("Port Forwarding") {
                ForEach(session.forwards) { forward in
                    Text(forward.summary).font(.callout.monospaced())
                }
                ForEach(Array(connectionStore.forwardingMenuItems(for: session, in: sessionStore).enumerated()),
                        id: \.offset) { _, item in
                    Button(item.title, action: item.run)
                }
            }
        }
    }
}

private struct TunnelRow: View {
    @Environment(\.theme) private var theme
    @Environment(ConnectionStore.self) private var connectionStore
    var forward: PortForward
    var sessionID: String

    var body: some View {
        let state = connectionStore.forwardState(forward.id, of: sessionID)
        let runs = state == .running || state == .opening
        VStack(alignment: .leading, spacing: 4) {
            Text(forward.summary)
                .font(.callout.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
                .help(forward.summary)
            HStack(spacing: 6) {
                if let state {
                    ForwardStateLabel(state: state)
                } else {
                    Text("Not open").foregroundStyle(theme.textSecondary.color)
                }
                Spacer(minLength: 0)
                if state == .running, let url = forward.browserURL {
                    Button("Open in Browser", systemImage: "safari") { NSWorkspace.shared.open(url) }
                        .labelStyle(.iconOnly)
                        .help("Open \(url.absoluteString)")
                }
                // Stop also while opening: a login that hangs ends here.
                Button(runs ? "Stop" : "Start") {
                    connectionStore.setForward(forward.id, of: sessionID, running: !runs)
                }
            }
            if case .failed(let reason)? = state {
                Text(reason)
                    .foregroundStyle(theme.danger.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - The connection

private struct ConnectionSection: View {
    @Environment(\.theme) private var theme
    @Environment(ConnectionStore.self) private var connectionStore
    @Environment(SessionStore.self) private var sessionStore
    @Environment(AppState.self) private var appState
    var tab: Connection

    var body: some View {
        PageSection("Connection") {
            LabeledContent("Address") {
                Text(tab.address).textSelection(.enabled).foregroundStyle(theme.textSecondary.color)
            }
            // The page's own scroll bar, which it reaches from a row inside.
            .background(ThinScroller(isDark: theme.isDark, alwaysVisible: true))
            if !tab.isLocalShell {
                ValueRow("Protocol", tab.kind == .telnet ? "Telnet, not encrypted" : tab.kind.label)
            }
            if tab.kind == .s3, let region = tab.sessionID.flatMap(sessionStore.session)?.s3Options?.region, !region.isEmpty {
                ValueRow("Region", region)
            }
            if !tab.keyDescription.isEmpty {
                LabeledContent(tab.isLocalShell ? "Shell" : "Login") {
                    Text(tab.keyDescription)
                        .lineLimit(2)
                        .textSelection(.enabled)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            if let size { ValueRow(tab.kind.hasTerminal ? "Terminal" : "Desktop", size) }
            if tab.kind.hasTerminal { log }
            if let id = tab.sessionID, sessionStore.session(id) != nil {
                Button("Session Settings…") { appState.route = .sessionSettings(id: id) }
            }
        }
    }

    /// Columns × rows for a terminal, pixels for a desktop.
    private var size: String? {
        if let desktop = tab.desktop, let size = desktop.size {
            let pixels = "\(Int(size.width)) × \(Int(size.height))"
            return desktop.zoom == 100 ? pixels : "\(pixels), \(desktop.zoom)%"
        }
        if let size = tab.vnc?.size { return "\(Int(size.width)) × \(Int(size.height))" }
        return tab.kind.hasTerminal && tab.columns > 0 ? "\(tab.columns) × \(tab.rows)" : nil
    }

    private var log: some View {
        LabeledContent("Log") {
            if let log = tab.log {
                HStack(spacing: 6) {
                    Button("Show in Finder", systemImage: "magnifyingglass.circle") {
                        NSWorkspace.shared.activateFileViewerSelecting([log.url])
                    }
                    .labelStyle(.iconOnly)
                    .help("Writing to \(log.url.lastPathComponent)")
                    Button("Stop") { tab.stopLog() }
                }
            } else {
                Button("Start") { connectionStore.startLog(tab) }
                    .help("Write this tab’s output to a file")
            }
        }
    }
}
