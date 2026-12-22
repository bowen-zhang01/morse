import AppKit
import SwiftUI

/// What every form window is made of: a grouped form that scrolls, and under
/// it the buttons, always in reach.
struct FormScaffold<Fields: View, Actions: View>: View {
    var width: CGFloat = 560
    /// As tall as its fields when `nil`.
    var height: CGFloat?
    @ViewBuilder var fields: Fields
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            Form { fields }
                .formStyle(.grouped)
                .fixedSize(horizontal: false, vertical: height == nil)
            Divider()
            HStack(spacing: 8) { actions }
                .controlSize(.large)
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
        }
        .frame(width: width, height: height)
    }
}

/// A row of a form: what it is on the left, its control on the right. The
/// controls share one width, so the fields line up down the form.
struct FormRow<Content: View>: View {
    var label: String
    var width: CGFloat? = FormMetrics.controlWidth
    @ViewBuilder var content: Content

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) { content }
                .frame(width: width, alignment: .leading)
        } label: {
            Text(label)
        }
    }
}

/// A row that only tells something: its name, and its value at the other end.
/// `LabeledContent(_:value:)` with the app's secondary text for the value: the
/// form's own is 3.9:1 on a light one.
struct ValueRow: View {
    @Environment(\.theme) private var theme
    private let label: String
    private let value: String

    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }

    var body: some View {
        LabeledContent(label) { Text(value).foregroundStyle(theme.textSecondary.color) }
    }
}

/// A row's label with a line under it on what it does, for a form to set: the
/// first text is the row's name and the second its caption.
struct CaptionedLabel: View {
    @Environment(\.theme) private var theme
    private let title: String
    private let caption: String

    init(_ title: String, _ caption: String) {
        self.title = title
        self.caption = caption
    }

    var body: some View {
        Text(title)
        Text(caption).foregroundStyle(theme.textSecondary.color)
    }
}

enum FormMetrics {
    static let controlWidth: CGFloat = 330
    static let portWidth: CGFloat = 64
}

/// One choice of a few, as a segmented control across a row's control width.
struct FormChoice<Option: Identifiable & Hashable>: View {
    var title: String
    /// What VoiceOver calls it, where the title alone could be any of several.
    var spokenTitle: String?
    var options: [Option]
    @Binding var selection: Option
    var label: (Option) -> String

    var body: some View {
        FormRow(label: title) {
            Picker(spokenTitle ?? title, selection: $selection) {
                ForEach(options) { Text(label($0)).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }
}

/// A line of explanation in a form, under what it explains.
struct FormNote: View {
    @Environment(\.theme) private var theme
    private let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(theme.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What keeps a form from being saved, said where it can be put right.
struct FormProblem: View {
    @Environment(\.theme) private var theme
    private let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.subheadline)
            .foregroundStyle(theme.danger.color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }
}

/// A label over its control, for the cards laid over a tab, which are too
/// narrow to put the two side by side.
struct FormField<Content: View>: View {
    @Environment(\.theme) private var theme
    var label: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.callout)
                .foregroundStyle(theme.textSecondary.color)
            content
        }
    }
}

/// A text field with its bezel and focus ring, in a form where a row gives it
/// its label.
struct SBTextField: View {
    @Binding var text: String
    var placeholder: String
    /// What VoiceOver calls it.
    var label = ""
    /// Set in SF Mono, for what is compared or copied character by character:
    /// a host, a user, a path.
    var isMono = false
    var isSecure = false
    /// Takes the keyboard when it appears: a question asked inside a tab has
    /// no window of its own to pick a first field.
    var focusOnAppear = false
    @FocusState private var isFocused: Bool

    var body: some View {
        Group {
            if isSecure {
                SecureField(label, text: $text, prompt: Text(verbatim: placeholder))
            } else {
                TextField(label, text: $text, prompt: Text(verbatim: placeholder))
            }
        }
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
        .font(isMono ? .body.monospaced() : .body)
        .multilineTextAlignment(.leading)
        .focused($isFocused)
        .onAppear {
            // After the view is in the window, or the request goes nowhere.
            if focusOnAppear { DispatchQueue.main.async { isFocused = true } }
        }
    }
}

/// Host and port on one line, as they are said together.
struct AddressFields: View {
    @Environment(\.theme) private var theme
    @Binding var host: String
    @Binding var port: String
    var hostPlaceholder: String
    var portPlaceholder: String
    var hostLabel = "Host"
    var portLabel = "Port"

    var body: some View {
        SBTextField(text: $host, placeholder: hostPlaceholder, label: hostLabel, isMono: true)
        Text(verbatim: ":").foregroundStyle(theme.textSecondary.color).accessibilityHidden(true)
        SBTextField(text: $port, placeholder: portPlaceholder, label: portLabel, isMono: true)
            .frame(width: FormMetrics.portWidth)
    }
}

/// A path that can be typed or chosen.
struct PathField: View {
    @Binding var path: String
    var placeholder: String
    var label: String
    var choose: (String) -> String?

