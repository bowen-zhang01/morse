import SwiftUI

/// Creates a session, or edits an existing one.
///
/// One column, in the order the answers are known: what it is called, where
/// it is, how to log in. What a type adds comes next, then the way through
/// jump hosts, and how it looks in the sidebar last.
struct SessionSheet: View {
    enum Mode: Hashable {
        case create(parentGroupID: String?)
        case edit(sessionID: String)
    }

    @Environment(\.theme) private var theme
    @Environment(\.closeForm) private var close
    @Environment(SessionStore.self) private var sessionStore
    @Environment(ConnectionStore.self) private var connectionStore

    var mode: Mode

    @State private var kind: SessionKind = .ssh
    @State private var name = ""
    @State private var host = ""
    @State private var port = "22"
    @State private var user = ""
    @State private var icon: SessionIcon = .server
    @State private var parentID: String?
    @State private var authMode: SessionAuth = .password
    @State private var keyPath = Session.defaultKeyPath
    @State private var password = ""
    @State private var passphrase = ""
    @State private var saveToKeychain = true
    @State private var pinToTop = false
    @State private var logs = false
    /// The session's own color: `nil` takes the group's (see `Session.colorID`).
    @State private var colorID: String?
    @State private var jumps: [JumpHost] = []
    /// What was typed into the hops' password fields. Never part of the model:
    /// on Save it goes to the Keychain (see `storeSecrets`) and nowhere else.
    @State private var jumpPasswords: [UUID: String] = [:]
    /// Edited in their own form (`PortForwardingSheet`); carried through a
    /// save here untouched.
    @State private var forwards: [PortForward] = []
    @State private var s3 = S3Options()
    @State private var endpoint = ""
    @State private var accessKey = ""
    @State private var s3Secret = ""
    @State private var sessionToken = ""
    @State private var keychainFailure = false
    @State private var rdp = RDPOptions()
    @State private var telnetLineEnding = TelnetLineEnding.crlf
    @State private var vnc = VNCOptions()
    @State private var vncFileAccess = VNCFileAccess()
    @State private var vncFileAccessEnabled = false
    @State private var vncFilePort = "22"
    @State private var vncFilePassword = ""
    @State private var vncFilePassphrase = ""
    @State private var vncOpens = false
    /// `nil` until one is chosen, also where the one chosen before is gone.
    @State private var vncOpeningSession: UUID?
    @State private var vncOpeningCommand = ""
    @State private var vncOpeningText = ""
    /// The fixed size's fields, as typed; read into `rdp.display` on save.
    @State private var displayChoice: DisplayChoice = .fitTab
    @State private var fixedWidth = "1920"
    @State private var fixedHeight = "1080"
    /// Keychain accounts that already hold something, looked up when the form
    /// opens. Only their existence is read — the secrets never enter the UI.
    @State private var storedAccounts: Set<String> = []
    @State private var didLoad = false

    private var isEditing: Bool {
        if case .edit = mode { return true }
        return false
    }

    private var editingSessionID: String? {
        if case .edit(let id) = mode { return id }
        return nil
    }

    private var groupOptions: [(id: String, name: String, depth: Int, colorID: String?)] {
        sessionStore.groupOptions()
    }

    private var groupColorID: String? {
        parentID.flatMap { sessionStore.effectiveColorID(ofGroup: $0) }
    }

    private var hasGroupColor: Bool { GroupColor.rgb(for: groupColorID) != nil }

    /// What the session will show: its group's color when the group has one,
    /// otherwise its own (`GroupColor.sessionColorID`).
    private var tileColor: RGB? {
        GroupColor.rgb(for: GroupColor.sessionColorID(own: colorID, inherited: groupColorID), on: theme)
    }

    /// With no groups at all, saving creates the first one
    /// (`SessionStore.createSession`), and the field says so.
    private var groupName: String {
        parentID.flatMap { sessionStore.groupPath($0).last } ?? SessionStore.firstGroupName
    }

    /// Two sessions cannot share a name: it is what a jump host refers to.
    private var nameProblem: String? {
        let typed = name.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty, typed != editingSessionID, sessionStore.session(typed) != nil else { return nil }
        return "There is already a session named “\(typed)”."
    }

    @State private var reconnectCount = 0
    @State private var confirmsReconnect = false

    /// The tabs of the session being edited, in every workspace.
    private var openTabs: [Connection] {
        editingSessionID.flatMap { sessionStore.session($0) }.map(connectionStore.reconnectableTabs) ?? []
    }

    private func requestReconnect() {
        reconnectCount = openTabs.filter { $0.state.isRunning }.count
        if reconnectCount > 0 { confirmsReconnect = true }
        else { save(thenConnect: true) }
    }

    var body: some View {
        FormScaffold(width: 600, height: 640) {
            identity
            connection
            if kind.hasTerminal { terminal }
            jumpHosts
            appearance
        } actions: {
            actions
        }
        .onAppear(perform: load)
        .alert("Could not save S3 credentials in Keychain.", isPresented: $keychainFailure) {
            Button("OK") {}
        }
        .alert("Reconnect open tabs?", isPresented: $confirmsReconnect) {
            Button("Cancel", role: .cancel) {}
            Button("Save & Reconnect") { save(thenConnect: true) }
        } message: {
            Text("This will reconnect \(reconnectCount) open \(reconnectCount == 1 ? "tab" : "tabs") across all workspaces. Any running commands may stop.")
        }
    }

