import CryptoKit
import Foundation
@testable import VaultCrypto

/// Builds every vector file from the implementation and the fixed inputs. Generation is
/// deterministic: the same code always yields byte-identical files.
enum VectorGenerator {
    static let files: [(name: String, build: @Sendable () throws -> JSONValue)] = [
        ("hkdf", hkdf), ("seal", seal), ("recovery", recovery), ("identity", identity),
        ("device-grant", deviceGrant), ("pairing", pairing), ("vault-grant", vaultGrant),
        ("pin", pin), ("invitation", invitation), ("item", item), ("rotation", rotation),
        ("pin-tofu", pinTofu),
    ]

    static func hkdf() throws -> JSONValue {
        func derive(_ name: String, _ ikm: Data, _ label: DerivationLabel) -> JSONValue {
            VectorFile.positive(
                name, op: "hkdf",
                input: [("ikm", hex(ikm)), ("info", text(VaultCrypto.labelPrefix + label.rawValue)), ("salt", hex(Data()))],
                output: [("okm", hex(Primitives.hkdf(ikm, label).rawBytes))]
            )
        }
        let ownerProof = Fixed.accountKey().ownerProof
        return VectorFile.make("hkdf", description: "HKDF-SHA256 derivations of E2E.md §3.1 (32-byte output, empty salt) and ownerProofHash", cases: [
            derive("recovery-kek from rk", Fixed.rk, .recoveryKEK),
            derive("wrap from MK", Fixed.mk, .wrap),
            derive("owner-proof from MK", Fixed.mk, .ownerProof),
            derive("item from VK (keyVersion 1)", Fixed.vk, .item),
            derive("item from VK' (keyVersion 2)", Fixed.vkNext, .item),
            VectorFile.positive(
                "ownerProofHash = SHA-256(ownerProof)", op: "sha256",
                input: [("data", hex(ownerProof))], output: [("hash", hex(Primitives.sha256(ownerProof)))]
            ),
        ])
    }

