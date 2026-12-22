import Foundation
#if canImport(Sparkle)
import Sparkle
#endif

/// Updates outside the App Store, through Sparkle: an automatic check a day
/// against the appcast published with each release (`SUFeedURL` in
/// Info.plist), and "Check for Updates…" in the app menu. Sparkle verifies the
/// download against `SUPublicEDKey` before it replaces anything.
///
/// **This fork names no feed**, so none of that happens. The original's feed
/// would offer its next release here, and installing it replaces this app with
/// the original. Publishing builds of your own, put your `SUFeedURL`,
/// `SUPublicEDKey` and `SUEnableAutomaticChecks` into Info.plist: the check and
/// the menu item come back with them. `scripts/build-local.sh` builds without
/// Sparkle altogether.
///
/// Never started in a developer's launch (`DevelopmentLaunch`): a Debug build,
/// a test run or an `-sb-*` flag would otherwise offer to replace the build
/// under development with the published one.
@MainActor
final class AppUpdater {
    /// Whether this build has anywhere to get an update from.
    static let isAvailable: Bool = {
        #if canImport(Sparkle)
        Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil
        #else
        false
        #endif
    }()

    #if canImport(Sparkle)
    private let controller: SPUStandardUpdaterController?
    #endif
    let isActive: Bool

    init(starts: Bool = !DevelopmentLaunch.isActive) {
        isActive = starts && Self.isAvailable
        #if canImport(Sparkle)
        controller = isActive
            ? SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
            : nil
        #endif
    }

    func checkForUpdates() {
        #if canImport(Sparkle)
        controller?.checkForUpdates(nil)
        #endif
    }
}