    // MARK: - What it is

    private var identity: some View {
        Section {
            FormRow(label: "Name") {
                // As it will stand in the sidebar once connected.
                MachineTile(symbol: icon.symbolName, color: tileColor, status: .connected, size: 24)
                    .accessibilityHidden(true)
                SBTextField(text: $name, placeholder: "prod-web-03", label: "Name")
            }
            if let nameProblem { FormProblem(nameProblem) }
            FormChoice(title: "Type", options: SessionKind.allCases, selection: kindSelection, label: \.label)
            if groupOptions.isEmpty {
                ValueRow("Group", "\(groupName) (new)")
            } else {
                GroupPicker(title: "Group", selection: $parentID)
            }
        }
    }

    /// Switching the type carries the port and the icon along while they
    /// are still the other type's defaults; anything chosen by hand stays.
    private var kindSelection: Binding<SessionKind> {
        Binding(
            get: { kind },
            set: { new in
                guard new != kind else { return }
                if Int(port) == kind.defaultPort || port.isEmpty { port = String(new.defaultPort) }
                if icon == kind.defaultIcon { icon = new.defaultIcon }
                if new == .vnc, user == NSUserName() { user = "" }
                kind = new
            }
        )
    }

    // MARK: - Where it is and how to log in

    @ViewBuilder
    private var connection: some View {
        switch kind {
        case .ssh, .sftp:
            address
            sshSignIn
        case .rdp:
            address
            rdpSignIn
            rdpDisplay
            rdpSharing
        case .telnet:
            address
            telnetSignIn
        case .vnc:
            address
            vncAccess
            vncSignIn
            vncDesktop
            vncClipboard
            vncFiles
        case .s3:
            s3Address
            s3SignIn
        }
    }

    private var address: some View {
        Section("Address") {
            FormRow(label: "Host") {
                AddressFields(host: $host, port: $port, hostPlaceholder: "10.0.1.14",
                              portPlaceholder: String(kind.defaultPort))
            }
            // Telnet has no user of its own: the server asks on screen.
            if kind != .telnet {
                FormRow(label: "User") {
                    SBTextField(text: $user, placeholder: kind == .vnc ? "Optional" : "deploy",
                                label: "User", isMono: true)
                }
            }
        }
    }

    private var sshSignIn: some View {
        Section("Login") {
            FormChoice(title: "Authentication", options: SessionAuth.allCases, selection: $authMode, label: \.label)
            if authMode == .key {
                keyFileRow("Key file", path: $keyPath)
                secretRow("Key passphrase", text: $passphrase, account: passphraseAccount)
            } else {
                secretRow("Password", text: $password, account: sessionPasswordAccount)
            }
            keychainToggle
        }
    }

    private var telnetSignIn: some View {
        Section {
            ValueRow("User and password", "Asked for in the terminal")
        } header: {
            Text("Login")
        } footer: {
            FormNote("Telnet is not encrypted: what is typed, passwords included, crosses the network as it is. Use it for gear that speaks nothing else, on a network you trust. With jump hosts, ssh protects it as far as the last one, and the rest of the way is plain.")
        }
    }

    private var keychainToggle: some View {
        Toggle("Save to Keychain", isOn: $saveToKeychain)
    }

    private func keyFileRow(_ label: String, spoken: String? = nil, path: Binding<String>) -> some View {
        FormRow(label: label) {
            PathField(path: path, placeholder: Session.defaultKeyPath, label: spoken ?? label) {
                KeyFilePicker.choose(startingAt: $0)
            }
        }
    }

    /// A password-like row that knows whether the Keychain already has a value
    /// for it. An empty field then means "keep what is stored", not "none".
    private func secretRow(_ label: String, spoken: String? = nil, text: Binding<String>,
                           placeholder: String = "Ask on connect", account: String?) -> some View {
        let isStored = account.map(storedAccounts.contains) ?? false
        return FormRow(label: label) {
            SBTextField(text: text, placeholder: isStored ? "Saved in Keychain" : placeholder,
                        label: spoken ?? label, isSecure: true)
            if isStored, let account {
                Button("Forget") {
                    KeychainStore.shared.delete(account)
                    storedAccounts.remove(account)
                }
                .help("Remove the saved \(label.lowercased()) from the Keychain")
                .accessibilityLabel("Forget \(spoken ?? label)")
            }
        }
    }

    // MARK: - Terminal

    private var terminal: some View {
        Section("Terminal") {
            if kind == .telnet {
                FormChoice(title: "Return sends", options: TelnetLineEnding.allCases, selection: $telnetLineEnding,
                           label: \.rawValue)
            }
            Toggle(isOn: $logs) {
                CaptionedLabel("Log to file", "Each tab writes its output to the log folder in Settings.")
            }
        }
    }

    // MARK: - Remote desktop

    /// The picker's two choices; a fixed size's numbers live in their fields.
    enum DisplayChoice: String, CaseIterable, Identifiable {
        case fitTab, fixed
        var id: String { rawValue }
        var label: String { self == .fitTab ? "Fit to Tab" : "Fixed Size" }
    }

