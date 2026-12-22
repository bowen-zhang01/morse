import SwiftUI

/// Creates a group, or edits an existing one. A group's color lives here rather
/// than in the sidebar, so this is the one place it is set.
struct GroupSheet: View {
    enum Mode: Hashable {
        case create(parentGroupID: String?)
        case edit(groupID: String)
    }

    @Environment(\.closeForm) private var close
    @Environment(SessionStore.self) private var sessionStore

    var mode: Mode

    @State private var name = ""
    @State private var parentID: String?
    @State private var colorID: String?
    @State private var didLoad = false

    private var isEditing: Bool {
        if case .edit = mode { return true }
        return false
    }

    private var editingGroupID: String? {
        if case .edit(let id) = mode { return id }
        return nil
    }

    /// Top-level groups are plain folders, so the palette only applies below.
    private var isTopLevel: Bool { parentID == nil }

    /// The color the parent passes down, if any — after its own "no color".
    private var inheritedColor: RGB? {
        guard let parentID else { return nil }
        return GroupColor.rgb(for: sessionStore.effectiveColorID(ofGroup: parentID))
    }

    private var colorNote: String {
        guard let parentID else {
            return "Top-level groups are plain folders. Put a group inside one to color it."
        }
        let parentName = sessionStore.groupPath(parentID).last ?? "the parent"
        switch colorID {
        case nil where inheritedColor != nil:
            return "Takes \(parentName)’s color, and passes it on."
        case nil, "none":
            return inheritedColor == nil
                ? "Sessions inside keep colors of their own."
                : "No color, even inside \(parentName). Groups and sessions inside have none either, unless they set their own."
        default:
            return "Sessions inside use this color. So do groups inside, unless they set their own."
        }
    }

    var body: some View {
        FormScaffold(width: 520) {
            Section {
                FormRow(label: "Name") {
                    SBTextField(text: $name, placeholder: "Group name", label: "Name")
                }
                // Not inside itself, nor inside a group of its own.
                GroupPicker(title: "Inside", selection: $parentID, offersTopLevel: true,
                            leavingOut: editingGroupID.map { sessionStore.subtreeGroupIDs(of: $0) } ?? [])
                if !isTopLevel {
                    FormRow(label: "Color") { ColorSwatchRow(selection: $colorID, inherited: inheritedColor) }
                }
            } footer: {
                FormNote(colorNote)
            }
        } actions: {
            Spacer(minLength: 0)
            Button("Cancel") { close() }
                .keyboardShortcut(.cancelAction)
            Button(isEditing ? "Save" : "Create Group", action: save)
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .onAppear(perform: load)
    }

    private func load() {
        guard !didLoad else { return }
        didLoad = true
        switch mode {
        case .create(let parent):
            name = ""
            parentID = parent
            colorID = nil
        case .edit(let id):
            let path = sessionStore.groupPath(id)
            name = path.last ?? ""
            parentID = sessionStore.parentID(ofGroup: id)
            colorID = sessionStore.colorID(ofGroup: id)
        }
    }

    private func save() {
        if let editingGroupID {
            sessionStore.applyGroupEdits(id: editingGroupID, name: name,
                                         colorID: colorID, parentID: parentID)
        } else {
            sessionStore.createGroup(name: name, parentID: parentID, colorID: colorID)
        }
        close()
    }
}
