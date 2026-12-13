import CryptoKit
import Foundation
import Synchronization

/// Commit-then-reveal device pairing (docs/E2E.md §5.3).
public enum Pairing {
    /// `SHA-256(L("pair-commit") ‖ devicePub ‖ nD)`.
    public static func commitment(devicePublicKey: Data, nonce: Data) throws -> Data {
        try Primitives.hash(
            .pairCommit,
            P256Codec.validatedPublicKey(devicePublicKey),
            Primitives.expectLength(nonce, VaultCrypto.protocolNonceSize, "pairing nonce")
        )
    }

    /// Throws `commitment` on mismatch (constant-time).
    public static func verifyCommitment(_ commitment: Data, devicePublicKey: Data, nonce: Data) throws {
        guard Primitives.constantTimeEqual(try self.commitment(devicePublicKey: devicePublicKey, nonce: nonce), commitment) else {
            throw VaultCryptoError.commitment
        }
    }

    /// The SHA-256 digest behind the SAS.
    static func sasDigest(requestId: ObjectId, devicePublicKey: Data, approverPublicKey: Data, nonce: Data) throws -> Data {
        try Primitives.hash(
            .sas,
            requestId.bytes,
            P256Codec.validatedPublicKey(devicePublicKey),
            P256Codec.validatedPublicKey(approverPublicKey),
            Primitives.expectLength(nonce, VaultCrypto.protocolNonceSize, "pairing nonce")
        )
    }

    /// `u32be(SHA-256(L("sas") ‖ requestId ‖ devicePub ‖ E_pub ‖ nD)[0..4]) mod 10⁶` as `"482 913"`.
    public static func sas(requestId: ObjectId, devicePublicKey: Data, approverPublicKey: Data, nonce: Data) throws -> String {
        try Primitives.sixDigitCode(sasDigest(requestId: requestId, devicePublicKey: devicePublicKey, approverPublicKey: approverPublicKey, nonce: nonce))
    }
}

/// The new device D (§5.3). One instance is one request: it keeps `nD` and, after the respond
/// step, the approver's `E_pub` in memory, and never takes either from the server again.
public final class PairingRequester: Sendable {
    private enum State {
        case awaitingResponse
        case revealed(requestId: ObjectId, approverPublicKey: Data)
        case finished
    }

    public let deviceKey: DeviceKey
    private let nonce: Data
    /// `commitment` for `POST /keys/pairing`.
    public let commitment: Data
    private let state = Mutex(State.awaitingResponse)

    public convenience init(deviceKey: DeviceKey) throws {
        try self.init(deviceKey: deviceKey, random: SystemRandom())
    }

    init(deviceKey: DeviceKey, random: some RandomSource) throws {
        self.deviceKey = deviceKey
        nonce = random.bytes(VaultCrypto.protocolNonceSize)
        commitment = try Pairing.commitment(devicePublicKey: deviceKey.publicKeyData, nonce: nonce)
    }

    public var devicePublicKey: Data { deviceKey.publicKeyData }

    /// Step 3, after the server shows the approver's `E_pub`: keeps it locally and returns the
    /// nonce to reveal plus the SAS to show. Accepts exactly one response; a retry needs a new
    /// requester (a new `nD`).
    public func receiveResponse(requestId: ObjectId, approverPublicKey: Data) throws -> (reveal: Data, sas: String) {
        let approver = try P256Codec.validatedPublicKey(approverPublicKey)
        let sas = try Pairing.sas(requestId: requestId, devicePublicKey: devicePublicKey, approverPublicKey: approver, nonce: nonce)
        try state.withLock { state in
            guard case .awaitingResponse = state else { throw VaultCryptoError.invalidInput("pairing response already received") }
            state = .revealed(requestId: requestId, approverPublicKey: approver)
        }
        return (nonce, sas)
    }

