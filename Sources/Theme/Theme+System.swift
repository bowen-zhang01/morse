import SwiftUI

extension Theme {
    /// Everything around the terminal — sidebar, tabs, inspector, forms,
    /// Settings — in macOS's own colors, light or dark, with the user's accent.
    /// The terminal itself, and only it, is drawn in `scheme`.
    ///
    /// The system's colors are read out as numbers rather than used as
    /// `NSColor`s, for two reasons. Views mix and compare them. And two of
    /// them do not carry text as they come: on a white window the secondary
    /// label is 3.95:1 and the system red 3.57:1, below the 4.5:1 WCAG asks of
    /// text this size. Fills and strokes take the system's value untouched;
    /// what draws words is moved towards the label color only as far as it
    /// takes to read — on the window, the sidebar, a field and the inspector's
    /// rows alike. A selected row has colors of its own (`selectedRow`).
    ///
    /// AppKit's high-contrast appearances resolve these to the same values, so
    /// Increase Contrast is answered here: 7:1 for text, and separators strong
    /// enough to be seen as edges (3:1).
    static func system(dark: Bool, increaseContrast: Bool = false, scheme: Theme) -> Theme {
        let palette = SystemPalette(dark: dark)
        let window = palette.window
        let label = palette.color(.labelColor)
        let sidebar = palette.color(.underPageBackgroundColor)
        let field = palette.color(.textBackgroundColor)
        let accent = palette.color(.controlAccentColor)

        let floor = increaseContrast ? 7 : GroupColor.minimumContrast
        // `label` tops out at 12:1 to 15:1; black and white are what is left
        // when Increase Contrast wants more than it has to give.
        let extreme = dark ? RGB(0xFFFFFF) : RGB(0x000000)
        // The rows of a form in the inspector: glass, darker in light than the
        // plain sidebar, and the rows' own fill on it. No system color says
        // what comes of that; on screen it is #E6E6E6 and #2E2D2B.
        let row = sidebar.mix(extreme, dark ? 0.03 : 0.065)
        func text(_ color: NSColor) -> RGB {
            GroupColor.readable(palette.color(color), against: [window, sidebar, field, row],
                                toward: extreme, minimum: floor)
        }
        let secondary = text(.secondaryLabelColor)
        let separator = palette.color(.separatorColor)
        func edge(_ strength: Double) -> RGB { window.mix(label, strength) }

        return Theme(
            id: "system-\(dark ? "dark" : "light")\(increaseContrast ? "-contrast" : "")-\(scheme.id)",
            name: dark ? "Dark" : "Light",
            kind: dark ? .dark : .light,
            window: window,
            chrome: window,
            sidebar: sidebar,
            terminal: scheme.terminal,
            field: field,
            inset: palette.color(.quaternarySystemFill),
            elevated: dark ? sidebar : window,
            // `selectedFill` on a sidebar of glass, which comes out a little
            // darker than the plain one in light, and lighter in dark.
            selected: sidebar.mix(extreme, dark ? 0.18 : 0.15),
            selectedInFocus: GroupColor.readable(palette.color(.selectedContentBackgroundColor),
                                                 against: [RGB(0xFFFFFF)], toward: RGB(0x000000), minimum: floor),
            selectedStrong: palette.color(.unemphasizedSelectedContentBackgroundColor),
            border: increaseContrast ? edge(0.5) : separator,
            borderStrong: edge(increaseContrast ? 0.6 : 0.2),
            borderStronger: edge(increaseContrast ? 0.7 : 0.3),
            text: increaseContrast ? extreme : label,
            textSecondary: secondary,
            // Two levels of text and a disabled one. The third and fourth the
            // schemes carry would sit under the floor above.
            textMuted: secondary,
            textFaint: secondary,
            disabled: palette.color(.tertiaryLabelColor),
            accent: accent,
            accentHover: accent.mix(label, 0.15),
            onAccent: accent.onTop,
            accentText: text(.controlAccentColor),
            danger: text(.systemRed),
            warning: text(.systemOrange),
            success: text(.systemGreen),
            ansiText: scheme.ansiText,
            ansiGreen: scheme.ansiGreen,
            ansiBlue: scheme.ansiBlue,
            ansiYellow: scheme.ansiYellow,
            ansiRed: scheme.ansiRed,
            ansiDim: scheme.ansiDim,
            minimumContrast: floor
        )
    }

    /// Behind a selected row while something else has the keyboard. Laid over
    /// the list's ground rather than mixed with it, as macOS does: a sidebar of
    /// glass has no one color.
    var selectedFill: Color {
        isDark ? RGB(0xFFFFFF).color(0.14) : RGB(0x000000).color(0.11)
    }

    /// This theme inside a selected row (`RowSelection`).
    func selectedRow(hasKeyboard: Bool) -> Theme {
        var row = self
        guard hasKeyboard else {
            for token in [\Theme.textSecondary, \.accentText, \.danger, \.warning, \.success] {
                row[keyPath: token] = GroupColor.readable(self[keyPath: token], against: [selected], toward: text,
                                                          minimum: minimumContrast)
            }
            return row
        }
        let white = RGB(0xFFFFFF)
        row.window = selectedInFocus
        row.text = white
        row.textSecondary = white
        row.accent = white
        row.accentText = white
        row.danger = white
        row.warning = white
        row.success = white
        return row
    }
}

/// macOS's semantic colors as they look in one appearance, whatever appearance
/// the app happens to be drawing in — translucent ones laid over the window's
/// background, which is what most of them sit on.
private struct SystemPalette {
    private let appearance: NSAppearance
    let window: RGB

    init(dark: Bool) {
        appearance = NSAppearance(named: dark ? .darkAqua : .aqua) ?? .currentDrawing()
        window = Self.resolve(.windowBackgroundColor, in: appearance)
            .map { RGB(r: $0.redComponent, g: $0.greenComponent, b: $0.blueComponent) }
            ?? RGB(dark ? 0x1E1E1E : 0xFFFFFF)
    }

    func color(_ color: NSColor) -> RGB {
        guard let resolved = Self.resolve(color, in: appearance) else { return window }
        let opaque = RGB(r: resolved.redComponent, g: resolved.greenComponent, b: resolved.blueComponent)
        return window.mix(opaque, resolved.alphaComponent)
    }

    private static func resolve(_ color: NSColor, in appearance: NSAppearance) -> NSColor? {
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.sRGB) }
        return resolved
    }
}

extension RGB {
    /// Black or white, whichever reads better on this color. White wins a
    /// near tie: on the system's blue black is a hair ahead by the formula,
    /// and no Mac button has ever looked like that.
    var onTop: RGB {
        let white = RGB(0xFFFFFF), black = RGB(0x000000)
        return contrast(with: white) >= 3 ? white : black
    }
}
