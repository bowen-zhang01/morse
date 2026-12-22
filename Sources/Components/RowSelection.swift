import SwiftUI

/// A selected row, as macOS draws one in its own lists: white on the accent
/// while the list has the keyboard, the usual text on gray while something else
/// does. Which of the two says where the arrows and Return will go.
///
/// What the row holds is handed a theme of colors that read on either, so that
/// its parts need not know about the selection. Only what has a color of its
/// own — a tile, a folder — asks for `backgroundProminence`, SwiftUI's own word
/// for a row on the accent.
struct RowSelection: ViewModifier {
    @Environment(\.theme) private var theme
    var isSelected: Bool
    var hasKeyboard: Bool
    var radius: CGFloat = 6

    func body(content: Content) -> some View {
        content
            .environment(\.theme, isSelected ? theme.selectedRow(hasKeyboard: hasKeyboard) : theme)
            .environment(\.backgroundProminence, isSelected && hasKeyboard ? .increased : .standard)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(hasKeyboard ? theme.selectedInFocus.color : theme.selectedFill)
                }
            }
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
