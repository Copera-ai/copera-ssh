import Foundation
import Observation
import SFTPKit

/// The transfer panel's model: rows from every remote pane's `TransferQueue`, cancel, and the
/// "already exists" question (one at a time, answered from the conflict modal).
@MainActor
@Observable
final class SFTPTransferCenter {
    struct PendingConflict: Identifiable {
        let id = UUID()
        let info: SFTPConflictInfo
        /// Demo questions have no queue behind them; the answer is only logged.
        let isDemo: Bool
    }

    private(set) var rows: [SFTPTransferRow] = []
    var isCollapsed = false
    private(set) var conflict: PendingConflict?

    /// Called when a transfer completes (the workspace refreshes the destination pane).
    @ObservationIgnored var onCompleted: (@MainActor (SFTPTransferRow) -> Void)?
    @ObservationIgnored private var waiting: [(PendingConflict, CheckedContinuation<ConflictDecision, Never>)] = []
    @ObservationIgnored private var queues: [TransferID: TransferQueue] = [:]
    @ObservationIgnored private var watchers: [ObjectIdentifier: Task<Void, Never>] = [:]
    @ObservationIgnored private var demoTasks: [TransferID: Task<Void, Never>] = [:]

    var activeCount: Int { rows.count { !$0.state.isFinished } }
    var hasFinished: Bool { rows.contains { $0.state.isFinished } }

    /// A queue for one remote pane, wired to the conflict modal.
    func makeQueue(client: SFTPClient?) -> TransferQueue {
        let queue = TransferQueue(client: client, conflictHandler: { [self] conflict in
            await self.ask(SFTPConflictInfo(conflict), isDemo: false)
        })
        watch(queue)
        return queue
    }

    /// The queue for copies within this Mac (local pane → local pane); created on first use.
    var localQueue: TransferQueue {
        if let queue = localOnlyQueue { return queue }
        let queue = makeQueue(client: nil)
        localOnlyQueue = queue
        return queue
    }

    @ObservationIgnored private var localOnlyQueue: TransferQueue?

    /// Stops following a queue (its pane closed) after cancelling what it still runs.
    func detach(_ queue: TransferQueue) async {
        watchers.removeValue(forKey: ObjectIdentifier(queue))?.cancel()
        await queue.cancelAll()
        for (id, owner) in queues where owner === queue {
            queues[id] = nil
            if let index = rows.firstIndex(where: { $0.id == id }), !rows[index].state.isFinished {
                rows[index].state = .cancelled
            }
        }
    }

    func cancel(_ id: TransferID) {
        if let task = demoTasks.removeValue(forKey: id) {
            task.cancel()
            update(id) { $0.state = .cancelled }
            return
        }
        guard let queue = queues[id] else { return }
        Task { await queue.cancel(id) }
    }

    func cancelAll() {
        for row in rows where !row.state.isFinished { cancel(row.id) }
    }

    func clearFinished() {
        let finished = Set(rows.filter(\.state.isFinished).map(\.id))
        rows.removeAll { finished.contains($0.id) }
        var owners: [ObjectIdentifier: TransferQueue] = [:]
        for id in finished {
            if let queue = queues.removeValue(forKey: id) { owners[ObjectIdentifier(queue)] = queue }
        }
        Task { [owners] in
            for queue in owners.values { await queue.removeFinished() }
        }
    }

    // MARK: Conflicts

    /// The question goes away when its transfer is cancelled, also because the connection ended.
    func ask(_ info: SFTPConflictInfo, isDemo: Bool) async -> ConflictDecision {
        let item = PendingConflict(info: info, isDemo: isDemo)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(returning: ConflictDecision(.cancel)) }
                waiting.append((item, continuation))
                if conflict == nil { conflict = item }
            }
        } onCancel: {
            Task { @MainActor in self.withdraw(item.id) }
        }
    }

    private func withdraw(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.0.id == id }) else { return }
        let continuation = waiting.remove(at: index).1
        if conflict?.id == id { conflict = waiting.first?.0 }
        continuation.resume(returning: ConflictDecision(.cancel))
    }

    func answer(_ resolution: ConflictResolution, applyToAll: Bool) {
        guard let current = conflict, let index = waiting.firstIndex(where: { $0.0.id == current.id }) else { return }
        let continuation = waiting.remove(at: index).1
        conflict = waiting.first?.0
        continuation.resume(returning: ConflictDecision(resolution, applyToAll: applyToAll))
    }

    // MARK: Demo (debug automation, screenshots without a server)

    /// Three fake transfers (one finishes, one keeps running, one waits) and a conflict question.
    func startDemo() {
        isCollapsed = false
        let items = [
            DemoItem(name: "release-build.tar.gz", direction: .upload, size: 734_003_200, rate: 48_000_000),
            DemoItem(name: "logs", direction: .download, size: 52_428_800, rate: 6_500_000),
            DemoItem(name: "notes.md", direction: .upload, size: 18_432, rate: 0),
        ]
        for (index, item) in items.enumerated() {
            var row = SFTPTransferRow(name: item.name, direction: item.direction, destinationPath: "/srv/demo/" + item.name)
            row.bytesTotal = item.size
            row.filesTotal = item.name == "logs" ? 24 : 1
            rows.append(row)
            let id = row.id
            demoTasks[id] = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300 * (index + 1)))
                var done: Int64 = 0
                while !Task.isCancelled, done < item.size, item.rate > 0 {
                    done = min(item.size, done + Int64(item.rate / 10))
                    self?.update(id) {
                        $0.state = .running
                        $0.bytesDone = done
                        $0.bytesPerSecond = item.rate
                        $0.filesDone = $0.filesTotal > 1 ? Int(Double($0.filesTotal) * Double(done) / Double(item.size)) : 0
                        $0.estimatedTimeRemaining = Double(item.size - done) / item.rate
                    }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                if !Task.isCancelled, item.rate > 0 { self?.update(id) { $0.state = .completed } }
            }
        }
        Task {
            let info = SFTPConflictInfo(
                name: "notes.md", direction: .upload, sourceSize: 18432, existingSize: 9_120,
                sourceModified: Date(), existingModified: Date().addingTimeInterval(-86400 * 3)
            )
            _ = await ask(info, isDemo: true)
        }
    }

    private struct DemoItem {
        var name: String
        var direction: TransferDirection
        var size: Int64
        var rate: Double
    }

    // MARK: Internals

    private func watch(_ queue: TransferQueue) {
        watchers[ObjectIdentifier(queue)] = Task { [weak self] in
            for await progress in await queue.updates() {
                self?.apply(progress, from: queue)
            }
        }
    }

    private func apply(_ progress: TransferProgress, from queue: TransferQueue) {
        let row = SFTPTransferRow(progress)
        queues[row.id] = queue
        if let index = rows.firstIndex(where: { $0.id == row.id }) {
            let wasFinished = rows[index].state.isFinished
            rows[index] = row
            if !wasFinished, row.state == .completed { onCompleted?(row) }
        } else {
            rows.append(row)
            isCollapsed = false
            if row.state == .completed { onCompleted?(row) }
        }
    }

    private func update(_ id: TransferID, _ change: (inout SFTPTransferRow) -> Void) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        change(&rows[index])
    }
}
