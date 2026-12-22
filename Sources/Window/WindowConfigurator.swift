import AppKit
import SwiftUI

/// Reaches the hosting `NSWindow` for the few things SwiftUI has no word for:
/// light or dark, what a drag on the background does, and the frame to come
/// back to. The title, the toolbar and the sidebar are the system's own.
struct WindowConfigurator: NSViewRepresentable {
    var theme: Theme
    /// Remembers where the window was and how big, across launches.
    var frameAutosaveName: String?
    var onWindow: ((NSWindow) -> Void)?

    func makeNSView(context: Context) -> NSView {
        let view = ProbeView()
        view.onAttach = { window in
            attach(context.coordinator, to: window)
            apply(to: window)
            onWindow?(window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let window = nsView.window else { return }
        attach(context.coordinator, to: window)
        apply(to: window)
    }

    func makeCoordinator() -> FrameKeeper { FrameKeeper() }

    private func attach(_ keeper: FrameKeeper, to window: NSWindow) {
        if let frameAutosaveName { keeper.attach(to: window, name: frameAutosaveName) }
    }

    private func apply(to window: NSWindow) {
        // Only the titlebar moves the window. Dragging the background moved it
        // too, so a drag that started on a quiet part of the sidebar carried
        // the whole window away.
        window.isMovableByWindowBackground = false
        window.appearance = theme.appearance

        // Popovers, panels and the forms are each their own `NSWindow` and do
        // not inherit this one's appearance: they fall back to whatever macOS
        // is set to. Anything AppKit draws inside them — a field editor's text
        // and insertion point, selection highlights, placeholder text — then
        // comes out of the *system* palette, which is how a dark app on a
        // light Mac ended up with black text on a dark field.
        if NSApp.appearance?.name != theme.appearance?.name {
            NSApp.appearance = theme.appearance
        }
    }

    private final class ProbeView: NSView {
        var onAttach: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            onAttach?(window)
        }
    }
}

/// Brings a window back where it was, at the size it had, across launches.
///
/// SwiftUI only does that through system state restoration, which is off
/// whenever "Close windows when quitting an application" is on — the macOS
/// default. AppKit's `frameAutosaveName` is no help either: SwiftUI names the
/// windows of its own scenes and puts its name back, so a check for "already
/// set up" never held, the saved frame was re-applied on every update, and the
/// Settings window jumped back each time a theme was picked. So the frame is
/// applied exactly once per window, and saved here on every move and resize.
@MainActor
final class FrameKeeper {
    private weak var window: NSWindow?
    private var observers: [any NSObjectProtocol] = []

    static func key(_ name: String) -> String { "window.frame.\(name)" }

    func attach(to window: NSWindow, name: String) {
        guard self.window !== window else { return }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        self.window = window

        let key = Self.key(name)
        // The previous build saved through AppKit's autosave, under its key.
        let saved = UserDefaults.standard.string(forKey: key)
            ?? UserDefaults.standard.string(forKey: "NSWindow Frame \(name)")
        if let saved {
            Self.restore(saved, to: window)
            // Once more after the first layout: the hosting view sizes the
            // window to its content when it first lays out, which kept the
            // restored position but threw away the restored size.
            RunLoop.main.perform { [weak window] in
                MainActor.assumeIsolated { if let window { Self.restore(saved, to: window) } }
            }
        }
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            observers.append(NotificationCenter.default.addObserver(
                forName: name, object: window, queue: .main
            ) { [weak window] _ in
                MainActor.assumeIsolated {
                    guard let window else { return }
                    UserDefaults.standard.set(window.frameDescriptor, forKey: key)
                }
            })
        }
    }

    /// A window the user can resize gets its size back; one sized by its
    /// content keeps its content's size and only moves back to where it was —
    /// a size saved from an earlier layout would stretch it around content
    /// that no longer fills it.
    static func restore(_ saved: String, to window: NSWindow) {
        let current = window.frame
        if let frame = frame(in: saved) {
            window.setFrame(frame, display: false)
        } else {
            window.setFrame(from: saved)
        }
        guard !window.styleMask.contains(.resizable) else { return }
        let top = window.frame.maxY
        window.setFrame(NSRect(x: window.frame.minX, y: top - current.height,
                               width: current.width, height: current.height), display: false)
    }

    /// The frame as it was saved, while its titlebar still falls on a display.
    /// AppKit's own `setFrame(from:)` moves the window to the display that has
    /// the keyboard: with two of them, a window left on one came back on the
    /// other. It stays for the rest — a display since unplugged or made smaller.
    private static func frame(in saved: String) -> NSRect? {
        let numbers = saved.split(separator: " ").compactMap { Double($0) }
        guard numbers.count >= 4, numbers[2] > 0, numbers[3] > 0 else { return nil }
        let frame = NSRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
        let grip = NSPoint(x: frame.midX, y: frame.maxY - 10)
        return NSScreen.screens.contains { $0.visibleFrame.contains(grip) } ? frame : nil
    }

    // No deinit teardown: once the window is gone the observers hold it only
    // weakly and do nothing.
}
