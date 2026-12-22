import SwiftUI

/// One pane's tabs. With a single pane, the window's.
struct TabBarView: View {
    @Environment(\.theme) private var theme
    @Environment(SessionStore.self) private var sessionStore
    @Environment(ConnectionStore.self) private var connectionStore
    @Environment(AppState.self) private var appState
    @Environment(ThemeStore.self) private var themeStore

    var pane = 0

    /// The tab being dragged along the strip.
    @State private var drag: TabDrag?
    /// Each tab's width, which decides when a dragged tab has passed one.
    @State private var widths: [UUID: CGFloat] = [:]
    /// Where the pointer last was during a drag, for a drop on another pane.
    @State private var dragPoint: CGPoint?

    private var tabs: [Connection] { connectionStore.tabs(in: pane) }
    /// Several panes, this one not focused: its tab in front is drawn quieter,
    /// so the focused pane is the one that stands out.
    private var isQuiet: Bool {
        connectionStore.layout.paneCount > 1 && connectionStore.focusedPane != pane
    }

    private struct TabDrag {
        var id: UUID
        /// The pointer's travel since the press.
        var travel: CGFloat = 0
        /// How far the tab's slot has moved as it passed its neighbours.
        var shift: CGFloat = 0
        /// Where the tab is drawn, measured from its slot.
        var offset: CGFloat { travel - shift }
    }

    var body: some View {
        // Walked once for the whole strip rather than once per tab.
        let index = sessionStore.sessionIndex

        return HStack(spacing: 0) {
            // Laid out in a plain row while the tabs fit, and scrolled once
            // they do not. A row alone cannot shrink below its tabs' icons and
            // buttons, so many tabs widened the window's content and pushed
            // the sidebar off its left edge.
            ViewThatFits(in: .horizontal) {
                tabRow(index)
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) { tabRow(index).background(TabStripScrolling()) }
                        .scrollIndicators(.never)
                        .onAppear { reveal(connectionStore.active(in: pane)?.id, in: proxy) }
                        .onChange(of: connectionStore.active(in: pane)?.id) { _, id in reveal(id, in: proxy) }
                }
            }
            // First claim on the width, ahead of the spacer below, so the
            // tabs scroll only when they truly do not fit.
            .layoutPriority(1)

            newTabMenu

            Spacer(minLength: 0)

