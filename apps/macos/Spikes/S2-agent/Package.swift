// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "S2Agent",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "s2agent",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