    static func seal() throws -> JSONValue {
        let nonces = NonceCounter()
        let account = Fixed.accountKey()
        let rk = try RecoveryKey(bytes: Fixed.rk)
        let vk = Fixed.vaultKey()
        let devicePublic = Fixed.publicKey(Fixed.deviceKeyD)
        let deviceGrantKey = try DeviceGrant.grantKey(
            secret: P256Codec.ecdh(Fixed.privateKey(Fixed.ephemeral1), P256Codec.publicKey(devicePublic)),
            approverPublicKey: Fixed.publicKey(Fixed.ephemeral1), devicePublicKey: devicePublic
        )
        let grantContext = try VaultGrant.context(vaultId: Fixed.vaultId, userId: Fixed.ownerId, keyVersion: 1)
        let item = try ItemPadding.pad(Data(#"{"kind":"host","address":"example.com"}"#.utf8))
        struct Spec {
            let label: Seal.Label, key: SymmetricKey, context: Data, plaintext: Data
            init(_ label: Seal.Label, _ key: SymmetricKey, _ context: Data, _ plaintext: Data) {
                self.label = label
                self.key = key
                self.context = context
                self.plaintext = plaintext
            }
        }
        let specs: [Spec] = [
            Spec(.mkRecovery, rk.kek, Fixed.ownerId.bytes, Fixed.mk),
            Spec(.deviceGrant, deviceGrantKey, Fixed.deviceD.bytes, Fixed.mk),
            Spec(.identityPrivate, account.wrapKey, Fixed.ownerId.bytes, Fixed.identityOwner),
            Spec(.vaultGrant, Primitives.hkdf(Fixed.repeated(0x99, 64), .vaultGrant), grantContext, Fixed.vk),
            Spec(.pin, account.wrapKey, Fixed.vaultId.bytes + Fixed.inviteeId.bytes, Fixed.publicKey(Fixed.identityInvitee)),
            Spec(.item, vk.itemKey, Fixed.vaultId.bytes + Fixed.itemId.bytes, item),
        ]
        var cases: [JSONValue] = []
        var blobs: [Seal.Label: (SymmetricKey, Data, Data)] = [:]
        for spec in specs {
            let (label, key, context, plaintext) = (spec.label, spec.key, spec.context, spec.plaintext)
            let nonce = nonces.take()
            let blob = try Seal.seal(plaintext, key: key, label: label, context: context, nonce: nonce)
            blobs[label] = (key, context, blob)
            cases.append(VectorFile.positive(
                "seal \(label.rawValue)", op: "seal",
                input: [("key", hex(key.rawBytes)), ("label", text(label.rawValue)), ("context", hex(context)),
                        ("nonce", hex(Data(nonce))), ("plaintext", hex(plaintext))],
                output: [("blob", hex(blob))]
            ))
        }
        let (key, context, blob) = try require2(blobs[.identityPrivate])
        func open(
            _ name: String, key: SymmetricKey = key, label: String = "identity-private", context: Data = context, blob: Data, error: String
        ) -> JSONValue {
            VectorFile.negative(
                name, op: "open",
                input: [("key", hex(key.rawBytes)), ("label", text(label)), ("context", hex(context)), ("blob", hex(blob))], error: error
            )
        }
        var formatTwo = blob
        formatTwo[0] = 0x02
        var tagFlip = blob
        tagFlip[tagFlip.count - 1] ^= 0x01
        var ciphertextFlip = blob
        ciphertextFlip[13] ^= 0x80
        cases += [
            open("format byte 0x02", blob: formatTwo, error: "unsupported-format"),
            open("flipped tag bit", blob: tagFlip, error: "authentication"),
            open("flipped ciphertext bit", blob: ciphertextFlip, error: "authentication"),
            open("wrong label (pin)", label: "pin", blob: blob, error: "authentication"),
            open("wrong context (invitee userId)", context: Fixed.inviteeId.bytes, blob: blob, error: "authentication"),
            open("wrong key (MK instead of wrapKey)", key: account.key, blob: blob, error: "authentication"),
            open("blob of 28 bytes", blob: blob.prefix(28), error: "invalid-input"),
        ]
        return VectorFile.make("seal", description: "seal/open for every label of E2E.md §3.2, with negatives", cases: cases)
    }

    static func recovery() throws -> JSONValue {
        let rk = try RecoveryKey(bytes: Fixed.rk)
        let other = try RecoveryKey(bytes: Fixed.rkOther)
        let encoded = rk.encoded
        let otherEncoded = other.encoded
        precondition(otherEncoded.contains("0") && otherEncoded.contains("1"), "substitution fixture must contain 0 and 1")
        func decode(_ name: String, _ input: String, _ bytes: Data) -> JSONValue {
            VectorFile.positive(name, op: "decode", input: [("text", text(input))], output: [("rk", hex(bytes))])
        }
        func typo(_ name: String, _ input: String, _ error: String) throws -> JSONValue {
            do {
                _ = try RecoveryKey(parsing: input)
                preconditionFailure("\(name) must fail")
            } catch let failure as VaultCryptoError {
                precondition(failure.code == error, "\(name): \(failure.code)")
            }
            return VectorFile.negative(name, op: "decode", input: [("text", text(input))], error: error)
        }
        var chars = Array(encoded)
        let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        chars[2] = alphabet[(try require2(alphabet.firstIndex(of: chars[2])) + 1) % alphabet.count]
        let oneChanged = String(chars)
        let compact = encoded.replacingOccurrences(of: "-", with: "")
        let substituted = otherEncoded.replacingOccurrences(of: "0", with: "o")
            .replacingOccurrences(of: "1", with: "I").lowercased().replacingOccurrences(of: "i", with: "l")
        let account = Fixed.accountKey()
        let wrap = try rk.wrap(account, userId: Fixed.ownerId, nonce: Fixed.gcmNonce(1))
        let cases: [JSONValue] = try [
            VectorFile.positive("encode fixed rk", op: "encode", input: [("rk", hex(Fixed.rk))],
                                output: [("recoveryKey", text(encoded)), ("recoveryKEK", hex(rk.kek.rawBytes))]),
            VectorFile.positive("encode substitution rk", op: "encode", input: [("rk", hex(Fixed.rkOther))],
                                output: [("recoveryKey", text(otherEncoded)), ("recoveryKEK", hex(other.kek.rawBytes))]),
            decode("decode canonical", encoded, Fixed.rk),
            decode("decode lowercase", encoded.lowercased(), Fixed.rk),
            decode("decode without dashes", compact, Fixed.rk),
            decode("decode with spaces, tabs and newlines", "  " + encoded.replacingOccurrences(of: "-", with: " \t") + "\r\n", Fixed.rk),
            decode("decode O/I/L substitutions", substituted, Fixed.rkOther),
            typo("one changed char", oneChanged, "checksum"),
            typo("51 chars", String(compact.dropLast()), "invalid-input"),
            typo("53 chars", compact + "0", "invalid-input"),
            typo("contains U", "U" + compact.dropFirst(), "invalid-input"),
            typo("non-ASCII char", "É" + compact.dropFirst(), "invalid-input"),
            VectorFile.positive(
                "recoveryWrap", op: "wrap",
                input: [("rk", hex(Fixed.rk)), ("userId", text(Fixed.ownerId.string)), ("mk", hex(Fixed.mk)), ("nonce", hex(Fixed.gcmNonce(1).data))],
                output: [("recoveryKEK", hex(rk.kek.rawBytes)), ("recoveryWrap", hex(wrap))]
            ),
            VectorFile.positive(
                "open recoveryWrap", op: "unwrap",
                input: [("rk", hex(Fixed.rk)), ("userId", text(Fixed.ownerId.string)), ("recoveryWrap", hex(wrap))], output: [("mk", hex(Fixed.mk))]
            ),
            VectorFile.negative(
                "wrong recovery key", op: "unwrap",
                input: [("rk", hex(Fixed.rkOther)), ("userId", text(Fixed.ownerId.string)), ("recoveryWrap", hex(wrap))], error: "authentication"
            ),
            VectorFile.negative(
                "other userId", op: "unwrap",
                input: [("rk", hex(Fixed.rk)), ("userId", text(Fixed.inviteeId.string)), ("recoveryWrap", hex(wrap))], error: "authentication"
            ),
        ]
        return VectorFile.make("recovery", description: "Recovery key encoding, decoding, typos and recoveryWrap (E2E.md §4.2)", cases: cases)
    }

    static func identity() throws -> JSONValue {
        let account = Fixed.accountKey()
        let identity = Fixed.identity(Fixed.identityOwner)
        let wrap = try identity.wrap(accountKey: account, userId: Fixed.ownerId, nonce: Fixed.gcmNonce(1))
        func verify(_ name: String, userId: ObjectId = Fixed.ownerId, publicKey: Data = identity.publicKeyData,
                    proofHash: Data = account.ownerProofHash, error: String?) -> JSONValue {
            let input: [(String, JSONValue)] = [
                ("mk", hex(Fixed.mk)), ("userId", text(userId.string)), ("identityPublicKey", hex(publicKey)),
                ("identityPrivateWrap", hex(wrap)), ("ownerProofHash", hex(proofHash)),
            ]
            if let error { return VectorFile.negative(name, op: "verify", input: input, error: error) }
            return VectorFile.positive(name, op: "verify", input: input, output: [("identityPrivate", hex(Fixed.identityOwner))])
        }
        return VectorFile.make("identity", description: "identityPrivateWrap and the fresh-MK verification of E2E.md §4.3/§4.5", cases: [
            VectorFile.positive(
                "identityPrivateWrap", op: "wrap",
                input: [("mk", hex(Fixed.mk)), ("userId", text(Fixed.ownerId.string)), ("identityPrivate", hex(Fixed.identityOwner)),
                        ("nonce", hex(Fixed.gcmNonce(1).data))],
                output: [("wrapKey", hex(account.wrapKey.rawBytes)), ("identityPublicKey", hex(identity.publicKeyData)),
                         ("ownerProof", hex(account.ownerProof)), ("ownerProofHash", hex(account.ownerProofHash)),
                         ("identityPrivateWrap", hex(wrap))]
            ),
            verify("verify MK and open identity key", error: nil),
            verify("wrap opened under another userId context", userId: Fixed.inviteeId, error: "authentication"),
            verify("bundle public key differs from the derived one", publicKey: Fixed.publicKey(Fixed.identityInvitee), error: "authentication"),
            verify("ownerProofHash does not match MK", proofHash: Data(repeating: 0, count: 32), error: "authentication"),
        ])
    }
}

/// `#require` outside a test: a missing value is a generator bug.
func require2<T>(_ value: T?, _ what: String = "value") throws -> T {
    guard let value else { throw VaultCryptoError.invalidInput("generator: missing \(what)") }
    return value
}

extension AES.GCM.Nonce {
    var data: Data { withUnsafeBytes { Data($0) } }
}
