// swift-tools-version: 6.0
// Spike S1: askpass round trip over a Unix socket. Throwaway, not part of any target.
// `termio-askpass` is the helper ssh runs; `askpass-host` plays the app: it owns the socket,
// spawns /usr/bin/ssh with SSH_ASKPASS_REQUIRE=force and answers prompts from a rule file.
// S3, S5 and S7 reuse both executables.
import PackageDescription

let package = Package(
    name: "S1Askpass",
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "AskpassWire"),
        .executableTarget(name: "termio-askpass", dependencies: ["AskpassWire"]),
        .executableTarget(name: "askpass-host", dependencies: ["AskpassWire"]),
    ],
    swiftLanguageModes: [.v6]
)
