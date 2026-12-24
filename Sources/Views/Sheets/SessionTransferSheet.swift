import SwiftUI
import UniformTypeIdentifiers

struct SessionTransferSheet: View {
    static let fileType = UTType(exportedAs: SessionArchive.format, conformingTo: .json)
    enum Mode {
        case export(groupID: String?), importFile(groupID: String?)
        var id: String {
            switch self {
            case .export(let id): "export:\(id ?? "all")"
            case .importFile(let id): "import:\(id ?? "top")"
            }
        }
        var title: String { isExport ? "Export Sessions" : "Import Sessions" }
        var isExport: Bool { if case .export = self { return true }; return false }
    }
    var mode: Mode
    @Environment(\.theme) private var theme
    @Environment(\.closeForm) private var close
    @Environment(SessionStore.self) private var store

    @State private var groupID: String?
    @State private var keepFolders = true
    @State private var includePasswords = false
    @State private var password = ""
    @State private var confirmation = ""
    @State private var conflict = SessionTransfer.Conflict.keepBoth
    @State private var fileName = ""
    @State private var fileData: Data?
    @State private var encrypted = false
    @State private var contents: SessionArchive.Contents?
    @State private var busy = false
    @State private var problem: String?
    @State private var result: String?

    private var snapshot: SessionSnapshot { SessionTransfer.exportSnapshot(store.snapshot, groupID: groupID) }
    private var plan: SessionTransfer.Plan? {
        guard let contents else { return nil }
        return try? SessionTransfer.plan(contents, into: store.snapshot, conflict: conflict,
                                         destinationGroupID: groupID, keepFolders: keepFolders)
    }
    private var ready: Bool {
        if busy || result != nil { return false }
        if mode.isExport { return !snapshot.sessions.isEmpty && (!includePasswords || (!password.isEmpty && password == confirmation)) }
        return contents != nil && (plan?.added.isEmpty == false)
    }

    var body: some View {
        FormScaffold(width: 580, height: 560) {
            Group {
                if mode.isExport { exportOptions } else { importOptions }
            }
            .disabled(busy || result != nil)
            if busy || problem != nil || result != nil {
                Section {
                    if busy { ProgressView().controlSize(.small).frame(maxWidth: .infinity) }
                    if let problem { FormProblem(problem) }
                    if let result {
                        Label(result, systemImage: "checkmark.circle.fill").textSelection(.enabled)
                    }
                }
            }
        } actions: {
            Spacer(minLength: 0)
            Button(result == nil ? "Cancel" : "Done") { close() }
                .keyboardShortcut(.cancelAction)
                .disabled(busy)
            if result == nil {
                Button(mode.isExport ? "Export…" : "Import") {
                    if mode.isExport { chooseDestination() } else { importSessions() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!ready)
            }
        }
        .background(TransferWorkGuard(isWorking: busy))
        .onAppear {
            switch mode {
            case .export(let id), .importFile(let id): groupID = id
            }
        }
    }

    @ViewBuilder
    private var exportOptions: some View {
        Section {
            Picker("Sessions", selection: $groupID) {
                Text("All Sessions").tag(String?.none)
                Divider()
                ForEach(store.groupOptions(), id: \.id) { group in
                    Text(String(repeating: "    ", count: group.depth) + group.name).tag(Optional(group.id))
                }
            }
            ValueRow("In the file", Self.counted(snapshot.sessions.count, "session"))
        } footer: {
            FormNote("Folders, colors, jump hosts and tunnels are included, and sessions from other folders that serve as jump hosts. Private-key files, ssh config and shared folders are not copied: their paths are kept, so check them on the other Mac. Commands that open a VNC desktop are left out as well.")
        }
        Section {
            Toggle("Include saved passwords and key passphrases", isOn: $includePasswords)
            if includePasswords {
                passwordRow("File password", text: $password)
                passwordRow("Confirm password", text: $confirmation)
                if !confirmation.isEmpty && confirmation != password { FormProblem("The passwords do not match.") }
            }
        } footer: {
            FormNote(includePasswords
                ? "The whole file is encrypted. Keep its password: it cannot be recovered. macOS may ask you to allow access to saved passwords."
                : "Saved passwords are left out, and asked for on the other Mac when connecting. The file still has server addresses and user names in it.")
        }
    }

    @ViewBuilder
    private var importOptions: some View {
        Section {
            LabeledContent {
                Button("Choose File…", action: chooseSource)
            } label: {
                Text(fileName.isEmpty ? "File" : fileName).lineLimit(1).truncationMode(.middle)
                if let contents {
                    Text(Self.counted(contents.snapshot.sessions.count, "session") + ", "
                         + Self.counted(contents.credentials.count, "saved password"))
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            if encrypted && contents == nil {
                FormRow(label: "File password") {
                    SBTextField(text: $password, placeholder: "Required", label: "File password", isSecure: true)
                    Button("Unlock", action: unlock).disabled(password.isEmpty)
                }
            }
        }
        Section {
            Picker("Import into", selection: $groupID) {
                Text("Top Level").tag(String?.none)
                Divider()
                ForEach(store.groupOptions(), id: \.id) { group in
                    Text(store.groupPath(group.id).joined(separator: " / ")).tag(Optional(group.id))
                }
            }
            if groupID != nil {
                Toggle(isOn: $keepFolders) {
                    CaptionedLabel("Keep folders from file",
                                   keepFolders ? "They are added inside the chosen group."
                                               : "Every session is added to the chosen group itself.")
                }
            }
            if contents != nil {
                Picker("If a session already exists", selection: $conflict) {
                    ForEach(SessionTransfer.Conflict.allCases) { Text($0.label).tag($0) }
                }
            }
        }
        if let contents { review(contents) } else { nothingToReview }
    }

    /// The place where the review will be, so that the first thing the form
    /// says is that there is one.
    private var nothingToReview: some View {
        Section("What Will Change") {
            EmptyNotice(encrypted ? "File Is Encrypted" : "No File Chosen", symbol: encrypted ? "lock.doc" : "doc",
                        detail: encrypted
                            ? "Enter its password to see what it adds."
                            : "Choose a file exported from \(appName) to see what it adds. Nothing changes until you import it.")
            .frame(maxWidth: .infinity, minHeight: 220)
        }
    }

    /// What pressing Import will do, before anything is added.
    private func review(_ contents: SessionArchive.Contents) -> some View {
        Section {
            if let plan {
                ValueRow("Added", plan.added.count.formatted())
                ValueRow("Renamed", plan.renamed.count.formatted())
                ValueRow("Skipped", plan.skipped.formatted())
                ForEach(plan.added.prefix(12)) { session in
                    LabeledContent {
                        Text(session.host)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(theme.textSecondary.color)
                    } label: {
                        CaptionedLabel(session.id, session.kind.label).lineLimit(1)
                    }
                }
                if plan.added.count > 12 { FormNote("And \(plan.added.count - 12) more.") }
            } else {
                FormProblem(planningProblem)
            }
            if contents.snapshot.sessions.isEmpty {
                FormNote("There are no sessions in the file that this version of \(appName) can import.")
            }
            if contents.unsupportedCount > 0 {
                FormNote("Left out with their saved passwords: \(Self.counted(contents.unsupportedCount, "session")) of types this version does not know (\(contents.unsupportedTypes.joined(separator: ", "))).")
            }
        } header: {
            Text("What Will Change")
        } footer: {
            FormNote("Existing sessions and passwords are kept. A session is also skipped if it needs a jump host that is. Imported passwords go into this Mac’s Keychain; key files and shared folders may need new paths. Nothing is connected.")
        }
    }

    private static func counted(_ number: Int, _ noun: String) -> String {
        number == 1 ? "1 \(noun)" : "\(number) \(noun)s"
    }

    private var planningProblem: String {
        guard let contents else { return "" }
        do {
            _ = try SessionTransfer.plan(contents, into: store.snapshot, conflict: conflict,
                                         destinationGroupID: groupID, keepFolders: keepFolders)
            return ""
        }
        catch { return error.localizedDescription }
    }

    private func passwordRow(_ label: String, text: Binding<String>) -> some View {
        FormRow(label: label) { SBTextField(text: text, placeholder: "Required", label: label, isSecure: true) }
    }

    private func chooseSource() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [Self.fileType, .json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            fileName = url.lastPathComponent
            contents = nil; fileData = nil; encrypted = false; password = ""; problem = nil; busy = true
            Task { @MainActor in
                defer { busy = false }
                do {
                    let data = try await BlockingWork.run { try SessionArchive.read(from: url) }
                    encrypted = try SessionArchive.isEncrypted(data)
                    fileData = data
                    if !encrypted { contents = try SessionArchive.decode(data) }
                } catch { problem = error.localizedDescription }
            }
        }
    }

    private func unlock() {
        guard let fileData else { return }
        let password = password
        busy = true; problem = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                contents = try await BlockingWork.run { try SessionArchive.decode(fileData, password: password) }
                self.password = ""
            } catch { problem = error.localizedDescription }
        }
    }

