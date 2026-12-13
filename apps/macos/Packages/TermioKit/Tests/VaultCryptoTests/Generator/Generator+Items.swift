import CryptoKit
import Foundation
@testable import VaultCrypto

extension VectorGenerator {
    static func itemIdString(_ first: UInt8) -> String {
        // swiftlint:disable:next force_try
        try! ItemId(bytes: Data(first...(first + 15))).string
    }

    /// Sample items in a fixed key order. Keys and addresses are placeholders, not real keys.
    static var sampleItems: [(name: String, object: JSONObject)] {
        [
            ("host (all fields, reserved and one unknown)", JSONObject([
                ("kind", text("host")), ("address", text("db.example.internal")), ("label", text("Production DB")),
                ("comment", text("primário \"main\"\nline 2")), ("port", number(2222)), ("username", text("deploy")),
                ("password", text("correct horse battery staple")), ("keyId", text(itemIdString(0x10))),
                ("startupCommand", text("tmux attach || tmux")), ("parentId", text(itemIdString(0x20))),
                ("tags", .array([text("prod"), text("db")])), ("terminalTheme", text("solarized-dark")),
                ("jumpHostIds", .array([text(itemIdString(0x30))])), ("agentForwarding", .bool(false)),
                ("env", .array([.object(JSONObject([("name", text("LANG")), ("value", text("en_US.UTF-8"))]))])),
                ("x-future", .object(JSONObject([("nested", .array([number(1), .number("2.5"), .null]))]))),
            ])),
            ("group", JSONObject([
                ("kind", text("group")), ("name", text("Production")), ("parentId", text(itemIdString(0x40))),
                ("port", number(22)), ("username", text("ops")), ("keyId", text(itemIdString(0x10))),
            ])),
            ("key", JSONObject([
                ("kind", text("key")), ("label", text("deploy key")), ("keyType", text("ssh-ed25519")),
                ("privateKey", text("-----BEGIN OPENSSH PRIVATE KEY-----\nVEVTVC1PTkxZLU5PVC1BLVJFQUwtS0VZ\n-----END OPENSSH PRIVATE KEY-----\n")),
                ("publicKey", text("ssh-ed25519 VEVTVC1PTkxZLU5PVC1BLVJFQUwtS0VZ deploy@example")), ("passphrase", text("hunter2")),
            ])),
            ("knownHost", JSONObject([
                ("kind", text("knownHost")), ("hostPattern", text("db.example.internal")), ("port", number(22)),
                ("keyType", text("ssh-ed25519")), ("publicKey", text("VEVTVC1PTkxZLU5PVC1BLVJFQUwtS0VZ")),
                ("addedAt", text("2026-12-13T10:00:00Z")),
            ])),
            ("unknown kind (passthrough)", JSONObject([
                ("kind", text("snippet")), ("name", text("deploy")), ("script", text("make deploy")), ("runs", number(3)),
            ])),
        ]
    }

    static func padCase(_ length: Int) throws -> JSONValue {
        let input: [(String, JSONValue)] = [("length", number(length)), ("fill", text("61"))]
        let content = Data(repeating: 0x61, count: length)
        guard length <= ItemPadding.maxContentLength else {
            return VectorFile.negative("pad \(length) bytes (too long)", op: "pad", input: input, error: "padding")
        }
        let padded = try ItemPadding.pad(content)
        var output: [(String, JSONValue)] = [
            ("paddedLength", number(padded.count)), ("paddingLength", number(padded.count - 4 - length)),
            ("paddedSha256", hex(Primitives.sha256(padded))),
        ]
        if padded.count <= 256 { output.append(("padded", hex(padded))) }
        return VectorFile.positive("pad \(length) bytes", op: "pad", input: input, output: output)
    }

