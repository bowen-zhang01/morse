import SwiftUI

/// What a list, a page or a pane says while there is nothing in it, and what
/// to do about that: macOS's own empty view. By itself it writes in the
/// secondary label color, which is 3.9:1 on a light window, so the words are
/// given the app's.
struct EmptyNotice<Actions: View>: View {
    @Environment(\.theme) private var theme
    private let title: String
    private let symbol: String
    private let detail: String
    private let actions: Actions

    init(_ title: String, symbol: String, detail: String, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.symbol = symbol
        self.detail = detail
        self.actions = actions()
    }

    var body: some View {
        ContentUnavailableView {
            Label {
                Text(title).foregroundStyle(theme.textSecondary.color)
            } icon: {
                Image(systemName: symbol)
            }
        } description: {
            Text(detail).foregroundStyle(theme.textSecondary.color)
        } actions: {
            actions
        }
    }
}

extension EmptyNotice where Actions == EmptyView {
    init(_ title: String, symbol: String, detail: String) {
        self.init(title, symbol: symbol, detail: detail) { EmptyView() }
    }
}
