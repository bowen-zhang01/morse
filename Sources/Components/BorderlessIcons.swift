import SwiftUI

extension View {
    /// Buttons in here are an icon and nothing else: no title, no bezel.
    ///
    /// A borderless button answers only where it draws, and a lone glyph is
    /// some 10 × 12 pt, half of the 20 × 20 pt macOS asks for at the least. So
    /// each gets a box of its own to be hit in.
    func borderlessIcons() -> some View {
        labelStyle(BoxedIconLabelStyle()).buttonStyle(.borderless)
    }
}

private struct BoxedIconLabelStyle: LabelStyle {
    /// Through `.iconOnly`, which keeps the title for VoiceOver.
    func makeBody(configuration: Configuration) -> some View {
        Label(configuration)
            .labelStyle(.iconOnly)
            .frame(minWidth: 24, minHeight: 22)
            .contentShape(Rectangle())
    }
}
