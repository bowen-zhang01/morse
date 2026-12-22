import AppKit
import SwiftUI

/// The width of the sidebar or the inspector, which SwiftUI's split views keep
/// to themselves: noted down when its edge has been dragged, for the next
/// launch or a workspace to save, and set when a workspace asks for the width
/// it was saved with.
struct ColumnWidthLink: NSViewRepresentable {
    enum Side { case leading, trailing }

    var side: Side
    @Binding var requested: Double?
    var onChange: (Double) -> Void

    func makeNSView(context: Context) -> LinkView { LinkView(side: side) }

    func updateNSView(_ view: LinkView, context: Context) {
        view.onChange = onChange
        guard let width = requested else { return }
        view.apply(width)
        // Cleared outside this update, which must not change what it reads.
        DispatchQueue.main.async { requested = nil }
    }

    final class LinkView: NSView {
        var onChange: ((Double) -> Void)?
        let side: Side
        /// Asked for while the column was put away, with no edge to move.
        private var pending: Double?

        init(side: Side) {
            self.side = side
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        /// The split view whose outer column this view is in, and that column
        /// while it is out.
        private var column: (split: NSSplitView, view: NSView)? {
            var ancestor = superview
            while let current = ancestor {
                if let split = current as? NSSplitView, split.isVertical, split.arrangedSubviews.count > 1,
                   let outer = side == .leading ? split.arrangedSubviews.first : split.arrangedSubviews.last,
                   isDescendant(of: outer) {
                    return split.isSubviewCollapsed(outer) || outer.frame.width <= 0 ? nil : (split, outer)
                }
                ancestor = current.superview
            }
            return nil
        }

        func apply(_ width: Double) {
            guard let (split, view) = column else {
                pending = width
                return
            }
            pending = nil
            switch side {
            case .leading:
                split.setPosition(width, ofDividerAt: 0)
            case .trailing:
                // From where the edge is now: the inspector lies over the
                // content on macOS 26, and beside it with a divider before.
                let index = split.arrangedSubviews.count - 2
                let edge = view.frame.maxX - width
                let isOverContent = split.arrangedSubviews[index].frame.maxX > view.frame.minX
                split.setPosition(isOverContent ? edge : edge - split.dividerThickness, ofDividerAt: index)
            }
        }

        override func layout() {
            super.layout()
            guard column != nil else { return }
            if let pending {
                self.pending = nil
                // Outside this layout pass, which moving an edge would start anew.
                DispatchQueue.main.async { [weak self] in self?.apply(pending) }
            } else if NSApp.currentEvent?.type == .leftMouseDragged, window?.inLiveResize == false {
                // Only a drag is a choice. Widths passed through while the
                // window is put together, or a column slides out, are not, and
                // one of those was what the next launch started with. Read once
                // it is over: the default mode does not run during the drag.
                NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(note), object: nil)
                perform(#selector(note), with: nil, afterDelay: 0.2, inModes: [.default])
            }
        }

        @objc private func note() {
            guard let width = column?.view.frame.width else { return }
            onChange?(Double(width))
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
