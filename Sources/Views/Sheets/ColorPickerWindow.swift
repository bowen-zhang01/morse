import AppKit
import SwiftUI

/// A color as hue, saturation and brightness, each 0…1 — the space the
/// picker's square and hue strip work in.
struct HSBColor: Equatable {
    var hue: Double
    var saturation: Double
    var brightness: Double

    init(hue: Double, saturation: Double, brightness: Double) {
        self.hue = hue
        self.saturation = saturation
        self.brightness = brightness
    }

    init(_ rgb: RGB) {
        let color = rgb.nsColor.usingColorSpace(.sRGB) ?? rgb.nsColor
        hue = Double(color.hueComponent)
        saturation = Double(color.saturationComponent)
        brightness = Double(color.brightnessComponent)
    }

    var rgb: RGB {
        let color = NSColor(hue: hue, saturation: saturation, brightness: brightness, alpha: 1)
            .usingColorSpace(.sRGB)!
        return RGB(r: Double(color.redComponent), g: Double(color.greenComponent), b: Double(color.blueComponent))
    }
}

/// The "Custom color…" dialog, laid out like Photoshop's Color Picker: a big
/// saturation × brightness square, the hue as a vertical strip beside it, the
/// new color over the current one, the values as H S B, R G B and hex. Nothing
/// changes until it is confirmed.
///
/// It opens over a form that is itself app-modal, so it runs a modal session
/// of its own nested inside the form's — the form is blocked while it is up,
/// as Photoshop's dialog behind the picker is. `AppModal` cannot do this: it
/// waits for the default run-loop mode, which a modal session never returns
/// to, so this starts from the modal-panel mode instead.
@MainActor
enum ColorPickerWindow {
    private static var window: NSPanel?

    static func present(start: RGB, over parent: NSWindow?, theme: Theme,
                        onPick: @escaping (RGB) -> Void) {
        guard window == nil else { return }
        let panel = PickerPanel(contentRect: .zero,
                                styleMask: [.titled, .closable],
                                backing: .buffered, defer: false)
        let finish: (RGB?) -> Void = { picked in
            close()
            if let picked { onPick(picked) }
        }
        let content = ColorPickerView(start: start, onOK: { finish($0) }, onCancel: { finish(nil) })
            .environment(\.theme, theme)
        let controller = NSHostingController(rootView: content)
        panel.contentViewController = controller
        panel.title = "Custom Color"
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        panel.worksWhenModal = true
        panel.level = .modalPanel
        panel.appearance = theme.appearance
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.onCancel = { finish(nil) }
        panel.setContentSize(controller.view.fittingSize)

        // Centred on the form it belongs to, a little high, like a dialog.
        if let parent {
            let frame = panel.frame
            let origin = NSPoint(x: parent.frame.midX - frame.width / 2,
                                 y: parent.frame.midY - frame.height / 2 + 40)
            panel.setFrameOrigin(origin)
            parent.addChildWindow(panel, ordered: .above)
        } else {
            panel.center()
        }
        window = panel
        panel.makeKeyAndOrderFront(nil)

        RunLoop.main.perform(inModes: [.modalPanel, .default]) { [weak panel] in
            MainActor.assumeIsolated {
                guard let panel, panel.isVisible, window === panel else { return }
                NSApp.runModal(for: panel)
            }
        }
    }

    static func close() {
        guard let panel = window else { return }
        window = nil
        if NSApp.modalWindow === panel {
            NSApp.stopModal()
            // As in `AppModal.end`: a stop only lands after the next event.
            if let wake = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                             timestamp: 0, windowNumber: 0, context: nil,
                                             subtype: 0, data1: 0, data2: 0) {
                NSApp.postEvent(wake, atStart: true)
            }
        }
        panel.parent?.removeChildWindow(panel)
        panel.close()
    }

    static var isOpen: Bool { window != nil }

    private final class PickerPanel: NSPanel {
        var onCancel: (() -> Void)?
        override func cancelOperation(_ sender: Any?) { onCancel?() }
        override var canBecomeKey: Bool { true }
        override func close() {
            // The close button goes through here too; treat it as Cancel.
            if ColorPickerWindow.window === self {
                onCancel?()
            } else {
                super.close()
            }
        }
    }
}

