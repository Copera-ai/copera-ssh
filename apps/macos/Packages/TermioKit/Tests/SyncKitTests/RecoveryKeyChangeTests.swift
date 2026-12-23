import APIKit
import Foundation
@testable import SyncKit
import TermioCore
import Testing
import VaultCrypto

/// Changing the recovery key (`docs/E2E.md` §5.4): whatever happens to the answer, the user is told
/// which key works.
@Suite struct RecoveryKeyChangeTests {
    private struct Account {
        let server: FakeServer
        let device: TestDevice
        let email: String
        let oldKey: String

        func opens(with recoveryKey: String) async throws -> Bool {
            let second = Harness.device(server, email: email)
            try await second.signIn()
            do {
                try await second.session.recover(recoveryKey: recoveryKey)
                return true
            } catch SyncError.wrongRecoveryKey {
                return false
            }
        }
    }

    private func account(_ email: String) async throws -> Account {
        let server = FakeServer()
        let (device, key) = try await Harness.account(server, email: email)
        return Account(server: server, device: device, email: email, oldKey: key)
    }

    @Test func aLostAnswerIsCheckedAndTheNewKeyShown() async throws {
        let account = try await account("rk-lost@example.com")
        account.device.api.loseAnswer("putRecoveryWrap")
        let change = try await account.device.session.rotateRecoveryKey()
        #expect(change.isConfirmed)
        #expect(try await account.device.repo.recoveryKeyNotice() == nil)
        #expect(try await account.opens(with: change.recoveryKey))
        #expect(try await !account.opens(with: account.oldKey))
    }

    @Test func aLostRequestIsSentAgain() async throws {
        let account = try await account("rk-dropped@example.com")
        account.device.api.dropNext("putRecoveryWrap")
        let change = try await account.device.session.rotateRecoveryKey()
        #expect(change.isConfirmed)
        #expect(try await account.opens(with: change.recoveryKey))
    }

    @Test func withoutAConnectionTheKeyIsShownUnconfirmedAndSettledLater() async throws {
        let account = try await account("rk-later@example.com")
        account.device.api.loseAnswer("putRecoveryWrap", thenOffline: true)
        let change = try await account.device.session.rotateRecoveryKey()
        let repo = try await account.device.repo
        #expect(!change.isConfirmed && !"\(change)".contains(change.recoveryKey))
        #expect(await repo.recoveryKeyNotice() == .unconfirmed)
        try await repo.acknowledgeRecoveryKeyNotice() // Reading it does not settle it.
        #expect(await repo.recoveryKeyNotice() == .unconfirmed)
        #expect(try await account.device.repo.cache.accountMeta()?.bundle.recoveryWrap != nil)

        account.device.api.setOffline(false)
        await repo.syncNow()
        #expect(await repo.recoveryKeyNotice() == .newKeyWorks)
        #expect(try await account.opens(with: change.recoveryKey))
        try await repo.acknowledgeRecoveryKeyNotice()
        #expect(await repo.recoveryKeyNotice() == nil)
    }

    @Test func anUnsettledChangeThatTheServerRefusesLeavesThePreviousKey() async throws {
        let account = try await account("rk-refused-later@example.com")
        account.device.api.dropNext("putRecoveryWrap")
        let repo = try await account.device.repo
        let userId = try #require(await account.device.api.memberId())
        let previous = try #require(await account.server.recoveryWrap(of: userId))
        try await repo.cache.write {
            try $0.saveRecoveryChange(RecoveryChange(sent: "bmV3", previous: previous, notice: .unconfirmed))
        }
        await account.server.setRecoveryRefusal(FakeServer.fail(400, .validationError))
        await repo.syncNow() // The request is dropped: not settled.
        #expect(await repo.recoveryKeyNotice() == .unconfirmed)
        await repo.syncNow()
        #expect(await repo.recoveryKeyNotice() == .previousKeyWorks)
        #expect(try await account.opens(with: account.oldKey))
    }

    @Test func aRefusalChangesNothing() async throws {
        let account = try await account("rk-refused@example.com")
        await account.server.setRecoveryRefusal(FakeServer.fail(400, .validationError))
        await #expect(throws: APIError.self) { try await account.device.session.rotateRecoveryKey() }
        #expect(try await account.device.repo.recoveryKeyNotice() == nil)
        #expect(try await account.opens(with: account.oldKey))
    }

    @Test func aLaterChangeOnAnotherDeviceIsTold() async throws {
        let account = try await account("rk-elsewhere@example.com")
        let userId = try #require(await account.device.api.memberId())
        account.device.api.loseAnswer("putRecoveryWrap", thenOffline: true)
        _ = try await account.device.session.rotateRecoveryKey()
        await account.server.setRecoveryWrap("b3RoZXI", of: userId)
        account.device.api.setOffline(false)
        let repo = try await account.device.repo
        await repo.syncNow()
        #expect(await repo.recoveryKeyNotice() == .changedElsewhere)
    }
}
