import SwiftUI

/// Sharing modals over the app: vault name (new shared, new local, rename), members, add people or teams, refused
/// changes, items that do not open, and the security-code verification (on top). They step aside while a `ConfirmModal` asks a question.
struct SharingSheets: ViewModifier {
    let account: AccountModel?
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.overlay {
            if let account, model.confirm == nil {
                ZStack {
                    if account.verification != nil {
                        VerificationSheet(account: account).transition(.opacity)
                    } else if let modal = model.sharing.modal {
                        modalView(modal, account: account).transition(.opacity)
                    }
                }
                .animation(.fade, value: model.sharing.modal)
                .animation(.fade, value: account.verification == nil)
            }
        }
    }

    @ViewBuilder
    private func modalView(_ modal: SharingUI.Modal, account: AccountModel) -> some View {
        switch modal {
        case .newVault: VaultNameSheet(account: account, purpose: .newShared)
        case .newLocalVault: VaultNameSheet(account: account, purpose: .newLocal)
        case let .renameLocalVault(vault): VaultNameSheet(account: account, purpose: .renameLocal(vault))
        case let .members(vault): MembersSheet(account: account, vault: vault)
        case let .addAccess(vault): AccessPickerSheet(account: account, vault: vault)
        case let .orphaned(vault): OrphanedChangesSheet(account: account, vault: vault)
        case let .unreadable(vault): UnreadableItemsSheet(account: account, vault: vault)
        }
    }
}
