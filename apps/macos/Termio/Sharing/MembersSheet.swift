import APIKit
import SwiftUI
import SyncKit
import TermioCore

/// Members of a shared vault: people with role and key status, pending invitations, Invite…
/// (owner), Remove (owner) and Leave vault (members).
struct MembersSheet: View {
    let account: AccountModel
    let vault: VaultID
    @Environment(AppModel.self) private var model
    @State private var inviting = false
    @State private var email = ""
    @State private var role: APIRole = .editor
    @FocusState private var emailFocused: Bool

    private var isOwner: Bool { account.isOwner(of: vault) }
    private var vaultName: String {
        model.store.vaults.first { $0.id == vault }?.name ?? account.vaultInfo[vault]?.name ?? "Shared vault"
    }

    private var members: [VaultMemberInfo] { account.members[vault] ?? [] }

    private var pending: [APIInvitation] {
        let open: Set<APIInvitationStatus> = [.pending, .accepted, .responded, .revealed]
        return account.invites.outgoing.filter { VaultID($0.vaultId) == vault && open.contains($0.status) }
    }

    var body: some View {
        SharingModalCard(title: "Members of \(vaultName)", width: 600, onClose: close) {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if members.isEmpty {
                        if account.busy { SharingProgress(text: "Loading members\u{2026}") } else {
                            SharingText("No members loaded yet.")
                        }
                    }
                    ForEach(members) { member in memberRow(member) }
                    if !pending.isEmpty {
                        Text("Pending invitations")
                            .font(Typo.caption.weight(.semibold))
                            .foregroundStyle(Palette.textSecondary)
                            .padding(.top, 12)
                        ForEach(pending, id: \.id) { invitation in invitationRow(invitation) }
                    }
                }
            }
            .frame(maxHeight: 340)
            .fixedSize(horizontal: false, vertical: true)
            if isOwner { inviteSection }
            SharingErrorText(account: account)
        } footer: {
            if !isOwner, account.vaultInfo[vault] != nil || !members.isEmpty {
                Button("Leave vault", action: requestLeave).buttonStyle(AppButtonStyle(kind: .ghost))
            }
            Spacer()
            Button("Done", action: close)
                .buttonStyle(AppButtonStyle(kind: inviting ? .secondary : .primary))
                .keyboardShortcut(.cancelAction)
        }
        .task(id: vault) {
            await account.loadMembers(of: vault)
        }
    }

    // MARK: Rows

    private func memberRow(_ member: VaultMemberInfo) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Palette.tileHost)
                .frame(width: 34, height: 34)
                .overlay {
                    Text(String(member.displayName.prefix(1)).uppercased())
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(member.displayName).font(Typo.cardTitle).foregroundStyle(.white).lineLimit(1)
                if member.displayName != member.email {
                    Text(member.email).font(Typo.cardSubtitle).foregroundStyle(Palette.textSecondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            KeyStatusBadge(status: member.keyStatus, name: member.displayName)
            roleControl(member).frame(width: 92, alignment: .trailing)
            if isOwner, member.role != .owner, member.keyStatus != .me {
                IconButton(symbol: "person.badge.minus", tint: Palette.dangerText, help: "Remove from vault") {
                    requestRemove(member)
                }
            } else {
                Color.clear.frame(width: 28, height: 28)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 54)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Palette.card))
    }

    @ViewBuilder
    private func roleControl(_ member: VaultMemberInfo) -> some View {
        if isOwner, member.role != .owner, member.keyStatus != .me {
            Menu {
                ForEach([APIRole.editor, .viewer], id: \.self) { option in
                    Button {
                        guard option != member.role else { return }
                        Task { await account.setRole(option, for: member, in: vault) }
                    } label: {
                        if option == member.role { Label(SharingCopy.role(option), systemImage: "checkmark") } else {
                            Text(SharingCopy.role(option))
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(SharingCopy.role(member.role))
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                }
                .font(Typo.bodyMedium)
                .foregroundStyle(.white)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Change role")
        } else {
            Text(SharingCopy.role(member.role)).font(Typo.bodyMedium).foregroundStyle(Palette.textSecondary)
        }
    }

    private func invitationRow(_ invitation: APIInvitation) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Palette.tileNeutral)
                .frame(width: 34, height: 34)
                .overlay { Image(systemName: "envelope.fill").font(.system(size: 13)).foregroundStyle(.white) }
            VStack(alignment: .leading, spacing: 2) {
                Text(invitation.inviteeEmail).font(Typo.cardTitle).foregroundStyle(.white).lineLimit(1)
                Text("\(SharingCopy.role(invitation.role)) \u{00B7} \(invitation.status == .pending ? "Not accepted yet" : "Ready to compare codes")")
                    .font(Typo.cardSubtitle)
                    .foregroundStyle(Palette.textSecondary)
            }
            Spacer(minLength: 8)
            if isOwner {
                Button("Compare codes") { account.startOwnerFlow(invitation) }
                    .buttonStyle(AppButtonStyle(kind: .secondary, height: Metrics.smallButtonHeight))
                IconButton(symbol: "xmark", tint: Palette.textSecondary, help: "Cancel invitation") { requestCancel(invitation) }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 54)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Palette.divider))
    }

    // MARK: Invite

    @ViewBuilder private var inviteSection: some View {
        if inviting {
            VStack(alignment: .leading, spacing: Metrics.fieldGap) {
                HStack(spacing: Metrics.fieldGap) {
                    TextField("", text: $email, prompt: Text("name@example.com").foregroundStyle(Palette.textPlaceholder))
                        .sharingFieldStyle()
                        .focused($emailFocused)
                        .onSubmit(sendInvite)
                    Picker("", selection: $role) {
                        Text(SharingCopy.role(.editor)).tag(APIRole.editor)
                        Text(SharingCopy.role(.viewer)).tag(APIRole.viewer)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 110)
                }
                Text(SharingCopy.roleHint(role)).font(Typo.caption).foregroundStyle(Palette.textSecondary)
                HStack(spacing: 10) {
                    Spacer()
                    Button("Cancel") { inviting = false }.buttonStyle(AppButtonStyle(kind: .ghost, height: Metrics.smallButtonHeight))
                    Button("Send invitation", action: sendInvite)
                        .buttonStyle(AppButtonStyle(kind: .primary, height: Metrics.smallButtonHeight))
                        .keyboardShortcut(.defaultAction)
                        .disabled(!email.contains("@") || account.busy)
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Palette.surface))
            .onAppear { emailFocused = true }
        } else {
            Button {
                account.error = nil
                inviting = true
            } label: {
                Label("Invite\u{2026}", systemImage: "person.badge.plus")
            }
            .buttonStyle(AppButtonStyle(kind: .secondary, height: Metrics.smallButtonHeight))
        }
    }

    private func sendInvite() {
        let address = email.trimmingCharacters(in: .whitespaces)
        guard address.contains("@"), !account.busy else { return }
        Task {
            await account.invite(email: address, role: role, to: vault)
            if account.error == nil {
                inviting = false
                email = ""
            }
        }
    }

    // MARK: Confirmations

    private func requestRemove(_ member: VaultMemberInfo) {
        let message = "\(member.displayName) will lose access to new changes, and the vault key will be rotated. "
            + "They keep anything they already synced: change the passwords and keys they could see on your servers."
        model.confirm = ConfirmRequest(
            title: "Remove member", message: message,
            item: .init(symbol: "person.fill", fill: Palette.tileHost, title: member.displayName, subtitle: member.email)
        ) { [account, vault] in
            await account.removeMember(member, from: vault)
        }
    }

    private func requestLeave() {
        model.confirm = ConfirmRequest(
            title: "Leave vault",
            message: "You will no longer see \(vaultName) on any of your devices. The owner has to invite you again to get it back.",
            confirmTitle: "Leave"
        ) { [account, vault, model] in
            model.sharing.modal = nil
            await account.leave(vault)
        }
    }

    private func requestCancel(_ invitation: APIInvitation) {
        model.confirm = ConfirmRequest(
            title: "Cancel invitation",
            message: "\(invitation.inviteeEmail) will no longer be able to join \(vaultName) with this invitation.",
            confirmTitle: "Cancel invitation"
        ) { [account] in
            await account.cancelInvitation(invitation)
        }
    }

    private func close() { model.sharing.modal = nil }
}
