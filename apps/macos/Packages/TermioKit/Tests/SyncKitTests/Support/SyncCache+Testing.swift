import Foundation
@testable import SyncKit

extension SyncCache {
    func enqueue(
        vaultId: String, itemId: String, baseRev: Int, keyVersion: Int, blob: Data?, state: OutboxState = .pending
    ) throws {
        try write {
            try $0.enqueue(vaultId: vaultId, itemId: itemId, baseRev: baseRev, keyVersion: keyVersion, blob: blob, state: state)
        }
    }
}
