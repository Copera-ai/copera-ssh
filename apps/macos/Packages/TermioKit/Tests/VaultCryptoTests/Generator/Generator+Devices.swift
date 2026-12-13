import CryptoKit
import Foundation
@testable import VaultCrypto

extension VectorGenerator {
    static func deviceGrant() throws -> JSONValue {
        let account = Fixed.accountKey()
        let devicePublic = Fixed.publicKey(Fixed.deviceKeyD)
        let ephemeral = Fixed.ephemeral(Fixed.ephemeral1)
        let secret = try P256Codec.ecdh(ephemeral.privateKey, P256Codec.publicKey(devicePublic))
        let grantKey = try DeviceGrant.grantKey(secret: secret, approverPublicKey: ephemeral.publicKeyData, devicePublicKey: devicePublic)
        let grant = try DeviceGrant.create(
            accountKey: account, deviceId: Fixed.deviceD, devicePublicKey: devicePublic, ephemeral: ephemeral, nonce: Fixed.gcmNonce(1)
        )
        func open(_ name: String, device: Data = Fixed.deviceKeyD, deviceId: ObjectId = Fixed.deviceD,
                  approver: Data = grant.approverPublicKey, error: String?) -> JSONValue {
            let input: [(String, JSONValue)] = [
                ("devicePrivate", hex(device)), ("deviceId", text(deviceId.string)),
                ("approverPublicKey", hex(approver)), ("wrap", hex(grant.wrap)),
            ]
            if let error { return VectorFile.negative(name, op: "open", input: input, error: error) }
            return VectorFile.positive(name, op: "open", input: input, output: [("mk", hex(Fixed.mk))])
        }
        var offCurve = Fixed.publicKey(Fixed.ephemeral2)
        offCurve[64] ^= 0x01
        return VectorFile.make("device-grant", description: "Device grant of E2E.md §5.2 (salt = E_pub ‖ devicePub)", cases: [
            VectorFile.positive(
                "grant MK to device D", op: "grant",
                input: [("mk", hex(Fixed.mk)), ("deviceId", text(Fixed.deviceD.string)), ("devicePrivate", hex(Fixed.deviceKeyD)),
                        ("ephemeralPrivate", hex(Fixed.ephemeral1)), ("nonce", hex(Fixed.gcmNonce(1).data))],
                output: [("devicePublicKey", hex(devicePublic)), ("approverPublicKey", hex(grant.approverPublicKey)),
                         ("sharedSecret", hex(secret)), ("grantKey", hex(grantKey.rawBytes)), ("wrap", hex(grant.wrap))]
            ),
            open("open with device D", error: nil),
            open("wrong deviceId context (device A)", deviceId: Fixed.deviceA, error: "authentication"),
            open("other device key (device A)", device: Fixed.deviceKeyA, error: "authentication"),
            open("tampered approverPublicKey (other valid point)", approver: Fixed.publicKey(Fixed.ephemeral2), error: "authentication"),
            open("approverPublicKey not on the curve", approver: offCurve, error: "invalid-input"),
        ] + deviceGrantValidationCases(grant: grant))
    }

    static func pairing() throws -> JSONValue {
        let devicePublic = Fixed.publicKey(Fixed.deviceKeyD)
        let approver1 = Fixed.publicKey(Fixed.ephemeral1)
        let approver2 = Fixed.publicKey(Fixed.ephemeral2)
        let commitment = try Pairing.commitment(devicePublicKey: devicePublic, nonce: Fixed.nD)
        func sas(_ name: String, approver: Data, nonce: Data) throws -> JSONValue {
            let digest = try Pairing.sasDigest(requestId: Fixed.requestId, devicePublicKey: devicePublic, approverPublicKey: approver, nonce: nonce)
            return VectorFile.positive(
                name, op: "sas",
                input: [("requestId", text(Fixed.requestId.string)), ("devicePublicKey", hex(devicePublic)),
                        ("approverPublicKey", hex(approver)), ("nonce", hex(nonce))],
                output: [("digest", hex(digest)), ("sas", text(Primitives.sixDigitCode(digest)))]
            )
        }
        let paddedNonce = try zeroPaddedVariant(of: Fixed.nD) { nonce in
            try Pairing.sasDigest(requestId: Fixed.requestId, devicePublicKey: devicePublic, approverPublicKey: approver1, nonce: nonce)
        }
        var otherNonce = Fixed.nD
        otherNonce[0] ^= 0xFF
        return VectorFile.make("pairing", description: "Pairing commitment and SAS of E2E.md §5.3", cases: try [
            VectorFile.positive("commitment", op: "commitment",
                                input: [("devicePublicKey", hex(devicePublic)), ("nonce", hex(Fixed.nD))], output: [("commitment", hex(commitment))]),
            VectorFile.positive("commitment verifies", op: "verifyCommitment",
                                input: [("devicePublicKey", hex(devicePublic)), ("nonce", hex(Fixed.nD)), ("commitment", hex(commitment))], output: []),
            VectorFile.negative("revealed nonce does not match the commitment", op: "verifyCommitment",
                                input: [("devicePublicKey", hex(devicePublic)), ("nonce", hex(otherNonce)), ("commitment", hex(commitment))],
                                error: "commitment"),
            VectorFile.negative("device key swapped after commitment", op: "verifyCommitment",
                                input: [("devicePublicKey", hex(Fixed.publicKey(Fixed.deviceKeyA))), ("nonce", hex(Fixed.nD)),
                                        ("commitment", hex(commitment))], error: "commitment"),
            sas("SAS, approver E1", approver: approver1, nonce: Fixed.nD),
            sas("SAS, approver E2", approver: approver2, nonce: Fixed.nD),
            sas("SAS needing zero padding", approver: approver1, nonce: paddedNonce),
        ])
    }

