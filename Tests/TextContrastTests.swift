import AppKit
import ApplicationServices
import SwiftUI
import Testing
@testable import Termstead

/// Every word in every form, page and Settings pane can be read: 4.5:1 or more
/// against what is behind it. This is measured on pictures of the windows, not
/// worked out from the theme: wherever a view does not say what color its text
/// has, SwiftUI brings one of its own, and its secondary color — a form's
/// values, the line under a toggle, an empty list — is 3.9:1 in light.
@MainActor
struct TextContrastTests {
    @Test(arguments: [false, true])
    func inTheForms(dark: Bool) async throws {
        let folder = RemoteFile(name: "projects", path: "/home/lab/projects", kind: .directory, size: 0, modified: Date(),
                                permissions: "rwxr-sr-x", owner: "lab", group: "developers")
        var forms: [(String, AnyView)] = ["prod-web-02", "lab-rdp", "lab-vnc", "lab-s3", "lab-telnet"].map {
            ("settings of \($0)", AnyView(SessionSheet(mode: .edit(sessionID: $0))))
        }
        forms += [
            ("new session", AnyView(SessionSheet(mode: .create(parentGroupID: "web")))),
            ("port forwarding", AnyView(PortForwardingSheet(sessionID: "lab-app-tunnels"))),
            ("group", AnyView(GroupSheet(mode: .edit(groupID: "canary")))),
            ("address", AnyView(QuickConnectSheet())),
            ("snippet", AnyView(SnippetSheet(snippetID: nil))),
            ("export", AnyView(SessionTransferSheet(mode: .export(groupID: nil)))),
            ("import", AnyView(SessionTransferSheet(mode: .importFile(groupID: nil)))),
            ("properties", AnyView(FilePropertiesSheet(file: folder, location: folder.path, isBucket: false, canEdit: true,
                                                       theme: .system(dark: dark, scheme: .graphite)) { _ in })),
        ]
        for (name, form) in forms {
            try await check(form.environment(SessionStore.sample()).environment(ConnectionStore())
                .environment(SnippetStore(url: nil, snippets: SnippetStore.sample))
                .environment(AppState()),
                            called: name, width: 600, height: 1400, dark: dark)
        }
    }

    @Test(arguments: [false, true])
    func inSettings(dark: Bool) async throws {
        let before = UserDefaults.standard.string(forKey: "settings.tab")
        defer { UserDefaults.standard.set(before, forKey: "settings.tab") }
        for pane in SettingsView.Pane.allCases {
            UserDefaults.standard.set(pane.rawValue, forKey: "settings.tab")
            try await check(SettingsView().environment(AppState()),
                            called: "Settings, \(pane)", width: 560, height: 1400, dark: dark)
        }
    }

    /// The main window's columns, without its split view: the outer two lie on
    /// glass there, which redraws a text without a color of its own, and that
    /// is not in the picture.
    @Test(arguments: [false, true])
    func inTheColumns(dark: Bool) async throws {
        let empty = SessionStore(tree: [], sessions: [:], selectedID: nil, pinnedIDs: [])
        for (name, sessions, snippets) in [("with sessions", SessionStore.sample(), SnippetStore.sample), ("empty", empty, [])] {
            for page in AppState.InspectorTab.allCases {
                let suite = "termstead-contrast-\(UUID().uuidString)"
                let defaults = try #require(UserDefaults(suiteName: suite))
                defer { defaults.removePersistentDomain(forName: suite) }
                let state = AppState(defaults: defaults)
                state.inspectorTab = page
                let connections = ConnectionStore()
                defer { connections.closeAll() }
                let connects = page != .files
                if connects {
                    connections.add(Connection(sessionID: nil, title: "one", address: "one.example.com", keyDescription: "key ~/.ssh/id"))
                    connections.setLayout(.sideBySide)
                }
                try await check(HStack(spacing: 0) {
                    SidebarView().frame(width: 250)
                    if connects { PaneLayoutView() } else { EmptyStateView() }
                    InspectorView().frame(width: 300)
                }.environment(sessions).environment(connections).environment(SnippetStore(url: nil, snippets: snippets))
                    .environment(state), called: "\(name), \(page)", width: 1280, height: 900, dark: dark)
            }
        }
    }

