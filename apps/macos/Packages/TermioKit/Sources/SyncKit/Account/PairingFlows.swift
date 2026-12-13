import APIKit
import Foundation
import Observation
import VaultCrypto

extension AccountSession {
    /// New device D (state `.needsDeviceApproval`): asks another device of the account to approve.
    @MainActor
    public func makePairingRequest() -> DevicePairingRequestFlow { DevicePairingRequestFlow(session: self) }

    /// Existing device A (state `.ready`): answers an incoming request (from
    /// ``openPairingRequests()`` or a ``SyncNotification/pairing(_:)`` with status `pending`).
    @MainActor
    public func makePairingApproval(for request: APIPairingRequest) -> DevicePairingApprovalFlow {
        DevicePairingApprovalFlow(session: self, request: request)
    }

    /// Open requests of other devices (for the approval prompt).
    public func openPairingRequests() async throws -> [APIPairingRequest] {
        let current = api.storedTokens()?.deviceId
        return try await api.openPairings().filter { $0.deviceId != current }
    }

    func pollDelay() -> Duration { options.pollInterval }
}

/// The new device's side of pairing (§5.3), driven by the UI:
/// `idle` → ``start()`` → `waitingForApprover` → `showCode(sas)` (show the 6 digits; the user
/// approves on the other device) → `approved` (the session is now `.ready`). `failed` for deny,
/// expiry or a code mismatch; start again with a new flow.
@MainActor @Observable
public final class DevicePairingRequestFlow {
    public enum State: Equatable, Sendable {
        case idle
        /// "Open <app> on a device where you're signed in to approve this Mac."
        case waitingForApprover
        /// Show "482 913" and "Check that the numbers match on your other device."
        case showCode(String)
        case approved
        case failed(SyncError)
    }

    public private(set) var state: State = .idle
    private let session: AccountSession
    private var task: Task<Void, Never>?
    private var requestId: String?

    init(session: AccountSession) {
        self.session = session
    }

    /// Creates the request and follows it to the end.
    public func start() {
        guard task == nil else { return }
        task = Task { [weak self] in await self?.run() }
    }

    /// Stops waiting and denies the request ("Cancel" or "The numbers don't match").
    public func cancel() async {
        task?.cancel()
        task = nil
        if let requestId { _ = try? await session.api.denyPairing(id: requestId) }
        if case .approved = state { return }
        state = .failed(.pairingDenied)
    }

    private func run() async {
        do {
            let api = session.api
            let deviceKey = try await session.deviceKeyForApproval()
            let requester = try PairingRequester(deviceKey: deviceKey)
            let created = try await api.createPairing(
                devicePublicKey: requester.devicePublicKey.base64URLString, commitment: requester.commitment.base64URLString
            )
            requestId = created.id
            state = .waitingForApprover
            let requestObjectId = try Codec.objectId(created.id)
            var revealed = false
            while !Task.isCancelled {
                let request = try await api.pairing(id: created.id)
                switch request.status {
                case .responded where !revealed:
                    let approverKey = try Codec.bytes(request.approverPublicKey, "approver key")
                    let (nonce, sas) = try requester.receiveResponse(requestId: requestObjectId, approverPublicKey: approverKey)
                    _ = try await api.revealPairing(id: created.id, nonce: nonce.base64URLString)
                    revealed = true
                    state = .showCode(sas)
                case .approved:
                    guard let grant = request.grant else { throw SyncError.malformedServerData("pairing grant") }
                    try await finish(grant: grant, requester: requester)
                    return
                case .denied:
                    throw SyncError.pairingDenied
                case .expired:
                    throw SyncError.pairingExpired
                default:
                    break
                }
                try await Task.sleep(for: session.pollDelay())
            }
        } catch is CancellationError {
            return
        } catch let error as SyncError {
            state = .failed(error)
        } catch let error as APIError where error.code == .pairingExpired {
            state = .failed(.pairingExpired)
        } catch let error as APIError where error.code == .commitmentMismatch {
            state = .failed(.commitmentMismatch)
        } catch {
            state = .failed(.invalidState(String(describing: type(of: error))))
        }
    }