    /// A remote desktop logs in with a password, optionally in a domain;
    /// the jump hosts carry it over ssh as they would a shell.
    private var rdpSignIn: some View {
        Section("Login") {
            FormRow(label: "Domain") {
                SBTextField(text: $rdp.domain, placeholder: "Optional", label: "Domain", isMono: true)
            }
            secretRow("Password", text: $password, account: sessionPasswordAccount)
            keychainToggle
        }
    }

    private var rdpDisplay: some View {
        Section {
            FormChoice(title: "Size", options: DisplayChoice.allCases, selection: $displayChoice, label: \.label)
            if displayChoice == .fixed {
                FormRow(label: "Width × height") {
                    SBTextField(text: $fixedWidth, placeholder: "1920", label: "Width", isMono: true)
                        .frame(width: 84)
                    Text(verbatim: "×").foregroundStyle(theme.textSecondary.color).accessibilityHidden(true)
                    SBTextField(text: $fixedHeight, placeholder: "1080", label: "Height", isMono: true)
                        .frame(width: 84)
                }
            }
            zoomPicker("Zoom", selection: $rdp.zoom, steps: RDPDesktop.zoomSteps)
            Toggle("Sharp on Retina displays", isOn: $rdp.sharpOnRetina)
        } header: {
            Text("Display")
        } footer: {
            FormNote("With Sharp on, Windows draws text and windows at the zoom itself. Linux servers (xrdp) ignore it and look small: turn it off for them, and the picture is enlarged here instead.")
        }
    }

    private var rdpSharing: some View {
        Section {
            Toggle(isOn: $rdp.clipboard) {
                CaptionedLabel("Share the clipboard", "Text and files, both ways.")
            }
            Toggle("Play sound", isOn: $rdp.sound)
            FormRow(label: "Shared folder") {
                PathField(path: $rdp.sharedFolder, placeholder: "None", label: "Shared folder") {
                    FolderPicker.choose(startingAt: $0)
                }
            }
        } header: {
            Text("Sharing")
        } footer: {
            FormNote("The server sees the shared folder as a drive, and can read and write in it while connected.")
        }
    }

    /// `fits` offers "Fit to Tab", stored as zero.
    private func zoomPicker(_ title: String, selection: Binding<Int>, steps: [Int], fits: Bool = false) -> some View {
        Picker(title, selection: selection) {
            if fits {
                Text("Fit to Tab").tag(0)
                Divider()
            }
            ForEach(steps, id: \.self) { Text(verbatim: "\($0)%").tag($0) }
            // Set from the tab, to a step this list does not have.
            if !steps.contains(selection.wrappedValue), !(fits && selection.wrappedValue == 0) {
                Text(verbatim: "\(selection.wrappedValue)%").tag(selection.wrappedValue)
            }
        }
    }

    // MARK: - VNC

    /// See `VNCOpening`.
    private var vncAccess: some View {
        Section {
            Toggle(isOn: runsCommandFirst) {
                CaptionedLabel("Run a command over SSH first",
                               "For a computer that keeps screen sharing off until you need it.")
            }
            if vncOpens {
                Picker("Run on", selection: $vncOpeningSession) {
                    if vncOpeningSession == nil { Text("None").tag(UUID?.none) }
                    ForEach(sshSessions, id: \.persistentID) { Text($0.id).tag($0.persistentID) }
                }
                FormRow(label: "Command") {
                    SBTextField(text: $vncOpeningCommand, placeholder: "sudo /usr/local/bin/open-screen",
                                label: "Command", isMono: true)
                }
                FormRow(label: "Ready when it prints") {
                    SBTextField(text: $vncOpeningText, placeholder: "Ready", label: "Ready when it prints", isMono: true)
                }
                if let vncOpeningProblem { FormProblem(vncOpeningProblem) }
            }
        } header: {
            Text("Access")
        } footer: {
            if vncOpens {
                VStack(alignment: .leading, spacing: 6) {
                    FormNote("The command runs in the tab each time you connect, on an SSH connection of its own, and asks there for what it needs, such as a password. Once the text appears the desktop is connected, directly and not over SSH.")
                    FormNote("When you close the tab, \(appName) presses Return in the command, waits for it to end and checks that the port is closed. The command itself has to close access when it ends, and when it loses its terminal.")
                    FormNote("The command is saved as plain text: keep passwords out of it. Exported session files leave it out.")
                }
            }
        }
    }

    private var runsCommandFirst: Binding<Bool> {
        Binding(
            get: { vncOpens },
            set: { new in
                vncOpens = new
                guard new, vncOpeningSession == nil else { return }
                // The same computer's, if there is one. Any other is a choice to
                // make, not one to overlook.
                let address = host.trimmingCharacters(in: .whitespaces)
                vncOpeningSession = sshSessions.first { $0.host.caseInsensitiveCompare(address) == .orderedSame }?.persistentID
            }
        )
    }

