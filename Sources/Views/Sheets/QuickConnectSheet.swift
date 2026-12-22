import SwiftUI

/// Connect to an address without saving it — the "+" in the tab strip, ⌘T,
/// and ⌘K once tabs are open. The first-launch screen has the same field
/// inline; this is it for when that screen is not showing.
struct QuickConnectSheet: View {
    @Environment(\.closeForm) private var close
    @Environment(ConnectionStore.self) private var connectionStore

    @State private var address = ""
    /// Checked as typed, so a mistyped address is caught here rather than as
    /// an error in a new tab.
    private var problem: String? {
        let trimmed = address.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        do {
            _ = try SSHLaunch.parseAddress(trimmed)
            return nil
        } catch {
            return String(describing: error)
        }
    }

    private var canConnect: Bool {
        !address.trimmingCharacters(in: .whitespaces).isEmpty && problem == nil
    }

    var body: some View {
        FormScaffold(width: 480) {
            Section {
                FormRow(label: "Address") {
                    SBTextField(text: $address, placeholder: "user@host:22", label: "Address", isMono: true,
                                focusOnAppear: true)
                        .onSubmit(connect)
                }
            } footer: {
                if let problem {
                    FormProblem(problem)
                } else {
                    FormNote("Opens a tab without adding the machine to the sidebar. Keys, the ssh agent and ~/.ssh/config apply as usual.")
                }
            }
        } actions: {
            Spacer(minLength: 0)
            Button("Cancel") { close() }
                .keyboardShortcut(.cancelAction)
            Button("Connect", action: connect)
                .keyboardShortcut(.defaultAction)
                .disabled(!canConnect)
        }
    }

    private func connect() {
        guard canConnect else { return }
        let target = address.trimmingCharacters(in: .whitespaces)
        close()
        connectionStore.connect(address: target)
    }
}
