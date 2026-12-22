import AppKit
import SwiftUI
import Testing
@testable import Termstead

/// macOS's rule for lists: the selected row is in the accent color while the
/// arrows go to its list, and gray while they go somewhere else.
@MainActor
@Suite(.serialized)
struct RowSelectionTests {
    /// A window that is in front when its test says so. A real one hears of
    /// it from macOS, and only while the app is the active one.
    private final class TestWindow: NSWindow {
        var isInFront = false {
            didSet {
                NotificationCenter.default.post(
                    name: isInFront ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification, object: self)
            }
        }
        override var isKeyWindow: Bool { isInFront }
    }

    private enum Look { case accent, gray, none }

    /// Which of the three grounds a row can have is nearest. Not equal: the
    /// picture is in the display's colors.
    private func look(of row: NSView, in window: WindowReader, theme: Theme) async throws -> Look {
        try await window.settle()
        // Beside the edge, where nothing is written.
        let color = try window.color(at: NSPoint(x: row.bounds.maxX - 5, y: row.bounds.midY), in: row, over: theme.sidebar)
        func distance(_ other: RGB) -> Double {
            abs(color.r - other.r) + abs(color.g - other.g) + abs(color.b - other.b)
        }
        let grounds: [(Look, RGB)] = [(.accent, theme.selectedInFocus), (.gray, theme.selected), (.none, theme.sidebar)]
        return try #require(grounds.min { distance($0.1) < distance($1.1) }).0
    }

    private func click(_ row: NSView, in window: NSWindow) throws {
        row.mouseDown(with: try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: row.convert(NSPoint(x: 40, y: 10), to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
    }

    private func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    @Test(arguments: [false, true])
    func inTheSidebar(dark: Bool) async throws {
        let theme = Theme.system(dark: dark, scheme: .graphite)
        let window = TestWindow(contentRect: NSRect(x: 100, y: 100, width: 260, height: 760),
                                styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = NSHostingView(rootView:
            SidebarView()
                .frame(width: 248, height: 760)
                .environment(SessionStore.sample())
                .environment(AppState())
                .environment(ConnectionStore())
                .environment(SnippetStore(url: nil))
                .environment(\.theme, theme))
        window.orderFront(nil)
        defer { window.close() }
        let reader = WindowReader(window: window)
        try await reader.settle()
        window.isInFront = true
        let row = try #require(views(RowInteractionView.self, in: window.contentView!).first {
            $0.item == SidebarDragItem(kind: .session, id: "nas")
        })
        #expect(try await look(of: row, in: reader, theme: theme) == .none)

        try click(row, in: window)
        #expect(try await look(of: row, in: reader, theme: theme) == .accent)
        window.isInFront = false
        #expect(try await look(of: row, in: reader, theme: theme) == .gray, "with another window in front")
        window.isInFront = true
        #expect(try await look(of: row, in: reader, theme: theme) == .accent)

        let field = try #require(views(NSTextField.self, in: window.contentView!).first { $0.isEditable })
        #expect(window.makeFirstResponder(field))
        #expect(try await look(of: row, in: reader, theme: theme) == .gray, "while typing in the search field")
    }

    @Test(arguments: [false, true])
    func inTheFiles(dark: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("termstead-rows-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["one.txt", "two.txt"] { try Data().write(to: folder.appendingPathComponent(name)) }
        let browser = FileBrowser(localFiles: LocalFiles())
        await browser.load(folder.path)

        let theme = Theme.system(dark: dark, scheme: .graphite)
        func list(_ state: ControlActiveState) -> some View {
            FileBrowserView(browser: browser, title: "Test")
                .frame(width: 300, height: 400)
                .environment(ConnectionStore())
                .environment(AppState())
                .environment(\.controlActiveState, state)
                .environment(\.theme, theme)
        }
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 300, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        let host = NSHostingView(rootView: list(.key))
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        let reader = WindowReader(window: window)
        try await reader.settle()
        let row = try #require(views(FileDragView.self, in: host).first, "no files listed")
        #expect(try await look(of: row, in: reader, theme: theme) == .none)

        try click(row, in: window)
        #expect(browser.selectedPaths.count == 1)
        #expect(try await look(of: row, in: reader, theme: theme) == .accent)
        host.rootView = list(.inactive)
        #expect(try await look(of: row, in: reader, theme: theme) == .gray, "with another window in front")
        host.rootView = list(.key)
        #expect(try await look(of: row, in: reader, theme: theme) == .accent)
        window.makeFirstResponder(nil)
        #expect(try await look(of: row, in: reader, theme: theme) == .gray, "with the keyboard elsewhere")
    }
}
