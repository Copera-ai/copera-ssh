import APIKit
import Foundation
import VaultCrypto

/// What a broken or rolled-back server answers, and what other clients may have written.
extension FakeServer {
    func setWriteRefusal(_ error: APIError?, in vaultId: String? = nil, after accepted: Int = 0) {
        (writeRefusal, refusedVault, acceptedBeforeRefusal) = (error, vaultId, accepted)
    }

    func setRecoveryRefusal(_ error: APIError?) { recoveryRefusal = error }

    func setEchoesJunk(_ value: Bool) { echoesJunk = value }
    func refuseRotation(of vaultId: String, with error: APIError = fail(413, .payloadTooLarge)) { refusedRotations[vaultId] = error }

    /// Another manager rotated: nothing is left to do.
    func finishRotation(of vaultId: String) { vaults[vaultId]?.rotationPending = false }

    /// Another device changes the recovery key.
    func setRecoveryWrap(_ wrap: String, of userId: String) { users[userId]?.bundle?.recoveryWrap = wrap }

    /// Forgets the pin `pinner` holds about `subject`.
    func dropPin(vaultId: String, pinner: String, subject: String) { pins[pinKey(vaultId, pinner, subject)] = nil }

    /// Stops listing a vault, and returns it for ``show(_:)``.
    func hide(_ vaultId: String) -> Vault? {
        vaultOrder.removeAll { $0 == vaultId }
        return vaults.removeValue(forKey: vaultId)
    }

    func show(_ vault: Vault) {
        vaults[vault.id] = vault
        vaultOrder.append(vault.id)
    }

    func setGrant(_ grant: APIVaultGrant?, vaultId: String, userId: String) {
        guard let index = vaults[vaultId]?.members.firstIndex(where: { $0.userId == userId }) else { return }
        vaults[vaultId]?.members[index].grant = grant
    }

    func recoveryWrap(of userId: String) -> String? { users[userId]?.bundle?.recoveryWrap }

    /// A well-formed envelope that opens under no key.
    static func unopenableBlob() -> String {
        var blob = Data(repeating: 0, count: 93)
        blob[0] = 1
        for index in 20..<28 { blob[index] = UInt8.random(in: 0...255) }
        return blob.base64URLString
    }
}
