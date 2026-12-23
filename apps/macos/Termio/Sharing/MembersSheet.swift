import APIKit
import SwiftUI
import SyncKit
import TermioCore

/// Sharing of a vault (docs/api-sharing.md): "People and teams with access" (owner and managers
/// add, change and remove; manager entries are the owner's call), then the members the server
/// computes from them with state and key badge, Verify…, Make owner… (owner), Forget security key… and
/// Leave vault.
struct MembersSheet: View {
    let account: AccountModel
    let vault: VaultID
    @Environment(AppModel.self) private var model

    private var isOwner: Bool { account.isOwner(of: vault) }
    private var canManage: Bool { account.canManage(vault) }
    private var isPending: Bool { account.vaultInfo[vault]?.me.state == .pending }
    private var vaultName: String { account.vaultName(vault) }
    private var entries: [APIAccessEntry] { account.access[vault] ?? [] }

    /// Owner first, then the server's order (by name).
    private var members: [VaultMemberInfo] {
        let list = account.members[vault] ?? []
        return list.filter { $0.role == .owner } + list.filter { $0.role != .owner }
    }

    var body: some View {
        SharingModalCard(title: "Share \(vaultName)", width: 640, onClose: close) {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if !isPending { accessSection }
                    membersSection
                }
            }
            .frame(maxHeight: 460)
            .fixedSize(horizontal: false, vertical: true)
            SharingErrorText(account: account)
        } footer: {
            if !isOwner, account.vaultInfo[vault] != nil || !members.isEmpty {
                Button("Leave vault", action: requestLeave).buttonStyle(AppButtonStyle(kind: .ghost))
            }
            Spacer()
            Button("Done", action: close)
                .buttonStyle(AppButtonStyle(kind: .primary))
                .keyboardShortcut(.cancelAction)
        }
        .task(id: vault) {
            await account.loadMembers(of: vault)
        }
    }

    // MARK: Access

    @ViewBuilder private var accessSection: some View {
        HStack {
            sectionTitle("People and teams with access")
            Spacer()
            if canManage {
                Button {
                    model.sharing.open(.addAccess(vault), account: account)
                } label: {
                    Label("Add people or teams\u{2026}", systemImage: "person.badge.plus")
                }
                .buttonStyle(AppButtonStyle(kind: .secondary, height: Metrics.smallButtonHeight))
            }
        }
        .padding(.bottom, 2)
        if entries.isEmpty {
            SharingText(
                account.access[vault] == nil
                    ? (account.busy ? "Loading\u{2026}" : "Not loaded yet.")
                    : "Only the owner so far. Add people or teams to share this vault."
            )
            .padding(.vertical, 6)
        }
        ForEach(entries, id: \.principalId) { entry in
            AccessEntryRow(
                entry: entry, editable: canEdit(entry), roles: roleChoices,
                lockedHelp: canManage && entry.role == .manager ? "Only the owner can change managers." : nil,
                onRole: { role in Task { await account.changeAccess(entry, to: role, in: vault) } },
                onRemove: { requestRemove(entry) }
            )
        }
    }

    /// Managers are the owner's call: only the owner adds, changes or removes manager entries.
    private func canEdit(_ entry: APIAccessEntry) -> Bool {
        canManage && (isOwner || entry.role != .manager)
    }

    private var roleChoices: [APIRole] { isOwner ? [.manager, .editor, .viewer] : [.editor, .viewer] }

    // MARK: Members

    @ViewBuilder private var membersSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            sectionTitle(members.isEmpty ? "Members" : "Members (\(members.count))")
            Text(membersHint)
                .font(Typo.caption)
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, isPending ? 0 : 14)
        .padding(.bottom, 2)
        if members.isEmpty {
            if account.busy { SharingProgress(text: "Loading members\u{2026}") } else { SharingText("No members loaded yet.") }
        }
        ForEach(members) { member in
            MemberRow(
                member: member,
                canVerify: canVerify(member),
                canMakeOwner: isOwner && member.keyStatus != .me && member.role != .owner && member.state == .active,
                onVerify: { Task { await account.startVerification(with: member.userId, in: vault) } },
                onMakeOwner: { requestMakeOwner(member) },
                onForgetKey: { model.confirm = Self.forgetKey(of: member, in: vault, account: account) }
            )
        }
    }

    private var membersHint: String {
        if isPending {
            return "You get the vault key when an owner or manager opens \(AppBrand.displayName())."
        }
        return "Everyone the access above reaches. New people get the vault key when an owner or manager "
            + "has \(AppBrand.displayName()) open."
    }

    /// Codes can be compared with anyone else who has a key bundle.
    private func canVerify(_ member: VaultMemberInfo) -> Bool {
        member.keyStatus != .me && member.keyStatus != .notSetUp
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(Typo.caption.weight(.semibold)).foregroundStyle(Palette.textSecondary)
    }

    // MARK: Confirmations

    private func requestRemove(_ entry: APIAccessEntry) {
        let team = entry.principalType == .team
        model.confirm = ConfirmRequest(
            title: "Remove access", message: SharingCopy.removeAccess(team ? "Everyone in \(entry.name)" : entry.name),
            item: .init(
                symbol: team ? "person.3.fill" : "person.fill", fill: team ? Palette.tileGroup : Palette.tileHost,
                title: entry.name, subtitle: SharingCopy.role(entry.role)
            )
        ) { [account, vault] in
            await account.removeAccess(entry, from: vault)
        }
    }

    private func requestMakeOwner(_ member: VaultMemberInfo) {
        model.confirm = ConfirmRequest(
            title: "Make owner",
            message: "\(member.displayName) becomes the owner of \(vaultName). You stay a manager. Only the owner can add "
                + "or remove managers and delete the vault.",
            item: .init(symbol: "person.fill", fill: Palette.tileHost, title: member.displayName, subtitle: member.email),
            confirmTitle: "Make owner",
            confirmKind: .primary
        ) { [account, vault] in
            await account.transferOwnership(of: vault, to: member)
        }
    }

    static func forgetKey(of member: VaultMemberInfo, in vault: VaultID, account: AccountModel) -> ConfirmRequest {
        ConfirmRequest(
            title: "Forget security key", message: SharingCopy.forgetKey(member.displayName),
            item: .init(symbol: "person.fill", fill: Palette.tileHost, title: member.displayName, subtitle: member.email),
            confirmTitle: "Forget key"
        ) {
            await account.forgetSecurityKey(of: member, in: vault)
        }
    }

    private func requestLeave() {
        model.confirm = ConfirmRequest(
            title: "Leave vault",
            message: "You will no longer see \(vaultName) on any of your devices. An owner or manager has to add you again "
                + "to get it back.",
            confirmTitle: "Leave"
        ) { [account, vault, model] in
            if await account.leave(vault) { model.sharing.modal = nil }
        }
    }

    private func close() { model.sharing.modal = nil }
}
