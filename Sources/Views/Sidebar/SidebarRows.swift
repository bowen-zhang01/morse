import SwiftUI

/// Metrics for the tree. Two lines to a machine: names alone do not tell
/// `web-01` in one group from `web-01` in another, and an address alone is
/// nobody's name for a server.
enum SidebarMetrics {
    static let sessionRowHeight: CGFloat = 38
    static let groupRowHeight: CGFloat = 26
    static let headerHeight: CGFloat = 22
    static let pinnedRowHeight: CGFloat = 28
    /// The machine tile's size, and the box a group's folder sits in.
    static let glyphBox: CGFloat = 20
    /// The chevron hangs in the indentation to the left of the icon column, the
    /// way Finder does it, so that a group's icon is not pushed right of a
    /// session's at the same depth — and nothing is pushed right at all.
    static let chevronBox: CGFloat = 12
    static let chevronGap: CGFloat = 2
    /// How far left of the icon the chevron starts.
    static let chevronInset: CGFloat = 12 + 2
    /// Gap between an icon and the text beside it.
    static let iconToText: CGFloat = 8
    static let selectionRadius: CGFloat = 7

    /// Where the chevron sits for a row whose icon column is at `indent`. The
    /// mouse layer hands this strip back to SwiftUI so the chevron button under
    /// it still gets the click.
    static func chevronRange(at indent: CGFloat) -> ClosedRange<CGFloat> {
        (indent - chevronInset)...indent
    }
}

/// The chevron in front of a folder. A button of its own, so a click on it opens
/// the group while a click anywhere else on the row selects it — the way Finder
/// behaves. It has no competing gesture, so it fires without waiting.
///
/// It answers on all of the strip the mouse layer leaves it, down to the row's
/// height, and not on its 9 pt glyph alone.
private struct DisclosureChevron: View {
    var name: String
    var isCollapsed: Bool
    var color: RGB
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(color.color)
                .rotationEffect(.degrees(isCollapsed ? -90 : 0))
                .frame(width: SidebarMetrics.chevronBox)
                .padding(.trailing, SidebarMetrics.chevronGap)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(isCollapsed ? "Expand" : "Collapse") \(name)")
    }
}

/// A top-level folder: a section's caption, as macOS sets one in a sidebar.
struct TopGroupHeaderView: View {
    @Environment(\.theme) private var theme
    var row: TopGroupRow
    var isCollapsed: Bool
    var actions: TreeRowActions
    var onToggleCollapse: () -> Void
    var onAddSession: () -> Void
    var onAddSubgroup: () -> Void
    var onOpenSettings: () -> Void
    var onExport: () -> Void = {}
    var onImport: () -> Void = {}

    private var isSelected: Bool { actions.isSelected }
    private var hasKeyboard: Bool { isSelected && !actions.isRenaming && actions.keyboard.hasKeyboard }
    /// The row's own colors; `theme` is what a drag of it is drawn in.
    private var colors: Theme { isSelected ? theme.selectedRow(hasKeyboard: hasKeyboard) : theme }

    var body: some View {
        HStack(spacing: 0) {
            // The chevron sits in the gutter, so the caption starts on the same
            // column the rows below it use for their icons.
            Color.clear
                .frame(width: SessionStore.indentBase - SidebarMetrics.chevronInset)
            DisclosureChevron(name: row.name, isCollapsed: isCollapsed, color: colors.textSecondary,
                              action: onToggleCollapse)

            actions.name(
                Text(row.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1),
                font: .subheadline.weight(.semibold))
            Spacer(minLength: 0)
        }
        .foregroundStyle(colors.textSecondary.color)
        .frame(height: SidebarMetrics.headerHeight)
        .padding(.trailing, 4)
        .modifier(RowSelection(isSelected: isSelected, hasKeyboard: hasKeyboard,
                               radius: SidebarMetrics.selectionRadius))
        .overlay {
            // Out of the way while the name is edited, so the field gets the clicks.
            if !actions.isRenaming {
                RowInteraction(
                    item: SidebarDragItem(kind: .group, id: row.id),
                    dropMode: .intoOnly,
                    theme: theme,
                    dragLabel: row.name,
                    dragSymbol: "folder",
                    dragTint: theme.textSecondary,
                    indicatorLeading: SessionStore.indentBase,
                    passthrough: SidebarMetrics.chevronRange(at: SessionStore.indentBase),
                    dragItems: actions.dragItems,
                    isInMultiSelection: actions.isInMultiSelection,
                    onClick: actions.onSelect,
                    onDoubleClick: onToggleCollapse,
                    canDrop: { items, edge in actions.canDrop(items, row.dropTarget(for: edge)) },
                    performDrop: { items, edge in actions.onDrop(items, row.dropTarget(for: edge)) },
                    onSpringOpen: isCollapsed ? onToggleCollapse : nil,
                    keyboard: actions.keyboard,
                    // A row already in the selection keeps it, so the menu
                    // acts on all of it; any other row becomes the selection.
                    onContextClick: actions.isSelected ? nil : { actions.onSelect([]) }
                )
            }
        }
        .contextMenu {
            Button("New Session…", action: onAddSession)
            Button("New Subgroup…", action: onAddSubgroup)
            Button("Export Sessions…", action: onExport)
            Button("Import Sessions…", action: onImport)
            Divider()
            actions.renameItem()
            actions.moveMenu(includingTopLevel: true)
            Button("Group Settings…", action: onOpenSettings)
            actions.deleteItem()
        }
    }
}

