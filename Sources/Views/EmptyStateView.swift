import SwiftUI

/// What the window shows with nothing open: a field for an address, and the
/// machines connected to last.
struct EmptyStateView: View {
    static let contentWidth: CGFloat = 440

    @Environment(\.theme) private var theme
    @Environment(AppState.self) private var appState
    @Environment(ConnectionStore.self) private var connectionStore
    @Environment(SessionStore.self) private var sessionStore
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Connect to a Machine")
                    .font(.title.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                addressField
            }

            let machines = machines
            if !machines.sessions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(machines.title)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    MachineGrid(sessions: machines.sessions)
                }
            }

            // This Mac's own shell needs no address: the one way in from here
            // that asks nothing. Saving a machine is the sidebar's.
            Button("New Local Terminal", systemImage: "apple.terminal") { connectionStore.openLocalTerminal() }
                .help("Your Mac’s own shell, in a tab (⌥⌘T)")
        }
        .frame(maxWidth: Self.contentWidth, alignment: .leading)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.window.color)
        .defaultFocus($addressFocused, true)
        .onChange(of: appState.quickConnectFocusToken) { addressFocused = true }
    }

    private var addressField: some View {
        @Bindable var appState = appState
        let isEmpty = appState.quickConnect.trimmingCharacters(in: .whitespaces).isEmpty
        return HStack(spacing: 8) {
            TextField("Address", text: $appState.quickConnect, prompt: Text(verbatim: "user@host:22"))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                // A hidden label is still read out in a form, and only there.
                .accessibilityLabel("Address")
                .font(.body.monospaced())
                .focused($addressFocused)
                .onSubmit { connectQuickly() }
            Button("Connect") { connectQuickly() }
                .buttonStyle(.borderedProminent)
                .disabled(isEmpty)
        }
        .controlSize(.large)
    }

    /// The last ones used; before there are any, the pinned ones, which were
    /// picked for the same reason.
    private var machines: (title: String, sessions: [Session]) {
        let recent = connectionStore.recentSessions(in: sessionStore)
        if !recent.isEmpty { return ("Recent", recent) }
        return ("Pinned", Array(sessionStore.pinnedIDs.compactMap(sessionStore.session)
            .prefix(ConnectionStore.recentLimit)))
    }

    /// Host keys are checked by ssh itself: a host it has not seen asks
    /// yes/no in the terminal, against the real `known_hosts`.
    private func connectQuickly() {
        connectionStore.connect(address: appState.quickConnect)
        appState.quickConnect = ""
    }
}

private struct MachineGrid: View {
    @Environment(\.theme) private var theme
    @Environment(ConnectionStore.self) private var connectionStore
    @Environment(SessionStore.self) private var sessionStore
    var sessions: [Session]

    var body: some View {
        let index = sessionStore.sessionIndex
        Grid(horizontalSpacing: 8, verticalSpacing: 8) {
            ForEach(Array(stride(from: 0, to: sessions.count, by: 2)), id: \.self) { start in
                GridRow {
                    button(sessions[start], color: index.colorID[sessions[start].id])
                    if start + 1 < sessions.count {
                        button(sessions[start + 1], color: index.colorID[sessions[start + 1].id])
                    } else {
                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    }
                }
            }
        }
    }

    private func button(_ session: Session, color: String?) -> some View {
        Button {
            sessionStore.select(session: session.id)
            connectionStore.connect(sessionID: session.id, in: sessionStore)
        } label: {
            HStack(spacing: 10) {
                MachineTile(symbol: session.icon.symbolName, color: GroupColor.rgb(for: color, on: theme),
                            status: .idle, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(session.id).foregroundStyle(theme.text.color)
                    AddressLine(session: session)
                }
                .lineLimit(1)
                .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(MachineButtonStyle(theme: theme))
        .accessibilityLabel("Connect to \(session.id)")
        .help("Connect to \(session.subtitle)")
    }
}

/// A machine to press: a quiet well that answers the pointer and the press.
private struct MachineButtonStyle: ButtonStyle {
    var theme: Theme

    func makeBody(configuration: Configuration) -> some View {
        Well(theme: theme, configuration: configuration)
    }

    private struct Well: View {
        var theme: Theme
        var configuration: Configuration
        @State private var hovered = false

        var body: some View {
            configuration.label
                .background(configuration.isPressed || hovered ? theme.selectedFill : theme.inset.color,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .onHover { hovered = $0 }
        }
    }
}