    private func chooseDestination() {
        guard let window = NSApp.keyWindow else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [Self.fileType]
        panel.nameFieldStringValue = "\(appName) sessions.termstead"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            let snapshot = snapshot
            let include = includePasswords
            let password = include ? password : nil
            busy = true; problem = nil
            Task { @MainActor in
                defer { busy = false }
                do {
                    try await BlockingWork.run {
                        let credentials = include ? try SessionTransfer.credentials(for: snapshot, using: KeychainStore.shared) : []
                        let data = try SessionArchive.encode(SessionArchive.document(snapshot, credentials: credentials), password: password)
                        try SessionArchive.write(data, to: url)
                    }
                    self.password = ""; confirmation = ""
                    result = "Exported \(Self.counted(snapshot.sessions.count, "session")) to \(url.lastPathComponent)."
                } catch { problem = error.localizedDescription }
            }
        }
    }

    private func importSessions() {
        guard let contents else { return }
        busy = true; problem = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                let (plan, saved) = try await SessionTransfer.importSessions(contents, into: store, conflict: conflict,
                    destinationGroupID: groupID, keepFolders: keepFolders)
                self.contents = nil; fileData = nil
                result = "Imported \(Self.counted(plan.added.count, "session")) and saved \(Self.counted(saved, "password")) to the Keychain."
                    + (plan.skipped == 0 ? "" : " Skipped \(Self.counted(plan.skipped, "session")) already here, or that needed one left out.")
            } catch { problem = error.localizedDescription }
        }
    }
}

/// Keep a transfer's model and Keychain commit together, even if Escape or
/// the titlebar's close button is pressed while Keychain is answering.
private struct TransferWorkGuard: NSViewRepresentable {
    var isWorking: Bool
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ nsView: Probe, context: Context) {
        nsView.isWorking = isWorking
        nsView.updateWindow()
    }
    final class Probe: NSView {
        var isWorking = false
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); updateWindow() }
        func updateWindow() {
            guard let window = window as? FormWindow else { return }
            window.isWorking = isWorking
            window.standardWindowButton(.closeButton)?.isEnabled = !isWorking
        }
    }
}