/// A nested folder. Its color is edited in the group settings sheet, not here.
struct GroupRowView: View {
    @Environment(\.theme) private var theme
    var row: GroupRowData
    var onToggleCollapse: () -> Void
    var onAddSession: () -> Void
    var onAddSubgroup: () -> Void
    var onOpenSettings: () -> Void
    var actions: TreeRowActions
    var onExport: () -> Void = {}
    var onImport: () -> Void = {}

    private var isSelected: Bool { actions.isSelected }
    private var hasKeyboard: Bool { isSelected && !actions.isRenaming && actions.keyboard.hasKeyboard }
    /// The row's own colors; `theme` is what a drag of it is drawn in.
    private var colors: Theme { isSelected ? theme.selectedRow(hasKeyboard: hasKeyboard) : theme }

    private var tint: RGB? { row.effectiveColor(on: theme) }

    var body: some View {
        HStack(spacing: 0) {
            Color.clear
                .frame(width: row.indent - SidebarMetrics.chevronInset)
            DisclosureChevron(name: row.name, isCollapsed: row.isCollapsed, color: colors.textSecondary,
                              action: onToggleCollapse)

            // The group's color, once, on its folder; its machines carry it on
            // their tiles. Names stay in the label color, which reads.
            Image(systemName: row.effectiveColor == nil ? "folder" : "folder.fill")
                .font(.system(size: 13))
                .foregroundStyle((hasKeyboard ? colors.text : tint ?? colors.textSecondary).color)
                .frame(width: SidebarMetrics.glyphBox)

            actions.name(
                Text(row.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(colors.text.color)
                    .lineLimit(1)
                    .truncationMode(.tail),
                font: .body.weight(.medium))
                .padding(.leading, SidebarMetrics.iconToText)

            Spacer(minLength: 0)
        }
        .frame(height: SidebarMetrics.groupRowHeight)
        .padding(.trailing, 4)
        .modifier(RowSelection(isSelected: isSelected, hasKeyboard: hasKeyboard,
                               radius: SidebarMetrics.selectionRadius))
        .overlay {
            // Out of the way while the name is edited, so the field gets the clicks.
            if !actions.isRenaming {
                RowInteraction(
                    item: SidebarDragItem(kind: .group, id: row.id),
                    dropMode: .intoAndBetween,
                    theme: theme,
                    dragLabel: row.name,
                    dragSymbol: row.effectiveColor == nil ? "folder" : "folder.fill",
                    dragTint: tint,
                    indicatorLeading: row.indent,
                    passthrough: SidebarMetrics.chevronRange(at: row.indent),
                    dragItems: actions.dragItems,
                    isInMultiSelection: actions.isInMultiSelection,
                    onClick: actions.onSelect,
                    onDoubleClick: onToggleCollapse,
                    canDrop: { items, edge in actions.canDrop(items, row.dropTarget(for: edge)) },
                    performDrop: { items, edge in actions.onDrop(items, row.dropTarget(for: edge)) },
                    onSpringOpen: row.isCollapsed ? onToggleCollapse : nil,
                    keyboard: actions.keyboard,
                    // A row already in the selection keeps it, so the menu
                    // acts on all of it; any other row becomes the selection.
                    onContextClick: actions.isSelected ? nil : { actions.onSelect([]) }
                )
            }
        }
        .contextMenu {
            Button("New Session…", action: onAddSession)
            Button("New Subgroup…", action: onAddSubgroup)
            Button("Export Sessions…", action: onExport)
            Button("Import Sessions…", action: onImport)
            Divider()
            actions.renameItem()
            actions.moveMenu(includingTopLevel: true)
            Button("Group Settings…", action: onOpenSettings)
            actions.deleteItem()
        }
    }
}

/// A machine: its tile, its name, and its address underneath.
struct SessionRowView: View {
    @Environment(\.theme) private var theme
    var row: SessionRowData
    var isPinned: Bool
    /// Of the tab the machine is open in, if it is.
    var status: MachineTile.Status
    var onConnect: () -> Void
    var onConnectInNewTab: () -> Void
    var onTogglePin: () -> Void
    var onOpenSettings: () -> Void
    var onOpenForwards: () -> Void
    /// Start or Stop Port Forwarding — see
    /// `ConnectionStore.forwardingMenuItems`.
    var forwardingItems: [(title: String, run: () -> Void)] = []
    /// Port forwarding is on for the session: the mark beside its name.
    var forwarding: ForwardingSummary?
    var onDuplicate: () -> Void
    var actions: TreeRowActions

