import AppKit
import SwiftUI

/// Find in terminal output and scrollback (⌘F).
///
/// SwiftTerm ships a find bar of its own; this one searches every pane that
/// takes broadcast input at once, and counts the matches.
struct FindBar: View {
    @Environment(AppState.self) private var appState
    @Environment(ConnectionStore.self) private var connectionStore
    var theme: Theme
    var terminal: SSHTerminalView

    @FocusState private var fieldFocused: Bool
    @State private var countResult: CountResult?

    private struct CountResult {
        var preview: Preview
        var label: String
    }

    private struct CountRequest: Equatable {
        var preview: Preview
        var step: Int
    }

    private struct Preview: Equatable {
        var query: String
        var caseSensitive: Bool
        var targets: [UUID]
    }

    private var preview: Preview {
        Preview(query: appState.findQuery, caseSensitive: appState.findCaseSensitive,
                targets: connectionStore.terminalSearchTargets.map(\.id))
    }

    private var scopeLabel: String {
        let count = connectionStore.terminalSearchTargets.count
        return count > 1 ? "Find in \(count) terminals" : "Find"
    }

    private var resultLabel: String? {
        if appState.findStatus == .notFound { return "Not found" }
        guard let countResult, countResult.preview == preview else { return nil }
        return countResult.label
    }

    private var resultHelp: String {
        let targets = preview.targets.count
        if targets > 1, case .found(let count) = appState.findStatus {
            return "\(resultLabel ?? "Find") · \(count)/\(targets) terminals"
        }
        return resultLabel ?? scopeLabel
    }

    private var displayedResult: String {
        let targets = preview.targets.count
        if targets > 1, case .found(let count) = appState.findStatus {
            return resultLabel.map { "\(count)/\(targets) · \($0)" } ?? "\(count)/\(targets) terminals"
        }
        return resultLabel ?? ""
    }

    var body: some View {
        @Bindable var appState = appState
        // Broadcast search also shows how many panes have matches.
        let resultWidth: CGFloat = connectionStore.terminalSearchTargets.count > 1 ? 96 : 72

        // The field says "Find" by itself; a magnifying glass beside it took
        // the room that a pane at its narrowest does not have.
        HStack(spacing: 6) {
            TextField(scopeLabel, text: $appState.findQuery)
                .textFieldStyle(.plain)
                // The field and the count share what is left in halves; more
                // than half of a narrow pane's would push the bar out of it.
                .frame(minWidth: 32, idealWidth: 130, maxWidth: 130)
                .focused($fieldFocused)
                .onSubmit {
                    // Return searches up, ⇧Return down; `onSubmit` carries no
                    // event, so the modifier is read from the current one.
                    let down = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
                    find(upward: !down)
                    fieldFocused = true
                }
                .onExitCommand { close() }
                .onChange(of: appState.findQuery) { appState.clearFindResults() }
                .accessibilityLabel(scopeLabel)

            Color.clear
                .frame(minWidth: 24, idealWidth: resultWidth, maxWidth: resultWidth)
                .frame(height: 22)
                .overlay(alignment: .trailing) {
                    Text(displayedResult)
                        .font(.callout.monospacedDigit())
                        .foregroundStyle((appState.findStatus == .notFound ? theme.danger : theme.textSecondary).color)
                        .lineLimit(1)
                        .allowsTightening(true)
                        .minimumScaleFactor(0.75)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(resultHelp)
                .help(resultHelp)

            Toggle("Match case", systemImage: "textformat", isOn: Binding(
                get: { appState.findCaseSensitive },
                set: { appState.findCaseSensitive = $0; appState.clearFindResults() }))
                .toggleStyle(.button)
                // Flat until it is on: a bezel there from the start looked pressed.
                .buttonStyle(.accessoryBar)
                .help("Match case")

            ControlGroup {
                Button("Find Next", systemImage: "chevron.up") { find(upward: true) }
                    .help("Find next — older output (Return, ⌘G)")
                Button("Find Previous", systemImage: "chevron.down") { find(upward: false) }
                    .help("Find previous — newer output (⇧Return, ⇧⌘G)")
            }
            .fixedSize()

            Button("Close", systemImage: "xmark") { close() }
                .borderlessIcons()
                .help("Close (Esc)")
        }
        .labelStyle(.iconOnly)
        .foregroundStyle(theme.text.color)
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 38)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(theme.elevated.color)
                .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(theme.borderStrong.color, lineWidth: 1)
        }
        .task(id: appState.findFocusToken) {
            await Task.yield()
            guard !Task.isCancelled else { return }
            fieldFocused = true
        }
        .task(id: CountRequest(preview: preview, step: appState.findStep)) {
            let request = preview
            guard !request.query.isEmpty else { countResult = nil; return }
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            var revisions: [Int]?
            while !Task.isCancelled {
                let views = connectionStore.terminalSearchTargets.map(\.terminalView)
                let currentRevisions = views.map(\.searchBufferRevision)
                if revisions != currentRevisions, let count = await appState.recountFind(in: views) {
                    revisions = currentRevisions
                    let label = if let current = count.current { "\(current) of \(count.total)" }
                        else { count.total == 1 ? "1 match" : "\(count.total) matches" }
                    countResult = CountResult(preview: request, label: label)
                }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        .task(id: preview) {
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard !Task.isCancelled, appState.isFindOpen, appState.findStatus == .idle else { return }
            appState.previewFind(in: connectionStore.terminalSearchTargets.map(\.terminalView))
        }
    }

    private func find(upward: Bool) {
        appState.find(in: connectionStore.terminalSearchTargets.map(\.terminalView), upward: upward)
    }

    private func close() {
        appState.closeFind()
        terminal.window?.makeFirstResponder(terminal)
    }
}