    /// Step 5: opens the approved grant's `wrap` with the `E_pub` kept at step 3. The server's
    /// `approverPublicKey` must equal it (else `authentication`). Run
    /// ``AccountKey/verify(bundle:userId:)`` on the result.
    public func openGrant(_ grant: DeviceGrant, deviceId: ObjectId) throws -> AccountKey {
        let approverPublicKey = try state.withLock { state -> Data in
            guard case let .revealed(_, key) = state else { throw VaultCryptoError.invalidInput("pairing not revealed") }
            return key
        }
        guard Primitives.constantTimeEqual(grant.approverPublicKey, approverPublicKey) else { throw VaultCryptoError.authentication }
        let accountKey = try DeviceGrant.open(wrap: grant.wrap, approverPublicKey: approverPublicKey, deviceKey: deviceKey, deviceId: deviceId)
        state.withLock { $0 = .finished }
        return accountKey
    }
}

/// The existing device A that holds MK (§5.3). One instance per request: it snapshots the
/// request (device key, commitment) when first seen and creates `E` once.
public final class PairingApprover: Sendable {
    private enum State {
        case responded
        case revealed(nonce: Data)
        case finished
    }

    public let requestId: ObjectId
    public let deviceId: ObjectId
    public let devicePublicKey: Data
    public let commitment: Data
    private let ephemeral: EphemeralKey
    private let state = Mutex(State.responded)

    /// From the pairing request as first received. Fails on malformed keys or commitment.
    public convenience init(requestId: ObjectId, deviceId: ObjectId, devicePublicKey: Data, commitment: Data) throws {
        try self.init(requestId: requestId, deviceId: deviceId, devicePublicKey: devicePublicKey, commitment: commitment, ephemeral: .generate())
    }

    init(requestId: ObjectId, deviceId: ObjectId, devicePublicKey: Data, commitment: Data, ephemeral: EphemeralKey) throws {
        self.requestId = requestId
        self.deviceId = deviceId
        self.devicePublicKey = try P256Codec.validatedPublicKey(devicePublicKey)
        self.commitment = try Primitives.expectLength(commitment, 32, "commitment")
        self.ephemeral = ephemeral
    }

    /// `approverPublicKey` for `POST /keys/pairing/:id/respond`.
    public var approverPublicKey: Data { ephemeral.publicKeyData }

    /// Step 3–4: verifies the revealed `nD` against the commitment kept locally (`commitment`
    /// error → abort) and returns the SAS. Only one reveal is accepted.
    public func receiveReveal(nonce: Data) throws -> String {
        try Pairing.verifyCommitment(commitment, devicePublicKey: devicePublicKey, nonce: nonce)
        let sas = try Pairing.sas(requestId: requestId, devicePublicKey: devicePublicKey, approverPublicKey: approverPublicKey, nonce: nonce)
        try state.withLock { state in
            guard case .responded = state else { throw VaultCryptoError.invalidInput("pairing reveal already received") }
            state = .revealed(nonce: nonce)
        }
        return sas
    }

    /// Step 5 after the user compared the SAS: grants MK with the same `E`. A re-fetched copy of
    /// the request must match what the SAS covered (`commitment` error otherwise). Single use.
    public func approve(
        accountKey: AccountKey, refetchedDevicePublicKey: Data, refetchedCommitment: Data
    ) throws -> DeviceGrant {
        try approve(
            accountKey: accountKey, refetchedDevicePublicKey: refetchedDevicePublicKey,
            refetchedCommitment: refetchedCommitment, nonce: AES.GCM.Nonce()
        )
    }

    func approve(
        accountKey: AccountKey, refetchedDevicePublicKey: Data, refetchedCommitment: Data, nonce: AES.GCM.Nonce
    ) throws -> DeviceGrant {
        guard Primitives.constantTimeEqual(refetchedDevicePublicKey, devicePublicKey),
              Primitives.constantTimeEqual(refetchedCommitment, commitment)
        else { throw VaultCryptoError.commitment }
        try state.withLock { state in
            guard case .revealed = state else { throw VaultCryptoError.invalidInput("pairing not revealed or already approved") }
            state = .finished
        }
        return try DeviceGrant.create(accountKey: accountKey, deviceId: deviceId, devicePublicKey: devicePublicKey, ephemeral: ephemeral, nonce: nonce)
    }
}
