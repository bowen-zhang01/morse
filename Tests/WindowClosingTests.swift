import AppKit
import Testing
@testable import Termstead

/// The main window's close button quits, and asks before the window is gone.
@MainActor
struct WindowClosingTests {
    @Test func theButtonAsksAndTheWindowStays() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        var pressed = 0, closed = 0
        let closing = MainWindowClosing(window, buttonPressed: { pressed += 1 }, closed: { closed += 1 })
        window.orderFront(nil)
        try #require(window.standardWindowButton(.closeButton)).performClick(nil)
        #expect(pressed == 1 && closed == 0 && window.isVisible)

        // A titlebar set up anew has AppKit's own button back.
        let button = try #require(window.standardWindowButton(.closeButton))
        button.target = window
        button.action = #selector(NSWindow.performClose(_:))
        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
        try #require(window.standardWindowButton(.closeButton)).performClick(nil)
        #expect(pressed == 2 && closed == 0 && window.isVisible)

        window.close()
        #expect(pressed == 2 && closed == 1)
        withExtendedLifetime(closing) {}
    }

    /// These tests run in the app, with its own window up.
    @Test func theAppsOwnWindowIsWatched() {
        #expect(NSApp.windows.contains { $0.standardWindowButton(.closeButton)?.target is MainWindowClosing })
    }
}
