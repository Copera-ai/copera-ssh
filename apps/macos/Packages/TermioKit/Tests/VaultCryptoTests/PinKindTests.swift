import CryptoKit
import Foundation
import Testing
@testable import VaultCrypto

/// Pin kinds (E2E.md §7.5, v1 rev 2): `pin-tofu.json` re-derived, plus the granter trust anchor.
@Suite struct PinKindTests {
    let owner = Fixed.identity(Fixed.identityOwner)
    let member = Fixed.identity(Fixed.identityInvitee)
    let memberAccount = Fixed.accountKey(Fixed.mkInvitee)

    @Test func pinTofuVectors() throws {
        let verifiedMemberPin = try VectorFile.load("pin").first { $0.name == "memberPin (owner pins invitee)" }?.out("pin")
        for vector in try VectorFile.load("pin-tofu") {
            switch vector.op {
            case "seal":
                vector.run {
                    let kind = try Pin.Kind.parse(vector.string("kind"))
                    let account = try AccountKey(bytes: vector.data("mk"))
                    let pin = try Pin.seal(
                        kind: kind, accountKey: account, vaultId: vector.oid("vaultId"), subjectUserId: vector.oid("subjectUserId"),
                        subjectPublicKey: vector.data("subjectPublicKey"), nonce: AES.GCM.Nonce(data: vector.data("nonce"))
                    )
                    #expect(try pin == vector.out("pin"))
                    #expect(pin.count == Pin.sealedSize)
                    #expect(try account.wrapKey.rawBytes == vector.out("wrapKey"))
                    if kind == .verified { #expect(pin == verifiedMemberPin, "verified kind must reproduce pin.json") }
                }
            case "open":
                vector.run {
                    let key = try Pin.open(
                        vector.data("pin"), kind: Pin.Kind.parse(vector.string("kind")), accountKey: AccountKey(bytes: vector.data("mk")),
                        vaultId: vector.oid("vaultId"), subjectUserId: vector.oid("subjectUserId")
                    )
                    #expect(try key == vector.out("subjectPublicKey"))
                }
            default: Issue.record("unknown op \(vector.op)")
            }
        }
    }

    @Test func kindsMapToLabels() {
        #expect(Pin.Kind.verified.label == .pin)
        #expect(Pin.Kind.tofu.label == .pinTofu)
        #expect(Seal.Label.pinTofu.rawValue == "pin-tofu")
        #expect(throws: VaultCryptoError.self) { try Pin.Kind.parse("Verified") }
    }

    /// A manager (here: the `owner` key, acting as any granter) grants; the member opens with its
    /// own pin of either kind for that granter.
    @Test(arguments: Pin.Kind.allCases)
    func granterPinOpensGrant(kind: Pin.Kind) throws {
        let vaultKey = try VaultKey(bytes: Fixed.vk, keyVersion: 3)
        let grant = try VaultGrant.create(vaultKey: vaultKey, vaultId: Fixed.vaultId, granter: owner, granterId: Fixed.ownerId,
                                        memberId: Fixed.inviteeId, memberPublicKey: member.publicKeyData)
        let pin = try Pin.seal(kind: kind, accountKey: memberAccount, vaultId: Fixed.vaultId, subjectUserId: Fixed.ownerId,
                               subjectPublicKey: owner.publicKeyData)
        let opened = try grant.open(vaultId: Fixed.vaultId, member: member, memberId: Fixed.inviteeId,
                                    trustAnchor: .granterPin(pin, kind: kind, granterId: Fixed.ownerId, accountKey: memberAccount))
        #expect(opened.rawBytes == Fixed.vk)

        let other: Pin.Kind = kind == .verified ? .tofu : .verified
        expectCryptoError("untrusted-granter", "pin opened as the other kind") {
            _ = try grant.open(vaultId: Fixed.vaultId, member: member, memberId: Fixed.inviteeId,
                               trustAnchor: .granterPin(pin, kind: other, granterId: Fixed.ownerId, accountKey: memberAccount))
        }
        expectCryptoError("untrusted-granter", "grant from someone other than the pinned granter") {
            _ = try grant.open(vaultId: Fixed.vaultId, member: member, memberId: Fixed.inviteeId,
                               trustAnchor: .granterPin(pin, kind: kind, granterId: Fixed.deviceA, accountKey: memberAccount))
        }
        expectCryptoError("untrusted-granter", "no pin") {
            _ = try grant.open(vaultId: Fixed.vaultId, member: member, memberId: Fixed.inviteeId,
                               trustAnchor: .granterPin(nil, kind: kind, granterId: Fixed.ownerId, accountKey: memberAccount))
        }
    }

    @Test func granterPinRejectsSubstitutedGranterKey() throws {
        let vaultKey = try VaultKey(bytes: Fixed.vk, keyVersion: 1)
        let impostor = Fixed.identity(Fixed.deviceKeyD)
        let grant = try VaultGrant.create(vaultKey: vaultKey, vaultId: Fixed.vaultId, granter: impostor, granterId: Fixed.ownerId,
                                        memberId: Fixed.inviteeId, memberPublicKey: member.publicKeyData)
        let pin = try Pin.seal(kind: .tofu, accountKey: memberAccount, vaultId: Fixed.vaultId, subjectUserId: Fixed.ownerId,
                               subjectPublicKey: owner.publicKeyData)
        expectCryptoError("untrusted-granter", "grant sealed by a key other than the pinned one") {
            _ = try grant.open(vaultId: Fixed.vaultId, member: member, memberId: Fixed.inviteeId,
                               trustAnchor: .granterPin(pin, kind: .tofu, granterId: Fixed.ownerId, accountKey: memberAccount))
        }
    }
}
