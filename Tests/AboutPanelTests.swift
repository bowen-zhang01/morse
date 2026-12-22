import AppKit
import Testing
@testable import Termstead

@MainActor
struct AboutPanelTests {
    /// The About panel names the website and the source, as links.
    @Test func theCreditsLinkTheWebsiteAndTheSource() {
        let credits = AboutPanel.credits
        var links: [URL] = []
        credits.enumerateAttribute(.link, in: NSRange(location: 0, length: credits.length)) { value, _, _ in
            if let url = value as? URL { links.append(url) }
        }
        #expect(links == [AboutPanel.website, AboutPanel.source])
        #expect(credits.string.contains("khorenyan.com/termstead"))
    }

    /// The app menu opens with About, then Check for Updates — in a build that
    /// has a feed to check. Without one the item could never do anything.
    @Test func theAppMenuStartsWithAbout() throws {
        let appMenu = try #require(NSApp.mainMenu?.items.first?.submenu)
        let titles = appMenu.items.filter { !$0.isSeparatorItem }.map(\.title)
        #expect(titles.first == "About Termstead")
        #expect(titles.contains("Check for Updates…") == AppUpdater.isAvailable)
        #expect(titles.filter { $0.hasPrefix("About") }.count == 1)
    }

    /// The original's feed would replace this app with the original.
    @Test func noUpdateComesFromTheOriginal() {
        let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String
        #expect(feed?.contains("pkhorenyan") != true)
    }
}
