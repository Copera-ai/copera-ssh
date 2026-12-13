// swift-tools-version: 6.0
// Spike S4: SwiftTerm TerminalView hosting /usr/bin/ssh in a PTY. Throwaway, not part of any target.
import PackageDescription

let package = Package(
    name: "S4SwiftTerm",
    platforms: [.macOS("26.0")], // .v26 needs tools 6.2
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.6"),
    ],
    targets: [
        .executableTarget(
            name: "S4App",
            dependencies: [.product(name: "SwiftTerm", package: "SwiftTerm")]
        ),
        // posix_spawn trampoline that acquires the controlling terminal (see main.c).
        .executableTarget(name: "S4PtyExec"),
    ],
    swiftLanguageModes: [.v6]
)