    var body: some View {
        SBTextField(text: $path, placeholder: placeholder, label: label, isMono: true)
        Button("Choose…") { if let chosen = choose(path) { path = chosen } }
            .accessibilityLabel("Choose \(label.prefix(1).lowercased() + label.dropFirst())…")
    }
}

/// The groups a session or a group can be put in, as a pop-up menu indented
/// like the sidebar.
struct GroupPicker: View {
    @Environment(SessionStore.self) private var sessionStore
    var title: String
    @Binding var selection: String?
    /// Groups can stand at the top level; sessions cannot.
    var offersTopLevel = false
    /// A group and all inside it, which cannot be put inside itself.
    var leavingOut: Set<String> = []

    var body: some View {
        Picker(title, selection: $selection) {
            if offersTopLevel {
                Text("Top Level").tag(String?.none)
                Divider()
            }
            ForEach(sessionStore.groupOptions().filter { !leavingOut.contains($0.id) }, id: \.id) { option in
                Text(String(repeating: "    ", count: option.depth) + option.name).tag(String?.some(option.id))
            }
        }
    }
}

/// The round swatch row used wherever a group color is chosen.
struct ColorSwatchRow: View {
    @Environment(\.theme) private var theme
    /// `nil` inherits the parent's color, `"none"` is explicitly no color —
    /// which also stops the parent's color reaching anything inside — and
    /// anything else is a palette color.
    @Binding var selection: String?
    /// The parent's color, when it has one. Only then is inheriting a choice
    /// of its own; otherwise it looks and acts exactly like no color.
    var inherited: RGB?
    var diameter: CGFloat = 20

    var body: some View {
        HStack(spacing: 9) {
            if let inherited {
                swatch(isOn: selection == nil, label: "Inherit from parent") {
                    selection = nil
                } content: {
                    Circle()
                        .strokeBorder(theme.textSecondary.color, style: StrokeStyle(lineWidth: 2, dash: [3, 2]))
                        .overlay(Circle().fill(inherited.color).padding(5))
                }
            }
            ForEach(GroupColor.palette) { color in
                if color.rgb == nil {
                    swatch(isOn: selection == "none" || (selection == nil && inherited == nil),
                           label: "No color") {
                        selection = "none"
                    } content: {
                        Circle()
                            .strokeBorder(theme.textSecondary.color, lineWidth: 2)
                            .overlay(
                                Rectangle()
                                    .fill(theme.textSecondary.color)
                                    .frame(width: 2, height: diameter - 6)
                                    .rotationEffect(.degrees(45))
                            )
                    }
                } else {
                    swatch(isOn: selection == color.id, label: color.label) {
                        selection = color.id
                    } content: {
                        Circle().fill(color.rgb?.color ?? .clear)
                    }
                }
            }
            customSwatch
        }
        .padding(.vertical, 3)
        .onDisappear { ColorPickerWindow.close() }
    }

    /// Any color at all, from `ColorPickerWindow`. Before one is picked it
    /// is a wheel of the palette's own hues; after, the color itself.
    private var customSwatch: some View {
        let picked = GroupColor.picked(selection)
        return swatch(isOn: picked != nil, label: "Custom color…") {
            let start = picked ?? GroupColor.rgb(for: selection) ?? inherited ?? theme.accent
            ColorPickerWindow.present(start: start, over: NSApp.keyWindow, theme: theme) {
                selection = GroupColor.customID($0)
            }
        } content: {
            if let picked {
                Circle().fill(picked.color)
            } else {
                // A whole disc: with a hole cut in the middle it read as a
                // ring around a dark dot.
                let hues = GroupColor.palette.compactMap { $0.rgb?.color }
                Circle()
                    .fill(AngularGradient(colors: hues + hues.prefix(1), center: .center))
            }
        }
    }

    private func swatch(isOn: Bool, label: String, action: @escaping () -> Void,
                        @ViewBuilder content: () -> some View) -> some View {
        Button(action: action) {
            content()
                .frame(width: diameter, height: diameter)
                .overlay {
                    if isOn {
                        Circle().strokeBorder(theme.window.color, lineWidth: 2)
                            .padding(-1)
                            .overlay(Circle().strokeBorder(theme.text.color, lineWidth: 2)
                                .padding(-3))
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Picks a private key. Starts in `~/.ssh` with hidden files shown, since that
/// is where keys live and half of what is there begins with a dot. Returns the
/// path with the home directory abbreviated to `~`, the way it is displayed and
/// the way ssh_config accepts it.
@MainActor
enum KeyFilePicker {
    static func choose(startingAt current: String) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.prompt = "Choose"
        panel.message = "Choose a private key"

        let expanded = (current as NSString).expandingTildeInPath
        let folder = (expanded as NSString).deletingLastPathComponent
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: folder, isDirectory: &isDirectory), isDirectory.boolValue {
            panel.directoryURL = URL(fileURLWithPath: folder, isDirectory: true)
        } else {
            panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".ssh", isDirectory: true)
        }

        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return (url.path as NSString).abbreviatingWithTildeInPath
    }
}

/// A folder — the one a remote desktop shares, where logs go — `~`
/// abbreviated.
@MainActor
enum FolderPicker {
    static func choose(startingAt current: String, prompt: String = "Share",
                       message: String = "Choose a folder the remote desktop can open") -> String? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        panel.message = message
        let expanded = (current as NSString).expandingTildeInPath
        panel.directoryURL = URL(fileURLWithPath: expanded.isEmpty ? NSHomeDirectory() : expanded,
                                 isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return (url.path as NSString).abbreviatingWithTildeInPath
    }
}
