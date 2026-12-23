import APIKit
import SwiftUI
import SyncKit
import TermioCore

/// Settings › Account: sign in to sync, or the signed-in member and workspace, its devices
/// and recovery key.
struct AccountSettingsPane: View {
    let account: AccountModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if account.isReady {
                SignedInAccountForm(account: account)
            } else {
                signedOut
            }
        }
        .sheet(isPresented: approvalShown) { DeviceApprovalSheet(account: account) }
        .modifier(AccountSignOutGuard(account: account))
        .modifier(AccountNoticeToast(account: account))
    }

    private var signedOut: some View {
        Form {
            Section("Account") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(account.mode == .account ? "Finish signing in" : "Not signed in").font(.headline)
                    Text("Your vaults are stored on this Mac only. Sign in to back them up and sync them, "
                        + "end-to-end encrypted, with your other devices. Items on this Mac move into your personal vault.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
                if account.isConfigured {
                    Button("Sign in to sync\u{2026}") {
                        Task { await account.chooseSignIn() }
                        // The sign-in screen takes over the main window.
                        openWindow(id: "main")
                    }
                    .disabled(account.mode == .account)
                } else {
                    Text("Sync is not configured in this build.").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var approvalShown: Binding<Bool> {
        Binding(get: { account.pairingApproval != nil && account.screen.approvalInSettings }, set: { shown in
            if !shown { account.closeApprovalSheet() }
        })
    }
}

private struct SignedInAccountForm: View {
    let account: AccountModel
    @State private var revoking: APIDevice?
    @State private var confirmsRotation = false
    @State private var confirmsSwitch = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            Section("Account") {
                LabeledContent("Name", value: account.user?.name ?? "\u{2014}")
                LabeledContent("E-mail", value: account.user?.email ?? "\u{2014}")
                LabeledContent("Workspace", value: account.user?.workspaceName ?? "\u{2014}")
                HStack {
                    Spacer()
                    Button("Switch Workspace\u{2026}") { confirmsSwitch = true }
                        .disabled(account.busy)
                    Button("Sign Out") { Task { await account.signOut() } }
                        .disabled(account.busy)
                }
            }
            devicesSection
            recoverySection
            if let error = account.error {
                Section { AccountErrorLine(text: error) }
            }
        }
        .formStyle(.grouped)
        .task { await account.loadDevices() }
        .confirmationDialog(
            "Remove \u{201C}\(revoking?.name ?? "")\u{201D}?", isPresented: revokeShown, titleVisibility: .visible,
            presenting: revoking
        ) { device in
            Button("Remove Device", role: .destructive) { Task { await account.revokeDevice(device) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This device can no longer sign in. If it may have been compromised, treat anything it could read as exposed.")
        }
        .alert("Switch workspace?", isPresented: $confirmsSwitch) {
            Button("Sign Out and Switch") {
                // The sign-in screen takes over the main window.
                openWindow(id: "main")
                Task { await account.signOut(thenSignIn: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You will be signed out of \(account.user?.workspaceName ?? "this workspace") on this Mac, then asked to "
                + "sign in again in your browser, where you choose the workspace. Coming back later needs this Mac "
                + "to be approved again or your recovery key.")
        }
        .alert("Create a new recovery key?", isPresented: $confirmsRotation) {
            Button("Create New Key") { Task { await account.rotateRecoveryKey() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your current recovery key stops working right away. Save the new one before you close this window.")
        }
        .sheet(isPresented: rotatedShown) { RotatedKeySheet(account: account) }
    }

    private var devicesSection: some View {
        Section {
            if account.devices.isEmpty {
                Text(account.busy ? "Loading devices\u{2026}" : "No devices.").foregroundStyle(.secondary)
            }
            ForEach(account.devices, id: \.id) { device in
                DeviceRow(device: device) { revoking = device }
            }
            HStack {
                Button("Approve a New Device\u{2026}") {
                    account.screen.approvalInSettings = true
                    Task {
                        await account.checkPairingRequests()
                        if account.pairingApproval == nil { account.screen.approvalInSettings = false }
                    }
                }
                Spacer()
                Button { Task { await account.loadDevices() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help("Refresh")
            }
            .disabled(account.busy)
        } header: {
            Text("Devices")
        } footer: {
            Text("To add a Mac, sign in on it and choose \u{201C}Approve from another device\u{201D}, then approve it here.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var recoverySection: some View {
        Section("Recovery key") {
            Text("The recovery key unlocks your account on a new device when no other device is available.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let notice = account.recoveryKeyNotice {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "key.horizontal.fill").foregroundStyle(Palette.warning)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(HeldCopy.recoveryTitle(notice)).font(.body.weight(.medium))
                        Text(HeldCopy.recoveryMessage(notice)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if notice != .unconfirmed {
                        Button("OK") { Task { await account.acknowledgeRecoveryKeyNotice() } }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Create a New Recovery Key\u{2026}") { confirmsRotation = true }
                    .disabled(account.busy)
            }
        }
    }

    private var revokeShown: Binding<Bool> {
        Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } })
    }

    private var rotatedShown: Binding<Bool> {
        Binding(get: { account.rotatedRecoveryKey != nil }, set: { if !$0 { account.rotatedRecoveryKey = nil } })
    }
}

private struct DeviceRow: View {
    let device: APIDevice
    let revoke: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: device.platform == .web ? "globe" : "laptopcomputer")
                .font(.system(size: 16))
                .foregroundStyle(.secondary)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(device.name).font(.body.weight(.medium))
                    if device.current {
                        Text("This Mac")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(Palette.accent.opacity(0.25)))
                            .foregroundStyle(Palette.accentHover)
                    }
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !device.current {
                Button("Revoke", role: .destructive, action: revoke)
            }
        }
        .padding(.vertical, 2)
    }

    private var subtitle: String {
        var parts = [platformName]
        if let version = device.appVersion { parts.append("v\(version)") }
        if !device.current, let seen = DeviceDates.relative(device.lastSeenAt) { parts.append("last seen \(seen)") }
        if !device.hasGrant { parts.append("not approved") }
        return parts.joined(separator: " \u{00B7} ")
    }

    private var platformName: String {
        switch device.platform {
        case .macos: "macOS"
        case .windows: "Windows"
        case .web: "Web"
        case .unknown: "Other"
        }
    }
}

/// ISO 8601 timestamps from the API → "5 minutes ago".
enum DeviceDates {
    static func relative(_ iso: String, now: Date = .now) -> String? {
        let withFraction = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        guard let date = (try? withFraction.parse(iso)) ?? (try? Date.ISO8601FormatStyle().parse(iso)) else { return nil }
        return date.formatted(.relative(presentation: .named, unitsStyle: .wide))
    }
}

/// The new recovery key after a rotation, shown once.
private struct RotatedKeySheet: View {
    let account: AccountModel

    private var isUnconfirmed: Bool { account.rotatedRecoveryKey?.isConfirmed == false }

    private var message: String {
        let save = "Save this one somewhere safe and offline; it is shown only once."
        return isUnconfirmed
            ? "We could not confirm the change. Keep both your previous recovery key and this one until this app confirms "
                + "which one works. " + save
            : "The previous key no longer works. " + save
    }

    var body: some View {
        VStack(spacing: 14) {
            Text("Your new recovery key").font(Typo.emptyTitle).foregroundStyle(Palette.textPrimary)
            Text(message)
                .font(Typo.body)
                .foregroundStyle(isUnconfirmed ? Palette.warning : Palette.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let key = account.rotatedRecoveryKey?.recoveryKey {
                RecoveryKeyGrid(recoveryKey: key)
                RecoveryKeyActions(recoveryKey: key, account: account)
            }
            Button("Done") { account.rotatedRecoveryKey = nil }
                .buttonStyle(AppButtonStyle(kind: .primary, fullWidth: true))
                .keyboardShortcut(.defaultAction)
        }
        .padding(28)
        .frame(width: 460)
        .background(Palette.card)
        .preferredColorScheme(.dark)
    }
}
