// swift-tools-version: 6.0
// Spike S6: minimal SFTP v3 client over `/usr/bin/ssh -s sftp` (ControlMaster mux). Throwaway, not part of any target.
import PackageDescription

let package = Package(
    name: "S6SFTP",
    platforms: [.macOS("26.0")], // .v26 needs tools 6.2
    targets: [
        .executableTarget(name: "S6SFTP"),
    ],
    swiftLanguageModes: [.v6]
)
