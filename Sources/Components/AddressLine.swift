import SwiftUI

/// A saved machine's address and the hosts it is reached through. The address
/// is kept whole for as long as it fits and the route gives way: as one text
/// cut in the middle, what was left named neither.
struct AddressLine: View {
    @Environment(\.theme) private var theme
    var session: Session

    var body: some View {
        HStack(spacing: 4) {
            Text(session.address)
                .truncationMode(.middle)
                .layoutPriority(1)
            if let route = session.jumpSummary {
                Text(route).truncationMode(.tail)
            }
        }
        .font(.subheadline)
        .monospacedDigit()
        .foregroundStyle(theme.textSecondary.color)
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}