    private var isSelected: Bool { actions.isSelected }
    private var hasKeyboard: Bool { isSelected && !actions.isRenaming && actions.keyboard.hasKeyboard }
    /// The row's own colors; `theme` is what a drag of it is drawn in.
    private var colors: Theme { isSelected ? theme.selectedRow(hasKeyboard: hasKeyboard) : theme }

    private var tint: RGB? { row.color(on: theme) }

    var body: some View {
        HStack(spacing: SidebarMetrics.iconToText) {
            MachineTile(symbol: row.session.icon.symbolName, color: tint, status: status,
                        size: SidebarMetrics.glyphBox)
                .padding(.leading, row.indent)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    actions.name(
                        Text(row.id)
                            .font(.body)
                            .foregroundStyle(colors.text.color)
                            .lineLimit(1)
                            .truncationMode(.middle),
                        font: .body)
                    Spacer(minLength: 0)
                    if let forwarding { TunnelMark(summary: forwarding) }
                    // Marks a tree row that is also in the Pinned strip. The
                    // strip's own rows need no mark — their heading says it.
                    // A marker, not a button: pinning is in the context menu.
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(colors.textSecondary.color)
                            .accessibilityLabel("Pinned")
                    }
                }

                AddressLine(session: row.session)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 8)
        }
        .frame(height: SidebarMetrics.sessionRowHeight)
        .modifier(RowSelection(isSelected: isSelected, hasKeyboard: hasKeyboard,
                               radius: SidebarMetrics.selectionRadius))
        .overlay {
            // Out of the way while the name is edited, so the field gets the clicks.
            if !actions.isRenaming {
                RowInteraction(
                    item: SidebarDragItem(kind: .session, id: row.id),
                    dropMode: .between,
                    theme: theme,
                    dragLabel: row.id,
                    dragSymbol: row.session.icon.symbolName,
                    dragTint: tint,
                    indicatorLeading: row.indent,
                    dragItems: actions.dragItems,
                    isInMultiSelection: actions.isInMultiSelection,
                    onClick: actions.onSelect,
                    onDoubleClick: onConnect,
                    canDrop: { items, edge in actions.canDrop(items, row.dropTarget(for: edge)) },
                    performDrop: { items, edge in actions.onDrop(items, row.dropTarget(for: edge)) },
                    keyboard: actions.keyboard,
                    // A row already in the selection keeps it, so the menu
                    // acts on all of it; any other row becomes the selection.
                    onContextClick: actions.isSelected ? nil : { actions.onSelect([]) },
                    // The route is the part a narrow sidebar cuts short.
                    toolTip: row.session.jumps.isEmpty ? nil : row.session.subtitle
                )
            }
        }
        .contextMenu {
            Button("Connect", action: onConnect)
            Button("Open in New Tab", action: onConnectInNewTab)
            Divider()
            actions.renameItem()
            Button("Duplicate", action: onDuplicate)
            actions.moveMenu(includingTopLevel: false)
            Button("Session Settings…", action: onOpenSettings)
            // A remote desktop has no ssh to carry tunnels.
            if row.session.kind == .ssh {
                Button("Port Forwarding…", action: onOpenForwards)
            }
            ForEach(Array(forwardingItems.enumerated()), id: \.offset) { _, item in
                Button(item.title, action: item.run)
            }
            Button(isPinned ? "Unpin" : "Pin to Top", action: onTogglePin)
            actions.deleteItem()
        }
    }
}

