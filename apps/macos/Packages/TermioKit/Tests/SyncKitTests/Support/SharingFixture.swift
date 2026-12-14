import APIKit
import CryptoKit
import Foundation
@testable import SyncKit
import TermioCore
import Testing
import VaultCrypto

/// A shared vault with an owner and members, set up through access principals
/// (`docs/api-sharing.md`): the owner adds people, its app grants them on sync.
struct SharedSetup {
    let server: FakeServer
    let owner: TestDevice
    let ownerId: String
    let vault: Vault
    var vaultId: String { vault.id.rawValue }

    /// A new account (keys set up, first sync done) and its member id.
    static func person(_ server: FakeServer, _ email: String) async throws -> (TestDevice, String) {
        let (device, _) = try await Harness.account(server, email: email)
        return (device, try #require(await device.api.memberId()))
    }

    static func make(_ prefix: String) async throws -> SharedSetup {
        let server = FakeServer()
        let (owner, ownerId) = try await person(server, "\(prefix)-owner@example.com")
        let vault = try await owner.repo.createSharedVault(name: "Shared \(prefix)")
        return SharedSetup(server: server, owner: owner, ownerId: ownerId, vault: vault)
    }

    /// Adds `email` as a direct person with `role`; the owner's app grants, the member opens.
    func add(_ email: String, role: APIRole = .editor, by granter: TestDevice? = nil) async throws -> (TestDevice, String) {
        let (device, userId) = try await Self.person(server, email)
        try await (granter ?? owner).repo.addAccess(.user, id: userId, role: role, to: vault.id)
        try await device.sync()
        return (device, userId)
    }

    /// The owner adds a person from elsewhere (another device, the portal): the server records
    /// a pending member, and no app of the owner grants until it syncs.
    func addWithoutGranting(_ userId: String, role: APIRole) async throws {
        let caller = try Caller(userId: ownerId, deviceId: #require(await owner.api.deviceId()))
        let proof = try await owner.repo.context.accountKey.ownerProof
        _ = try await server.putAccess(
            caller, vaultId: vaultId, APIPutAccessRequest(principalType: .user, principalId: userId, role: role), proof: proof
        )
    }

    func member(_ userId: String) async -> FakeServer.Member? { await server.vaultState(vaultId)?.member(userId) }

    func phase(_ device: TestDevice) async throws -> VaultSyncStatus.Phase? { try await device.repo.status(of: vault.id)?.phase }

    func keyStatus(of userId: String, seenBy device: TestDevice) async throws -> VaultMemberInfo.KeyStatus? {
        try await device.repo.members(of: vault.id).first { $0.userId == userId }?.keyStatus
    }

    func pinKind(by pinner: String, about subject: String) async -> APIPinKind? {
        await server.storedPin(vaultId: vaultId, pinner: pinner, subject: subject)?.kind
    }

    /// A valid P-256 public key that belongs to nobody (a changed or substituted key).
    static func strangerKey() -> String { P256.KeyAgreement.PrivateKey().publicKey.x963Representation.base64URLString }

    func save(_ address: String, on device: TestDevice) async throws -> Host {
        let host = Host(vaultID: vault.id, address: address)
        try await device.repo.save(.host(host))
        try await device.sync()
        return host
    }
}
