import Foundation

/// Copies files and whole directories between this Mac and SFTP servers, in any combination.
///
/// Requests made with `TransferRequest(direction:…)` use the queue's own `client`; requests with
/// explicit `TransferLocation`s can name any client (server → server across hosts) or none
/// (this Mac → this Mac, which needs no client at all).
///
/// Each top-level item is a job. Up to `maxConcurrent` jobs run at once; inside a job the files of
/// a directory go one after another, each one pipelined by the client. Progress snapshots arrive
/// on `updates()` (throttled to `progressInterval`, plus every state change).
public actor TransferQueue: TransferEnqueuing {
    /// The default server for requests that do not name one. nil for a local-only queue.
    public let client: SFTPClient?
    public let options: TransferQueueOptions
    private let conflictHandler: ConflictHandler?
    /// Set by an "apply to all" answer; overrides `.ask` for the rest of this queue's life.
    var stickyResolution: ConflictResolution?
    var jobs: [TransferID: Job] = [:]
    private var order: [TransferID] = []
    private var subscribers: [UUID: AsyncStream<TransferProgress>.Continuation] = [:]
    private var finishWaiters: [TransferID: [CheckedContinuation<TransferProgress, Never>]] = [:]
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    struct Job {
        var progress: TransferProgress
        var task: Task<Void, Never>?
        let meter: TransferMeter
    }

    public init(client: SFTPClient?, options: TransferQueueOptions = .init(), conflictHandler: ConflictHandler? = nil) {
        self.client = client
        self.options = options
        self.conflictHandler = conflictHandler
    }

    // MARK: public API

    @discardableResult
    public func enqueue(_ request: TransferRequest) -> TransferID {
        let id = TransferID()
        let name = RemotePath.lastComponent(request.sourcePath)
        let progress = TransferProgress(
            id: id, request: request, name: name,
            destinationPath: RemotePath.join(request.destinationDirectory, name)
        )
        jobs[id] = Job(progress: progress, task: nil, meter: TransferMeter())
        order.append(id)
        broadcast(progress)
        pump()
        return id
    }

    /// Cancels a queued or running transfer. The partial file follows `partialFilePolicy`.
    public func cancel(_ id: TransferID) {
        guard let job = jobs[id], !job.progress.state.isFinished else { return }
        if let task = job.task {
            task.cancel()
        } else {
            finish(id, state: .cancelled)
        }
    }

    public func cancelAll() {
        for id in order { cancel(id) }
    }

    /// Every transfer in enqueue order.
    public var transfers: [TransferProgress] { order.compactMap { jobs[$0]?.progress } }

    public func progress(for id: TransferID) -> TransferProgress? { jobs[id]?.progress }

    /// Drops finished transfers from `transfers`.
    public func removeFinished() {
        order.removeAll { jobs[$0]?.progress.state.isFinished ?? true }
        jobs = jobs.filter { !$0.value.progress.state.isFinished }
    }

    /// A stream of snapshots. It starts with the current state of every transfer.
    public func updates() -> AsyncStream<TransferProgress> {
        let (stream, continuation) = AsyncStream<TransferProgress>.makeStream(bufferingPolicy: .bufferingNewest(256))
        let key = UUID()
        subscribers[key] = continuation
        for progress in transfers { continuation.yield(progress) }
        continuation.onTermination = { @Sendable _ in
            Task { await self.unsubscribe(key) }
        }
        return stream
    }

    /// Waits until the transfer reaches a final state and returns it.
    public func wait(for id: TransferID) async -> TransferProgress? {
        guard let job = jobs[id] else { return nil }
        if job.progress.state.isFinished { return job.progress }
        return await withCheckedContinuation { finishWaiters[id, default: []].append($0) }
    }

    /// Waits until no transfer is queued or running.
    public func waitUntilIdle() async {
        if isIdle { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    // MARK: scheduling

    private var isIdle: Bool { !jobs.values.contains { !$0.progress.state.isFinished } }

    private func pump() {
        var running = jobs.values.count { $0.progress.state == .running }
        for id in order where running < options.maxConcurrent {
            guard let job = jobs[id], job.progress.state == .queued, job.task == nil else { continue }
            running += 1
            jobs[id]?.progress.state = .running
            jobs[id]?.task = Task { await self.run(id) }
            broadcast(jobs[id]?.progress)
        }
    }

    private func unsubscribe(_ key: UUID) {
        subscribers[key] = nil
    }

    func broadcast(_ progress: TransferProgress?) {
        guard let progress else { return }
        for continuation in subscribers.values { continuation.yield(progress) }
    }

    func update(_ id: TransferID, _ change: (inout TransferProgress) -> Void) {
        guard var progress = jobs[id]?.progress else { return }
        change(&progress)
        jobs[id]?.progress = progress
        broadcast(progress)
    }

    /// Copies the meter's numbers into the snapshot and broadcasts it.
    func emitProgress(_ id: TransferID) {
        guard let job = jobs[id], job.progress.state == .running else { return }
        let reading = job.meter.reading()
        update(id) {
            $0.bytesDone = reading.bytes
            $0.bytesPerSecond = reading.rate
            $0.estimatedTimeRemaining = reading.rate > 0 && $0.bytesTotal > reading.bytes
                ? Double($0.bytesTotal - reading.bytes) / reading.rate : nil
        }
    }

    func finish(_ id: TransferID, state: TransferState) {
        guard jobs[id] != nil else { return }
        if state == .completed { emitProgress(id) }
        update(id) {
            $0.state = state
            if state == .completed { $0.estimatedTimeRemaining = 0 }
        }
        jobs[id]?.task = nil
        if let progress = jobs[id]?.progress {
            finishWaiters.removeValue(forKey: id)?.forEach { $0.resume(returning: progress) }
        }
        pump()
        if isIdle {
            idleWaiters.forEach { $0.resume() }
            idleWaiters.removeAll()
        }
    }

    /// The answer that needs no question. An answer about files must not remove a folder.
    func knownResolution(replacesOtherKind: Bool) -> ConflictResolution? {
        if replacesOtherKind {
            if case let .always(resolution) = options.conflictPolicy, resolution != .overwrite { return resolution }
            return nil
        }
        if let stickyResolution { return stickyResolution }
        if case let .always(resolution) = options.conflictPolicy { return resolution }
        return nil
    }

    /// Asks the handler. Fails when there is none.
    func ask(_ conflict: TransferConflict) async throws -> ConflictResolution {
        guard let conflictHandler else { throw SFTPError.destinationExists(conflict.destinationPath) }
        let decision = await conflictHandler(conflict)
        if decision.applyToAll, !conflict.replacesOtherKind { stickyResolution = decision.resolution }
        return decision.resolution
    }
}
