// swift-tools-version: 6.0
//
// Builds the app with the Command Line Tools alone, no Xcode: `scripts/build-local.sh`
// runs this and wraps the result in an app bundle. `project.yml` stays the way
// to build with Xcode; the two list the same sources.
//
// Left out here: Sparkle (see AppUpdater), and the RDP and VNC engines, which are
// XPC services of C and Swift together — SwiftPM builds no such target, so the
// script compiles them itself.

import PackageDescription

let root = Context.packageDirectory

let package = Package(
    name: "Termstead",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "Vendor/SwiftTerm"),
    ],
    targets: [
        .executableTarget(
            name: "Termstead",
            dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")],
            path: ".",
            // `build` too, where the scripts put what they make: they create it first,
            // since SwiftPM warns about a folder left out that is not there.
            exclude: ["build", "Vendor", "Helpers", "Tests", "TestLab", "Resources", "docs", "scripts", "Config",
                      "README.md", "CHANGELOG.md", "CLAUDE.md", "LICENSE", "project.yml",
                      "Sources/S3/S3Transport.h"],
            sources: ["Sources", "Shared", "SharedRDP", "SharedVNC"],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
                // The S3 client reaches libcurl through a bridging header, as in project.yml.
                .unsafeFlags(["-import-objc-header", "\(root)/Sources/S3/S3Transport.h"]),
            ],
            linkerSettings: [.linkedLibrary("curl")]
        ),
        .testTarget(
            name: "TermsteadTests",
            dependencies: ["Termstead"],
            path: "Tests",
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
                .unsafeFlags(["-import-objc-header", "\(root)/Sources/S3/S3Transport.h"]),
            ]
        ),
    ]
)
