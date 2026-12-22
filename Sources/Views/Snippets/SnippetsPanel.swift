import SwiftUI
import UniformTypeIdentifiers

/// The inspector's Snippets page: commands to send to the tab in front with a
/// double-click — and, with broadcast input on, to every pane.
struct SnippetsPanel: View {
    @Environment(\.theme) private var theme
    @Environment(SnippetStore.self) private var snippets
    @Environment(ConnectionStore.self) private var connectionStore
    @Environment(AppState.self) private var appState

    @State private var selection: UUID?
    @State private var deleting: Snippet?

    var body: some View {
        VStack(spacing: 8) {
            header
            if snippets.snippets.isEmpty {
                empty
            } else {
                list
            }
        }
        .alert("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        )) {
            Button("Delete", role: .destructive) {
                if let deleting { snippets.delete(deleting.id) }
                deleting = nil
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(target.map { "Sends to \($0)" } ?? "No terminal to send to")
                .font(.subheadline)
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Group {
                // Beside the double-click, which nothing on screen gives away.
                Button("Send Snippet", systemImage: "return") {
                    if let selected { send(selected) }
                }
                .help("Send the selected snippet to the terminal")
                .disabled(selected == nil || connectionStore.snippetTarget == nil)
                Button("New Snippet…", systemImage: "plus") { appState.route = .snippet(id: nil) }
                    .help("New Snippet")
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.accessoryBar)
        }
        .padding(.leading, 4)
    }

    private var selected: Snippet? { snippets.snippets.first { $0.id == selection } }

    /// Where a double-click goes, as the header says it.
    private var target: String? {
        guard let tab = connectionStore.snippetTarget else { return nil }
        if connectionStore.isBroadcasting && connectionStore.canBroadcast {
            let panes = (0..<connectionStore.layout.paneCount).filter { connectionStore.receivesBroadcast(pane: $0) }.count
            return "\(tab.title) and \(max(panes - 1, 0)) more"
        }
        return tab.title
    }

    private var empty: some View {
        EmptyNotice("No Snippets", symbol: "text.badge.plus",
                    detail: "Save the commands you type often. Double-click one to send it to the terminal in front.") {
            Button("New Snippet…") { appState.route = .snippet(id: nil) }
        }
    }

    private var list: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(Array(snippets.snippets.enumerated()), id: \.element.id) { index, snippet in
                    row(snippet, at: index)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ThinScroller(isDark: theme.isDark, alwaysVisible: true))
        }
        .frame(maxHeight: .infinity)
        .contextMenu {
            Button("New Snippet…") { appState.route = .snippet(id: nil) }
        }
    }

    private func row(_ snippet: Snippet, at index: Int) -> some View {
        SnippetRow(snippet: snippet, isSelected: selection == snippet.id, theme: theme)
            .overlay(ContextClickDetector { selection = snippet.id })
            // Both taps, simultaneously: selection must not wait out the
            // double-click interval (see CLAUDE.md, the 357 ms lesson).
            .onTapGesture(count: 2) { send(snippet) }
            .simultaneousGesture(TapGesture().onEnded { selection = snippet.id })
            .onDrag { NSItemProvider(object: snippet.id.uuidString as NSString) }
            .onDrop(of: [.text], isTargeted: nil) { providers in
                guard let provider = providers.first else { return false }
                _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                    guard let text = object as? String, let id = UUID(uuidString: text) else { return }
                    Task { @MainActor in snippets.move(id, to: index) }
                }
                return true
            }
            .accessibilityElement(children: .combine)
            .accessibilityAction { selection = snippet.id }
            .accessibilityAction(named: "Send") { send(snippet) }
            .contextMenu {
                Button("Send") { send(snippet) }
                    .disabled(connectionStore.snippetTarget == nil)
                Button("Edit…") { appState.route = .snippet(id: snippet.id) }
                Button("Duplicate") { selection = snippets.duplicate(snippet.id)?.id }
                Divider()
                Button("Delete…", role: .destructive) { deleting = snippet }
            }
    }

    private func send(_ snippet: Snippet) {
        selection = snippet.id
        connectionStore.send(snippet)
    }
}

private struct SnippetRow: View {
    var snippet: Snippet
    var isSelected: Bool
    var theme: Theme

    // Clicking a snippet leaves the keyboard where it is, in the terminal the
    // snippet is for.
    private var colors: Theme { isSelected ? theme.selectedRow(hasKeyboard: false) : theme }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(snippet.name)
                    .foregroundStyle(colors.text.color)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !snippet.pressReturn {
                    // Left on the prompt, to finish by hand.
                    Image(systemName: "text.cursor")
                        .imageScale(.small)
                        .foregroundStyle(colors.textSecondary.color)
                        .help("Sent without Return")
                }
            }
            Text(snippet.firstLine)
                .font(.subheadline.monospaced())
                .foregroundStyle(colors.textSecondary.color)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(RowSelection(isSelected: isSelected, hasKeyboard: false))
        .contentShape(Rectangle())
        .help(snippet.text)
    }
}
