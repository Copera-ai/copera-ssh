import APIKit
import Foundation
import TermioCore
import VaultCrypto

/// Scheduling state of the sync engine.
struct EngineState {
    var running = false
    var loop: Task<Void, Never>?
    var events: Task<Void, Never>?
    var timer: Task<Void, Never>?
    var wantsRefresh = false
    var wantsPush = false
    var dirty: Set<VaultID> = []
    /// Earliest time the next network round may start (`Retry-After`, offline backoff).
    var notBefore: Date?
    var offlineFailures = 0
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

    /// Stops the engine (sign-out). Plaintext is dropped with the actor.
    public func stop() {
        engine.running = false
        engine.events?.cancel()
        engine.timer?.cancel()
        engine.loop?.cancel()
        engine = EngineState()
        runtimes = [:]
        finishSubscribers()
    }

    /// Runs a full sync now and returns when it is done (pull-to-refresh, tests, harness).
    public func syncNow() async {
        engine.notBefore = nil
        requestSync(refresh: true)
        while let loop = engine.loop { await loop.value }
    }

    func schedulePush() {
        guard engine.running else { return }
        engine.wantsPush = true
        startLoopIfNeeded()
    }

    func requestSync(refresh: Bool = false, pull vaults: Set<VaultID> = []) {
        guard engine.running else { return }
        if refresh { engine.wantsRefresh = true }
        engine.dirty.formUnion(vaults)
        engine.wantsPush = true
        startLoopIfNeeded()
    }

    private func startLoopIfNeeded() {
        guard engine.loop == nil else { return }
        engine.loop = Task { [weak self] in await self?.runLoop() }
    }

    private func runLoop() async {
        defer { engine.loop = nil }
        while engine.running, engine.wantsRefresh || engine.wantsPush || !engine.dirty.isEmpty {
            if let notBefore = engine.notBefore, notBefore > Date() { return }
            let refresh = engine.wantsRefresh
            var dirty = engine.dirty
            engine.wantsRefresh = false
            engine.wantsPush = false
            engine.dirty = []
            do {
                if refresh {
                    try await refreshVaults()
                    dirty.formUnion(runtimes.values.filter { !$0.removed }.map(\.id))
                }
                for vault in dirty.sorted(by: { $0.rawValue < $1.rawValue }) { try await pull(vault) }
                try await pushOutbox()
                try await rotatePendingVaults()
                try await grantPendingMembers()
                for vault in runtimes.keys where runtimes[vault]?.removed == false {
                    if case .syncing = runtimes[vault]?.phase { setPhase(vault, .synced) }
                    if case .offline = runtimes[vault]?.phase { setPhase(vault, .synced) }
                }
                engine.offlineFailures = 0
            } catch {
                handleEngineError(error)
                return
            }
        }
    }

    /// Network errors mark every vault offline (the timer retries with backoff); a rejected
    /// session stops the engine and tells the UI to sign in again.
    private func handleEngineError(_ error: any Error) {
        switch error {
        case APIClientError.notSignedIn:
            post(.signedOut)
            engine.running = false
        case let apiError as APIError where apiError.retryAfter != nil:
            engine.notBefore = Date().addingTimeInterval(apiError.retryAfter ?? 5)
            engine.wantsRefresh = true
        case is APIError:
            engine.wantsRefresh = true
        default:
            engine.offlineFailures += 1
            let backoff = min(60.0, pow(2.0, Double(engine.offlineFailures)))
            engine.notBefore = Date().addingTimeInterval(backoff)
            engine.wantsRefresh = true
            for vault in runtimes.keys where runtimes[vault]?.removed == false {
                switch runtimes[vault]?.phase {
                case .waitingForKey, .waitingForAccess, .granterKeyChanged, .keyRolledBack: break
                default: setPhase(vault, .offline)
                }
            }
        }
    }

    // MARK: SSE

    func handle(_ event: SyncEvent) {
        switch event {
        case .connected:
            engine.notBefore = nil
            engine.offlineFailures = 0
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

    /// `GET /vaults`: new vaults are added and their grants opened, changed ones updated, and
    /// vaults no longer listed are marked removed (their outbox entries become "no access").
    func refreshVaults() async throws {
        let list = try await api.vaults()
        var listChanged = false
        var seen: Set<VaultID> = []
        for (index, info) in list.enumerated() {
            guard let vault = Codec.vault(info) else { continue }
            seen.insert(vault.id)
            let existing = runtimes[vault.id].flatMap { $0.removed ? nil : $0 }
            let needsOpen = existing.map {
                $0.info.me.grant != info.me.grant || $0.info.me.state != info.me.state || $0.currentKey == nil
            } ?? true
            let block = needsOpen ? try await grantBlock(for: info) : nil
            if var runtime = runtimes[vault.id], !runtime.removed {
                if runtime.snapshot.vault != vault { listChanged = true }
                runtime.info = info
                runtime.snapshot.vault = vault
                runtime.position = index
                if needsOpen { acceptCurrentGrant(&runtime, block: block) }
                runtimes[vault.id] = runtime
            } else {
                if runtimes[vault.id]?.removed == true { try cache.deleteVault(vault.id.rawValue) }
                var runtime = VaultRuntime(
                    info: info, cursor: 0, localMaxKeyVersion: 0, snapshot: .empty(vault), removed: false, position: index
                )
                acceptCurrentGrant(&runtime, block: block)
                runtimes[vault.id] = runtime
                listChanged = true
            }
            if let phase = runtimes[vault.id]?.phase, phase != existing?.phase { post(.statusChanged(vault.id)) }
            persist(vault.id)
            rebuildSnapshot(vault.id)
        }
        for (id, runtime) in runtimes where !runtime.removed && !seen.contains(id) {
            markRemoved(id)
            listChanged = true
        }
        if listChanged { notifyChange(nil) }
        if !list.contains(where: { $0.kind == .personal && $0.ownerId == context.userId.string }) {
            try await createPersonalVault()
        }
    }

    /// The user left or was removed: drop plaintext and cached items, keep the vault row (so
    /// its outbox can still be decrypted for "Copy to another vault") until discarded.
    func markRemoved(_ vault: VaultID) {
        runtimes[vault]?.removed = true
        runtimes[vault]?.phase = .error("removed")
        let model = runtimes[vault]?.snapshot.vault ?? Vault(id: vault, name: "", kind: .shared)
        runtimes[vault]?.snapshot = .empty(model)
        try? cache.setOutboxState(vaultId: vault.rawValue, .noAccess)
        try? cache.writer.write { db in
            try db.execute(sql: "DELETE FROM items WHERE vaultId = ?", arguments: [vault.rawValue])
        }
        persist(vault)
        post(.statusChanged(vault))
    }

    /// §4.3 step 6 (also repairs a setup interrupted before it).
    func createPersonalVault(name: String = "Personal") async throws {
        let setup = try VaultSetup.create(owner: context.identityKey, ownerId: context.userId)
        do {
            _ = try await api.createVault(
                APICreateVaultRequest(id: setup.vaultId.string, name: name, kind: .personal, grant: Codec.apiGrant(setup.grant)),
                proof: context.accountKey.ownerProof
            )
        } catch let error as APIError where error.code == .personalVaultExists {
            return
        }
        try await refreshVaults()
    }
}