    // MARK: -

    private func check(_ content: some View, called name: String, width: CGFloat, height: CGFloat,
                       dark: Bool) async throws {
        let window = TallWindow(contentRect: NSRect(x: 100, y: 60, width: width, height: height),
                                styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let theme = Theme.system(dark: dark, scheme: dark ? .graphite : .daylight)
        window.contentView = NSHostingView(rootView: content.environment(\.theme, theme).environment(ThemeStore()))
        window.orderFront(nil)
        defer { window.close() }
        let reader = WindowReader(window: window)
        try await reader.settle()

        // A text scrolled out of sight is not drawn: what counts is how it
        // looks once it is there.
        var contrast: [String: Double] = [:]
        repeat {
            contrast.merge(try contrastOfTexts(in: reader, over: theme.window)) { max($0, $1) }
        } while reader.scrollDown()
        #expect(!contrast.isEmpty, "nothing to read in \(name)")
        for (text, contrast) in contrast.sorted(by: { $0.key < $1.key }) {
            #expect(contrast >= 4.5, "\(name), \(dark ? "dark" : "light"): “\(text)” is \(String(format: "%.2f", contrast)):1")
        }
    }

    /// Of each text, the pixel that stands out the most from the color around
    /// it, which is the one most of its pixels have.
    private func contrastOfTexts(in reader: WindowReader, over ground: RGB) throws -> [String: Double] {
        let content = try #require(reader.window.contentView)
        let picture = try Picture(of: content, over: ground)
        var contrast: [String: Double] = [:]
        for element in reader.elements where element.role == kAXStaticTextRole {
            let text = element.value.isEmpty ? element.name : element.value
            guard !text.isEmpty, element.frame.width > 1, content.bounds.intersects(element.frame) else { continue }
            let here = picture.contrast(in: element.frame)
            contrast[text] = max(contrast[text] ?? 0, here)
        }
        return contrast
    }

    /// Titled windows are otherwise cut to the height of the display.
    private final class TallWindow: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    /// A view as drawn at two pixels a point, whatever the display has, and as
    /// plain numbers: `NSBitmapImageRep.colorAt` takes a minute for all of it.
    private struct Picture {
        private static let scale = 2
        private let context: CGContext

        @MainActor init(of view: NSView, over ground: RGB) throws {
            let size = view.bounds.size
            let width = Int(size.width) * Self.scale, height = Int(size.height) * Self.scale
            let drawn = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            drawn.size = size
            view.cacheDisplay(in: view.bounds, to: drawn)
            context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let area = CGRect(x: 0, y: 0, width: width, height: height)
            context.setFillColor(CGColor(red: ground.r, green: ground.g, blue: ground.b, alpha: 1))
            context.fill(area)
            context.draw(try #require(drawn.cgImage), in: area)
        }

        func contrast(in frame: CGRect) -> Double {
            guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            let scale = CGFloat(Self.scale)
            let place = CGRect(x: frame.minX * scale, y: frame.minY * scale, width: frame.width * scale, height: frame.height * scale)
                .integral.intersection(CGRect(x: 0, y: 0, width: context.width, height: context.height))
            var counts: [UInt32: Int] = [:]
            for y in Int(place.minY)..<Int(place.maxY) {
                for x in Int(place.minX)..<Int(place.maxX) {
                    let at = data + y * context.bytesPerRow + x * 4
                    counts[UInt32(at[0]) << 16 | UInt32(at[1]) << 8 | UInt32(at[2]), default: 0] += 1
                }
            }
            guard let behind = counts.max(by: { $0.value < $1.value })?.key else { return 0 }
            return counts.keys.map { RGB($0).contrast(with: RGB(behind)) }.max() ?? 0
        }
    }
}
