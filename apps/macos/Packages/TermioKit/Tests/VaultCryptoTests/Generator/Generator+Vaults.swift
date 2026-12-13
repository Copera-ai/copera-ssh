import CryptoKit
import Foundation
@testable import VaultCrypto

extension VectorGenerator {
    /// A vault-grant "grant" case plus the grant it produced.
    static func grantCase( // swiftlint:disable:this function_parameter_count
        _ name: String, memberId: ObjectId, memberScalar: Data, vk: Data, keyVersion: Int, ephemeral: Data, nonce: Int
    ) throws -> (JSONValue, VaultGrant) {
        let owner = Fixed.identity(Fixed.identityOwner)
        let memberPublic = Fixed.publicKey(memberScalar)
        let eph = Fixed.ephemeral(ephemeral)
        let memberKey = try P256Codec.publicKey(memberPublic)
        let ikm = try P256Codec.ecdh(eph.privateKey, memberKey) + P256Codec.ecdh(owner.privateKey, memberKey)
        let grantKey = VaultGrant.grantKey(
            ikm: ikm, ephemeralPublicKey: eph.publicKeyData, granterPublicKey: owner.publicKeyData, memberPublicKey: memberPublic
        )
        let grant = try VaultGrant.create(
            vaultKey: Fixed.vaultKey(vk, keyVersion), vaultId: Fixed.vaultId, granter: owner, granterId: Fixed.ownerId,
            memberId: memberId, memberPublicKey: memberPublic, ephemeral: eph, nonce: Fixed.gcmNonce(nonce)
        )
        let vector = VectorFile.positive(
            name, op: "grant",
            input: [("vaultId", text(Fixed.vaultId.string)), ("granterId", text(Fixed.ownerId.string)),
                    ("granterPrivate", hex(Fixed.identityOwner)), ("userId", text(memberId.string)),
                    ("memberPublicKey", hex(memberPublic)), ("keyVersion", number(keyVersion)), ("vk", hex(vk)),
                    ("ephemeralPrivate", hex(ephemeral)), ("nonce", hex(Fixed.gcmNonce(nonce).data))],
            output: [("granterPublicKey", hex(owner.publicKeyData)), ("ephemeralPublicKey", hex(grant.ephemeralPublicKey)),
                     ("context", hex(try VaultGrant.context(vaultId: Fixed.vaultId, userId: memberId, keyVersion: keyVersion))),
                     ("ikm", hex(ikm)), ("grantKey", hex(grantKey.rawBytes)), ("wrap", hex(grant.wrap))]
        )
        return (vector, grant)
    }

    static func vaultGrant() throws -> JSONValue {
        let (selfCase, selfGrant) = try grantCase(
            "owner self-grant (g = m)", memberId: Fixed.ownerId, memberScalar: Fixed.identityOwner,
            vk: Fixed.vk, keyVersion: 1, ephemeral: Fixed.ephemeral1, nonce: 1
        )
        let (memberCase, memberGrant) = try grantCase(
            "owner grants invitee", memberId: Fixed.inviteeId, memberScalar: Fixed.identityInvitee,
            vk: Fixed.vk, keyVersion: 1, ephemeral: Fixed.ephemeral2, nonce: 2
        )
        let ownerPublic = Fixed.publicKey(Fixed.identityOwner)
        func open(
            _ name: String, grant: VaultGrant, member: Data, granter: Data = ownerPublic, vaultId: ObjectId = Fixed.vaultId,
            userId: ObjectId? = nil, keyVersion: Int? = nil, error: String?
        ) -> JSONValue {
            let input: [(String, JSONValue)] = [
                ("vaultId", text(vaultId.string)), ("userId", text((userId ?? grant.userId).string)),
                ("keyVersion", number(keyVersion ?? grant.keyVersion)), ("memberPrivate", hex(member)),
                ("granterPublicKey", hex(granter)), ("ephemeralPublicKey", hex(grant.ephemeralPublicKey)), ("wrap", hex(grant.wrap)),
            ]
            if let error { return VectorFile.negative(name, op: "open", input: input, error: error) }
            return VectorFile.positive(name, op: "open", input: input, output: [("vk", hex(Fixed.vk))])
        }
        func context(_ keyVersion: Int, error: String? = nil) throws -> JSONValue {
            let input: [(String, JSONValue)] = [
                ("vaultId", text(Fixed.vaultId.string)), ("userId", text(Fixed.inviteeId.string)), ("keyVersion", number(keyVersion)),
            ]
            if let error { return VectorFile.negative("context keyVersion \(keyVersion)", op: "context", input: input, error: error) }
            let value = try VaultGrant.context(vaultId: Fixed.vaultId, userId: Fixed.inviteeId, keyVersion: keyVersion)
            return VectorFile.positive("context keyVersion \(keyVersion)", op: "context", input: input,
                                       output: [("context", hex(value)), ("keyVersionBytes", hex(value.suffix(4)))])
        }
        let description = "Authenticated vault grant of E2E.md §6.2. A member grant that fails with the pinned owner key "
            + "is surfaced to the user as untrusted-granter"
        return VectorFile.make("vault-grant", description: description, cases: try [
            selfCase,
            memberCase,
            open("owner opens its self-grant with its own IK", grant: selfGrant, member: Fixed.identityOwner, granter: ownerPublic, error: nil),
            open("invitee opens with the pinned owner key", grant: memberGrant, member: Fixed.identityInvitee, error: nil),
            open("different granter key", grant: memberGrant, member: Fixed.identityInvitee,
                 granter: Fixed.publicKey(Fixed.deviceKeyA), error: "authentication"),
            open("wrong vaultId context", grant: memberGrant, member: Fixed.identityInvitee, vaultId: Fixed.otherVaultId, error: "authentication"),
            open("wrong userId context", grant: memberGrant, member: Fixed.identityInvitee, userId: Fixed.ownerId, error: "authentication"),
            open("wrong keyVersion context", grant: memberGrant, member: Fixed.identityInvitee, keyVersion: 2, error: "authentication"),
            open("other member's key", grant: memberGrant, member: Fixed.deviceKeyD, error: "authentication"),
            context(1),
            context(2),
            context(Int(Int32.max)),
            context(0, error: "invalid-input"),
            context(Int(Int32.max) + 1, error: "invalid-input"),
        ] + vaultGrantValidationCases(memberGrant: memberGrant))
    }