            if connectionStore.isBroadcasting && connectionStore.canBroadcast
                && connectionStore.supportsBroadcastInput(in: pane) {
                broadcastToggle
            }
        }
        // A click on the strip's empty part focuses the pane.
        .background {
            Color.clear.contentShape(Rectangle())
                .onTapGesture { connectionStore.focus(pane: pane) }
        }
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { appState.paneStrips[pane] = $0 }
        .overlay {
            if appState.dropPane == pane {
                Rectangle()
                    .fill(theme.accent.color.opacity(0.14))
                    .overlay(Rectangle().strokeBorder(theme.accent.color, lineWidth: 2))
                    .allowsHitTesting(false)
            }
        }
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tabs")
    }

    /// Both ways to a new tab, by name: this Mac's shell was once in a context
    /// menu here, and found by nobody. Another shell on a session already open
    /// is "Open in New Tab" in the sidebar's context menu.
    private var newTabMenu: some View {
        Menu {
            Button("Connect to Address…", systemImage: "bolt") {
                connectionStore.focus(pane: pane)
                appState.route = .quickConnect
            }
            Button("New Local Terminal", systemImage: "apple.terminal") {
                connectionStore.focus(pane: pane)
                connectionStore.openLocalTerminal()
            }
        } label: {
            Label("New Tab", systemImage: "plus")
        }
        .labelStyle(.iconOnly)
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(width: 34)
        .frame(maxHeight: .infinity)
        .help("New tab")
    }

    /// Leaves this pane out of broadcast input, or brings it back.
    private var broadcastToggle: some View {
        let isIn = !connectionStore.broadcastExcluded.contains(pane)
        return Button { connectionStore.toggleBroadcast(pane: pane) } label: {
            Image(systemName: isIn ? "antenna.radiowaves.left.and.right"
                                   : "antenna.radiowaves.left.and.right.slash")
                .foregroundStyle((isIn ? theme.warning : theme.textSecondary).color)
                .frame(width: 34)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(isIn ? "This pane takes broadcast input. Click to leave it out."
                   : "This pane is left out of broadcast input. Click to include it.")
        .accessibilityLabel(isIn ? "Leave this pane out of broadcast input" : "Include this pane in broadcast input")
    }

    private func tabRow(_ index: SessionStore.SessionIndex) -> some View {
        HStack(spacing: 0) {
            ForEach(tabs) { tab in
                let isDragged = drag?.id == tab.id
                tabView(tab, index: index)
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
                        widths[tab.id] = frame.width
                        appState.tabFrames[tab.id] = frame
                    }
                    .offset(x: isDragged && !isCarried(tab) ? shownOffset(of: tab) : 0)
                    // Carried off the strip, the tab waits in its slot and
                    // its ghost goes with the pointer.
                    .opacity(isCarried(tab) ? 0.35 : 1)
                    .zIndex(isDragged ? 1 : 0)
                    // The dragged tab follows the pointer exactly: when it
                    // takes a neighbour's slot, its slot and its offset change
                    // together and must not animate apart. The neighbours slide.
                    .transaction { if isDragged { $0.animation = nil } }
            }
        }
    }

    @ViewBuilder
    private func menu(for tab: Connection) -> some View {
        let tabs = tabs
        let layout = connectionStore.layout
        let saved = tab.sessionID.flatMap { sessionStore.session($0) }
        if !tab.state.isRunning {
            Button("Reconnect") { tab.restart() }
        }
        if let desktop = tab.desktop, desktop.phase == .showing {
            Button("Send Ctrl+Alt+Del") { desktop.sendControlAltDelete() }
            Button("Send Windows Key") { desktop.sendWindowsKey() }
            Divider()
        }
        if let desktop = tab.vnc, desktop.phase == .showing {
            VNCSpecialKeysMenu(desktop: desktop).disabled(desktop.viewOnly)
            Button("Send Ctrl+Alt+Del") { desktop.sendControlAltDelete() }.disabled(desktop.viewOnly)
            Button("Send Windows Key") { desktop.sendWindowsKey() }.disabled(desktop.viewOnly)
            if let saved {
                Button("File Access Settings…") { appState.route = .sessionSettings(id: saved.id) }
            }
            Divider()
        }
        Button("Duplicate Tab") { duplicate(tab) }
            // A session deleted since the tab opened has nothing to copy.
            .disabled(tab.sessionID != nil && saved == nil)
        if tab.kind.hasTerminal {
            Button(tab.isLogging ? "Stop Logging" : "Start Logging") {
                if tab.isLogging { tab.stopLog() } else { connectionStore.startLog(tab) }
            }
            if let url = tab.log?.url ?? tab.lastLogURL {
                Button("Show Log in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        }
        if let saved {
            Button("Session Settings…") { appState.route = .sessionSettings(id: saved.id) }
            if saved.kind == .ssh {
                Button("Port Forwarding…") { appState.route = .portForwarding(sessionID: saved.id) }
            }
            ForEach(Array(connectionStore.forwardingMenuItems(for: saved, in: sessionStore).enumerated()),
                    id: \.offset) { _, item in
                Button(item.title, action: item.run)
            }
        }
        if layout.paneCount > 1 {
            Menu("Move to Pane") {
                ForEach(0..<layout.paneCount, id: \.self) { target in
                    Button(layout.name(ofPane: target)) { connectionStore.move(tab.id, toPane: target) }
                        .disabled(target == pane)
                }
            }
        }
        Divider()
        Button("Close Tab") {
            appState.requestClose(tab.id, in: connectionStore, confirm: themeStore.confirmClosingConnection)
        }
        Button("Close Other Tabs") {
            connectionStore.activeID = tab.id
            appState.requestClose(tabs.filter { $0.id != tab.id }.map(\.id), in: connectionStore,
                                  confirm: themeStore.confirmClosingConnection)
        }
        .disabled(tabs.count < 2)
        Button("Close Tabs to the Right") {
            let right = tabs.drop { $0.id != tab.id }.dropFirst().map(\.id)
            appState.requestClose(Array(right), in: connectionStore, confirm: themeStore.confirmClosingConnection)
        }
        .disabled(tabs.last?.id == tab.id)
    }

    /// Another tab to the same place, in the same pane: the session as saved,
    /// the same address, or another shell on this Mac.
    private func duplicate(_ tab: Connection) {
        connectionStore.focus(pane: pane)
        if tab.isLocalShell {
            connectionStore.openLocalTerminal()
        } else if let id = tab.sessionID {
            connectionStore.connect(sessionID: id, in: sessionStore, newTab: true)
        } else {
            connectionStore.connect(address: tab.address)
        }
    }

    private func isCarried(_ tab: Connection) -> Bool { appState.carriedTab?.id == tab.id }

    private func shownOffset(of tab: Connection) -> CGFloat {
        guard let drag else { return 0 }
        let tabs = tabs
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return 0 }
        return TabReorder.clamped(drag.offset, at: index, widths: tabs.map { widths[$0.id] ?? 0 })
    }

    private func reveal(_ id: UUID?, in proxy: ScrollViewProxy) {
        guard let id else { return }
        withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) }
    }

    private func dragTab(_ id: UUID, travel: CGFloat) {
        var state = drag.flatMap { $0.id == id ? $0 : nil } ?? TabDrag(id: id)
        state.travel = travel
        let tabs = tabs
        // Over another pane's strip the tab is going there, not along this
        // one; carried off the strip, it is going nowhere along it either.
        guard appState.dropPane == nil, appState.carriedTab?.id != id, let from = tabs.firstIndex(where: { $0.id == id }) else {
            drag = state
            return
        }
        let slot = TabReorder.slot(from: from, offset: state.offset,
                                   widths: tabs.map { widths[$0.id] ?? 0 })
        guard slot.index != from else {
            drag = state
            return
        }
        state.shift += slot.shift
        withAnimation(.easeOut(duration: 0.15)) {
            connectionStore.move(id, to: slot.index)
            drag = state
        }
    }

    /// Notes which other pane's strip, if any, the dragged tab is over.
    private func trackDrag(at point: CGPoint) {
        let previous = dragPoint ?? point
        dragPoint = point
        let count = connectionStore.layout.paneCount
        // A little slack above and below: a strip is only 36pt tall.
        let target = appState.paneStrips.first { pane, frame in
            pane != self.pane && pane < count && frame.insetBy(dx: 0, dy: -12).contains(point)
        }?.key
        if appState.dropPane != target { appState.dropPane = target }
        carry(at: point, from: previous)
    }

    /// Off its own strip the tab is carried: its ghost follows the pointer
    /// anywhere in the window. Back over the strip it slides along it again.
    /// - Parameter previous: the pointer at the last move, when the tab was
    ///   still drawn under it — one move can take it well off the strip.
    private func carry(at point: CGPoint, from previous: CGPoint) {
        // With one pane there is nowhere else to carry it.
        guard connectionStore.layout.paneCount > 1,
              let id = drag?.id, let strip = appState.paneStrips[pane] else { return }
        let onStrip = strip.insetBy(dx: 0, dy: -12).contains(point)
        if onStrip {
            if appState.carriedTab != nil { appState.carriedTab = nil }
            return
        }
        appState.carryPoint = point
        guard appState.carriedTab?.id != id, let frame = appState.tabFrames[id],
              let tab = tabs.first(where: { $0.id == id }) else { return }
        // The tab is drawn at its slot plus the offset the drag gave it.
        let left = frame.minX + shownOffset(of: tab)
        let grab = CGSize(width: min(max(previous.x - left, 0), frame.width),
                          height: min(max(previous.y - frame.minY, 0), frame.height))
        appState.carriedTab = AppState.CarriedTab(id: id, grab: grab, size: frame.size)
    }

    private func endDrag() {
        appState.carriedTab = nil
        if let target = appState.dropPane, let id = drag?.id, let point = dragPoint {
            // Before the first tab whose middle is right of the pointer.
            let index = connectionStore.tabs(in: target)
                .filter { (appState.tabFrames[$0.id]?.midX ?? .infinity) < point.x }.count
            appState.dropPane = nil
            drag = nil
            dragPoint = nil
            connectionStore.move(id, toPane: target, at: index)
            return
        }
        dragPoint = nil
        // Settles into its slot from wherever the pointer left it.
        withAnimation(.easeOut(duration: 0.15)) { drag = nil }
    }

    private func tabView(_ tab: Connection, index: SessionStore.SessionIndex) -> some View {
        let isActive = connectionStore.active(in: pane)?.id == tab.id
        let color = GroupColor.rgb(for: tab.sessionID.flatMap { index.colorID[$0] }, on: theme)

        return HStack(spacing: 2) {
            Button {
                connectionStore.activeID = tab.id
            } label: {
                HStack(spacing: 7) {
                    MachineTile(symbol: tab.symbolName(for: tab.sessionID.flatMap(sessionStore.session)),
                                color: color, status: tab.tileStatus, size: 16)
                    Text(tab.title)
                        .font(.callout)
                        .foregroundStyle((isActive ? theme.text : theme.textSecondary).color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        // Capped, so one long address does not take the strip;
                        // fixed, so a short title is not stretched to the cap.
                        .frame(maxWidth: Metrics.tabTitleMaxWidth, alignment: .leading)
                        .fixedSize()
                    if tab.isLogging {
                        Image(systemName: "record.circle")
                            .font(.caption)
                            .foregroundStyle(theme.danger.color)
                            .accessibilityLabel("Logging")
                    }
                }
                .padding(.leading, 8)
                .padding(.trailing, 4)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isActive ? .isSelected : [])
            .overlay {
                TabInteraction(
                    onSelect: { connectionStore.activeID = tab.id },
                    onMiddleClick: {
                        appState.requestClose(tab.id, in: connectionStore,
                                              confirm: themeStore.confirmClosingConnection)
                    },
                    onDrag: { dragTab(tab.id, travel: $0) },
                    onDragPointer: { trackDrag(at: $0) },
                    onDragEnd: endDrag)
            }

            TabCloseButton {
                appState.requestClose(tab.id, in: connectionStore,
                                      confirm: themeStore.confirmClosingConnection)
            }
        }
        .padding(.trailing, 6)
        .frame(maxHeight: .infinity)
        .background {
            if isActive {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(theme.selectedStrong.color.opacity(isQuiet ? 0.45 : 1))
            }
        }
        .padding(.leading, 4)
        .padding(.vertical, 4)
        .contextMenu { menu(for: tab) }
    }
}

