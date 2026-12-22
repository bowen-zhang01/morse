import SwiftUI

/// A session's tunnels, opened from its context menu. They run on a
/// connection of their own, started with "Start Port Forwarding" — never
/// with the session's terminal. An edit reaches running tunnels through
/// "Save & Restart"; stopping and starting a tunnel that is already there
/// goes to the running ssh at once.
struct PortForwardingSheet: View {
    @Environment(\.theme) private var theme
    @Environment(\.closeForm) private var close
    @Environment(SessionStore.self) private var sessionStore
    @Environment(ConnectionStore.self) private var connectionStore

    var sessionID: String

    @State private var forwards: [PortForward] = []
    @State private var didLoad = false
    /// What "Import from ~/.ssh/config" found, or that it found nothing.
    @State private var importNote: String?
    @State private var isImporting = false

    private var problem: String? {
        for (index, forward) in kept.enumerated() {
            do { _ = try SSHLaunch.forwardArguments(forward, index: index) } catch {
                return String(describing: error)
            }
        }
        return nil
    }

    /// Rows with nothing typed are dropped rather than saved as blanks.
    private var kept: [PortForward] { forwards.filter { !$0.isBlank } }

    private var isForwarding: Bool { connectionStore.isForwarding(sessionID) }

    var body: some View {
        FormScaffold(width: 600, height: 540) {
            ForEach(Array(forwards.enumerated()), id: \.element.id) { index, forward in
                Section {
                    fields(number: index + 1, forward: binding(for: forward))
                } header: {
                    HStack {
                        Text("Tunnel \(index + 1)")
                        Spacer(minLength: 0)
                        Button("Remove Tunnel \(index + 1)", systemImage: "trash") {
                            forwards.removeAll { $0.id == forward.id }
                        }
                        .borderlessIcons()
                        .help("Remove")
                    }
                }
            }
            Section {
                LabeledContent {
                    Button("Import from ~/.ssh/config", action: importFromConfig).disabled(isImporting)
                    Button("Add Tunnel") { forwards.append(PortForward()) }
                } label: {
                    Text(forwards.isEmpty ? "No tunnels" : forwards.count == 1 ? "1 tunnel" : "\(forwards.count) tunnels")
                    if let importNote { Text(importNote).foregroundStyle(theme.textSecondary.color) }
                }
            } footer: {
                FormNote("Tunnels run on a connection of their own, not with the terminal. Local reaches a port behind the server from this Mac, Remote opens a port on the server that leads back here, and SOCKS sends a browser through the server.")
            }
        } actions: {
            if let problem { FormProblem(problem).lineLimit(2) }
            Spacer(minLength: 0)
            Button("Cancel") { close() }
                .keyboardShortcut(.cancelAction)
            Button("Save") { save(thenStart: false) }
                .disabled(problem != nil)
            Button(isForwarding ? "Save & Restart" : "Save & Start") { save(thenStart: true) }
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil || kept.isEmpty)
        }
        .onAppear(perform: load)
    }

    /// By id, not by place: a field being edited writes once more after its
    /// tunnel was removed, and the place may be another one's by then.
    private func binding(for forward: PortForward) -> Binding<PortForward> {
        Binding(
            get: { forwards.first { $0.id == forward.id } ?? forward },
            set: { new in
                guard let index = forwards.firstIndex(where: { $0.id == forward.id }) else { return }
                forwards[index] = new
            }
        )
    }

    @ViewBuilder
    private func fields(number: Int, forward: Binding<PortForward>) -> some View {
        let kind = forward.wrappedValue.kind
        FormChoice(title: "Kind", spokenTitle: "Kind of tunnel \(number)", options: PortForward.Kind.allCases,
                   selection: forward.kind, label: \.label)
        liveState(forward.wrappedValue, number: number)
        FormRow(label: "Listens on \(kind.listenSide)") {
            AddressFields(host: forward.bindAddress, port: portBinding(forward, \.listenPort),
                          hostPlaceholder: "localhost", portPlaceholder: kind == .dynamic ? "1080" : "8080",
                          hostLabel: "Listen address for tunnel \(number)", portLabel: "Listen port for tunnel \(number)")
        }
        if kind != .dynamic {
            FormRow(label: "Leads from \(kind.destinationSide) to") {
                AddressFields(host: forward.destinationHost, port: portBinding(forward, \.destinationPort),
                              hostPlaceholder: "localhost", portPlaceholder: "80",
                              hostLabel: "Destination host for tunnel \(number)",
                              portLabel: "Destination port for tunnel \(number)")
            }
        }
    }

    /// The tunnel while port forwarding is on: its state with Stop / Start
    /// beside it, and a failure's reason below. Nothing while port
    /// forwarding is off.
    @ViewBuilder
    private func liveState(_ forward: PortForward, number: Int) -> some View {
        if connectionStore.isForwarding(sessionID) {
            if let state = liveStateOf(forward) {
                let runs = state == .running || state == .opening
                LabeledContent {
                    if state == .running, let url = forward.browserURL {
                        Button("Open in Browser") { NSWorkspace.shared.open(url) }
                            .help(url.absoluteString)
                            .accessibilityLabel("Open in Browser, tunnel \(number)")
                    }
                    Button(runs ? "Stop" : "Start") {
                        connectionStore.setForward(forward.id, of: sessionID, running: !runs)
                    }
                    .accessibilityLabel("\(runs ? "Stop" : "Start") Tunnel \(number)")
                } label: {
                    ForwardStateLabel(state: state)
                }
                if case .failed(let reason) = state { FormProblem(reason) }
            } else {
                FormNote("Changed since port forwarding started: applies on restart.")
            }
        }
    }

    /// The tunnel's state, when it is as port forwarding started it — not
    /// edited here or saved since; `nil` otherwise.
    private func liveStateOf(_ forward: PortForward) -> ForwardState? {
        guard forward == saved(forward.id),
              forward == connectionStore.launchedForward(forward.id, of: sessionID) else { return nil }
        return connectionStore.forwardState(forward.id, of: sessionID)
    }

    private func saved(_ id: UUID) -> PortForward? {
        sessionStore.session(sessionID)?.forwards.first { $0.id == id }
    }

    /// Adds the tunnels the user's `~/.ssh/config` gives this host. Termstead
    /// no longer lets ssh open those by itself (`ClearAllForwardings`), so
    /// this is how a session imported earlier gets them back.
    private func importFromConfig() {
        guard let host = sessionStore.session(sessionID)?.host else { return }
        isImporting = true
        Task {
            let found = await BlockingWork.wait { SSHConfigImport.forwards(forHost: host) }
            isImporting = false
            let fresh = found.filter { candidate in
                !forwards.contains { $0.kind == candidate.kind && $0.listenPort == candidate.listenPort }
            }
            forwards.removeAll(where: \.isBlank)
            forwards += fresh
            importNote = fresh.isEmpty
                ? "~/.ssh/config has no tunnels for \(host) that are not here already."
                : "Added \(fresh.count) from ~/.ssh/config. Save to keep them."
        }
    }

    private func portBinding(_ forward: Binding<PortForward>,
                             _ field: WritableKeyPath<PortForward, Int?>) -> Binding<String> {
        Binding(
            get: { forward.wrappedValue[keyPath: field].map(String.init) ?? "" },
            set: { forward.wrappedValue[keyPath: field] = Int($0.filter(\.isNumber).prefix(5)) }
        )
    }


    // MARK: - Loading and saving

    private func load() {
        guard !didLoad else { return }
        didLoad = true
        forwards = sessionStore.session(sessionID)?.forwards ?? []
        if forwards.isEmpty { forwards = [PortForward()] }
    }

    /// "Save & Start" starts port forwarding; "Save & Restart" starts it
    /// again with what was just saved.
    private func save(thenStart: Bool) {
        guard problem == nil, var session = sessionStore.session(sessionID) else { return }
        session.forwards = kept
        // No parent: the session stays where it is in its group.
        sessionStore.applySessionEdits(originalID: sessionID, updated: session, parentID: nil)
        close()
        guard thenStart else { return }
        connectionStore.stopTunnels(sessionID: sessionID)
        connectionStore.startTunnels(sessionID: sessionID, in: sessionStore)
    }
}

/// A tunnel's state in its form and in the inspector: a symbol and a word,
/// so that it does not take telling one color from another.
struct ForwardStateLabel: View {
    @Environment(\.theme) private var theme
    var state: ForwardState

    var body: some View {
        Label {
            Text(title).foregroundStyle(theme.text.color)
        } icon: {
            Image(systemName: symbol).foregroundStyle(color.color)
        }
        .labelStyle(.titleAndIcon)
    }

    private var title: String {
        switch state {
        case .opening: "Opening…"
        case .running: "Running"
        case .stopped: "Stopped"
        case .failed: "Failed"
        }
    }

    private var symbol: String {
        switch state {
        case .opening: "ellipsis.circle"
        case .running: "checkmark.circle.fill"
        case .stopped: "stop.circle"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    private var color: RGB {
        switch state {
        case .running: theme.success
        case .opening, .stopped: theme.textSecondary
        case .failed: theme.danger
        }
    }
}
