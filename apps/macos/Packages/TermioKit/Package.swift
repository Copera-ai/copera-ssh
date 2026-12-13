// swift-tools-version: 6.2
// Every module is declared here up front, so feature work only adds files inside its own
// Sources/<Module> and Tests/<Module>Tests directories and never edits this file.
import PackageDescription

let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny"),
]

let package = Package(
    name: "TermioKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "TermioCore", targets: ["TermioCore"]),
        .library(name: "VaultCrypto", targets: ["VaultCrypto"]),
        .library(name: "APIKit", targets: ["APIKit"]),
        .library(name: "SyncKit", targets: ["SyncKit"]),
        .library(name: "SSHTransport", targets: ["SSHTransport"]),
        .library(name: "SFTPKit", targets: ["SFTPKit"]),
        .library(name: "TerminalKit", targets: ["TerminalKit"]),
        .library(name: "UpdateKit", targets: ["UpdateKit"]),
        // Helpers bundled into Termio.app/Contents/Helpers (docs/transport.md).
        .executable(name: "termio-askpass", targets: ["termio-askpass"]),
        .executable(name: "termio-pty", targets: ["termio-pty"]),
    ],
    dependencies: [
        // Same version as FileBase Drive.
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.11.1"),
        // 2.0 line, pre-final API: pinned exactly and isolated in TerminalKit.
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.6"),
    ],
    targets: [
        .target(name: "TermioCore", swiftSettings: swiftSettings),
        .target(name: "VaultCrypto", dependencies: ["TermioCore"], swiftSettings: swiftSettings),
        .target(name: "APIKit", dependencies: ["TermioCore"], swiftSettings: swiftSettings),
        .target(
            name: "SyncKit",
            dependencies: [
                "TermioCore", "VaultCrypto", "APIKit",
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            swiftSettings: swiftSettings
        ),
        .target(name: "SSHTransport", dependencies: ["TermioCore"], swiftSettings: swiftSettings),
        .target(name: "SFTPKit", dependencies: ["TermioCore", "SSHTransport"], swiftSettings: swiftSettings),
        .target(
            name: "TerminalKit",
            dependencies: ["TermioCore", "SSHTransport", .product(name: "SwiftTerm", package: "SwiftTerm")],
            swiftSettings: swiftSettings
        ),
        .target(name: "UpdateKit", swiftSettings: swiftSettings),
        // Tiny helpers with no dependencies (askpass forwarder, TIOCSCTTY exec trampoline).
        .executableTarget(name: "termio-askpass", swiftSettings: swiftSettings),
        .executableTarget(name: "termio-pty", swiftSettings: swiftSettings),
        .testTarget(name: "TermioCoreTests", dependencies: ["TermioCore"], swiftSettings: swiftSettings),
        .testTarget(name: "VaultCryptoTests", dependencies: ["VaultCrypto"], swiftSettings: swiftSettings),
        .testTarget(name: "APIKitTests", dependencies: ["APIKit"], swiftSettings: swiftSettings),
        .testTarget(name: "SyncKitTests", dependencies: ["SyncKit"], swiftSettings: swiftSettings),
        .testTarget(
            name: "SSHTransportTests",
            // The helpers are dependencies only so `swift test` builds them next to the test bundle.
            dependencies: ["SSHTransport", "termio-askpass", "termio-pty"],
            swiftSettings: swiftSettings
        ),
        .testTarget(name: "SFTPKitTests", dependencies: ["SFTPKit"], swiftSettings: swiftSettings),
        .testTarget(name: "TerminalKitTests", dependencies: ["TerminalKit"], swiftSettings: swiftSettings),
        .testTarget(name: "UpdateKitTests", dependencies: ["UpdateKit"], swiftSettings: swiftSettings),
    ],
    swiftLanguageModes: [.v6]
)