    static func item() throws -> JSONValue {
        var cases = try [0, 1, 59, 60, 61, 100, 124, ItemPadding.maxContentLength, ItemPadding.maxContentLength + 1].map(padCase)
        let hundred = try ItemPadding.pad(Data(repeating: 0x61, count: 100))
        cases.append(VectorFile.positive("unpad 128 bytes", op: "unpad", input: [("padded", hex(hundred))],
                                         output: [("content", hex(Data(repeating: 0x61, count: 100)))]))
        var beyond = Data(count: 64)
        beyond[3] = 61
        var nonZero = hundred
        nonZero[nonZero.count - 1] = 0x01
        for (name, padded) in [
            ("length prefix beyond buffer", beyond), ("non-zero padding byte", nonZero),
            ("padded length not a multiple of 64", hundred.prefix(127)), ("empty", Data()),
        ] {
            cases.append(VectorFile.negative(name, op: "unpad", input: [("padded", hex(padded))], error: "padding"))
        }
        let cipher = ItemCipher(vaultId: Fixed.vaultId, vaultKey: Fixed.vaultKey())
        var hostBlob = Data()
        for (index, sample) in sampleItems.enumerated() {
            let json = JSONValue.object(sample.object).encoded()
            let padded = try ItemPadding.pad(json)
            let sealed = try cipher.sealPadded(padded, itemId: Fixed.itemId, nonce: Fixed.gcmNonce(index + 1))
            if index == 0 { hostBlob = sealed.blob }
            cases.append(VectorFile.positive(
                "seal \(sample.name)", op: "seal",
                input: [("vk", hex(Fixed.vk)), ("keyVersion", number(1)), ("vaultId", text(Fixed.vaultId.string)),
                        ("itemId", text(Fixed.itemId.string)), ("json", text(utf8(json))),
                        ("nonce", hex(Fixed.gcmNonce(index + 1).data))],
                output: [("itemKey", hex(cipher.vaultKey.itemKey.rawBytes)), ("padded", hex(padded)), ("blob", hex(sealed.blob))]
            ))
        }
        func open(_ name: String, vk: Data = Fixed.vk, keyVersion: Int = 1, vaultId: ObjectId = Fixed.vaultId, itemId: ItemId = Fixed.itemId) -> JSONValue {
            VectorFile.negative(
                name, op: "open",
                input: [("vk", hex(vk)), ("keyVersion", number(keyVersion)), ("vaultId", text(vaultId.string)),
                        ("itemId", text(itemId.string)), ("blob", hex(hostBlob))],
                error: "authentication"
            )
        }
        cases += [
            VectorFile.positive(
                "open host", op: "open",
                input: [("vk", hex(Fixed.vk)), ("keyVersion", number(1)), ("vaultId", text(Fixed.vaultId.string)),
                        ("itemId", text(Fixed.itemId.string)), ("blob", hex(hostBlob))],
                output: [("json", text(utf8(JSONValue.object(sampleItems[0].object).encoded())))]
            ),
            open("blob opened with another itemId", itemId: Fixed.otherItemId),
            open("blob opened with another vaultId", vaultId: Fixed.otherVaultId),
            open("blob presented under keyVersion 2 (VK')", vk: Fixed.vkNext, keyVersion: 2),
        ]
        cases += try itemValidationCases(cipher: cipher, hostBlob: hostBlob)
        return VectorFile.make(
            "item", description: "Item padding and sealing of E2E.md §8.2–8.4. pad cases use `length` bytes of `fill`; `padded` is listed when ≤ 256 bytes",
            cases: cases
        )
    }

