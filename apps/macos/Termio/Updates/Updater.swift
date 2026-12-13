import AppKit
import Observation
import os
import Sparkle

/// Sparkle 2 updates from the appcast on the repo's GitHub Releases (`SUFeedURL` and
/// `SUPublicEDKey` come from Info.plist; see project.yml and docs/design.md › Updates).
///
/// The updater only starts when the feed is https and `SUPublicEDKey` is a real EdDSA public
/// key (the build fills it from the gitignored `.sparkle-public-key`; without it the
/// placeholder stays and updates are off). Debug builds never start it unless
/// `TERMIO_DEBUG_FEED_URL` points at a test feed: a development build (build 1) would
/// otherwise offer to replace itself with the latest release.
///
/// Schedule: Sparkle checks every `SUScheduledCheckInterval` (3600 s). On top of that, one
/// background check runs ~30 s after launch so a long-unopened app catches up quickly.
@MainActor
@Observable
final class Updater {
    /// Why the updater is not running, shown in Settings › Updates.
    enum Status: Equatable {
        case active
        case notConfigured
        case debugBuild
    }

    static let firstCheckDelay: Duration = .seconds(30)

    @ObservationIgnored private let controller: SPUStandardUpdaterController?
    @ObservationIgnored private let updaterDelegate: UpdaterDelegate
    @ObservationIgnored private var firstCheck: Task<Void, Never>?
    @ObservationIgnored private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "app", category: "updates")

    let status: Status

    /// Mirrors Sparkle's preference so SwiftUI toggles update when it changes.
    var automaticallyChecksForUpdates: Bool {
        didSet {
            guard automaticallyChecksForUpdates != oldValue else { return }
            controller?.updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        }
    }

    init(bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment) {
        let feedOverride = Self.debugFeedOverride(environment)
        let delegate = UpdaterDelegate(feedURLOverride: feedOverride)
        let status: Status
        if !Self.isConfigured(bundle: bundle) {
            status = .notConfigured
        } else if Self.isDebugBuild, feedOverride == nil {
            status = .debugBuild
        } else {
            status = .active
        }
        let controller = status == .active
            ? SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: delegate, userDriverDelegate: nil)
            : nil
        updaterDelegate = delegate
        self.controller = controller
        self.status = status
        automaticallyChecksForUpdates = controller?.updater.automaticallyChecksForUpdates ?? false
        switch status {
        case .active: scheduleFirstCheck()
        case .notConfigured: log.info("Sparkle disabled: SUFeedURL/SUPublicEDKey not set in this build")
        case .debugBuild: log.info("Sparkle not started: Debug build without TERMIO_DEBUG_FEED_URL")
        }
    }

    var isAvailable: Bool { controller != nil }

    var version: String { Self.infoString("CFBundleShortVersionString") }
    var build: String { Self.infoString("CFBundleVersion") }

    /// When Sparkle last checked, if it ever did.
    var lastCheck: Date? { controller?.updater.lastUpdateCheckDate }

    /// User-initiated check: Sparkle shows its own progress and result windows.
    func checkForUpdates() {
        guard let controller else { return }
        NSApp.activate()
        controller.checkForUpdates(nil)
    }

    private func scheduleFirstCheck() {
        firstCheck = Task { [weak self] in
            try? await Task.sleep(for: Self.firstCheckDelay)
            guard let self, let updater = controller?.updater, !Task.isCancelled else { return }
            if updater.automaticallyChecksForUpdates, updater.canCheckForUpdates, !updater.sessionInProgress {
                updater.checkForUpdatesInBackground()
            }
        }
    }

    // MARK: - Configuration

    /// A feed over https and a 32-byte EdDSA public key (44 base64 characters). The
    /// placeholder written when `.sparkle-public-key` is missing fails this check.
    static func isConfigured(bundle: Bundle) -> Bool {
        guard let feed = bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: feed), url.scheme == "https", url.host() != nil,
              let key = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
        else { return false }
        return isPublicKey(key)
    }

    static func isPublicKey(_ key: String) -> Bool {
        key.wholeMatch(of: /[A-Za-z0-9+\/]{43}=/) != nil
    }

    private static func debugFeedOverride(_ environment: [String: String]) -> String? {
        guard isDebugBuild, let value = environment["TERMIO_DEBUG_FEED_URL"], URL(string: value) != nil else { return nil }
        return value
    }

    private static var isDebugBuild: Bool {
        #if DEBUG
            true
        #else
            false
        #endif
    }

    private static func infoString(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "?"
    }
}

/// Sparkle's updater delegate: only overrides the feed in Debug test runs
/// (`TERMIO_DEBUG_FEED_URL`); Release builds always use Info.plist's `SUFeedURL`.
@MainActor
private final class UpdaterDelegate: NSObject, SPUUpdaterDelegate {
    let feedURLOverride: String?

    init(feedURLOverride: String?) {
        self.feedURLOverride = feedURLOverride
    }

    func feedURLString(for _: SPUUpdater) -> String? {
        feedURLOverride
    }
}
