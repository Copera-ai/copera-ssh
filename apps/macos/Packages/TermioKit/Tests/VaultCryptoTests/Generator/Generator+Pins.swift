import CryptoKit
import Foundation
@testable import VaultCrypto

/// `pin-tofu.json`: pin kinds of E2E.md §7.5. Added in v1 rev 2 without touching `pin.json`.
extension VectorGenerator {
    static func pinTofu() throws -> JSONValue {
        let owner = Fixed.accountKey()
        let invitee = Fixed.accountKey(Fixed.mkInvitee)
        let ownerPublic = Fixed.publicKey(Fixed.identityOwner)
        let inviteePublic = Fixed.publicKey(Fixed.identityInvitee)
        let tofuMemberPin = try Pin.seal(
            kind: .tofu, accountKey: owner, vaultId: Fixed.vaultId, subjectUserId: Fixed.inviteeId,
            subjectPublicKey: inviteePublic, nonce: Fixed.gcmNonce(1)
        )
        let tofuOwnerPin = try Pin.seal(
            kind: .tofu, accountKey: invitee, vaultId: Fixed.vaultId, subjectUserId: Fixed.ownerId,
            subjectPublicKey: ownerPublic, nonce: Fixed.gcmNonce(2)
        )
        // Same inputs and nonce as pin.json's memberPin: the bytes must equal that file's value.
        let verifiedMemberPin = try Pin.seal(
            kind: .verified, accountKey: owner, vaultId: Fixed.vaultId, subjectUserId: Fixed.inviteeId,
            subjectPublicKey: inviteePublic, nonce: Fixed.gcmNonce(1)
        )
        let notAPoint = try Seal.seal(
            offCurve(Fixed.identityInvitee), key: owner.wrapKey, label: .pinTofu,
            context: Fixed.vaultId.bytes + Fixed.inviteeId.bytes, nonce: Fixed.gcmNonce(3)
        )
        // swiftlint:disable:next function_parameter_count
        func seal(_ name: String, kind: String, mk: Data, subject: ObjectId, key: Data, nonce: Int, pin: Data?) -> JSONValue {
            let input: [(String, JSONValue)] = [
                ("kind", text(kind)), ("mk", hex(mk)), ("vaultId", text(Fixed.vaultId.string)),
                ("subjectUserId", text(subject.string)), ("subjectPublicKey", hex(key)), ("nonce", hex(Fixed.gcmNonce(nonce).data)),
            ]
            guard let pin else { return VectorFile.negative(name, op: "seal", input: input, error: "invalid-input") }
            return VectorFile.positive(name, op: "seal", input: input,
                                       output: [("wrapKey", hex(Fixed.accountKey(mk).wrapKey.rawBytes)), ("pin", hex(pin))])
        }
        // swiftlint:disable:next function_parameter_count
        func open(_ name: String, kind: String, mk: Data, subject: ObjectId, pin: Data, key: Data?, error: String = "authentication") -> JSONValue {
            let input: [(String, JSONValue)] = [
                ("kind", text(kind)), ("mk", hex(mk)), ("vaultId", text(Fixed.vaultId.string)),
                ("subjectUserId", text(subject.string)), ("pin", hex(pin)),
            ]
            guard let key else { return VectorFile.negative(name, op: "open", input: input, error: error) }
            return VectorFile.positive(name, op: "open", input: input, output: [("subjectPublicKey", hex(key))])
        }
        let description = "Pin kinds of E2E.md §7.5 (v1 rev 2): kind \"verified\" seals under label \"pin\" "
            + "(byte-identical to pin.json), kind \"tofu\" under \"pin-tofu\". A pin opens only with the label of "
            + "its own kind. The invitee's MK is 808182…9f"
        return try VectorFile.make("pin-tofu", description: description, cases: [
            seal("tofu memberPin (owner pins invitee)", kind: "tofu", mk: Fixed.mk, subject: Fixed.inviteeId,
                 key: inviteePublic, nonce: 1, pin: tofuMemberPin),
            seal("tofu ownerPin (invitee pins owner)", kind: "tofu", mk: Fixed.mkInvitee, subject: Fixed.ownerId,
                 key: ownerPublic, nonce: 2, pin: tofuOwnerPin),
            seal("verified memberPin equals pin.json", kind: "verified", mk: Fixed.mk, subject: Fixed.inviteeId,
                 key: inviteePublic, nonce: 1, pin: verifiedMemberPin),
            seal("unknown kind", kind: "trusted", mk: Fixed.mk, subject: Fixed.inviteeId, key: inviteePublic, nonce: 1, pin: nil),
            open("open tofu memberPin", kind: "tofu", mk: Fixed.mk, subject: Fixed.inviteeId, pin: tofuMemberPin, key: inviteePublic),
            open("open tofu ownerPin", kind: "tofu", mk: Fixed.mkInvitee, subject: Fixed.ownerId, pin: tofuOwnerPin, key: ownerPublic),
            open("open verified memberPin", kind: "verified", mk: Fixed.mk, subject: Fixed.inviteeId,
                 pin: verifiedMemberPin, key: inviteePublic),
            open("tofu pin presented as verified", kind: "verified", mk: Fixed.mk, subject: Fixed.inviteeId, pin: tofuMemberPin, key: nil),
            open("verified pin presented as tofu", kind: "tofu", mk: Fixed.mk, subject: Fixed.inviteeId, pin: verifiedMemberPin, key: nil),
            open("tofu memberPin with swapped subject userId", kind: "tofu", mk: Fixed.mk, subject: Fixed.ownerId,
                 pin: tofuMemberPin, key: nil),
            open("tofu memberPin opened with another account's MK", kind: "tofu", mk: Fixed.mkInvitee, subject: Fixed.inviteeId,
                 pin: tofuMemberPin, key: nil),
            open("open: unknown kind", kind: "trusted", mk: Fixed.mk, subject: Fixed.inviteeId, pin: tofuMemberPin,
                 key: nil, error: "invalid-input"),
            open("open: authentic tofu pin whose plaintext is not a valid point", kind: "tofu", mk: Fixed.mk,
                 subject: Fixed.inviteeId, pin: notAPoint, key: nil, error: "invalid-input"),
        ])
    }
}