/// The × on a tab. Always there, not only under the pointer: a control that
/// appears on hover is one a keyboard, a trackpad tap or VoiceOver never finds.
private struct TabCloseButton: View {
    @Environment(\.theme) private var theme
    var action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle((hovered ? theme.text : theme.textSecondary).color)
                .frame(width: 20, height: 20)
                .background {
                    if hovered { Circle().fill(theme.text.color.opacity(0.1)) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel("Close tab")
        .help("Close tab (⌘W)")
    }
}

/// Shortcuts intercepted by the viewer Mac can still be sent explicitly.
struct VNCSpecialKeysMenu: View {
    let desktop: VNCDesktop

    var body: some View {
        Menu("Send Shortcut") {
            ForEach(desktop.shortcuts) { shortcut in
                Button(shortcut.title) { desktop.sendShortcut(shortcut) }
            }
        }
    }
}

/// The copy of a tab carried off its strip, under the pointer. It lies over
/// the whole window and takes no clicks; the drag itself stays with the
/// tab's own mouse layer, which goes on reporting the pointer.
struct TabGhostLayer: View {
    @Environment(\.theme) private var theme
    @Environment(SessionStore.self) private var sessionStore
    @Environment(ConnectionStore.self) private var connectionStore
    @Environment(AppState.self) private var appState