    static func rotation() throws -> JSONValue {
        let owner = Fixed.identity(Fixed.identityOwner)
        let oldKey = Fixed.vaultKey()
        let newKey = Fixed.vaultKey(Fixed.vkNext, 2)
        let oldCipher = ItemCipher(vaultId: Fixed.vaultId, vaultKey: oldKey)
        let nonces = NonceCounter()
        let samples = [sampleItems[0], sampleItems[2], sampleItems[4]]
        let ids = [Fixed.itemId, Fixed.otherItemId, try ItemId(bytes: Data(0x50...0x5F))]
        let before = try zip(samples, ids).map { sample, id in
            try oldCipher.sealPadded(ItemPadding.pad(JSONValue.object(sample.object).encoded()), itemId: id, nonce: nonces.take())
        }
        let recipients = [
            VaultRotation.Recipient(userId: Fixed.ownerId, publicKey: owner.publicKeyData),
            VaultRotation.Recipient(userId: Fixed.inviteeId, publicKey: Fixed.publicKey(Fixed.identityInvitee)),
        ]
        let firstRotationNonce = nonces.next
        var ephemerals = [Fixed.ephemeral3, Fixed.ephemeral4].makeIterator()
        let result = try VaultRotation.rotate(
            vaultId: Fixed.vaultId, current: oldKey, next: newKey, liveItems: before, recipients: recipients, owner: owner,
            ownerId: Fixed.ownerId, nonces: nonces.take, ephemerals: { Fixed.ephemeral(ephemerals.next()!) }
        )
        let rotationNonces = (firstRotationNonce..<nonces.next).map { hex(Fixed.gcmNonce($0).data) }
        let itemsOut = try zip(before, result.items).map { old, new -> JSONValue in
            let padded = try oldCipher.openPadded(old).data
            return .object(JSONObject([("itemId", text(new.id.string)), ("padded", hex(padded)), ("blob", hex(new.blob))]))
        }
        let grantsOut = result.grants.map { grant -> JSONValue in
            .object(JSONObject([
                ("userId", text(grant.userId.string)), ("keyVersion", number(grant.keyVersion)), ("granterId", text(grant.granterId.string)),
                ("ephemeralPublicKey", hex(grant.ephemeralPublicKey)), ("wrap", hex(grant.wrap)),
            ]))
        }
        func classify(_ name: String, item: Int, vault: Int, held: Int, result: String?) -> JSONValue {
            let input: [(String, JSONValue)] = [
                ("itemKeyVersion", number(item)), ("vaultKeyVersion", number(vault)), ("localMaxKeyVersion", number(held)),
            ]
            guard let result else { return VectorFile.negative(name, op: "classifyItem", input: input, error: "stale-key-version") }
            return VectorFile.positive(name, op: "classifyItem", input: input, output: [("readiness", text(result))])
        }
        return VectorFile.make(
            "rotation",
            description: "Rotation of E2E.md §9.2: `nonces` are consumed in order, items first then grants; `ephemeralPrivates` one per grant",
            cases: [
                VectorFile.positive(
                    "rotate 3 items (one unknown kind) from keyVersion 1 to 2", op: "rotate",
                    input: [
                        ("vaultId", text(Fixed.vaultId.string)), ("ownerId", text(Fixed.ownerId.string)),
                        ("ownerPrivate", hex(Fixed.identityOwner)), ("vk", hex(Fixed.vk)), ("keyVersion", number(1)),
                        ("newVk", hex(Fixed.vkNext)), ("newKeyVersion", number(2)),
                        ("items", .array(before.map { .object(JSONObject([("itemId", text($0.id.string)), ("blob", hex($0.blob))])) })),
                        ("recipients", .array(recipients.map {
                            .object(JSONObject([("userId", text($0.userId.string)), ("publicKey", hex($0.publicKey))]))
                        })),
                        ("nonces", .array(rotationNonces)),
                        ("ephemeralPrivates", .array([hex(Fixed.ephemeral3), hex(Fixed.ephemeral4)])),
                    ],
                    output: [("items", .array(itemsOut)), ("grants", .array(grantsOut))]
                ),
                VectorFile.negative("item at keyVersion 1 in a vault at keyVersion 2", op: "checkItem",
                                    input: [("itemKeyVersion", number(1)), ("vaultKeyVersion", number(2))], error: "stale-key-version"),
                VectorFile.positive("item at the vault's keyVersion", op: "checkItem",
                                    input: [("itemKeyVersion", number(2)), ("vaultKeyVersion", number(2))], output: []),
                classify("item at the held grant's keyVersion", item: 2, vault: 2, held: 2, result: "openable"),
                classify("item newer than the held grant (rotation not caught up)", item: 3, vault: 2, held: 2, result: "awaiting-newer-grant"),
                classify("item newer than the held grant and the reported vault keyVersion", item: 3, vault: 3, held: 2, result: "awaiting-newer-grant"),
                classify("item older than the vault's keyVersion", item: 1, vault: 2, held: 2, result: nil),
                classify("item older than the held grant (server reports an old vault keyVersion)", item: 1, vault: 1, held: 2, result: nil),
                VectorFile.negative("grant keyVersion 1 after seeing 2", op: "acceptGrant",
                                    input: [("keyVersion", number(1)), ("localMaxKeyVersion", number(2))], error: "stale-key-version"),
                VectorFile.positive("grant keyVersion 2 after seeing 1", op: "acceptGrant",
                                    input: [("keyVersion", number(2)), ("localMaxKeyVersion", number(1))],
                                    output: [("localMaxKeyVersion", number(2))]),
            ]
        )
    }
}