    static func pin() throws -> JSONValue {
        let owner = Fixed.accountKey()
        let invitee = Fixed.accountKey(Fixed.mkInvitee)
        let ownerPublic = Fixed.publicKey(Fixed.identityOwner)
        let inviteePublic = Fixed.publicKey(Fixed.identityInvitee)
        let memberPin = try Pin.seal(
            accountKey: owner, vaultId: Fixed.vaultId, subjectUserId: Fixed.inviteeId, subjectPublicKey: inviteePublic, nonce: Fixed.gcmNonce(1)
        )
        let ownerPin = try Pin.seal(
            accountKey: invitee, vaultId: Fixed.vaultId, subjectUserId: Fixed.ownerId, subjectPublicKey: ownerPublic, nonce: Fixed.gcmNonce(2)
        )
        // swiftlint:disable:next function_parameter_count
        func seal(_ name: String, mk: Data, subject: ObjectId, key: Data, nonce: Int, pin: Data, wrapKey: SymmetricKey) -> JSONValue {
            VectorFile.positive(
                name, op: "seal",
                input: [("mk", hex(mk)), ("vaultId", text(Fixed.vaultId.string)), ("subjectUserId", text(subject.string)),
                        ("subjectPublicKey", hex(key)), ("nonce", hex(Fixed.gcmNonce(nonce).data))],
                output: [("wrapKey", hex(wrapKey.rawBytes)), ("pin", hex(pin))]
            )
        }
        func open(_ name: String, mk: Data, subject: ObjectId, pin: Data, key: Data?) -> JSONValue {
            let input: [(String, JSONValue)] = [
                ("mk", hex(mk)), ("vaultId", text(Fixed.vaultId.string)), ("subjectUserId", text(subject.string)), ("pin", hex(pin)),
            ]
            guard let key else { return VectorFile.negative(name, op: "open", input: input, error: "authentication") }
            return VectorFile.positive(name, op: "open", input: input, output: [("subjectPublicKey", hex(key))])
        }
        func status(_ name: String, pinned: Data, published: Data, result: String) -> JSONValue {
            VectorFile.positive(name, op: "status", input: [("pinnedPublicKey", hex(pinned)), ("publishedPublicKey", hex(published))],
                                output: [("status", text(result))])
        }
        return try VectorFile.make("pin", description: "Member pins of E2E.md §7.5. The invitee's MK is 808182…9f", cases: [
            seal("memberPin (owner pins invitee)", mk: Fixed.mk, subject: Fixed.inviteeId, key: inviteePublic,
                 nonce: 1, pin: memberPin, wrapKey: owner.wrapKey),
            seal("ownerPin (invitee pins owner)", mk: Fixed.mkInvitee, subject: Fixed.ownerId, key: ownerPublic,
                 nonce: 2, pin: ownerPin, wrapKey: invitee.wrapKey),
            open("open memberPin", mk: Fixed.mk, subject: Fixed.inviteeId, pin: memberPin, key: inviteePublic),
            open("open ownerPin", mk: Fixed.mkInvitee, subject: Fixed.ownerId, pin: ownerPin, key: ownerPublic),
            open("memberPin with swapped subject userId", mk: Fixed.mk, subject: Fixed.ownerId, pin: memberPin, key: nil),
            open("ownerPin with swapped subject userId", mk: Fixed.mkInvitee, subject: Fixed.inviteeId, pin: ownerPin, key: nil),
            open("memberPin opened with another account's MK", mk: Fixed.mkInvitee, subject: Fixed.inviteeId, pin: memberPin, key: nil),
            status("pinned key still published", pinned: inviteePublic, published: inviteePublic, result: "matches"),
            status("published key changed", pinned: inviteePublic, published: Fixed.publicKey(Fixed.deviceKeyD), result: "key-changed"),
        ] + pinValidationCases())
    }
}