    private var sshSessions: [Session] {
        sessionStore.sessions.values.filter { $0.kind == .ssh && $0.persistentID != nil }
            .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    private var vncOpening: VNCOpening? {
        vncOpeningSession.map {
            VNCOpening(sshSessionID: $0, command: vncOpeningCommand.trimmingCharacters(in: .whitespaces),
                       readyText: vncOpeningText.trimmingCharacters(in: .whitespaces))
        }
    }

    private var vncOpeningProblem: String? {
        guard let vncOpening else {
            return sshSessions.isEmpty ? "There is no SSH session to run it on. Save one for that computer first."
                : "Choose the SSH session to run it on."
        }
        guard !jumps.contains(where: { !$0.host.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            return "This does not work with the jump hosts below. Remove one or the other."
        }
        return vncOpening.problem
    }

    private var vncSignIn: some View {
        Section {
            secretRow("Password", text: $password, account: sessionPasswordAccount)
            keychainToggle
            FormChoice(title: "Security", options: VNCOptions.Security.allCases, selection: $vnc.security,
                       label: \.label)
            Toggle("Allow servers without authentication", isOn: $vnc.allowNoAuth)
        } header: {
            Text("Login")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                FormNote("Use the server’s VNC password, or a user and password for Apple Remote Desktop and TLS username logins. Classic VNC passwords use only the first 8 bytes.")
                FormNote(vnc.security == .tls
                    ? "Requires VeNCrypt with an X.509 server certificate, checked by macOS or explicitly trusted here. Anonymous TLS and plain connections are refused."
                    : "Standard VNC screen traffic is unencrypted. Use a trusted network or SSH jump hosts, or choose Require TLS if the server supports X.509 VeNCrypt.")
            }
        }
    }

    private var vncDesktop: some View {
        Section {
            FormChoice(title: "Remote system", options: VNCOptions.Keyboard.allCases, selection: $vnc.keyboard,
                       label: \.label)
            FormChoice(title: "Picture", options: VNCOptions.Quality.allCases, selection: $vnc.quality, label: \.label)
            zoomPicker("Zoom", selection: $vnc.zoom, steps: VNCDesktop.zoomSteps, fits: true)
            Toggle("View only", isOn: $vnc.viewOnly)
            Toggle("Reconnect when the connection drops", isOn: $vnc.autoReconnect)
        } header: {
            Text("Desktop")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                FormNote("Copy, Paste and the other Edit commands are sent with the remote system’s own key: Command on macOS, Control on Windows and Linux.")
                FormNote("Balanced uses full color and moderate compression, Sharp compresses more, and Fast uses fewer colors and compresses less.")
            }
        }
    }

    private var vncClipboard: some View {
        Section("Clipboard") {
            Toggle("Share text", isOn: $vnc.clipboard)
            if vnc.clipboard {
                Toggle("From this Mac to the server", isOn: $vnc.sendClipboard)
                Toggle("From the server to this Mac", isOn: $vnc.receiveClipboard)
            }
        }
    }

    private var vncFiles: some View {
        Section {
            if vnc.fileSSHSessionID == nil || vncFileAccessEnabled {
                Toggle("Browse and transfer files over SSH", isOn: $vncFileAccessEnabled)
            }
            if vncFileAccessEnabled {
                FormRow(label: "SSH host") {
                    AddressFields(host: $vncFileAccess.host, port: $vncFilePort, hostPlaceholder: "Same as VNC host",
                                  portPlaceholder: "22", hostLabel: "SSH host", portLabel: "SSH port")
                }
                FormRow(label: "SSH user") {
                    SBTextField(text: $vncFileAccess.user, placeholder: "Account on the server", label: "SSH user",
                                isMono: true)
                }
                FormChoice(title: "SSH authentication", options: SessionAuth.allCases, selection: $vncFileAccess.auth,
                           label: \.label)
                if vncFileAccess.auth == .key {
                    keyFileRow("SSH key file", path: $vncFileAccess.keyPath)
                    secretRow("SSH key passphrase", text: $vncFilePassphrase, account: vncFilePassphraseAccount)
                } else {
                    secretRow("SSH password", text: $vncFilePassword, account: vncFilePasswordAccount)
                }
            } else if let id = vnc.fileSSHSessionID {
                savedFileAccess(id)
            }
        } header: {
            Text("Files")
        } footer: {
            FormNote(vncFileAccessEnabled
                ? "SSH uses this session’s jump hosts. Leave the host blank if it is the same computer; SSH often has a different user and port from VNC."
                : "The inspector then shows the same computer’s files beside the desktop. VNC and SSH log in separately.")
        }
    }

    /// Sessions from before file access had settings of its own point at a
    /// saved SSH session instead.
    private func savedFileAccess(_ id: UUID) -> some View {
        let linked = sessionStore.sessions.values.first { $0.persistentID == id && $0.kind == .ssh }
        return LabeledContent {
            Button("Copy Settings Here") {
                if let linked {
                    vncFileAccess.host = linked.host
                    vncFilePort = String(linked.port)
                    vncFileAccess.user = linked.user
                    vncFileAccess.auth = linked.auth
                    vncFileAccess.keyPath = linked.keyPath
                }
                vncFileAccessEnabled = true
            }
            .help("Then check the jump hosts and the login before saving")
            Button("Stop Using") { vnc.fileSSHSessionID = nil }
        } label: {
            CaptionedLabel("From the session “\(linked?.id ?? "missing")”", "Files use that session’s SSH settings.")
        }
    }

    // MARK: - S3