struct ColorPickerView: View {
    @Environment(\.theme) private var theme
    let start: RGB
    var onOK: (RGB) -> Void
    var onCancel: () -> Void

    @State private var hsb: HSBColor
    @State private var hexText: String

    private static let squareSide: CGFloat = 256
    private static let stripWidth: CGFloat = 20

    init(start: RGB, onOK: @escaping (RGB) -> Void, onCancel: @escaping () -> Void) {
        self.start = start
        self.onOK = onOK
        self.onCancel = onCancel
        _hsb = State(initialValue: HSBColor(start))
        _hexText = State(initialValue: String(start.hex.dropFirst()))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                // What they set by hand, the fields beside them say and take.
                square.accessibilityHidden(true)
                hueStrip.accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 14) {
                    comparison
                    Spacer(minLength: 0)
                    fields
                }
                .frame(width: 150, height: Self.squareSide)
            }
            .padding(20)
            Divider()
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Use Color") { onOK(hsb.rgb) }
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .fixedSize()
    }

    // MARK: - Square and strip

    /// Saturation left to right, brightness bottom to top: white fading in
    /// from the left over the pure hue, and black rising from the bottom.
    private var square: some View {
        let side = Self.squareSide
        return ZStack {
            Rectangle().fill(HSBColor(hue: hsb.hue, saturation: 1, brightness: 1).rgb.color)
            LinearGradient(colors: [RGB(0xFFFFFF).color, RGB(0xFFFFFF).color(0)],
                           startPoint: .leading, endPoint: .trailing)
            LinearGradient(colors: [RGB(0x000000).color(0), RGB(0x000000).color],
                           startPoint: .top, endPoint: .bottom)
            Circle()
                .strokeBorder(hsb.brightness > 0.55 && hsb.saturation < 0.45
                              ? RGB(0x000000).color : RGB(0xFFFFFF).color, lineWidth: 1.5)
                .frame(width: 12, height: 12)
                .position(x: hsb.saturation * side, y: (1 - hsb.brightness) * side)
        }
        .frame(width: side, height: side)
        .clipped()
        .overlay(Rectangle().strokeBorder(theme.border.color, lineWidth: 1))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
            hsb.saturation = clamp(value.location.x / side)
            hsb.brightness = 1 - clamp(value.location.y / side)
            syncHex()
        })
    }

    /// Red at the top and bottom, through the spectrum, as in Photoshop.
    private var hueStrip: some View {
        let side = Self.squareSide
        return ZStack(alignment: .top) {
            LinearGradient(colors: stride(from: 1.0, through: 0.0, by: -1.0 / 6).map {
                               HSBColor(hue: $0, saturation: 1, brightness: 1).rgb.color
                           },
                           startPoint: .top, endPoint: .bottom)
                .overlay(Rectangle().strokeBorder(theme.border.color, lineWidth: 1))
            // Photoshop's pair of arrows, as one bar across the strip.
            RoundedRectangle(cornerRadius: 1.5)
                .strokeBorder(RGB(0xFFFFFF).color, lineWidth: 2)
                .background(RoundedRectangle(cornerRadius: 1.5).strokeBorder(RGB(0x000000).color(0.5), lineWidth: 3))
                .frame(width: Self.stripWidth + 6, height: 6)
                .offset(y: (1 - hsb.hue) * side - 3)
        }
        .frame(width: Self.stripWidth, height: side)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
            hsb.hue = 1 - clamp(value.location.y / side)
            syncHex()
        })
    }

    // MARK: - New and current

    private var comparison: some View {
        VStack(alignment: .center, spacing: 4) {
            Text("New")
                .font(.subheadline)
                .foregroundStyle(theme.textSecondary.color)
            VStack(spacing: 0) {
                Rectangle().fill(hsb.rgb.color).frame(height: 34)
                // Photoshop's "current" swatch puts the old color back on click.
                Button {
                    hsb = HSBColor(start)
                    syncHex()
                } label: {
                    Rectangle().fill(start.color).frame(height: 34)
                }
                .buttonStyle(.plain)
                .help("Back to the current color")
                .accessibilityLabel("Back to the current color")
            }
            .frame(width: 88)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(theme.border.color, lineWidth: 1)
            }
            Text("Current")
                .font(.subheadline)
                .foregroundStyle(theme.textSecondary.color)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Values

    private var fields: some View {
        let rgb = hsb.rgb
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 6) {
                    number("H", "Hue", value: Int((hsb.hue * 360).rounded()), unit: "°", range: 0...360) {
                        hsb.hue = Double($0) / 360
                    }
                    number("S", "Saturation", value: Int((hsb.saturation * 100).rounded()), unit: "%", range: 0...100) {
                        hsb.saturation = Double($0) / 100
                    }
                    number("B", "Brightness", value: Int((hsb.brightness * 100).rounded()), unit: "%", range: 0...100) {
                        hsb.brightness = Double($0) / 100
                    }
                }
                // Each column read down, not the two across.
                .accessibilityElement(children: .contain)
                VStack(spacing: 6) {
                    number("R", "Red", value: Int((rgb.r * 255).rounded()), unit: "", range: 0...255) {
                        setRGB(RGB(r: Double($0) / 255, g: rgb.g, b: rgb.b))
                    }
                    number("G", "Green", value: Int((rgb.g * 255).rounded()), unit: "", range: 0...255) {
                        setRGB(RGB(r: rgb.r, g: Double($0) / 255, b: rgb.b))
                    }
                    number("B", "Blue", value: Int((rgb.b * 255).rounded()), unit: "", range: 0...255) {
                        setRGB(RGB(r: rgb.r, g: rgb.g, b: Double($0) / 255))
                    }
                }
                .accessibilityElement(children: .contain)
            }
            HStack(spacing: 6) {
                Text("#")
                    .monospaced()
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(width: 12, alignment: .trailing)
                    .accessibilityHidden(true)
                TextField("", text: $hexText)
                    .textFieldStyle(.roundedBorder)
                    .monospaced()
                    .onSubmit(applyHex)
                    .onChange(of: hexText) { if hexText.count == 6 { applyHex() } }
                    .accessibilityLabel("Hex color")
            }
            .padding(.top, 4)
        }
    }

    /// One labelled value, committed on Return or when focus leaves it. The
    /// letter is the usual one; two of them are B, so VoiceOver says the name.
    private func number(_ letter: String, _ name: String, value: Int, unit: String, range: ClosedRange<Int>,
                        set: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 5) {
            Text(letter)
                .foregroundStyle(theme.textSecondary.color)
                .frame(width: 12, alignment: .trailing)
                .help(name)
                .accessibilityHidden(true)
            TextField("", value: Binding(get: { value },
                                         set: { set(min(range.upperBound, max(range.lowerBound, $0))); syncHex() }),
                      format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .frame(width: 42)
                .accessibilityLabel(name)
            Text(unit)
                .foregroundStyle(theme.textSecondary.color)
                .frame(width: 12, alignment: .leading)
        }
    }

    private func setRGB(_ rgb: RGB) {
        var next = HSBColor(rgb)
        // A grey has no hue of its own; keep the one the strip shows.
        if next.saturation == 0 || next.brightness == 0 { next.hue = hsb.hue }
        hsb = next
    }

    private func syncHex() { hexText = String(hsb.rgb.hex.dropFirst()) }

    private func applyHex() {
        guard let rgb = RGB(hex: hexText.trimmingCharacters(in: .whitespaces)) else { return }
        setRGB(rgb)
    }

    private func clamp(_ value: Double) -> Double { min(1, max(0, value)) }
}
