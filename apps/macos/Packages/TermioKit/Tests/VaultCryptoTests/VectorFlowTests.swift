import CryptoKit
import Foundation
import Testing
@testable import VaultCrypto

/// Re-derives every output of the device, pairing, vault, pin and invitation vectors.
@Suite struct FlowVectorTests {
    @Test func deviceGrant() throws {
        for vector in try VectorFile.load("device-grant") {
            switch vector.op {
            case "grant":
                let device = Fixed.privateKey(try vector.data("devicePrivate"))
                let ephemeral = Fixed.ephemeral(try vector.data("ephemeralPrivate"))
                let grant = try DeviceGrant.create(
                    accountKey: AccountKey(bytes: vector.data("mk")), deviceId: vector.oid("deviceId"),
                    devicePublicKey: device.publicKey.x963Representation, ephemeral: ephemeral, nonce: AES.GCM.Nonce(data: vector.data("nonce"))
                )
                #expect(try device.publicKey.x963Representation == vector.out("devicePublicKey"))
                #expect(try grant.approverPublicKey == vector.out("approverPublicKey"))
                #expect(try P256Codec.ecdh(ephemeral.privateKey, device.publicKey) == vector.out("sharedSecret"))
                #expect(try P256Codec.ecdh(device, ephemeral.privateKey.publicKey) == vector.out("sharedSecret"))
                #expect(try grant.wrap == vector.out("wrap"))
            case "open":
                vector.run {
                    let account = try DeviceGrant.open(
                        wrap: vector.data("wrap"), approverPublicKey: vector.data("approverPublicKey"),
                        privateKey: P256Codec.privateKey(scalar: vector.data("devicePrivate")), deviceId: vector.oid("deviceId")
                    )
                    #expect(try account.rawBytes == vector.out("mk"))
                }
            default: Issue.record("unknown op \(vector.op)")
            }
        }
    }

    @Test func pairing() throws {
        var codes: [String] = []
        for vector in try VectorFile.load("pairing") {
            switch vector.op {
            case "commitment":
                #expect(try Pairing.commitment(devicePublicKey: vector.data("devicePublicKey"), nonce: vector.data("nonce")) == vector.out("commitment"))
            case "verifyCommitment":
                vector.run {
                    try Pairing.verifyCommitment(vector.data("commitment"), devicePublicKey: vector.data("devicePublicKey"), nonce: vector.data("nonce"))
                }
            case "sas":
                let args = try (vector.oid("requestId"), vector.data("devicePublicKey"), vector.data("approverPublicKey"), vector.data("nonce"))
                #expect(try Pairing.sasDigest(requestId: args.0, devicePublicKey: args.1, approverPublicKey: args.2, nonce: args.3) == vector.out("digest"))
                let sas = try Pairing.sas(requestId: args.0, devicePublicKey: args.1, approverPublicKey: args.2, nonce: args.3)
                #expect(try sas == vector.outString("sas"))
                codes.append(sas)
            default: Issue.record("unknown op \(vector.op)")
            }
        }
        #expect(codes.count == 3)
        #expect(codes.contains { $0.hasPrefix("0") }, "one SAS must need zero padding")
        #expect(codes.allSatisfy { $0.count == 7 && $0.dropFirst(3).first == " " })
    }

