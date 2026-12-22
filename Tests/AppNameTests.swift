import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Termstead

/// The app has a name of its own; its code and its data keep the one they came
/// with (CLAUDE.md, "Names").
struct AppNameTests {
    @Test func theAppGoesByItsOwnName() throws {
        let bundle = Bundle.main
        #expect(appName != "Termstead")
        #expect(bundle.object(forInfoDictionaryKey: "CFBundleName") as? String == appName)
        // What Finder and the Dock show, and what Activity Monitor lists.
        #expect(bundle.bundleURL.lastPathComponent == "\(appName).app")
        #expect(bundle.object(forInfoDictionaryKey: "CFBundleExecutable") as? String == appName)
        let types = try #require(bundle.object(forInfoDictionaryKey: "UTExportedTypeDeclarations") as? [[String: Any]])
        #expect(types.allSatisfy { ($0["UTTypeDescription"] as? String)?.hasPrefix("\(appName) ") == true })
    }

    /// Changing one of these would leave the user's sessions, settings or
    /// passwords behind, whatever the app is called.
    @Test func itsDataStaysWhereItWas() {
        #expect(SessionPersistence.defaultURL.path.hasSuffix("/Library/Application Support/Termstead/sessions.json"))
        #expect(KeychainStore.shared.service == "com.pavelkhorenyan.Termstead")
        #expect(SessionArchive.format == "com.pavelkhorenyan.termstead.sessions")
    }

    /// Each release of upstream's brings texts that say "Termstead". Only what
    /// finds data may, and the credit to the original.
    @Test func noTextUsesTheNameOfTheCode() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        #expect(files.count > 50)
        let allowed = /com\.pavelkhorenyan\.Termstead|appendingPathComponent\("Termstead|Termstead by Pavel Khorenyan/
        for file in files {
            let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
            for (number, line) in lines.enumerated() where line.contains("Termstead") {
                let code = line.trimmingCharacters(in: .whitespaces).hasPrefix("//")
                    ? "" : line.components(separatedBy: " // ")[0].replacing(allowed, with: "")
                #expect(!code.contains(/\bTermstead\b/), "\(file.lastPathComponent):\(number + 1) should say appName")
            }
        }
    }
}