    /// Opens the grant with the `E_pub` kept at the reveal step, verifies MK (§4.5) and unlocks.
    private func finish(grant: APIDeviceGrant, requester: PairingRequester) async throws {
        guard let tokens = session.api.storedTokens(), let bundle = try await session.api.keyBundle() else {
            throw SyncError.notSignedIn
        }
        let deviceId = try Codec.objectId(tokens.deviceId)
        let accountKey: AccountKey
        do {
            accountKey = try requester.openGrant(Codec.deviceGrant(grant), deviceId: deviceId)
        } catch {
            throw SyncError.keysDoNotMatchAccount
        }
        let user = try await session.api.me()
        try await session.finishUnlock(accountKey: accountKey, user: user, deviceId: deviceId, bundle: bundle)
        state = .approved
    }
}

/// The approving device's side (§5.3): ``start()`` answers with a fresh ephemeral key →
/// `waitingForReveal` → `confirm(code, deviceName)`: ask "Allow <device name>? Check these numbers
/// match. It will be able to open all your vaults." → ``approve()`` or ``deny()``.
@MainActor @Observable
public final class DevicePairingApprovalFlow {
    public enum State: Equatable, Sendable {
        case incoming(deviceName: String)
        case waitingForReveal
        case confirm(code: String, deviceName: String)
        case approving
        case approved
        case denied
        case failed(SyncError)
    }

    public private(set) var state: State
    public let request: APIPairingRequest
    private let session: AccountSession
    private var approver: PairingApprover?
    private var task: Task<Void, Never>?

    init(session: AccountSession, request: APIPairingRequest) {
        self.session = session
        self.request = request
        state = .incoming(deviceName: request.deviceName)
    }

    public func start() {
        guard task == nil else { return }
        task = Task { [weak self] in await self?.run() }
    }

    private func run() async {
        do {
            let api = session.api
            let approver = try PairingApprover(
                requestId: Codec.objectId(request.id), deviceId: Codec.objectId(request.deviceId),
                devicePublicKey: Codec.bytes(request.devicePublicKey, "device key"),
                commitment: Codec.bytes(request.commitment, "commitment")
            )
            self.approver = approver
            _ = try await api.respondPairing(id: request.id, approverPublicKey: approver.approverPublicKey.base64URLString)
            state = .waitingForReveal
            while !Task.isCancelled {
                let current = try await api.pairing(id: request.id)
                switch current.status {
                case .revealed:
                    let nonce = try Codec.bytes(current.nonce, "pairing nonce")
                    do {
                        let code = try approver.receiveReveal(nonce: nonce)
                        state = .confirm(code: code, deviceName: request.deviceName)
                    } catch {
                        _ = try? await api.denyPairing(id: request.id)
                        throw SyncError.commitmentMismatch
                    }
                    return
                case .denied: throw SyncError.pairingDenied
                case .expired: throw SyncError.pairingExpired
                default: break
                }
                try await Task.sleep(for: session.pollDelay())
            }
        } catch is CancellationError {
            return
        } catch let error as SyncError {
            state = .failed(error)
        } catch {
            state = .failed(.invalidState(String(describing: type(of: error))))
        }
    }

    /// "Allow": re-fetches the request, checks it still matches what the code covered, and
    /// posts the grant (✱).
    public func approve() async {
        guard case .confirm = state, let approver else { return }
        state = .approving
        do {
            guard let context = await session.context else { throw SyncError.locked }
            let current = try await session.api.pairing(id: request.id)
            let grant: DeviceGrant
            do {
                grant = try approver.approve(
                    accountKey: context.accountKey,
                    refetchedDevicePublicKey: Codec.bytes(current.devicePublicKey, "device key"),
                    refetchedCommitment: Codec.bytes(current.commitment, "commitment")
                )
            } catch {
                throw SyncError.commitmentMismatch
            }
            _ = try await session.api.approvePairing(
                id: request.id, wrap: grant.wrap.base64URLString, proof: context.accountKey.ownerProof
            )
            state = .approved
        } catch let error as SyncError {
            state = .failed(error)
        } catch {
            state = .failed(.invalidState(String(describing: type(of: error))))
        }
    }

    /// "Deny" or "The numbers don't match".
    public func deny() async {
        task?.cancel()
        _ = try? await session.api.denyPairing(id: request.id)
        state = .denied
    }
}
