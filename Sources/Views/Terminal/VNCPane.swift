import AppKit
import SwiftUI

struct VNCPane: NSViewRepresentable {
    var connection: Connection
    @Bindable var desktop: VNCDesktop
    var theme: Theme
    var font: NSFont
    var optionAsMeta: Bool
    var takesFocus: Bool
    var onFocus: () -> Void
    func makeNSView(context: Context) -> TerminalPane.Container { TerminalPane.Container() }
    func updateNSView(_ container: TerminalPane.Container, context: Context) {
        container.layer?.backgroundColor = theme.terminal.nsColor.cgColor
        container.onFocus = onFocus
        let gainsFocus = takesFocus && !container.takesFocus
        container.takesFocus = takesFocus
        if let ssh = connection.fileAccess, !ssh.isLoggedIn, ssh.state.isRunning {
            // Show SSH authentication in this VNC pane until SFTP is ready.
            TerminalStyle.apply(theme: theme, font: font, to: ssh.terminalView)
            container.inset = NSEdgeInsets(top: 8, left: 12, bottom: 4, right: 4)
            container.mount(ssh.terminalView)
        } else if let ssh = desktop.filesSSH, !ssh.isLoggedIn, ssh.state.isRunning {
            // Host-key and password questions use the usual SSH terminal in
            // this pane, then return to the desktop. No extra tab is created.
            TerminalStyle.apply(theme: theme, font: font, to: ssh.terminalView)
            container.inset = NSEdgeInsets(top: 8, left: 12, bottom: 4, right: 4)
            container.mount(ssh.terminalView)
        } else if desktop.phase == .showing {
            container.inset = NSEdgeInsets()
            container.mount(desktop.viewport)
        } else {
            TerminalStyle.apply(theme: theme, font: font, to: connection.terminalView)
            // The password that a command asks for may have ⌥'s characters in it.
            connection.terminalView.optionAsMetaKey = optionAsMeta
            container.inset = NSEdgeInsets(top: 8, left: 12, bottom: 4, right: 4)
            container.mount(connection.terminalView)
        }
        if gainsFocus { container.focusTerminal() }
    }
}

/// What a VNC tab asks: whether to trust a certificate, a login, a scale — and
/// what went wrong with a copy of files.
struct VNCQuestionView: View {
    @Environment(\.theme) private var theme
    var desktop: VNCDesktop
    @State private var user = ""
    @State private var password = ""
    /// `nil` until somebody chooses.
    @State private var save: Bool?
    @State private var scale = "100"

    var body: some View {
        if let question = desktop.certificateQuestion {
            QuestionCard { certificate(question) }
        } else if let question = desktop.loginQuestion {
            QuestionCard { login(question) }
                .onChange(of: question, initial: true) { _, question in user = question.user; password = "" }
        } else if desktop.asksScale {
            QuestionCard(width: 300) { zoom }
                .onAppear { scale = String(desktop.zoom == 0 ? 100 : desktop.zoom) }
        } else if let error = desktop.fileCopy?.error {
            QuestionCard(width: 400) {
                QuestionTitle(text: "Files could not be copied", symbol: "exclamationmark.triangle.fill", isWarning: true)
                Text(error).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer(minLength: 0)
                    Button("OK") { desktop.dismissFileCopy() }
                        .keyboardShortcut(.defaultAction)
                }
                .controlSize(.large)
            }
        }
    }

    @ViewBuilder
    private func certificate(_ question: RDPDesktop.CertificateQuestion) -> some View {
        QuestionTitle(text: question.changed ? "The VNC server’s certificate has changed" : "Trust this VNC server?",
                      symbol: question.changed ? "exclamationmark.shield.fill" : "lock.shield",
                      isWarning: question.changed)
        Text(question.problem)
            .foregroundStyle(theme.danger.color)
            .fixedSize(horizontal: false, vertical: true)
        CertificateDetails(server: "\(question.host):\(question.port)", subject: question.subject,
                           fingerprint: question.fingerprint)
        Text(question.changed
             ? "A different certificate was trusted before. Check the new fingerprint with the server administrator before continuing."
             : "Check the fingerprint with the server administrator. \(appName) remembers certificates you trust.")
            .font(.callout)
            .foregroundStyle(theme.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
        HStack {
            Spacer(minLength: 0)
            Button("Cancel") { desktop.answerCertificate(trust: false) }.keyboardShortcut(.cancelAction)
            // No default button: trusting takes a click.
            Button(question.changed ? "Trust the New Certificate" : "Trust") { desktop.answerCertificate(trust: true) }
        }
        .controlSize(.large)
    }

    @ViewBuilder
    private func login(_ question: VNCDesktop.LoginQuestion) -> some View {
        QuestionTitle(text: "Log in to \(question.host)", symbol: "person.badge.key")
        if let problem = question.problem {
            Text(problem).foregroundStyle(theme.danger.color)
        }
        // A Mac's Screen Sharing (ARD) and TLS logins with a name need one;
        // VNC's own password has none.
        FormField(label: "User") {
            SBTextField(text: $user, placeholder: "Only for a Mac, or if the server asks")
        }
        FormField(label: "Password") {
            SBTextField(text: $password, placeholder: "", isSecure: true, focusOnAppear: true)
        }
        let saves = save ?? question.savesByDefault
        HStack {
            if question.canSave { Toggle("Save to Keychain", isOn: Binding { saves } set: { save = $0 }) }
            Spacer(minLength: 0)
            Button("Cancel") { desktop.cancelLogin() }.keyboardShortcut(.cancelAction)
            Button("Log In") {
                desktop.answerLogin(user: user.trimmingCharacters(in: .whitespaces), password: password,
                                    save: question.canSave && saves)
            }
            .keyboardShortcut(.defaultAction)
            .disabled(password.isEmpty)
        }
        .controlSize(.large)
    }

    @ViewBuilder
    private var zoom: some View {
        let value = Int(scale).flatMap { (25...400).contains($0) ? $0 : nil }
        FormField(label: "Desktop scale (25–400%)") {
            SBTextField(text: $scale, placeholder: "100", focusOnAppear: true)
        }
        HStack {
            Spacer(minLength: 0)
            Button("Cancel") { desktop.asksScale = false }.keyboardShortcut(.cancelAction)
            Button("Apply") {
                if let value { desktop.setZoom(value) }
                desktop.asksScale = false
            }
            .keyboardShortcut(.defaultAction)
            .disabled(value == nil)
        }
        .controlSize(.large)
    }
}
