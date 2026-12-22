import SwiftUI

/// A question that belongs to one tab — trust a certificate, a login, a desktop's
/// scale — laid over that tab instead of put up as an alert: the other tabs can
/// be used meanwhile, as with ssh's own questions in a terminal.
struct QuestionCard<Content: View>: View {
    @Environment(\.theme) private var theme
    var width: CGFloat = 420
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        ZStack {
            Color.black.opacity(theme.isDark ? 0.5 : 0.3)
            VStack(alignment: .leading, spacing: 14) { content }
                .foregroundStyle(theme.text.color)
                .padding(20)
                .frame(maxWidth: width, alignment: .leading)
                .background(theme.window.color, in: shape)
                .overlay { shape.strokeBorder(theme.borderStrong.color, lineWidth: 1) }
                .shadow(color: .black.opacity(0.25), radius: 16, y: 6)
                // A pane can be narrower than the card.
                .padding(12)
        }
    }
}

/// What a card asks, with a symbol that says how much it matters.
struct QuestionTitle: View {
    @Environment(\.theme) private var theme
    var text: String
    var symbol: String
    var isWarning = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle((isWarning ? theme.danger : theme.accent).color)
                .accessibilityHidden(true)
            Text(text)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        }
    }
}

/// The certificate a server presented, with what a person can compare.
struct CertificateDetails: View {
    @Environment(\.theme) private var theme
    var server: String
    var subject: String
    var fingerprint: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            detail("Server", server)
            if !subject.isEmpty { detail("Certificate", subject) }
            detail("SHA-256", fingerprintLines, isMono: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.inset.color, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    /// Sixteen bytes to a line: broken wherever the card ended, a line began
    /// with a colon and the last held a single letter — hard to compare.
    private var fingerprintLines: String {
        let bytes = fingerprint.split(separator: ":")
        return stride(from: 0, to: bytes.count, by: 16)
            .map { bytes[$0..<min($0 + 16, bytes.count)].joined(separator: ":") }
            .joined(separator: "\n")
    }

    private func detail(_ label: String, _ value: String, isMono: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(theme.textSecondary.color)
            Text(value)
                .font(isMono ? .callout.monospaced() : .callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
