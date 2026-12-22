import SwiftUI

struct S3VersionsWindow: View {
    private typealias Version = S3Client.Version
    let path: String
    let deletedOnly: Bool
    let browser: FileBrowser
    let theme: Theme
    @Environment(\.closeForm) private var dismiss
    @State private var opened: String?
    @State private var entries: [Version] = []
    @State private var cursor: S3Client.VersionCursor?
    @State private var visited = Set<S3Client.VersionCursor>()
    @State private var request = UUID()
    @State private var busy = true
    @State private var failure: String?
    @State private var confirming: Version?
    @State private var restoring: Version?
    @State private var hovered: Data?

    private var storage: S3Client? { browser.transferClient as? S3Client }
    private var listingDeleted: Bool { deletedOnly && opened == nil }
    private var location: String { opened ?? path }
    private var latest: Version? { entries.first(where: \.latest) }
    private var showsRestoreColumn: Bool {
        !browser.isReadOnly && latest != nil && entries.contains { !$0.latest && !$0.deleted }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if opened != nil {
                    Button("Back to Deleted Objects", systemImage: "chevron.left") { opened = nil; refresh() }
                        .help("Back to Deleted Objects")
                        .disabled(busy)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(listingDeleted ? "In this folder and its subfolders" : "Versions of one object")
                        .font(.headline)
                    Text(location)
                        .font(.callout.monospaced())
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1).truncationMode(.middle).help(location)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("Refresh", systemImage: "arrow.clockwise") { refresh() }
                    .help("Refresh")
                    .disabled(busy)
            }
            .borderlessIcons()
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Divider()
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(entries) { entry in
                        if listingDeleted { deletedRow(entry) }
                        else { versionRow(entry) }
                    }
                    if cursor != nil, !busy {
                        Button("Load More") {
                            busy = true
                            request = UUID()
                        }
                        .padding(.vertical, 8)
                    }
                }
                .padding(10)
            }
            .id(location)
            .frame(height: 300)
            .overlay {
                if entries.isEmpty && cursor == nil && !busy && failure == nil {
                    EmptyNotice(listingDeleted ? "No Deleted Objects" : "No Versions",
                                symbol: listingDeleted ? "trash" : "clock.arrow.circlepath",
                                detail: listingDeleted ? "Nothing in this folder has been deleted."
                                                       : "The server keeps none for this object.")
                }
            }
            Divider()
            HStack(spacing: 12) {
                if let failure { FormProblem(failure).lineLimit(3).help(failure) } else { FormNote(footer) }
                Button("Done") { dismiss() }
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 590)
        .foregroundStyle(theme.text.color)
        .task(id: request) { await load() }
        .alert("Restore this version?", isPresented: Binding(
            get: { confirming != nil }, set: { if !$0 { confirming = nil } }
        ), presenting: confirming) { version in
            Button("Cancel", role: .cancel) {}
            Button("Restore") {
                busy = true
                restoring = version
                request = UUID()
            }
        } message: { version in
            Text("Make the version from \(date(version)) current for \(location)? S3 will keep the existing versions.\n\nVersion ID  \(version.versionID)")
        }
    }

    private var footer: String {
        if restoring != nil { return "Restoring…" }
        if listingDeleted { return "Open an object to view its previous versions." }
        if entries.count == 1, latest?.versionID == "null" { return "Only the unversioned object is available." }
        return "Restore creates a new version and keeps the previous ones."
    }

    private func date(_ entry: Version) -> String {
        entry.modified.formatted(date: .abbreviated, time: .standard)
    }

    private func deletedRow(_ entry: Version) -> some View {
        Button {
            guard let storage, let folder = try? storage.resolve(path) else { return }
            let candidate = (storage.showsBuckets ? "/" + folder.bucket : "") + "/" + entry.key
            guard let target = try? storage.object(candidate), target.key.utf8.elementsEqual(entry.key.utf8) else {
                failure = "\(appName) cannot open this S3 key."
                return
            }
            opened = candidate
            refresh()
        } label: {
            HStack {
                Image(systemName: "doc").foregroundStyle(theme.textSecondary.color)
                Text(entry.key).lineLimit(1).truncationMode(.middle).help(entry.key)
                Spacer()
                Text(date(entry)).foregroundStyle(theme.textSecondary.color)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(theme.textSecondary.color)
            }
            .padding(10)
            .background((hovered == entry.id ? theme.selectedFill : Color.clear),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .onHover { inside in hovered = inside ? entry.id : nil }
    }

    private func versionRow(_ entry: Version) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(date(entry)).fontWeight(.medium)
                    if entry.deleted {
                        Text(entry.latest ? "Deleted" : "Delete marker")
                    } else {
                        Text(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
                        if entry.latest { Label("Current", systemImage: "checkmark.circle.fill").imageScale(.small) }
                    }
                }
                if entry.versionID != "null" {
                    HStack(spacing: 4) {
                        Text(entry.versionID).font(.subheadline.monospaced()).lineLimit(1)
                            .truncationMode(.middle).textSelection(.enabled).help(entry.versionID)
                        CopyButton(value: entry.versionID, label: "Copy Version ID")
                    }
                    .foregroundStyle(theme.textSecondary.color)
                }
            }
            Spacer(minLength: 0)
            if !entry.deleted {
                Button("Download to Downloads", systemImage: "arrow.down.to.line") {
                    do {
                        guard let storage else { throw SFTPError.notReady }
                        browser.download(try storage.versionFile(entry, in: location))
                        dismiss()
                    } catch { failure = String(describing: error) }
                }
                .borderlessIcons()
                .help("Download to Downloads")
                .disabled(busy)
                if showsRestoreColumn {
                    Button("Restore…") { confirming = entry }
                        .disabled(busy || entry.latest)
                        .opacity(entry.latest ? 0 : 1)
                        .accessibilityHidden(entry.latest)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(entry.latest ? theme.inset.color : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func refresh() {
        busy = true
        entries = []
        cursor = nil
        visited = []
        request = UUID()
    }

    private func load() async {
        let token = request
        failure = nil
        defer { if token == request { busy = false; restoring = nil } }
        do {
            guard let storage else { throw SFTPError.notReady }
            if let restoring, let latest {
                try await storage.restore(restoring, at: location, current: latest)
                browser.refresh()
                cursor = nil
                visited = []
                entries = []
            }
            let page = try await storage.versions(at: location, deletedOnly: listingDeleted, after: cursor)
            guard !Task.isCancelled, token == request else { return }
            if let next = page.next, !visited.insert(next).inserted {
                cursor = nil
                throw SFTPError.failed("The server repeated a page. Refresh and retry.")
            }
            cursor = page.next
            var seen = Set(entries.map(\.id))
            entries.append(contentsOf: page.entries.filter { seen.insert($0.id).inserted })
            entries.sort {
                if $0.latest != $1.latest { return $0.latest }
                return $0.modified > $1.modified
            }
        } catch {
            guard !Task.isCancelled, token == request else { return }
            failure = (error as? SFTPError)?.description ?? error.localizedDescription
        }
    }
}