    private var s3Identity: UUID? {
        guard let id = editingSessionID, let saved = sessionStore.session(id), saved.kind == .s3,
              saved.host == endpoint.trimmingCharacters(in: .whitespaces),
              saved.user == accessKey.trimmingCharacters(in: .whitespaces) else { return nil }
        return saved.persistentID
    }

    private var s3Address: some View {
        Section {
            FormRow(label: "Endpoint") {
                SBTextField(text: $endpoint, placeholder: "https://storage.example.com", label: "Endpoint", isMono: true)
            }
            FormRow(label: "Region") {
                SBTextField(text: $s3.region, placeholder: "us-east-1", label: "Region", isMono: true)
            }
            FormRow(label: "Bucket") {
                SBTextField(text: $s3.bucket, placeholder: s3.isAnonymous ? "Required" : "All buckets",
                            label: "Bucket", isMono: true)
            }
            FormChoice(title: "Bucket addressing", options: S3Options.Addressing.allCases, selection: $s3.addressing,
                       label: \.rawValue)
        } header: {
            Text("Address")
        } footer: {
            FormNote("Use an HTTPS endpoint without a bucket or path. HTTP is allowed on localhost for testing. If you cannot list buckets, enter the bucket’s name.")
        }
    }

    private var s3SignIn: some View {
        Section {
            Toggle(isOn: Binding(get: { s3.isAnonymous }, set: { s3.anonymous = $0 })) {
                CaptionedLabel("Anonymous access", "Read and download public objects of one bucket.")
            }
            if !s3.isAnonymous {
                FormRow(label: "Access key ID") {
                    SBTextField(text: $accessKey, placeholder: "Required", label: "Access key ID", isMono: true)
                }
                secretRow("Secret access key", text: $s3Secret, placeholder: "Required",
                          account: s3Identity.map(S3Options.secretAccount))
                secretRow("Session token", text: $sessionToken, placeholder: "For temporary credentials",
                          account: s3Identity.map(S3Options.tokenAccount))
            }
        } header: {
            Text("Login")
        } footer: {
            if !s3.isAnonymous { FormNote("The secret key and the token are saved in your Keychain.") }
        }
    }

    // MARK: - Keychain accounts

    /// Named after the session as it is saved; a new session has no account
    /// to show as stored yet.
    private var sessionPasswordAccount: String? {
        editingSessionID.map(SSHLaunch.sessionPasswordAccount)
    }

    private var passphraseAccount: String? {
        let path = keyPath.trimmingCharacters(in: .whitespaces)
        return path.isEmpty ? nil : SSHLaunch.passphraseAccount(forKey: path)
    }

    private var vncFilePasswordAccount: String? {
        editingSessionID.flatMap { sessionStore.session($0)?.persistentID }
            .map(SSHLaunch.vncFilePasswordAccount)
    }

    private var vncFilePassphraseAccount: String? {
        let path = vncFileAccess.keyPath.trimmingCharacters(in: .whitespaces)
        return path.isEmpty ? nil : SSHLaunch.passphraseAccount(forKey: path)
    }

    // MARK: - Jump hosts

    /// A section per hop, in the order they are passed through, then the
    /// whole route and the button that adds the next one.
    @ViewBuilder
    private var jumpHosts: some View {
        ForEach(Array(jumps.enumerated()), id: \.element.id) { index, hop in
            Section {
                hopFields(number: index + 1, hop: binding(for: hop))
            } header: {
                hopHeader(index: index, id: hop.id)
            }
        }
        Section {
            LabeledContent {
                Button("Add Jump Host") { jumps.append(JumpHost(host: "")) }
            } label: {
                Text("Route")
                Text(route)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityLabel(route.replacingOccurrences(of: "→", with: "to"))
            }
        } header: {
            if jumps.isEmpty { Text("Jump Hosts") }
        }
    }

    private var route: String {
        let typed = kind == .s3 ? S3Options.endpoint(endpoint)?.host ?? endpoint : host
        let destination = typed.trimmingCharacters(in: .whitespaces)
        return (["This Mac"] + jumps.map(\.hostPart) + [destination.isEmpty ? "…" : destination])
            .joined(separator: " → ")
    }

    /// By id, not by place: a field being edited writes once more after its
    /// hop was removed, and the place may be another hop's by then.
    private func binding(for hop: JumpHost) -> Binding<JumpHost> {
        Binding(
            get: { jumps.first { $0.id == hop.id } ?? hop },
            set: { new in
                guard let index = jumps.firstIndex(where: { $0.id == hop.id }) else { return }
                jumps[index] = new
            }
        )
    }

    private func hopHeader(index: Int, id: UUID) -> some View {
        HStack(spacing: 0) {
            Text("Jump Host \(index + 1)")
            Spacer(minLength: 0)
            Group {
                moveButton(index: index, by: -1)
                moveButton(index: index, by: 1)
                Button("Remove Jump Host \(index + 1)", systemImage: "trash") {
                    jumps.removeAll { $0.id == id }
                    jumpPasswords[id] = nil
                }
                .help("Remove")
            }
            .borderlessIcons()
        }
    }

    /// Swaps the hop with its neighbour; disabled at either end of the chain.
    private func moveButton(index: Int, by offset: Int) -> some View {
        let target = index + offset
        let direction = offset < 0 ? "Up" : "Down"
        return Button("Move Jump Host \(index + 1) \(direction)", systemImage: offset < 0 ? "arrow.up" : "arrow.down") {
            guard jumps.indices.contains(target) else { return }
            jumps.swapAt(index, target)
        }
        .help("Move \(direction)")
        .disabled(!jumps.indices.contains(target))
    }

