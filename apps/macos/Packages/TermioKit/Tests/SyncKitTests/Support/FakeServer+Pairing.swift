import APIKit
import Foundation
import VaultCrypto

// Pairing (`docs/api.md`).
extension FakeServer {
    // MARK: Pairing

    private func pairingRequest(_ caller: Caller, _ id: String) throws -> APIPairingRequest {
        guard let entry = pairings[id], entry.userId == caller.userId else { throw Self.fail(404, .notFound) }
        return entry.request
    }

    private func storePairing(_ request: APIPairingRequest, userId: String) -> APIPairingRequest {
        pairings[request.id] = (request, userId)
        hub.send(.pairing(request), to: [userId])
        return request
    }

    func createPairing(_ caller: Caller, devicePublicKey: String, commitment: String) throws -> APICreatedPairing {
        guard users[caller.userId]?.bundle != nil else { throw Self.fail(409, .keysNotSetUp) }
        guard devices[caller.deviceId]?.grant == nil else { throw Self.fail(409, .pairingState) }
        _ = try Self.bytes(devicePublicKey, count: 65)
        _ = try Self.bytes(commitment, count: 32)
        for (id, entry) in pairings where entry.request.deviceId == caller.deviceId && Self.isOpen(entry.request.status) {
            pairings[id]?.request.status = .denied
        }
        let request = APIPairingRequest(
            id: newId(), deviceId: caller.deviceId, deviceName: devices[caller.deviceId]?.name ?? "", devicePublicKey: devicePublicKey,
            commitment: commitment, status: .pending, expiresAt: Self.date
        )
        _ = storePairing(request, userId: caller.userId)
        return APICreatedPairing(id: request.id, expiresAt: request.expiresAt)
    }

    static func isOpen(_ status: APIPairingStatus) -> Bool { [.pending, .responded, .revealed].contains(status) }

    func openPairings(_ caller: Caller) -> [APIPairingRequest] {
        pairings.values.filter { $0.userId == caller.userId && Self.isOpen($0.request.status) }.map(\.request).sorted { $0.id > $1.id }
    }

    func pairing(_ caller: Caller, id: String) throws -> APIPairingRequest { try pairingRequest(caller, id) }

    func respondPairing(_ caller: Caller, id: String, approverPublicKey: String) throws -> APIPairingRequest {
        var request = try pairingRequest(caller, id)
        guard devices[caller.deviceId]?.grant != nil, caller.deviceId != request.deviceId else { throw Self.fail(403, .forbidden) }
        guard request.status == .pending else { throw Self.fail(409, .pairingState) }
        _ = try Self.bytes(approverPublicKey, count: 65)
        request.approverDeviceId = caller.deviceId
        request.approverPublicKey = approverPublicKey
        request.status = .responded
        return storePairing(request, userId: caller.userId)
    }

    func revealPairing(_ caller: Caller, id: String, nonce: String) throws -> APIPairingRequest {
        var request = try pairingRequest(caller, id)
        guard caller.deviceId == request.deviceId else { throw Self.fail(403, .forbidden) }
        guard request.status == .responded else { throw Self.fail(409, .pairingState) }
        let expected = try Self.hash(
            label: "pair-commit", Self.bytes(request.devicePublicKey, count: 65), Self.bytes(nonce, count: 32)
        )
        guard expected.base64URLString == request.commitment else {
            request.status = .denied
            _ = storePairing(request, userId: caller.userId)
            throw Self.fail(400, .commitmentMismatch)
        }
        request.nonce = nonce
        request.status = .revealed
        return storePairing(request, userId: caller.userId)
    }

    func approvePairing(_ caller: Caller, id: String, wrap: String, proof: Data) throws -> APIPairingRequest {
        var request = try pairingRequest(caller, id)
        guard request.approverDeviceId == caller.deviceId else { throw Self.fail(403, .forbidden) }
        try requireProof(caller, proof)
        guard request.status == .revealed, let approverKey = request.approverPublicKey else { throw Self.fail(409, .pairingState) }
        let grant = APIDeviceGrant(approverPublicKey: approverKey, wrap: wrap)
        devices[request.deviceId]?.grant = grant
        devices[request.deviceId]?.publicKey = request.devicePublicKey
        request.grant = grant
        request.status = .approved
        return storePairing(request, userId: caller.userId)
    }

    func denyPairing(_ caller: Caller, id: String) throws -> APIPairingRequest {
        var request = try pairingRequest(caller, id)
        guard Self.isOpen(request.status) else { throw Self.fail(409, .pairingState) }
        request.status = .denied
        return storePairing(request, userId: caller.userId)
    }
}
