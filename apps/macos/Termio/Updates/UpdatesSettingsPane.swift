import SwiftUI
import TermioCore

/// Settings › Updates: automatic checks (bound to Sparkle's preference), Check Now, and the
/// running version. Builds without a Sparkle public key, and Debug builds, say updates are off.
struct UpdatesSettingsPane: View {
    @Bindable var updater: Updater

    var body: some View {
        Form {
            Section("Updates") {
                Toggle("Check for updates automatically", isOn: $updater.automaticallyChecksForUpdates)
                    .disabled(!updater.isAvailable)
                LabeledContent("Updates") {
                    Button("Check Now") { updater.checkForUpdates() }
                        .disabled(!updater.isAvailable)
                }
                if let message = statusMessage {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Checks run every hour while \(AppBrand.displayName()) is open.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Version") {
                LabeledContent("Version", value: updater.version)
                LabeledContent("Build", value: updater.build)
                if let lastCheck = updater.lastCheck {
                    LabeledContent("Last checked", value: lastCheck.formatted(date: .abbreviated, time: .shortened))
                }
            }
        }
        .formStyle(.grouped)
    }

    private var statusMessage: String? {
        switch updater.status {
        case .active: nil
        case .notConfigured: "Updates are off in this build: it has no update signing key."
        case .debugBuild: "Updates are off in development builds."
        }
    }
}