    @Test func vaultGrant() throws {
        for vector in try VectorFile.load("vault-grant") {
            switch vector.op {
            case "grant":
                vector.run {
                    let granter = try IdentityKey(privateKey: P256Codec.privateKey(scalar: vector.data("granterPrivate")))
                    let ephemeral = try EphemeralKey(privateKey: P256Codec.privateKey(scalar: vector.data("ephemeralPrivate")))
                    let memberPublic = try vector.data("memberPublicKey")
                    let grant = try VaultGrant.create(
                        vaultKey: VaultKey(bytes: vector.data("vk"), keyVersion: vector.int("keyVersion")), vaultId: vector.oid("vaultId"),
                        granter: granter, granterId: vector.oid("granterId"), memberId: vector.oid("userId"), memberPublicKey: memberPublic,
                        ephemeral: ephemeral, nonce: AES.GCM.Nonce(data: vector.data("nonce"))
                    )
                    let member = try P256Codec.publicKey(memberPublic)
                    let ikm = try P256Codec.ecdh(ephemeral.privateKey, member) + P256Codec.ecdh(granter.privateKey, member)
                    #expect(ikm.count == 64)
                    #expect(try ikm == vector.out("ikm"))
                    #expect(try granter.publicKeyData == vector.out("granterPublicKey"))
                    #expect(try grant.ephemeralPublicKey == vector.out("ephemeralPublicKey"))
                    #expect(try VaultGrant.grantKey(
                        ikm: ikm, ephemeralPublicKey: grant.ephemeralPublicKey, granterPublicKey: granter.publicKeyData, memberPublicKey: memberPublic
                    ).rawBytes == vector.out("grantKey"))
                    #expect(try VaultGrant.context(vaultId: vector.oid("vaultId"), userId: vector.oid("userId"), keyVersion: vector.int("keyVersion"))
                        == vector.out("context"))
                    #expect(try grant.wrap == vector.out("wrap"))
                }
            case "open":
                vector.run {
                    let grant = try VaultGrant(
                        userId: vector.oid("userId"), keyVersion: vector.int("keyVersion"), granterId: Fixed.ownerId,
                        ephemeralPublicKey: vector.data("ephemeralPublicKey"), wrap: vector.data("wrap")
                    )
                    let key = try VaultGrant.openRaw(
                        grant, vaultId: vector.oid("vaultId"), member: IdentityKey(privateKey: P256Codec.privateKey(scalar: vector.data("memberPrivate"))),
                        granterPublicKey: vector.data("granterPublicKey")
                    )
                    #expect(try key.rawBytes == vector.out("vk"))
                }
            case "context":
                vector.run {
                    let context = try VaultGrant.context(vaultId: vector.oid("vaultId"), userId: vector.oid("userId"), keyVersion: vector.int("keyVersion"))
                    #expect(try context == vector.out("context"))
                    #expect(try context.suffix(4) == vector.out("keyVersionBytes"))
                }
            default: Issue.record("unknown op \(vector.op)")
            }
        }
    }

    @Test func pin() throws {
        for vector in try VectorFile.load("pin") {
            switch vector.op {
            case "seal":
                let account = try AccountKey(bytes: vector.data("mk"))
                let pin = try Pin.seal(
                    accountKey: account, vaultId: vector.oid("vaultId"), subjectUserId: vector.oid("subjectUserId"),
                    subjectPublicKey: vector.data("subjectPublicKey"), nonce: AES.GCM.Nonce(data: vector.data("nonce"))
                )
                #expect(try pin == vector.out("pin"))
                #expect(pin.count == Pin.sealedSize)
                #expect(try account.wrapKey.rawBytes == vector.out("wrapKey"))
            case "open":
                vector.run {
                    let key = try Pin.open(
                        vector.data("pin"), accountKey: AccountKey(bytes: vector.data("mk")),
                        vaultId: vector.oid("vaultId"), subjectUserId: vector.oid("subjectUserId")
                    )
                    #expect(try key == vector.out("subjectPublicKey"))
                }
            case "status":
                let status = try Pin.status(pinnedPublicKey: vector.data("pinnedPublicKey"), publishedPublicKey: vector.data("publishedPublicKey"))
                #expect(try (status == .matches ? "matches" : "key-changed") == vector.outString("status"))
            default: Issue.record("unknown op \(vector.op)")
            }
        }
    }

    @Test func invitation() throws {
        var codes: [String: String] = [:]
        for vector in try VectorFile.load("invitation") {
            switch vector.op {
            case "commitment":
                #expect(try Invitation.commitment(
                    inviteId: vector.oid("inviteId"), vaultId: vector.oid("vaultId"),
                    inviteePublicKey: vector.data("inviteePublicKey"), inviteeNonce: vector.data("inviteeNonce")
                ) == vector.out("commitment"))
            case "verifyCommitment":
                vector.run {
                    try Invitation.verifyCommitment(
                        vector.data("commitment"), inviteId: vector.oid("inviteId"), vaultId: vector.oid("vaultId"),
                        inviteePublicKey: vector.data("inviteePublicKey"), inviteeNonce: vector.data("inviteeNonce")
                    )
                }
            case "code":
                let code = try Invitation.securityCode(
                    inviteId: vector.oid("inviteId"), vaultId: vector.oid("vaultId"), ownerPublicKey: vector.data("ownerPublicKey"),
                    inviteePublicKey: vector.data("inviteePublicKey"), ownerNonce: vector.data("ownerNonce"), inviteeNonce: vector.data("inviteeNonce")
                )
                #expect(try code == vector.outString("code"))
                codes[vector.name] = code
            default: Issue.record("unknown op \(vector.op)")
            }
        }
        #expect(codes.values.contains { $0.hasPrefix("0") })
        let swapped = try #require(codes.first { $0.key.hasPrefix("nO and nI swapped") }?.value)
        #expect(swapped != codes["code"])
    }
}
