import AppKit

/// Closing the main window quits Termstead.
///
/// The app is that one window. Closed by itself, it left the app running with
/// nothing on screen and every connection still open, out of sight. So its close
/// button asks to quit, which asks about live connections while there is still a
/// window to keep. Should anything else close the window, there is nothing left
/// to ask about, and the connections end with it.
@MainActor
final class MainWindowClosing: NSObject {
    private(set) weak var window: NSWindow?
    private let buttonPressed: () -> Void
    private let closed: () -> Void

    init(_ window: NSWindow, buttonPressed: @escaping () -> Void, closed: @escaping () -> Void) {
        self.window = window
        self.buttonPressed = buttonPressed
        self.closed = closed
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(willClose), name: NSWindow.willCloseNotification, object: window)
        // In case AppKit has set the titlebar up anew.
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didEnterFullScreenNotification,
                     NSWindow.didExitFullScreenNotification] {
            center.addObserver(self, selector: #selector(claimButton), name: name, object: window)
        }
        claimButton()
    }

    /// The button rather than the window's delegate, which is SwiftUI's own.
    @objc private func claimButton() {
        let button = window?.standardWindowButton(.closeButton)
        button?.target = self
        button?.action = #selector(press)
    }

    @objc private func press() { buttonPressed() }

    @objc private func willClose() { closed() }
}