    /// The hop's address, then how it authenticates, then whatever that choice
    /// needs. A bastion often takes a different key from the host behind it,
    /// so the chain cannot assume one credential all the way down.
    @ViewBuilder
    private func hopFields(number: Int, hop: Binding<JumpHost>) -> some View {
        FormRow(label: "Host") {
            AddressFields(host: hop.host, port: portBinding(hop), hostPlaceholder: "bastion-01 or a saved session",
                          portPlaceholder: "22", hostLabel: "Host for jump host \(number)",
                          portLabel: "Port for jump host \(number)")
        }
        FormRow(label: "User") {
            SBTextField(text: hop.user, placeholder: "ssh default", label: "User for jump host \(number)", isMono: true)
        }
        FormChoice(title: "Authentication", spokenTitle: "Authentication for jump host \(number)",
                   options: JumpHost.Auth.allCases, selection: hop.auth, label: hopAuthLabel)
        switch hop.wrappedValue.auth {
        case .session:
            EmptyView()
        case .key:
            keyFileRow("Key file", spoken: "Key file for jump host \(number)", path: hop.keyPath)
        case .password:
            secretRow("Password", spoken: "Password for jump host \(number)",
                      text: passwordBinding(for: hop.wrappedValue.id),
                      account: SSHLaunch.hopPasswordAccount(hop.wrappedValue.id))
        }
    }

    /// A remote desktop's or a Telnet server's own login means nothing to
    /// ssh, so there the hop's first choice is ssh's default — or the saved
    /// session's, for a hop named after one — rather than "the same as this
    /// session".
    private func hopAuthLabel(_ auth: JumpHost.Auth) -> String {
        guard auth == .session else { return auth.label }
        return kind.usesSSHAuthentication ? "As Session" : "Default"
    }

    /// Digits only; an empty field means "the default", not port 0.
    private func portBinding(_ hop: Binding<JumpHost>) -> Binding<String> {
        Binding(
            get: { hop.wrappedValue.port.map(String.init) ?? "" },
            set: { hop.wrappedValue.port = Int($0.filter(\.isNumber).prefix(5)) }
        )
    }

    /// Kept out of `jumps` on purpose — see `jumpPasswords`.
    private func passwordBinding(for id: UUID) -> Binding<String> {
        Binding(
            get: { jumpPasswords[id] ?? "" },
            set: { jumpPasswords[id] = $0 }
        )
    }

    // MARK: - In the sidebar

    private var appearance: some View {
        Section("In the Sidebar") {
            FormRow(label: "Icon") { iconPicker }
            // A colored group sets the color of every session in it. The
            // session's own is kept, untouched, for when it moves out.
            if hasGroupColor {
                LabeledContent {
                    HStack(spacing: 6) {
                        Circle().fill((tileColor ?? theme.textSecondary).color).frame(width: 12, height: 12)
                        Text("\(groupName)’s").foregroundStyle(theme.textSecondary.color)
                    }
                } label: {
                    CaptionedLabel("Color", "To give this session its own, move it out of the group.")
                }
            } else {
                FormRow(label: "Color") { ColorSwatchRow(selection: $colorID, inherited: nil) }
            }
            Toggle("Pin to top", isOn: $pinToTop)
        }
    }

    /// A plain `Grid`, not a `LazyVGrid`: in the form window the lazy grid kept
    /// its height but never made its cells, and the icons were simply missing
    /// (an image of the form rendered with `cacheDisplay` showed them, so only
    /// the real window gave it away). Twelve icons gain nothing from laziness.
    private var iconPicker: some View {
        let icons = SessionIcon.allCases
        let perRow = 6
        return Grid(horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(Array(stride(from: 0, to: icons.count, by: perRow)), id: \.self) { start in
                GridRow {
                    ForEach(icons[start..<min(start + perRow, icons.count)]) { iconButton($0) }
                }
            }
        }
    }

