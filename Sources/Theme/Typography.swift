import SwiftUI

/// The app's type.
///
/// Everything around the terminal is set in San Francisco at the sizes of
/// macOS's own text styles, and in SF Mono where a person may have to compare
/// or copy character by character: an address, a path, a fingerprint. New views
/// should ask for the styles by name (`.body`, `.callout`, `.subheadline`).
/// `ui`, `mono` and their `NSFont` twins are there for views merged from
/// upstream, which gives sizes in points: they compile, and land on the nearest
/// style's size, so that no view keeps an odd half point.
///
/// JetBrains Mono is bundled for the terminal alone (`ThemeStore.terminalFont`).
enum SBFont {
    enum UIWeight {
        case regular, medium, semibold

        var weight: Font.Weight {
            switch self {
            case .regular: .regular
            case .medium: .medium
            case .semibold: .semibold
            }
        }

        var nsWeight: NSFont.Weight {
            switch self {
            case .regular: .regular
            case .medium: .medium
            case .semibold: .semibold
            }
        }
    }

    /// The terminal's bundled face, addressed by PostScript name: asking for
    /// the family could find another version the user has installed. Regular
    /// and Bold only: SwiftTerm finds Bold through the family.
    enum MonoWeight {
        case regular, bold

        var postScriptName: String {
            switch self {
            case .regular: "JetBrainsMono-Regular"
            case .bold: "JetBrainsMono-Bold"
            }
        }
    }

    /// The point sizes of macOS's text styles, footnote to large title.
    static func textStyleSize(_ size: CGFloat) -> CGFloat {
        switch size {
        case ..<10.5: 10
        case ..<11.5: 11
        case ..<12.5: 12
        case ..<14.5: 13
        case ..<16: 15
        case ..<19.5: 17
        case ..<24: 22
        default: 26
        }
    }

    static func ui(_ size: CGFloat, _ weight: UIWeight = .regular) -> Font {
        .system(size: textStyleSize(size), weight: weight.weight)
    }

    static func mono(_ size: CGFloat, _ weight: MonoWeight = .regular) -> Font {
        .system(size: textStyleSize(size), weight: weight == .bold ? .bold : .regular, design: .monospaced)
    }

    static func nsUI(_ size: CGFloat, _ weight: UIWeight = .regular) -> NSFont {
        .systemFont(ofSize: textStyleSize(size), weight: weight.nsWeight)
    }

    static func nsMono(_ size: CGFloat, _ weight: MonoWeight = .regular) -> NSFont {
        .monospacedSystemFont(ofSize: textStyleSize(size), weight: weight == .bold ? .bold : .regular)
    }

    /// Logs the faces that failed to register. Called once at launch so a
    /// missing or misnamed TTF surfaces immediately instead of as silent
    /// fallback text in the terminal.
    static func verifyBundledFonts() {
        let expected = [MonoWeight.regular, .bold].map(\.postScriptName) + ["SymbolsNFM"]
        let missing = expected.filter { NSFont(name: $0, size: 12) == nil }
        if !missing.isEmpty {
            print("[\(appName)] bundled fonts failed to register: \(missing.joined(separator: ", "))")
        }
    }
}