    var body: some View {
        GeometryReader { proxy in
            if let carried = appState.carriedTab,
               let tab = connectionStore.connections.first(where: { $0.id == carried.id }) {
                let origin = proxy.frame(in: .global).origin
                let point = appState.carryPoint
                let size = carried.size
                // Held inside the panes: past their edge the pointer goes on
                // alone, and the ghost waits at the edge.
                let x = point.x - carried.grab.width + size.width / 2 - origin.x
                let y = point.y - carried.grab.height + size.height / 2 - origin.y
                ghost(tab, size: size)
                    .position(x: Self.clamp(x, half: size.width / 2, within: proxy.size.width),
                              y: Self.clamp(y, half: size.height / 2, within: proxy.size.height))
            }
        }
        .allowsHitTesting(false)
    }

    /// A centre that keeps a box of `2 × half` inside `0...length`.
    static func clamp(_ centre: CGFloat, half: CGFloat, within length: CGFloat) -> CGFloat {
        min(max(centre, half), max(half, length - half))
    }

    private func ghost(_ tab: Connection, size: CGSize) -> some View {
        let colorID = tab.sessionID.flatMap { sessionStore.sessionIndex.colorID[$0] }
        return HStack(spacing: 7) {
            MachineTile(symbol: tab.symbolName(for: tab.sessionID.flatMap(sessionStore.session)),
                        color: GroupColor.rgb(for: colorID, on: theme), status: tab.tileStatus, size: 16)
            Text(tab.title)
                .font(.callout)
                .foregroundStyle(theme.text.color)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .frame(width: size.width, height: size.height)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(theme.elevated.color))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(theme.borderStrong.color))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
    }
}
