import SwiftUI
import Testing
@testable import Termstead

@MainActor
struct GroupColorTests {
    @Test func noColorStopsTheParentsColor() {
        let store = SessionStore.sample()
        // canary sits in the red "web" group and has its own orange.
        store.setColor("none", forGroup: "canary")
        #expect(store.color(forSession: "prod-web-02") == nil)
        #expect(GroupColor.rgb(for: store.effectiveColorID(ofGroup: "canary")) == nil)
        // The parent keeps its color.
        #expect(store.color(forSession: "prod-web-01") != nil)
    }

    @Test func inheritingTakesTheParentsColor() {
        let store = SessionStore.sample()
        store.setColor(nil, forGroup: "canary")
        #expect(store.colorID(forSession: "prod-web-02") == "red")
    }

    @Test func noColorIsSavedAsSuch() throws {
        let store = SessionStore.sample()
        store.setColor("none", forGroup: "canary")
        let restored = SessionStore(snapshot: store.snapshot)
        #expect(restored.colorID(ofGroup: "canary") == "none")
        #expect(restored.color(forSession: "prod-web-02") == nil)
    }

    /// Around the terminal a group's color is on tiles and folders, never on
    /// words, and WCAG asks 3:1 of those.
    @Test func tilesAndFoldersStandOutInTheSidebar() throws {
        for dark in [false, true] {
            let theme = Theme.system(dark: dark, scheme: .graphite)
            let fill = try #require(NSColor(theme.selectedFill).usingColorSpace(.sRGB))
            let selected = theme.sidebar.mix(RGB(r: fill.redComponent, g: fill.greenComponent, b: fill.blueComponent),
                                             fill.alphaComponent)
            for swatch in GroupColor.palette {
                guard let color = GroupColor.rgb(for: swatch.id, on: theme) else { continue }
                for (place, ground) in [("the sidebar", theme.sidebar), ("a selected row", selected)] {
                    let ratio = color.contrast(with: ground)
                    #expect(ratio >= 3, "\(swatch.label) on \(place), \(dark ? "dark" : "light"): \(ratio)")
                }
            }
        }
    }
}
