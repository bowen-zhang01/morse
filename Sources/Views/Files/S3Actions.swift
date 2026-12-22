import SwiftUI

struct NewBucketSheet: View {
    let browser: FileBrowser
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var region: String
    @State private var creating = false
    @State private var failure: String?
    @FocusState private var focused: Bool

    init(browser: FileBrowser) {
        self.browser = browser
        _region = State(initialValue: (browser.client as? S3Client)?.signer.options.region ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("New Bucket", systemImage: "externaldrive.badge.plus").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Bucket name")
                    TextField("my-bucket", text: $name)
                        .focused($focused)
                        .accessibilityLabel("Bucket name")
                }
                GridRow {
                    Text("Region")
                    TextField("Region", text: $region)
                }
            }
            .disabled(creating)
            Text("Use 3–63 lowercase letters, digits, dots or hyphens. Choose a region supported by this endpoint.")
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
            if let failure {
                FormProblem(failure)
            }
            HStack {
                if creating { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(creating)
                Button("Create") { creating = true }
                    .keyboardShortcut(.defaultAction)
                    .disabled(creating || !S3Client.validNewBucket(name) || !S3Options(region: region).valid ||
                              browser.transferClient == nil)
            }
        }
        .padding(22)
        .frame(width: 400)
        .interactiveDismissDisabled(creating)
        .onAppear { focused = true }
        .task(id: creating) {
            guard creating else { return }
            defer { creating = false }
            let revision = browser.sourceRevision
            do {
                guard browser.atBucketList, let storage = browser.transferClient as? S3Client else {
                    throw SFTPError.notReady
                }
                try await storage.createBucket(named: name, region: region)
                guard revision == browser.sourceRevision, !Task.isCancelled else { return }
                if browser.atBucketList {
                    await browser.load("/")
                    if let bucket = browser.files.first(where: { $0.name == name }) { browser.select(bucket) }
                }
                dismiss()
            } catch {
                failure = (error as? SFTPError)?.description ?? error.localizedDescription
            }
        }
    }
}

struct S3DeletionSheet: View {
    let browser: FileBrowser
    let request: S3Deletion
    @Environment(\.theme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var approved = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Delete from S3").font(.headline)
            Text(request.location).font(.system(.body, design: .monospaced))
                .lineLimit(2).truncationMode(.middle).help(request.location)
            switch request.phase {
            case .scanning:
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Checking subfolders · \(request.count) objects found")
                }
            case .review:
                if request.files.count > 1 {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(request.files) { file in
                                Label(file.name, systemImage: file.kind == .directory ? "folder" : "doc")
                                    .lineLimit(1).truncationMode(.middle).help(file.path)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(height: min(CGFloat(request.files.count) * 22, 100))
                }
                Text(request.count == 1 ? "Delete 1 object?" : "Delete \(request.count) objects?")
                    .font(.headline)
                if request.markers > 0 {
                    Text("Files  \(request.count - request.markers)     Folder markers  \(request.markers)")
                        .foregroundStyle(theme.textSecondary.color)
                }
                Text("This includes hidden files and all subfolders. \(appName) can’t undo this action.")
                    .fixedSize(horizontal: false, vertical: true)
            case .deleting, .finished:
                ProgressView("Deleted \(request.removed) of \(request.count)",
                             value: Double(request.removed), total: Double(request.count))
            case .failed(let reason):
                FormProblem(reason)
            }
            HStack {
                Spacer()
                switch request.phase {
                case .scanning, .review:
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    if request.phase == .review {
                        Button("Delete", role: .destructive) { approved = true }.disabled(approved)
                    }
                case .deleting, .finished:
                    Button(request.stopping ? "Stopping…" : "Stop") { request.stop() }
                        .disabled(request.stopping || request.phase == .finished)
                case .failed:
                    Button("OK") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 400)
        .interactiveDismissDisabled()
        .task(id: approved) {
            if approved {
                await request.confirm(in: browser)
                if request.phase == .finished { dismiss() }
            } else {
                await request.prepare(in: browser)
            }
        }
    }
}

struct S3PropertyRows: View {
    let file: RemoteFile
    let storage: S3Client
    let theme: Theme
    @State private var details: S3Client.Properties?
    @State private var failure: String?

    var body: some View {
        Section {
            if let details {
                if let type = details.contentType { ValueRow("Content type", type) }
                if let value = details.storageClass { ValueRow("Storage class", value) }
                if let value = details.encryption { ValueRow("Encryption", value) }
                if let version = details.versionID { CopyableRow(label: "Version ID", value: version) }
            } else if let failure {
                Text(failure)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                LabeledContent("Reading the object’s details…") { ProgressView().controlSize(.small) }
            }
        }
        .task(id: file.path) {
            do {
                details = try await storage.properties(for: file)
            } catch {
                if !Task.isCancelled {
                    failure = (error as? SFTPError)?.description ?? "Unable to load additional properties."
                }
            }
        }
        if let details, !details.metadata.isEmpty {
            Section("Metadata") {
                ForEach(details.metadata.keys.sorted(), id: \.self) { key in
                    CopyableRow(label: key, value: details.metadata[key] ?? "")
                }
            }
        }
    }
}
