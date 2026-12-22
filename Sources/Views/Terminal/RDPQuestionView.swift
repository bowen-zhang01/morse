import SwiftUI

/// What an RDP tab asks while connecting: whether to trust a certificate, or a
/// login.
struct RDPQuestionView: View {
    var desktop: RDPDesktop

    var body: some View {
        if let question = desktop.certificateQuestion {
            QuestionCard { CertificateQuestion(question: question, desktop: desktop) }
        } else if let question = desktop.loginQuestion {
            QuestionCard { LoginQuestion(question: question, desktop: desktop) }
        }
    }
}

private struct CertificateQuestion: View {
    @Environment(\.theme) private var theme
    var question: RDPDesktop.CertificateQuestion
    var desktop: RDPDesktop

    var body: some View {
        QuestionTitle(text: question.changed ? "The server’s certificate has changed" : "Trust this server?",
                      symbol: question.changed ? "exclamationmark.shield.fill" : "lock.shield",
                      isWarning: question.changed)
        Text(explanation)
            .foregroundStyle((question.changed ? theme.danger : theme.textSecondary).color)
            .fixedSize(horizontal: false, vertical: true)
        CertificateDetails(server: "\(question.host):\(question.port)", subject: question.subject,
                           fingerprint: question.fingerprint)
        HStack {
            Spacer(minLength: 0)
            Button("Cancel") { desktop.answerCertificate(trust: false) }
                .keyboardShortcut(.cancelAction)
            trustButton
        }
        .controlSize(.large)
    }

    /// Return trusts a new server, as "yes" would; a changed certificate
    /// takes a click — it is what an interception would look like.
    @ViewBuilder
    private var trustButton: some View {
        let button = Button(question.changed ? "Trust the New Certificate" : "Trust") {
            desktop.answerCertificate(trust: true)
        }
        if question.changed {
            button
        } else {
            button.keyboardShortcut(.defaultAction)
        }
    }

    private var explanation: String {
        if question.changed {
            return "A different certificate was trusted for this server before. It may have been given a new one — or someone may be intercepting the connection. \(question.problem)"
        }
        return "macOS does not trust the certificate this server presented: \(question.problem) Check the fingerprint with whoever runs the server; once trusted, \(appName) remembers it."
    }
}

private struct LoginQuestion: View {
    @Environment(\.theme) private var theme
    var question: RDPDesktop.LoginQuestion
    var desktop: RDPDesktop

    @State private var user = ""
    @State private var domain = ""
    @State private var password = ""
    @State private var save = true
    @State private var didLoad = false

    var body: some View {
        QuestionTitle(text: "Log in to \(question.host)", symbol: "person.badge.key")
        if let problem = question.problem {
            Text(problem).foregroundStyle(theme.danger.color)
        }

        HStack(alignment: .bottom, spacing: 10) {
            FormField(label: "User") {
                SBTextField(text: $user, placeholder: "Administrator")
            }
            FormField(label: "Domain") {
                SBTextField(text: $domain, placeholder: "Optional")
            }
            .frame(width: 130)
        }
        FormField(label: "Password") {
            SBTextField(text: $password, placeholder: "", isSecure: true, focusOnAppear: true)
        }

        HStack {
            if question.canSave { Toggle("Save to Keychain", isOn: $save) }
            Spacer(minLength: 0)
            Button("Cancel") { desktop.answerLogin(nil, save: false) }
                .keyboardShortcut(.cancelAction)
            Button("Log In") {
                desktop.answerLogin(RDPLogin(user: user.trimmingCharacters(in: .whitespaces),
                                             domain: domain.trimmingCharacters(in: .whitespaces),
                                             password: password),
                                    save: question.canSave && save)
            }
            .keyboardShortcut(.defaultAction)
            .disabled(user.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .controlSize(.large)
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            user = question.user
            domain = question.domain
        }
    }
}
