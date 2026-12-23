import Foundation
import Synchronization

/// Where the running transfers of every queue write. Two of them never go to one path at a time:
/// the second takes another name, as it would if the first had finished.
final class TransferTargets: Sendable {
    static let shared = TransferTargets()

    private struct Target: Hashable {
        var location: TransferLocation
        var path: String
    }

    private let taken = Mutex<[TransferID: Target]>([:])

    /// Gives up the path claimed before, if any. False when another transfer has this one.
    func claim(_ path: String, on location: TransferLocation, for id: TransferID) -> Bool {
        // Disks of a Mac see one name whatever its case.
        let normal = RemotePath.normalize(path)
        let target = Target(location: location, path: location.isRemote ? normal : normal.lowercased())
        return taken.withLock { taken in
            guard !taken.contains(where: { $0.key != id && $0.value == target }) else { return false }
            taken[id] = target
            return true
        }
    }

    func release(_ id: TransferID) { taken.withLock { _ = $0.removeValue(forKey: id) } }
}

/// One at a time per name, in the whole app and in the order they came. Waiting can be cancelled.
final class NamedLock: Sendable {
    static let shared = NamedLock()

    private typealias Waiter = (id: UUID, continuation: CheckedContinuation<Void, any Error>)
    /// A name that is here is held.
    private let held = Mutex<[String: [Waiter]]>([:])

    /// Call ``release(_:)`` once it returned.
    func acquire(_ name: String) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let result: Result<Void, any Error>? = held.withLock { held in
                    if Task.isCancelled { return .failure(CancellationError()) }
                    guard held[name] != nil else {
                        held[name] = []
                        return .success(())
                    }
                    held[name]?.append((id, continuation))
                    return nil
                }
                if let result { continuation.resume(with: result) }
            }
        } onCancel: {
            let waiter = held.withLock { held -> Waiter? in
                guard let index = held[name]?.firstIndex(where: { $0.id == id }) else { return nil }
                return held[name]?.remove(at: index)
            }
            waiter?.continuation.resume(throwing: CancellationError())
        }
    }

    func release(_ name: String) {
        let next = held.withLock { held -> Waiter? in
            guard held[name]?.isEmpty == false else {
                held[name] = nil
                return nil
            }
            return held[name]?.removeFirst()
        }
        next?.continuation.resume()
    }
}
