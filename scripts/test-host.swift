// Stands in for the app's executable while scripts/test-local.sh runs the tests:
// loads the test bundle, which has the whole app compiled into it, starts the
// app's own main, and hands over to Swift Testing once the app has launched —
// what Xcode does for tests hosted in an app.
import AppKit
import Testing

@main struct TestHost {
    static func main() {
        guard let path = ProcessInfo.processInfo.environment["TEST_BUNDLE"],
              let bundle = dlopen(path, RTLD_NOW | RTLD_GLOBAL) else {
            fatalError(dlerror().map { String(cString: $0) } ?? "TEST_BUNDLE is not set")
        }
        if ProcessInfo.processInfo.environment["QUIET"] != nil { runWithoutTheApp() }
        // SwiftPM renames the main of an executable that tests are linked with.
        guard let symbol = dlsym(bundle, "Termstead_main") else { fatalError("no Termstead_main in \(path)") }
        typealias Main = @convention(c) (Int32, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Int32
        let appMain = unsafeBitCast(symbol, to: Main.self)
        NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification,
                                               object: nil, queue: .main) { _ in
            Task.detached {
                // The first window is up and laid out by then.
                try? await Task.sleep(for: .milliseconds(600))
                // It is on the screen of whoever runs the tests, where it would
                // pass for a window of their own app.
                await MainActor.run { NSApp.windows.forEach { $0.title = "Tests (测试)" } }
                await Testing.__swiftPMEntryPoint() as Never
            }
        }
        exit(appMain(CommandLine.argc, CommandLine.unsafeArgv))
    }

    /// Nothing comes up on the screen then, and the keyboard stays where it is.
    static func runWithoutTheApp() -> Never {
        MainActor.assumeIsolated {
            NSApplication.shared.setActivationPolicy(.prohibited)
            Task.detached { await Testing.__swiftPMEntryPoint() as Never }
            NSApplication.shared.run()
        }
        exit(1)
    }
}
