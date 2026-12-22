import AppKit
import ApplicationServices
import SwiftUI
import Testing
@testable import Termstead

/// Works a window of a test's own as VoiceOver would: its controls are found
/// by the names read out for them, and pressed through the accessibility API.
/// A form can then be laid out anew without its tests being measured again, and
/// a control without a name is found out. Nothing touches the real keyboard or
/// pointer; asking about one's own process needs no permission and is answered
/// right on this thread.
@MainActor
struct WindowReader {
    let window: NSWindow

    init(window: NSWindow) {
        self.window = window
        // Titles repeat, and a window's own may change as the test goes on.
        window.setAccessibilityIdentifier("test-\(window.windowNumber)")
    }

    /// Opens a view in a window of its own, to be closed by the test.
    static func open(_ content: some View, width: CGFloat, height: CGFloat) async throws -> WindowReader {
        let window = NSWindow(contentRect: NSRect(x: 200, y: 200, width: width, height: height),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = NSHostingView(rootView: content)
        window.makeKeyAndOrderFront(nil)
        let reader = WindowReader(window: window)
        try await reader.settle()
        return reader
    }

    /// Long enough for SwiftUI to lay out, or to act on what was just done.
    func settle() async throws {
        for _ in 0..<12 { try await Task.sleep(for: .milliseconds(25)) }
        window.contentView?.layoutSubtreeIfNeeded()
    }

    struct Element {
        fileprivate let ref: AXUIElement
        var role: String
        /// What VoiceOver says: the control's own name, or its label's.
        var name: String
        var value: String
        /// In the window's content, measured from its top left.
        var frame: CGRect
        var isEnabled: Bool
        var isSelected: Bool
        var actions: [String]

        /// What a click or Space does.
        @MainActor func press() throws {
            #expect(isEnabled, "\(name) cannot be pressed")
            #expect(AXUIElementPerformAction(ref, kAXPressAction as CFString) == .success, "pressing \(name)")
        }
    }

    /// The controls a person can act on.
    static let controls: Set<String> = [
        kAXButtonRole, kAXTextFieldRole, kAXTextAreaRole, kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole,
        kAXMenuButtonRole, kAXSliderRole, kAXIncrementorRole, kAXComboBoxRole, kAXDisclosureTriangleRole
    ]

    /// Everything in the window, outermost first, but for what the system's
    /// scroll bars and steppers are made of.
    var elements: [Element] {
        guard let root else { return [] }
        var found: [Element] = []
        func walk(_ ref: AXUIElement, depth: Int) {
            guard depth < 60 else { return }
            let element = read(ref)
            found.append(element)
            guard element.role != kAXScrollBarRole, element.role != kAXIncrementorRole else { return }
            for child in Self.list(ref, kAXChildrenAttribute) { walk(child, depth: depth + 1) }
        }
        walk(root, depth: 0)
        return found
    }

    var controls: [Element] { elements.filter { Self.controls.contains($0.role) } }

    func has(_ name: String) -> Bool { elements.contains { $0.name == name } }

    func control(_ name: String) throws -> Element {
        let named = controls.filter { $0.name == name }
        return try #require(named.first, "no control is called \(name): \(controls.map(\.name))")
    }

    func press(_ name: String) throws { try control(name).press() }

    /// Puts the keyboard in a field and types, as the field editor sees it.
    func type(_ text: String, into name: String) throws {
        let element = try control(name)
        let content = try #require(window.contentView)
        let center = CGPoint(x: element.frame.midX, y: element.frame.midY)
        func fields(in view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields(in:))
        }
        let field = try #require(fields(in: content).first { frame(of: $0).contains(center) }, "\(name) is no text field")
        window.makeFirstResponder(field)
        let editor = try #require(field.currentEditor() as? NSTextView, "\(name) does not take the keyboard")
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    /// Brings the end of a form that scrolls into sight.
    func scrollToEnd() {
        while scrollDown() {}
    }

    /// Moves a form that scrolls on by what it shows. False at its end.
    func scrollDown() -> Bool {
        func scrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.documentView != nil { return scroll }
            return view.subviews.lazy.compactMap(scrollView(in:)).first
        }
        guard let scroll = window.contentView.flatMap(scrollView(in:)), let document = scroll.documentView else { return false }
        let clip = scroll.contentView
        let step = document.isFlipped ? clip.bounds.height : -clip.bounds.height
        let before = clip.bounds.origin.y
        clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: step)).origin)
        scroll.reflectScrolledClipView(clip)
        return abs(clip.bounds.origin.y - before) >= 1
    }

    /// The window's content as it is drawn.
    func picture() throws -> NSBitmapImageRep {
        let view = try #require(window.contentView)
        let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        return picture
    }

    /// The color drawn at a point of one of the window's views. The picture
    /// leaves out what is behind the views, which is what `ground` stands for.
    func color(at point: NSPoint, in view: NSView, over ground: RGB) throws -> RGB {
        let content = try #require(window.contentView)
        let picture = try picture()
        let place = view.convert(point, to: content)
        let scale = Double(picture.pixelsWide) / content.bounds.width
        let y = content.isFlipped ? place.y : content.bounds.height - place.y
        let color = try #require(picture.colorAt(x: Int(place.x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
        return ground.mix(RGB(r: color.redComponent, g: color.greenComponent, b: color.blueComponent), color.alphaComponent)
    }

    /// Saves the picture among the temporary files, for a person to look at,
    /// and says where.
    func savePicture(as name: String) throws {
        let png = try #require(picture().representation(using: .png, properties: [:]))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("termstead-\(name).png")
        try png.write(to: url)
        print("PICTURE \(url.path)")
    }

    // MARK: -

    /// The window among the process's own.
    private var root: AXUIElement? {
        let app = AXUIElementCreateApplication(getpid())
        return Self.list(app, kAXWindowsAttribute).first {
            Self.string($0, kAXIdentifierAttribute) == window.accessibilityIdentifier()
        }
    }

    private func read(_ ref: AXUIElement) -> Element {
        var name = Self.string(ref, kAXDescriptionAttribute)
        if name.isEmpty { name = Self.string(ref, kAXTitleAttribute) }
        if name.isEmpty, let label = Self.attribute(ref, kAXTitleUIElementAttribute), CFGetTypeID(label) == AXUIElementGetTypeID() {
            let label = label as! AXUIElement
            name = [kAXValueAttribute, kAXDescriptionAttribute, kAXTitleAttribute].lazy
                .map { Self.string(label, $0) }.first { !$0.isEmpty } ?? ""
        }
        let content = window.contentView.map { Self.flipped(window.convertToScreen($0.convert($0.bounds, to: nil))) } ?? .zero
        let frame = Self.frame(ref)
        var actions: CFArray?
        AXUIElementCopyActionNames(ref, &actions)
        return Element(ref: ref, role: Self.string(ref, kAXRoleAttribute), name: name,
                       value: Self.attribute(ref, kAXValueAttribute).map { "\($0)" } ?? "",
                       frame: frame.offsetBy(dx: -content.minX, dy: -content.minY),
                       isEnabled: (Self.attribute(ref, kAXEnabledAttribute) as? Bool) ?? true,
                       isSelected: (Self.attribute(ref, kAXSelectedAttribute) as? Bool) ?? false,
                       actions: actions as? [String] ?? [])
    }

    private func frame(of view: NSView) -> CGRect {
        guard let content = window.contentView else { return .zero }
        let rect = view.convert(view.bounds, to: content)
        return content.isFlipped ? rect
            : CGRect(x: rect.minX, y: content.bounds.height - rect.maxY, width: rect.width, height: rect.height)
    }

    private static func attribute(_ ref: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        return AXUIElementCopyAttributeValue(ref, name as CFString, &value) == .success ? value : nil
    }

    private static func string(_ ref: AXUIElement, _ name: String) -> String {
        attribute(ref, name) as? String ?? ""
    }

    private static func list(_ ref: AXUIElement, _ name: String) -> [AXUIElement] {
        attribute(ref, name) as? [AXUIElement] ?? []
    }

    private static func frame(_ ref: AXUIElement) -> CGRect {
        var origin = CGPoint.zero, size = CGSize.zero
        if let value = attribute(ref, kAXPositionAttribute) { AXValueGetValue(value as! AXValue, .cgPoint, &origin) }
        if let value = attribute(ref, kAXSizeAttribute) { AXValueGetValue(value as! AXValue, .cgSize, &size) }
        return CGRect(origin: origin, size: size)
    }

    /// AppKit measures from the bottom of the first display, accessibility from
    /// its top.
    private static func flipped(_ rect: CGRect) -> CGRect {
        let height = NSScreen.screens.first?.frame.maxY ?? 0
        return CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }
}