/// Compact row in the Pinned strip: tile, name, and the owning group.
struct PinnedRowView: View {
    @Environment(\.theme) private var theme
    var row: SessionRowData
    var isSelected: Bool
    var status: MachineTile.Status
    var onSelect: () -> Void
    var onConnect: () -> Void
    var onConnectInNewTab: () -> Void
    var onOpenSettings: () -> Void
    var onOpenForwards: () -> Void
    var forwardingItems: [(title: String, run: () -> Void)] = []
    var forwarding: ForwardingSummary?
    var onDuplicate: () -> Void
    var onUnpin: () -> Void
    var onDelete: () -> Void
    var keyboard: TreeKeyboardFocus?

    private var tint: RGB? { row.color(on: theme) }
    private var hasKeyboard: Bool { isSelected && keyboard?.hasKeyboard == true }
    private var colors: Theme { isSelected ? theme.selectedRow(hasKeyboard: hasKeyboard) : theme }

    var body: some View {
        HStack(spacing: SidebarMetrics.iconToText) {
            MachineTile(symbol: row.session.icon.symbolName, color: tint, status: status,
                        size: SidebarMetrics.glyphBox)

            Text(row.id)
                .font(.body)
                .foregroundStyle(colors.text.color)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)

            Spacer(minLength: 0)

            Text(row.groupName)
                .font(.subheadline)
                .foregroundStyle(colors.textSecondary.color)
                .lineLimit(1)

            if let forwarding { TunnelMark(summary: forwarding) }
        }
        .padding(.leading, SessionStore.indentBase)
        .padding(.trailing, 8)
        .frame(height: SidebarMetrics.pinnedRowHeight)
        .modifier(RowSelection(isSelected: isSelected, hasKeyboard: hasKeyboard,
                               radius: SidebarMetrics.selectionRadius))
        .overlay {
            // The strip mirrors rows that live further down the tree, so it is
            // neither a drag source nor a drop target — only clicks.
            RowInteraction(
                item: nil,
                dropMode: .between,
                theme: theme,
                dragLabel: row.id,
                dragSymbol: row.session.icon.symbolName,
                dragTint: tint,
                onClick: { _ in onSelect() },
                onDoubleClick: onConnect,
                canDrop: { _, _ in false },
                performDrop: { _, _ in false },
                keyboard: keyboard,
                onContextClick: isSelected ? nil : onSelect,
                toolTip: row.session.subtitle
            )
        }
        .contextMenu {
            Button("Connect", action: onConnect)
            Button("Open in New Tab", action: onConnectInNewTab)
            Divider()
            Button("Duplicate", action: onDuplicate)
            Button("Session Settings…", action: onOpenSettings)
            // A remote desktop has no ssh to carry tunnels.
            if row.session.kind == .ssh {
                Button("Port Forwarding…", action: onOpenForwards)
            }
            ForEach(Array(forwardingItems.enumerated()), id: \.offset) { _, item in
                Button(item.title, action: item.run)
            }
            Button("Unpin", action: onUnpin)
            Divider()
            Button("Delete…", role: .destructive, action: onDelete)
        }
    }
}

/// Port forwarding is on for a session: the tunnels' glyph beside its name,
/// another one when a tunnel failed, gray with all of them stopped.
struct TunnelMark: View {
    @Environment(\.theme) private var theme
    var summary: ForwardingSummary

    var body: some View {
        Image(systemName: summary.failed ? "exclamationmark.arrow.triangle.2.circlepath" : "arrow.left.arrow.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(color.color)
            .help(summary.description)
            .accessibilityLabel(summary.description)
    }

    private var color: RGB {
        if summary.failed { return theme.danger }
        return summary.running > 0 ? theme.success : theme.textSecondary
    }
}
