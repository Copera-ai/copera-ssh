import CryptoKit
import Foundation
@testable import VaultCrypto

/// Negative cases for E2E.md §2 "Order of checks and which code wins": malformed inputs are
/// `invalid-input` before any cryptography; after a successful open, bad padding is `padding` and a
/// plaintext of the wrong shape is `invalid-input`.
extension VectorGenerator {
    /// The P-256 group order n (not a valid scalar).
    static let curveOrder = Data(hex: "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551") ?? Data()
    static let uppercaseVaultId = "65A000000000000000000021"
    static let shortObjectId = "65a0000000000000000000"
    /// 22 chars, but the last char carries non-zero unused bits (non-canonical base64url).
    static let nonCanonicalItemId = "AAECAwQFBgcICQoLDA0ODx"
    static let keyVersionTooLarge = Int(Int32.max) + 1

    static func offCurve(_ scalar: Data) -> Data {
        var key = Fixed.publicKey(scalar)
        key[64] ^= 0x01
        return key
    }

    /// `input` with the named fields replaced (order kept).
    static func replacing(_ input: [(String, JSONValue)], _ changes: [String: JSONValue]) -> [(String, JSONValue)] {
        input.map { key, value in (key, changes[key] ?? value) }
    }

    static func itemValidationCases(cipher: ItemCipher, hostBlob: Data) throws -> [JSONValue] {
        let sealInput: [(String, JSONValue)] = [
            ("vk", hex(Fixed.vk)), ("keyVersion", number(1)), ("vaultId", text(Fixed.vaultId.string)),
            ("itemId", text(Fixed.itemId.string)), ("json", text(#"{"kind":"host","address":"a"}"#)), ("nonce", hex(Fixed.gcmNonce(9).data)),
        ]
        let prefix = #"{"kind":"host","address":""#
        let tooLong = prefix + String(repeating: "a", count: ItemPadding.maxContentLength + 1 - prefix.utf8.count - 2) + #""}"#
        precondition(tooLong.utf8.count == ItemPadding.maxContentLength + 1)
        let openInput: [(String, JSONValue)] = [
            ("vk", hex(Fixed.vk)), ("keyVersion", number(1)), ("vaultId", text(Fixed.vaultId.string)),
            ("itemId", text(Fixed.itemId.string)), ("blob", hex(hostBlob)),
        ]
        /// An authentic blob (correct key and context) over arbitrary padded bytes.
        func authentic(_ name: String, padded: Data, nonce: Int, error: String) throws -> JSONValue {
            let blob = try Seal.seal(padded, key: cipher.vaultKey.itemKey, label: .item, context: cipher.context(Fixed.itemId), nonce: Fixed.gcmNonce(nonce))
            return VectorFile.negative(name, op: "open", input: replacing(openInput, ["blob": hex(blob)]), error: error)
        }
        var nonZero = try ItemPadding.pad(Data(#"{"kind":"host","address":"a"}"#.utf8))
        nonZero[nonZero.count - 1] = 0x01
        return try [
            VectorFile.negative("seal: non-canonical base64url itemId", op: "seal",
                                input: replacing(sealInput, ["itemId": text(nonCanonicalItemId)]), error: "invalid-input"),
            VectorFile.negative("seal: uppercase vaultId", op: "seal",
                                input: replacing(sealInput, ["vaultId": text(uppercaseVaultId)]), error: "invalid-input"),
            VectorFile.negative("seal: keyVersion 0", op: "seal", input: replacing(sealInput, ["keyVersion": number(0)]), error: "invalid-input"),
            VectorFile.negative("seal: keyVersion 2^31", op: "seal",
                                input: replacing(sealInput, ["keyVersion": number(keyVersionTooLarge)]), error: "invalid-input"),
            VectorFile.negative("seal: JSON of 65,533 bytes", op: "seal", input: replacing(sealInput, ["json": text(tooLong)]), error: "padding"),
            VectorFile.negative("open: wrong-length vaultId", op: "open",
                                input: replacing(openInput, ["vaultId": text(shortObjectId)]), error: "invalid-input"),
            VectorFile.negative("open: non-canonical base64url itemId", op: "open",
                                input: replacing(openInput, ["itemId": text(nonCanonicalItemId)]), error: "invalid-input"),
            authentic("open: authentic blob with a non-zero padding byte", padded: nonZero, nonce: 6, error: "padding"),
            authentic("open: authentic blob whose JSON does not parse", padded: ItemPadding.pad(Data(#"{"kind":"#.utf8)), nonce: 7, error: "invalid-input"),
            authentic("open: authentic blob with an object without kind", padded: ItemPadding.pad(Data(#"{"name":"x"}"#.utf8)), nonce: 8,
                      error: "invalid-input"),
        ]
    }

    static func vaultGrantValidationCases(memberGrant: VaultGrant) -> [JSONValue] {
        let grantInput: [(String, JSONValue)] = [
            ("vaultId", text(Fixed.vaultId.string)), ("granterId", text(Fixed.ownerId.string)),
            ("granterPrivate", hex(Fixed.identityOwner)), ("userId", text(Fixed.inviteeId.string)),
            ("memberPublicKey", hex(Fixed.publicKey(Fixed.identityInvitee))), ("keyVersion", number(1)), ("vk", hex(Fixed.vk)),
            ("ephemeralPrivate", hex(Fixed.ephemeral2)), ("nonce", hex(Fixed.gcmNonce(3).data)),
        ]
        let openInput: [(String, JSONValue)] = [
            ("vaultId", text(Fixed.vaultId.string)), ("userId", text(Fixed.inviteeId.string)), ("keyVersion", number(1)),
            ("memberPrivate", hex(Fixed.identityInvitee)), ("granterPublicKey", hex(Fixed.publicKey(Fixed.identityOwner))),
            ("ephemeralPublicKey", hex(memberGrant.ephemeralPublicKey)), ("wrap", hex(memberGrant.wrap)),
        ]
        let contextInput: [(String, JSONValue)] = [
            ("vaultId", text(Fixed.vaultId.string)), ("userId", text(Fixed.inviteeId.string)), ("keyVersion", number(1)),
        ]
        func grant(_ name: String, _ changes: [String: JSONValue]) -> JSONValue {
            VectorFile.negative("grant: \(name)", op: "grant", input: replacing(grantInput, changes), error: "invalid-input")
        }
        func open(_ name: String, _ changes: [String: JSONValue]) -> JSONValue {
            VectorFile.negative("open: \(name)", op: "open", input: replacing(openInput, changes), error: "invalid-input")
        }
        return [
            grant("keyVersion 0", ["keyVersion": number(0)]),
            grant("keyVersion 2^31", ["keyVersion": number(keyVersionTooLarge)]),
            grant("member key off the curve", ["memberPublicKey": hex(offCurve(Fixed.identityInvitee))]),
            grant("granter scalar n", ["granterPrivate": hex(curveOrder)]),
            grant("ephemeral scalar 0", ["ephemeralPrivate": hex(Data(count: 32))]),
            open("ephemeral key off the curve", ["ephemeralPublicKey": hex(offCurve(Fixed.ephemeral2))]),
            open("granter key off the curve", ["granterPublicKey": hex(offCurve(Fixed.identityOwner))]),
            open("granter key of 64 bytes", ["granterPublicKey": hex(Fixed.publicKey(Fixed.identityOwner).prefix(64))]),
            open("member scalar 0", ["memberPrivate": hex(Data(count: 32))]),
            open("member scalar n", ["memberPrivate": hex(curveOrder)]),
            open("keyVersion 0", ["keyVersion": number(0)]),
            open("uppercase vaultId", ["vaultId": text(uppercaseVaultId)]),
            VectorFile.negative("context: uppercase vaultId", op: "context",
                                input: replacing(contextInput, ["vaultId": text(uppercaseVaultId)]), error: "invalid-input"),
            VectorFile.negative("context: wrong-length userId", op: "context",
                                input: replacing(contextInput, ["userId": text(shortObjectId)]), error: "invalid-input"),
        ]
    }

    static func pinValidationCases() throws -> [JSONValue] {
        let owner = Fixed.accountKey()
        let context = Fixed.vaultId.bytes + Fixed.inviteeId.bytes
        let notAPoint = try Seal.seal(offCurve(Fixed.identityInvitee), key: owner.wrapKey, label: .pin, context: context, nonce: Fixed.gcmNonce(3))
        let input: [(String, JSONValue)] = [
            ("mk", hex(Fixed.mk)), ("vaultId", text(Fixed.vaultId.string)), ("subjectUserId", text(Fixed.inviteeId.string)), ("pin", hex(notAPoint)),
        ]
        return [
            VectorFile.negative("open: authentic pin whose plaintext is not a valid point", op: "open", input: input, error: "invalid-input"),
            VectorFile.negative("open: uppercase subjectUserId", op: "open",
                                input: replacing(input, ["subjectUserId": text("65A000000000000000000002")]), error: "invalid-input"),
        ]
    }

    static func deviceGrantValidationCases(grant: DeviceGrant) -> [JSONValue] {
        let input: [(String, JSONValue)] = [
            ("devicePrivate", hex(Fixed.deviceKeyD)), ("deviceId", text(Fixed.deviceD.string)),
            ("approverPublicKey", hex(grant.approverPublicKey)), ("wrap", hex(grant.wrap)),
        ]
        return [
            VectorFile.negative("device scalar 0", op: "open", input: replacing(input, ["devicePrivate": hex(Data(count: 32))]), error: "invalid-input"),
            VectorFile.negative("device scalar n", op: "open", input: replacing(input, ["devicePrivate": hex(curveOrder)]), error: "invalid-input"),
            VectorFile.negative("uppercase deviceId", op: "open",
                                input: replacing(input, ["deviceId": text("65A000000000000000000012")]), error: "invalid-input"),
        ]
    }
}
