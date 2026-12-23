import APIKit
import Foundation
import SyncKit
import TermioCore

/// The verification on screen: the record, my side, and the flow's state (mirrored from
/// `VerificationFlow`; DEBUG fakes set it directly).
struct VerificationScreen: Equatable {
    var verification: APIVerification
    var role: VerificationFlow.Role
    var state: VerificationFlow.State

    /// The other party's name.
    var otherName: String {
        role == .initiator ? verification.responderName : verification.initiatorName
    }
}

/// One search over the workspace directory, people and teams paged separately.
struct DirectoryResults: Equatable {
    var query = ""
    var people: [APIDirectoryMember] = []
    var peopleCursor: String?
    var teams: [APIDirectoryTeam] = []
    var teamsCursor: String?
    var loading = false
    /// At least one page arrived for `query`.
    var loaded = false
}

// MARK: Verifications (optional security-code check, docs/E2E-vaults.md §7)

extension AccountModel {
    /// Incoming requests that still need my answer.
    var openIncomingVerifications: [APIVerification] {
        verifications.incoming.filter(\.status.isOpen)
    }

    func refreshVerifications() async {
        guard let repository else { return }
        if let list = try? await repository.verifications() { verifications = list }
    }

    /// Starts a check with a member (initiator), or resumes the open one between us.
    func startVerification(with userId: String, in vault: VaultID) async {
        await openVerification { try await $0.startVerification(with: userId, in: vault) }
    }

    /// "Start over" after a verification failed.
    func startVerificationOver() async {
        guard let failed = verification?.verification else { return }
        await openVerification { try await $0.startVerificationOver(failed) }
    }

    /// Shows what `start` returns, or the open verification that is in its way.
    private func openVerification(_ start: (SyncedVaultRepository) async throws -> APIVerification) async {
        guard let repository else { return }
        await perform {
            do {
                openVerification(try await start(repository))
            } catch let open as APIError where open.code == .verificationOpen {
                await refreshVerifications()
                let all = verifications.incoming + verifications.outgoing
                guard let existing = all.first(where: { $0.id == open.verificationId }) else { throw open }
                openVerification(existing)
            }
        }
    }

    /// Opens a verification on screen and starts driving it (either side).
    func openVerification(_ record: APIVerification) {
        guard let repository else { return }
        verificationFlow?.stop()
        let flow = repository.verificationFlow(for: record)
        verificationFlow = flow
        verification = VerificationScreen(verification: flow.verification, role: flow.role, state: flow.state)
        mirror(flow) { [weak self] flow in
            guard let self, verificationFlow === flow else { return }
            verification = VerificationScreen(verification: flow.verification, role: flow.role, state: flow.state)
        }
        flow.start()
    }

    func acceptVerification() async { await verificationFlow?.accept() }
    func verificationCodesMatch() async { await verificationFlow?.confirmCodesMatch() }
    func verificationCodesDontMatch() async { await verificationFlow?.codesDontMatch() }
    func declineVerification() async { await verificationFlow?.decline() }
    func cancelVerification() async { await verificationFlow?.cancel() }

    /// Closes the code sheet (the flow stops; the server keeps an open verification for later).
    func closeVerification() async {
        let vault = verification.flatMap { VaultID($0.verification.vaultId) }
        verificationFlow?.stop()
        verificationFlow = nil
        verification = nil
        await refreshVerifications()
        if let vault, members[vault] != nil { await reloadSharing(of: vault) }
    }

    // MARK: Directory

    /// First page of people and teams for `query` (empty = everyone). Called from a view task,
    /// so a newer query cancels this one.
    func searchDirectory(_ query: String) async {
        guard let repository else { return }
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        directory.query = trimmed
        directory.loading = true
        defer { if directory.query == trimmed { directory.loading = false } }
        let term = trimmed.isEmpty ? nil : trimmed
        do {
            async let people = repository.directoryMembers(query: term, cursor: nil)
            async let teams = repository.directoryTeams(query: term, cursor: nil)
            let (peoplePage, teamsPage) = try await (people, teams)
            guard !Task.isCancelled, directory.query == trimmed else { return }
            directory.people = peoplePage.items
            directory.peopleCursor = peoplePage.nextCursor
            directory.teams = teamsPage.items
            directory.teamsCursor = teamsPage.nextCursor
            directory.loaded = true
        } catch {
            guard !Task.isCancelled else { return }
            self.error = AccountCopy.describe(error)
        }
    }

    func loadMorePeople() async {
        guard let repository, let cursor = directory.peopleCursor else { return }
        let query = directory.query
        do {
            let page = try await repository.directoryMembers(query: query.isEmpty ? nil : query, cursor: cursor)
            guard directory.query == query else { return }
            directory.people += page.items
            directory.peopleCursor = page.nextCursor
        } catch { self.error = AccountCopy.describe(error) }
    }

    func loadMoreTeams() async {
        guard let repository, let cursor = directory.teamsCursor else { return }
        let query = directory.query
        do {
            let page = try await repository.directoryTeams(query: query.isEmpty ? nil : query, cursor: cursor)
            guard directory.query == query else { return }
            directory.teams += page.items
            directory.teamsCursor = page.nextCursor
        } catch { self.error = AccountCopy.describe(error) }
    }
}
