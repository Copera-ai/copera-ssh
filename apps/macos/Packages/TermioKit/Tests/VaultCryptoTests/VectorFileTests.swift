import CryptoKit
import Foundation
import Testing
@testable import VaultCrypto

/// The committed `docs/vectors/*.json` must equal the generator's output byte for byte.
/// `TERMIO_WRITE_VECTORS=1 swift test --filter VaultCryptoTests` rewrites them first (once, see
/// `VectorFile.prepared`) and then verifies them in the same run.
@Suite struct VectorFileTests {
    @Test(arguments: VectorGenerator.files.map(\.name))
    func committedFileMatchesGenerator(name: String) throws {
        try VectorFile.prepared.get()
        let build = try #require(VectorGenerator.files.first { $0.name == name }?.build)
        let generated = try build().prettyEncoded()
        let url = VectorFile.url(name)
        let committed = try #require(try? Data(contentsOf: url), "missing \(url.path); run with TERMIO_WRITE_VECTORS=1")
        #expect(committed == generated, "\(name).json drifted from the generator")
    }

    @Test func generationIsDeterministic() throws {
        for (name, build) in VectorGenerator.files {
            #expect(try build().prettyEncoded() == build().prettyEncoded(), "\(name)")
        }
    }

    @Test func everySealLabelHasAVector() throws {
        let labels = try VectorFile.load("seal").filter { $0.op == "seal" }.map { try $0.string("label") }
        // `pin-tofu` (v1 rev 2) has its own file so that seal.json stays byte-identical.
        let tofuSeals = try VectorFile.load("pin-tofu").contains { try $0.op == "seal" && $0.string("kind") == "tofu" }
        #expect(Set(labels).union(tofuSeals ? ["pin-tofu"] : []) == Set(Seal.Label.allCases.map(\.rawValue)))
    }

    @Test func everyFileHasPositiveAndNegativeCases() throws {
        for (name, _) in VectorGenerator.files where name != "hkdf" {
            let cases = try VectorFile.load(name)
            #expect(cases.contains { $0.error == nil }, "\(name) positive")
            #expect(cases.contains { $0.error != nil }, "\(name) negative")
        }
    }
}

/// Re-derives every output of `hkdf`, `seal`, `recovery` and `identity` from the inputs.
@Suite struct KeyVectorTests {
    @Test func hkdf() throws {
        for vector in try VectorFile.load("hkdf") {
            switch vector.op {
            case "hkdf":
                let info = try vector.string("info")
                #expect(info.hasPrefix(VaultCrypto.labelPrefix))
                let label = try #require(DerivationLabel(rawValue: String(info.dropFirst(VaultCrypto.labelPrefix.count))))
                #expect(try vector.data("salt").isEmpty)
                #expect(try Primitives.hkdf(vector.data("ikm"), label).rawBytes == vector.out("okm"), "\(vector)")
            case "sha256":
                #expect(try Primitives.sha256(vector.data("data")) == vector.out("hash"))
                #expect(try Fixed.accountKey().ownerProofHash == vector.out("hash"))
            default: Issue.record("unknown op \(vector.op)")
            }
        }
    }

    @Test func seal() throws {
        for vector in try VectorFile.load("seal") {
            let label = try #require(Seal.Label(rawValue: vector.string("label")))
            let key = try SymmetricKey(data: vector.data("key"))
            let context = try vector.data("context")
            switch vector.op {
            case "seal":
                let nonce = try AES.GCM.Nonce(data: vector.data("nonce"))
                let blob = try Seal.seal(vector.data("plaintext"), key: key, label: label, context: context, nonce: nonce)
                #expect(try blob == vector.out("blob"), "\(vector)")
                #expect(try blob.count == vector.data("plaintext").count + Seal.overhead)
                #expect(try Seal.open(vector.out("blob"), key: key, label: label, context: context) == vector.data("plaintext"))
            case "open":
                vector.run { _ = try Seal.open(vector.data("blob"), key: key, label: label, context: context) }
            default: Issue.record("unknown op \(vector.op)")
            }
        }
    }

    @Test func recovery() throws {
        for vector in try VectorFile.load("recovery") {
            switch vector.op {
            case "encode":
                let key = try RecoveryKey(bytes: vector.data("rk"))
                #expect(try key.encoded == vector.outString("recoveryKey"))
                #expect(try key.kek.rawBytes == vector.out("recoveryKEK"))
                #expect(key.encoded.count == 64)
            case "decode":
                vector.run {
                    let key = try RecoveryKey(parsing: vector.string("text"))
                    #expect(try key.bytes == vector.out("rk"), "\(vector)")
                }
            case "wrap":
                let key = try RecoveryKey(bytes: vector.data("rk"))
                let wrap = try key.wrap(AccountKey(bytes: vector.data("mk")), userId: vector.oid("userId"), nonce: AES.GCM.Nonce(data: vector.data("nonce")))
                #expect(try wrap == vector.out("recoveryWrap"))
                #expect(wrap.count == 61)
            case "unwrap":
                vector.run {
                    let key = try RecoveryKey(bytes: vector.data("rk"))
                    let account = try key.unwrap(vector.data("recoveryWrap"), userId: vector.oid("userId"))
                    #expect(try account.rawBytes == vector.out("mk"))
                }
            default: Issue.record("unknown op \(vector.op)")
            }
        }
    }

    @Test func identity() throws {
        for vector in try VectorFile.load("identity") {
            let account = try AccountKey(bytes: vector.data("mk"))
            switch vector.op {
            case "wrap":
                let identity = try IdentityKey(privateKey: P256Codec.privateKey(scalar: vector.data("identityPrivate")))
                let wrap = try identity.wrap(accountKey: account, userId: vector.oid("userId"), nonce: AES.GCM.Nonce(data: vector.data("nonce")))
                #expect(try wrap == vector.out("identityPrivateWrap"))
                #expect(try account.wrapKey.rawBytes == vector.out("wrapKey"))
                #expect(try account.ownerProof == vector.out("ownerProof"))
                #expect(try account.ownerProofHash == vector.out("ownerProofHash"))
                #expect(try identity.publicKeyData == vector.out("identityPublicKey"))
            case "verify":
                vector.run {
                    let bundle = try ServerKeyBundle(
                        identityPublicKey: vector.data("identityPublicKey"), identityPrivateWrap: vector.data("identityPrivateWrap"),
                        recoveryWrap: Data(), ownerProofHash: vector.data("ownerProofHash")
                    )
                    let identity = try account.verify(bundle: bundle, userId: vector.oid("userId"))
                    #expect(try identity.privateKey.rawRepresentation == vector.out("identityPrivate"))
                }
            default: Issue.record("unknown op \(vector.op)")
            }
        }
    }
}