    /// The first variant of `base` (last byte incremented) whose 6-digit value is < 100000.
    static func zeroPaddedVariant(of base: Data, digest: (Data) throws -> Data) throws -> Data {
        var nonce = base
        for _ in 0..<256 {
            nonce[nonce.count - 1] &+= 1
            if try Primitives.sixDigitCode(digest(nonce)).hasPrefix("0") { return nonce }
        }
        throw VaultCryptoError.invalidInput("generator: no zero-padded variant")
    }

    static func invitation() throws -> JSONValue {
        let ownerPublic = Fixed.publicKey(Fixed.identityOwner)
        let inviteePublic = Fixed.publicKey(Fixed.identityInvitee)
        let commitment = try Invitation.commitment(
            inviteId: Fixed.inviteId, vaultId: Fixed.vaultId, inviteePublicKey: inviteePublic, inviteeNonce: Fixed.nI
        )
        func digest(owner: Data, invitee: Data, nO: Data, nI: Data) throws -> Data {
            try Invitation.codeDigest(
                inviteId: Fixed.inviteId, vaultId: Fixed.vaultId, ownerPublicKey: owner, inviteePublicKey: invitee, ownerNonce: nO, inviteeNonce: nI
            )
        }
        func code(_ name: String, owner: Data = ownerPublic, invitee: Data = inviteePublic, nO: Data = Fixed.nO, nI: Data = Fixed.nI) throws -> JSONValue {
            let value = try digest(owner: owner, invitee: invitee, nO: nO, nI: nI)
            return VectorFile.positive(
                name, op: "code",
                input: [("inviteId", text(Fixed.inviteId.string)), ("vaultId", text(Fixed.vaultId.string)),
                        ("ownerPublicKey", hex(owner)), ("inviteePublicKey", hex(invitee)), ("ownerNonce", hex(nO)), ("inviteeNonce", hex(nI))],
                output: [("digest", hex(value)), ("code", text(Primitives.sixDigitCode(value)))]
            )
        }
        let paddedNI = try zeroPaddedVariant(of: Fixed.nI) { try digest(owner: ownerPublic, invitee: inviteePublic, nO: Fixed.nO, nI: $0) }
        let commitInput: (Data, Data) -> [(String, JSONValue)] = { key, nonce in
            [("inviteId", text(Fixed.inviteId.string)), ("vaultId", text(Fixed.vaultId.string)), ("inviteePublicKey", hex(key)),
             ("inviteeNonce", hex(nonce)), ("commitment", hex(commitment))]
        }
        return VectorFile.make("invitation", description: "Invitation commitment and security code of E2E.md §7.1", cases: try [
            VectorFile.positive(
                "commitment", op: "commitment",
                input: Array(commitInput(inviteePublic, Fixed.nI).dropLast()), output: [("commitment", hex(commitment))]
            ),
            VectorFile.positive("commitment verifies", op: "verifyCommitment", input: commitInput(inviteePublic, Fixed.nI), output: []),
            VectorFile.negative("revealed nI does not match", op: "verifyCommitment", input: commitInput(inviteePublic, Fixed.nO), error: "commitment"),
            VectorFile.negative("invitee key substituted", op: "verifyCommitment",
                                input: commitInput(Fixed.publicKey(Fixed.deviceKeyA), Fixed.nI), error: "commitment"),
            code("code"),
            code("code with another invitee key", invitee: Fixed.publicKey(Fixed.deviceKeyD)),
            code("code needing zero padding", nI: paddedNI),
            code("nO and nI swapped (differs from \"code\")", nO: Fixed.nI, nI: Fixed.nO),
        ])
    }
}