    /// The chosen one is filled, as a connected machine's tile is.
    private func iconButton(_ candidate: SessionIcon) -> some View {
        let isOn = candidate == icon
        let tint = tileColor ?? theme.textSecondary
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return Button { icon = candidate } label: {
            Image(systemName: candidate.symbolName)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle((isOn ? tint.onTop : theme.textSecondary).color)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background((isOn ? tint : theme.inset).color, in: shape)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(candidate.label)
        .accessibilityLabel(candidate.label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // MARK: - Buttons

    /// Return connects a session that is new. One being edited it only saves:
    /// reconnecting ends whatever is running in its tabs.
    @ViewBuilder
    private var actions: some View {
        Spacer(minLength: 0)
        Button("Cancel") { close() }
            .keyboardShortcut(.cancelAction)
        if isEditing {
            Button(openTabs.isEmpty ? "Save & Connect" : "Save & Reconnect", action: requestReconnect)
                .disabled(!isValid)
            Button("Save") { save(thenConnect: false) }
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid)
        } else {
            Button("Save") { save(thenConnect: false) }
                .disabled(!isValid)
            Button("Save & Connect", action: requestReconnect)
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid)
        }
    }

    private var isValid: Bool {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty, nameProblem == nil else { return false }
        if kind == .s3 {
            let saved = s3Identity.map(S3Options.secretAccount).map(storedAccounts.contains) ?? false
            return S3Options.endpoint(endpoint.trimmingCharacters(in: .whitespaces)) != nil &&
                (s3.isAnonymous || (!accessKey.trimmingCharacters(in: .whitespaces).isEmpty &&
                (saved || !s3Secret.isEmpty))) && s3.valid
        }
        return !host.trimmingCharacters(in: .whitespaces).isEmpty
            && (!vncFileAccessEnabled || kind != .vnc ||
                ((1...65535).contains(Int(vncFilePort) ?? 0)
                 && !vncFileAccess.user.trimmingCharacters(in: .whitespaces).isEmpty))
            && (!vncOpens || kind != .vnc || vncOpeningProblem == nil)
    }

    // MARK: - Loading and saving

    private func load() {
        guard !didLoad else { return }
        didLoad = true

        switch mode {
        case .create(let parent):
            parentID = parent ?? groupOptions.first?.id
            name = ""
            host = ""
            user = NSUserName()
            kind = .ssh
            port = "22"
            icon = .server
            colorID = nil
            authMode = .password
            keyPath = Session.defaultKeyPath
            jumps = []
            forwards = []

        case .edit(let id):
            guard let session = sessionStore.session(id) else { return }
            name = session.id
            host = session.host
            port = String(session.port)
            user = session.user
            icon = session.icon
            colorID = session.colorID
            parentID = sessionStore.currentGroupID(ofSession: id)
            pinToTop = sessionStore.isPinned(id)
            logs = session.logs
            authMode = session.auth
            keyPath = session.keyPath
            jumps = session.jumps
            forwards = session.forwards
            kind = session.kind
            if session.kind == .s3 {
                s3 = session.s3Options ?? S3Options()
                endpoint = session.host
                accessKey = session.user
                host = ""
                user = NSUserName()
            }
            rdp = session.rdp
            telnetLineEnding = session.telnetLineEnding
            vnc = session.vnc
            if let access = session.vnc.fileAccess {
                vncFileAccess = access
                vncFilePort = String(access.port)
                vncFileAccessEnabled = true
            }
            if let opening = session.vnc.opening {
                vncOpens = true
                vncOpeningSession = sessionStore.sshSession(opening.sshSessionID)?.persistentID
                vncOpeningCommand = opening.command
                vncOpeningText = opening.readyText
            }
            if case .fixed(let width, let height) = session.rdp.display {
                displayChoice = .fixed
                fixedWidth = String(width)
                fixedHeight = String(height)
            }
        }
        refreshStoredAccounts()
    }

    private func refreshStoredAccounts() {
        var accounts = jumps.map { SSHLaunch.hopPasswordAccount($0.id) }
        if let sessionPasswordAccount { accounts.append(sessionPasswordAccount) }
        if let passphraseAccount { accounts.append(passphraseAccount) }
        if let vncFilePasswordAccount { accounts.append(vncFilePasswordAccount) }
        if kind == .vnc, vncFileAccessEnabled, vncFileAccess.auth == .key,
           let vncFilePassphraseAccount { accounts.append(vncFilePassphraseAccount) }
        if let id = s3Identity {
            accounts += [S3Options.secretAccount(id), S3Options.tokenAccount(id)]
        }
        storedAccounts = Set(accounts.filter(KeychainStore.shared.contains))
    }

    /// Writes what was typed; leaves alone what was not. Also keeps the
    /// Keychain in step with a rename and with hops that were removed.
    private func storeSecrets(for sessionID: String, identity: UUID) {
        let keychain = KeychainStore.shared
        if let editingSessionID {
            keychain.move(SSHLaunch.sessionPasswordAccount(editingSessionID),
                          to: SSHLaunch.sessionPasswordAccount(sessionID))
            let kept = Set(jumps.map(\.id))
            for hop in sessionStore.session(editingSessionID)?.jumps ?? [] where !kept.contains(hop.id) {
                keychain.delete(SSHLaunch.hopPasswordAccount(hop.id))
            }
        }
        guard saveToKeychain else { return }

        if kind != .s3, authMode == .password || (!kind.hasTerminal && !kind.usesSSHAuthentication), !password.isEmpty {
            keychain.set(password, for: SSHLaunch.sessionPasswordAccount(sessionID))
        }
        if kind.usesSSHAuthentication, authMode == .key, !passphrase.isEmpty, let passphraseAccount {
            keychain.set(passphrase, for: passphraseAccount)
        }
        if kind == .vnc, vncFileAccessEnabled, vncFileAccess.auth == .password,
           !vncFilePassword.isEmpty {
            keychain.set(vncFilePassword, for: SSHLaunch.vncFilePasswordAccount(identity))
        }
        if kind == .vnc, vncFileAccessEnabled, vncFileAccess.auth == .key,
           !vncFilePassphrase.isEmpty, let vncFilePassphraseAccount {
            keychain.set(vncFilePassphrase, for: vncFilePassphraseAccount)
        }
        for hop in jumps where hop.auth == .password {
            if let secret = jumpPasswords[hop.id], !secret.isEmpty {
                keychain.set(secret, for: SSHLaunch.hopPasswordAccount(hop.id))
            }
        }
    }

    private func save(thenConnect: Bool) {
        guard isValid else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        var session = Session(
            id: trimmedName,
            user: user.trimmingCharacters(in: .whitespaces),
            host: host.trimmingCharacters(in: .whitespaces),
            port: Int(port) ?? kind.defaultPort,
            icon: icon,
            // A remote desktop always logs in with a password.
            auth: kind.usesSSHAuthentication || kind.hasTerminal ? authMode : .password,
            keyPath: keyPath.trimmingCharacters(in: .whitespaces).isEmpty
                ? Session.defaultKeyPath
                : keyPath.trimmingCharacters(in: .whitespaces),
            // Hops with nothing typed in them are dropped rather than saved as
            // blanks the chain summary would have to filter out again.
            jumps: jumps.filter { !$0.host.trimmingCharacters(in: .whitespaces).isEmpty },
            colorID: colorID
        )
        session.kind = kind
        session.persistentID = editingSessionID.flatMap { sessionStore.session($0)?.persistentID } ?? UUID()
        session.logs = kind.hasTerminal && logs
        switch kind {
        case .rdp:
            session.rdp = rdpOptionsToSave
        case .vnc:
            vncFileAccess.port = Int(vncFilePort) ?? 22
            vncFileAccess.host = vncFileAccess.host.trimmingCharacters(in: .whitespaces)
            vncFileAccess.user = vncFileAccess.user.trimmingCharacters(in: .whitespaces)
            vncFileAccess.keyPath = vncFileAccess.keyPath.trimmingCharacters(in: .whitespaces)
            vnc.fileAccess = vncFileAccessEnabled ? vncFileAccess : nil
            if vncFileAccessEnabled { vnc.fileSSHSessionID = nil }
            vnc.opening = vncOpens ? vncOpening : nil
            session.vnc = vnc
        case .ssh:
            session.forwards = forwards
        case .telnet:
            session.telnetLineEnding = telnetLineEnding
        case .sftp:
            break
        case .s3:
            session.host = endpoint.trimmingCharacters(in: .whitespaces)
            session.user = s3.isAnonymous ? "" : accessKey.trimmingCharacters(in: .whitespaces)
            session.port = S3Options.endpoint(session.host)?.port ?? (session.host.hasPrefix("http://") ? 80 : 443)
            session.s3Options = s3
            session.keyPath = ""
        }

        var savedID: String?
        guard let identity = session.persistentID else { return }
        if kind == .s3 {
            let keychain = KeychainStore.shared
            if s3.isAnonymous {
                keychain.delete(S3Options.secretAccount(identity))
                keychain.delete(S3Options.tokenAccount(identity))
            } else {
                if !s3Secret.isEmpty && !keychain.set(s3Secret, for: S3Options.secretAccount(identity)) {
                    keychainFailure = true
                    return
                }
                if !sessionToken.isEmpty {
                    guard keychain.set(sessionToken, for: S3Options.tokenAccount(identity)) else {
                        keychainFailure = true
                        return
                    }
                } else if s3Identity == nil {
                    keychain.delete(S3Options.tokenAccount(identity))
                }
            }
        } else {
            if let editingSessionID, sessionStore.session(editingSessionID)?.kind == .s3 {
                KeychainStore.shared.delete(S3Options.secretAccount(identity))
                KeychainStore.shared.delete(S3Options.tokenAccount(identity))
            }
        }
        storeSecrets(for: trimmedName, identity: identity)
        if let editingSessionID {
            sessionStore.applySessionEdits(originalID: editingSessionID,
                                           updated: session, parentID: parentID)
            connectionStore.renameSession(from: editingSessionID, to: trimmedName)
            applyPin(to: trimmedName)
            sessionStore.selectedID = trimmedName
            savedID = trimmedName
        } else if let created = sessionStore.createSession(session, parentID: parentID) {
            applyPin(to: created)
            sessionStore.selectedID = created
            savedID = created
        }
        if let savedID, kind == .vnc, !thenConnect {
            connectionStore.refreshVNCFileAccess(sessionID: savedID, in: sessionStore)
        }
        close()

        guard thenConnect, let savedID else { return }
        if isEditing {
            connectionStore.reconnect(sessionID: savedID, in: sessionStore)
        } else {
            connectionStore.connect(sessionID: savedID, in: sessionStore, newTab: true)
        }
    }

    /// The display as chosen; a fixed size is held to what RDP servers take.
    private var rdpOptionsToSave: RDPOptions {
        var options = rdp
        options.domain = rdp.domain.trimmingCharacters(in: .whitespaces)
        options.sharedFolder = rdp.sharedFolder.trimmingCharacters(in: .whitespaces)
        switch displayChoice {
        case .fitTab:
            options.display = .fitTab
        case .fixed:
            func size(_ text: String, default value: Int) -> Int {
                min(max(Int(text.filter(\.isNumber).prefix(5)) ?? value, 200), 8192)
            }
            options.display = .fixed(width: size(fixedWidth, default: 1920),
                                     height: size(fixedHeight, default: 1080))
        }
        return options
    }

    private func applyPin(to id: String) {
        if pinToTop != sessionStore.isPinned(id) { sessionStore.togglePin(id) }
    }
}
