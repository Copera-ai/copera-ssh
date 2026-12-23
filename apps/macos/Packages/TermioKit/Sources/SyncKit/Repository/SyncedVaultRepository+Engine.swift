import APIKit
import Foundation
import TermioCore
import VaultCrypto

/// Scheduling state of the sync engine.
struct EngineState {
    /// A round may ask for another one. This many in a row, and the rest waits for the next event,
    /// edit or timer.
    static let maxPasses = 4

    var running = false
    var loop: Task<Void, Never>?
    var events: Task<Void, Never>?
    var timer: Task<Void, Never>?
    var wantsRefresh = false
    var wantsPush = false
    var dirty: Set<VaultID> = []
    /// Rounds since something outside of them asked for one.
    var passes = 0
    /// Earliest time the next network round may start (`Retry-After`, offline backoff).
    var notBefore: Date?
    /// `Retry-After`: unlike our own backoff, a new connection does not shorten it.
    var wasToldToWait = false
    var failures = 0
    /// Retry interval of the background timer.
    var interval: Duration = .seconds(30)
}

extension SyncedVaultRepository {
    // MARK: Lifecycle

    /// Starts SSE, the retry timer and a full sync.
    public func start() {
        guard !engine.running else { return }
        engine.running = true
        let events = api.syncEvents()
        engine.events = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                await self.handle(event)
            }
        }
        engine.timer = Task { [weak self] in
            while !Task.isCancelled {
                guard let interval = await self?.engine.interval else { return }
                try? await Task.sleep(for: interval)
                await self?.requestSync(refresh: true)
            }
        }
        requestSync(refresh: true)
    }

    /// Stops the engine (sign-out) and returns when nothing uses the keys or the cache any more.
    /// Plaintext is dropped with the actor.
    public func stop() async {
        engine.running = false
        engine.events?.cancel()
        engine.timer?.cancel()
        engine.loop?.cancel()
        await acquireNetwork()
        defer { releaseNetwork() }
        engine = EngineState()
        runtimes = [:]
        finishSubscribers()
    }

    /// Runs a full sync now and returns when it is done (pull-to-refresh, tests, harness).
    public func syncNow() async {
        // The running round may fail, and its wait is not for this request.
        while let loop = engine.loop { await loop.value }
        engine.notBefore = nil
        requestSync(refresh: true)
        while let loop = engine.loop { await loop.value }
    }

    func schedulePush() {
        guard engine.running else { return }
        engine.wantsPush = true
        engine.passes = 0
        startLoopIfNeeded()
    }

    func requestSync(refresh: Bool = false, pull vaults: Set<VaultID> = []) {
        guard engine.running else { return }
        if refresh { engine.wantsRefresh = true }
        engine.dirty.formUnion(vaults)
        engine.wantsPush = true
        engine.passes = 0
        startLoopIfNeeded()
    }

    private func startLoopIfNeeded() {
        guard engine.loop == nil else { return }
        engine.loop = Task { [weak self] in await self?.runLoop() }
    }

    private var hasWork: Bool { engine.wantsRefresh || engine.wantsPush || !engine.dirty.isEmpty }

    private func runLoop() async {
        await acquireNetwork()
        defer {
            releaseNetwork()
            engine.loop = nil
        }
        while engine.running, hasWork, engine.passes < EngineState.maxPasses {
            // Read once it is this round's turn: the one before it may have failed.
            if let notBefore = engine.notBefore, notBefore > Date() { return }
            engine.passes += 1
            let refresh = engine.wantsRefresh
            let dirty = engine.dirty
            engine.wantsRefresh = false
            engine.wantsPush = false
            engine.dirty = []
            do {
                try await runPass(refresh: refresh, dirty: dirty)
            } catch {
                handleEngineError(error)
                return
            }
        }
    }

    private func runPass(refresh: Bool, dirty: Set<VaultID>) async throws {
        if refresh {
            try await refreshVaults()
            try await settleRecoveryKey()
        }
        for vault in activeVaults() where refresh || dirty.contains(vault) { try await pull(vault) }
        try await pushOutbox()
        try await rotatePendingVaults()
        try await grantPendingMembers()
        for vault in activeVaults() {
            switch runtimes[vault]?.phase {
            case .syncing, .offline: setPhase(vault, .synced)
            default: break
            }
        }
        engine.failures = 0
    }

    /// In a fixed order; a copy, because a round adds and removes vaults.
    func activeVaults() -> [VaultID] {
        runtimes.values.filter { !$0.removed }.map(\.id).sorted { $0.rawValue < $1.rawValue }
    }

    /// Every failure waits before the next round. A connection error marks the vaults offline, and
    /// one of this app shows on them; a rejected session stops the engine and tells the UI to sign
    /// in again.
    private func handleEngineError(_ error: any Error) {
        guard engine.running, !(error is CancellationError) else { return }
        if case APIClientError.notSignedIn = error {
            post(.signedOut)
            engine.running = false
            return
        }
        engine.wantsRefresh = true
        engine.failures += 1
        let retryAfter = (error as? APIError)?.retryAfter
        let backoff = min(60, pow(2, Double(min(engine.failures, 10))))
        engine.wasToldToWait = retryAfter != nil
        engine.notBefore = Date().addingTimeInterval(retryAfter.map { max(1, $0) } ?? backoff)
        let phase: VaultSyncStatus.Phase
        switch error {
        case is APIError: return // The server answered: this is not "offline".
        case APIClientError.transport, APIClientError.unreachable, is CoperaOAuthError: phase = .offline
        case is APIClientError, is SyncError: phase = .error(error.localizedDescription)
        default: phase = .error("Something went wrong while syncing. It will be tried again.")
        }
        for vault in activeVaults() { showFailure(phase, of: vault) }
    }

    /// A vault that waits for its key, or that is blocked, goes on saying so.
    func showFailure(_ phase: VaultSyncStatus.Phase, of vault: VaultID) {
        guard let current = runtimes[vault]?.phase, !current.isBlocked, current != .waitingForKey else { return }
        setPhase(vault, phase)
    }

    // MARK: SSE

    func handle(_ event: SyncEvent) {
        switch event {
        case .connected:
            if !engine.wasToldToWait { engine.notBefore = nil }
            engine.failures = 0
            requestSync(refresh: true)
        case .disconnected:
            break
        case let .vault(vaultId, changeSeq):
            guard let id = VaultID(vaultId) else { return }
            if let runtime = runtimes[id], runtime.cursor >= changeSeq { return }
            requestSync(refresh: runtimes[id] == nil, pull: [id])
        case let .membership(vaultId, reason, userId):
            // Every reason means: refetch the vault list (opens a new grant of mine, grants
            // pending members, rotates after a removal) and the vault's members when open.
            post(.membership(vaultId: vaultId))
            if reason == .ownerChanged { post(.ownerChanged(vaultId: vaultId, ownerId: userId ?? "")) }
            requestSync(refresh: true)
        case let .verification(id, vaultId, status, round):
            post(.verification(id: id, vaultId: vaultId, status: status, round: round))
            if status == .completed { requestSync(refresh: true) }
        case let .pairing(request):
            post(.pairing(request))
        }
    }

    // MARK: Vault list

    /// `GET /vaults`: opens new grants, and marks the vaults that are no longer listed as removed.
    func refreshVaults(createPersonal: Bool = true) async throws {
        let list = try await api.vaults()
        for (index, info) in list.enumerated() { try await updateVault(info, position: index) }
        let listed = Set(list.map(\.id))
        for vault in activeVaults() where !listed.contains(vault.rawValue) { try markRemoved(vault) }
        // docs/E2E.md §4.3 step 6. Here and not in the setup, so an interrupted one repairs itself.
        if createPersonal, !list.contains(where: { $0.kind == .personal && $0.ownerId == context.userId.string }) {
            try await createPersonalVault()
            try await refreshVaults(createPersonal: false)
        }
    }

    /// Applies one vault of the server, new or known. Its grant is opened when it changed, and as
    /// long as the last try left the vault without its key.
    func updateVault(_ info: APIVault, position: Int? = nil) async throws {
        guard let model = Codec.vault(info) else { return }
        let opens = runtimes[model.id].map { known in
            known.removed || known.info.me.grant != info.me.grant || known.info.me.state != info.me.state || known.phase.isBlocked
                || known.currentKey == nil || known.localMaxKeyVersion != info.me.grant?.keyVersion
        } ?? true
        let block = opens ? try await grantBlock(for: info) : nil
        let known = runtimes[model.id]
        // The key version accepted for this vault id holds in a new membership too (§6.4).
        var runtime = try known ?? VaultRuntime(
            info: info, cursor: 0, localMaxKeyVersion: cache.read { try $0.highestKeyVersion(vaultId: info.id) },
            snapshot: .empty(model), removed: false, position: position ?? 0
        )
        let isNew = known == nil || runtime.removed
        if runtime.removed {
            // Its items are pulled again. The changes kept from before stay, with the keys that open
            // them (§9.3).
            runtime.removed = false
            runtime.cursor = 0
            runtime.phase = .syncing
        }
        runtime.info = info
        runtime.position = position ?? runtime.position
        runtime.snapshot.vault = model
        if opens { try acceptCurrentGrant(&runtime, block: block) }
        runtimes[model.id] = runtime
        try cache.saveVault(record(of: runtime))
        rebuildIfNeeded(model.id)
        if isNew || known?.snapshot.vault != model { notifyChange(nil) }
        if isNew || known?.phase != runtime.phase { post(.statusChanged(model.id)) }
    }

    /// The user left, was removed, or the vault was deleted: drops the plaintext and the cached
    /// items. The vault and its keys stay only for changes that were not sent, so they can still be
    /// read.
    func markRemoved(_ vault: VaultID) throws {
        guard var runtime = runtimes[vault] else { return }
        runtime.removed = true
        runtime.cursor = 0
        let closed = try record(of: runtime)
        var stopped: Set<StoppedMove> = []
        let isKept = try cache.write { db in
            try db.keepMoved(vaultId: closed.id)
            stopped = try stopMoves(db.movesWaiting(for: closed.id), db: db)
            return try db.closeVault(closed)
        }
        runtimes[vault] = isKept ? runtime : nil
        rebuildSnapshot(vault)
        show(stopped)
        notifyChange(nil)
        post(.statusChanged(vault))
    }

    private func createPersonalVault() async throws {
        do {
            _ = try await createVault(name: "Personal", kind: .personal)
        } catch let error as APIError where error.code == .personalVaultExists {
            // Another device was faster: it is in the next list.
        }
    }

    func createVault(name: String, kind: APIVaultKind) async throws -> APIVault {
        let setup = try VaultSetup.create(owner: context.identityKey, ownerId: context.userId)
        return try await api.createVault(
            APICreateVaultRequest(id: setup.vaultId.string, name: name, kind: kind, grant: Codec.apiGrant(setup.grant)),
            proof: context.accountKey.ownerProof
        )
    }
}
