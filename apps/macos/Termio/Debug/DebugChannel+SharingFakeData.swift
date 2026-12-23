#if DEBUG
import APIKit
import Foundation
import SyncKit
import TermioCore

/// Invented sharing data for the `vfake …` screens (`example.test` only, never real people).
@MainActor
enum SharingFakeData {
    static let date = "2026-12-01T10:00:00.000Z"
    static let expires = "2026-12-08T10:00:00.000Z"

    static var me: APISession {
        APISession(
            userId: "u-alex", workspaceId: "w-north", workspaceName: "Northwind", name: "Alex Rivera",
            email: "alex@example.test", hasKeys: true, deviceId: "d-alex"
        )
    }

    static func vault(_ vault: Vault, owner: String, role: APIRole, state: APIMemberState = .active, members: Int) -> APIVault {
        APIVault(
            id: vault.id.rawValue, name: vault.name, kind: .shared, ownerId: owner, keyVersion: 2, changeSeq: 40,
            rotationPending: false, memberCount: members, pendingCount: 2, createdAt: date, updatedAt: date,
            me: APIMember(userId: me.userId, name: me.name, email: me.email, role: role, state: state, joinedAt: date)
        )
    }

    // MARK: Access and members

    private static let platform = APISource(principalType: .team, principalId: "t-platform", name: "Platform", role: .editor)
    private static let support = APISource(principalType: .team, principalId: "t-support", name: "Support", role: .viewer)

    private static func direct(_ id: String, _ name: String, _ role: APIRole) -> APISource {
        APISource(principalType: .user, principalId: id, name: name, role: role)
    }

    static func access(ownerIsMe: Bool) -> [APIAccessEntry] {
        var entries = [
            APIAccessEntry(principalType: .user, principalId: "u-sam", name: "Sam Lee", role: .manager, addedBy: "u-alex", addedAt: date),
            APIAccessEntry(principalType: .team, principalId: "t-platform", name: "Platform", role: .editor, memberCount: 3,
                           addedBy: "u-alex", addedAt: date),
            APIAccessEntry(principalType: .user, principalId: "u-riley", name: "Riley Chen", role: .editor, addedBy: "u-sam", addedAt: date),
            APIAccessEntry(principalType: .team, principalId: "t-support", name: "Support", role: .viewer, memberCount: 5,
                           addedBy: "u-sam", addedAt: date),
            APIAccessEntry(principalType: .user, principalId: "u-morgan", name: "Morgan Diaz", role: .viewer, addedBy: "u-alex", addedAt: date),
        ]
        // Seen by a manager: the owner (Sam) has no entry and I (Alex) have a manager entry.
        if !ownerIsMe {
            entries[0] = APIAccessEntry(principalType: .user, principalId: "u-alex", name: "Alex Rivera", role: .manager,
                                        addedBy: "u-sam", addedAt: date)
        }
        return entries
    }

    /// Owner first; every state and key badge (verified, unverified, key changed, waiting for key,
    /// not set up yet).
    static func members(ownerIsMe: Bool) -> [VaultMemberInfo] {
        let owner = ownerIsMe ? "u-alex" : "u-sam"
        let alex = VaultMemberInfo(
            userId: me.userId, email: me.email, name: me.name, role: ownerIsMe ? .owner : .manager,
            sources: ownerIsMe ? [] : [direct("u-alex", "Alex Rivera", .manager)], keyStatus: .me
        )
        let sam = VaultMemberInfo(
            userId: "u-sam", email: "sam.lee@example.test", name: "Sam Lee", role: owner == "u-sam" ? .owner : .manager,
            sources: owner == "u-sam" ? [] : [direct("u-sam", "Sam Lee", .manager)], keyStatus: .verified
        )
        let others = [
            VaultMemberInfo(userId: "u-jordan", email: "jordan@example.test", name: "Jordan Park", role: .editor,
                            sources: [platform], keyStatus: .keyChanged, canForgetKey: true),
            VaultMemberInfo(userId: "u-riley", email: "riley@example.test", name: "Riley Chen", role: .editor,
                            sources: [platform, direct("u-riley", "Riley Chen", .editor)], keyStatus: .unverified),
            VaultMemberInfo(userId: "u-casey", email: "casey@example.test", name: "Casey Nguyen", role: .viewer, state: .pending,
                            sources: [support], keyStatus: .unverified),
            VaultMemberInfo(userId: "u-morgan", email: "morgan@example.test", name: "Morgan Diaz", role: .viewer, state: .pending,
                            sources: [direct("u-morgan", "Morgan Diaz", .viewer)], keyStatus: .notSetUp),
        ]
        return ownerIsMe ? [alex, sam] + others : [sam, alex] + others
    }

    static var directory: DirectoryResults {
        DirectoryResults(
            query: "",
            people: [
                APIDirectoryMember(userId: "u-taylor", name: "Taylor Brooks", email: "taylor@example.test", hasKeys: true),
                APIDirectoryMember(userId: "u-drew", name: "Drew Kim", email: "drew@example.test", hasKeys: false),
                APIDirectoryMember(userId: "u-sam", name: "Sam Lee", email: "sam.lee@example.test", hasKeys: true),
                APIDirectoryMember(userId: "u-alex", name: "Alex Rivera", email: "alex@example.test", hasKeys: true),
            ],
            peopleCursor: "page-2",
            teams: [
                APIDirectoryTeam(teamId: "t-platform", name: "Platform", memberCount: 3),
                APIDirectoryTeam(teamId: "t-design", name: "Design", memberCount: 4),
                APIDirectoryTeam(teamId: "t-ops", name: "Operations", memberCount: 12),
            ],
            teamsCursor: nil, loading: false, loaded: true
        )
    }

    // MARK: What waits for a person

    static func held(_ vault: Vault, refused: Bool) -> OrphanedChanges {
        let gone = Vault(id: VaultID("0000000000000000000000aa") ?? .random(), name: "Old Staging", kind: .shared)
        let home = refused ? vault : gone
        let web = VaultItem.host(Host(vaultID: home.id, address: "web.example.test", label: "Web server"))
        let database = VaultItem.host(Host(vaultID: home.id, address: "db.example.test", label: "Database"))
        let group = VaultItem.group(HostGroup(vaultID: home.id, name: "Staging"))
        func change(
            _ id: Int64, _ reason: OrphanReason, _ item: VaultItem, isDelete: Bool = false, hasChangedSince: Bool = false
        ) -> OrphanedChange {
            OrphanedChange(
                id: .init(isKept: !refused, rowId: id), reason: refused ? reason : .lostAccess, item: item, isDelete: isDelete,
                hasChangedSince: refused && hasChangedSince
            )
        }
        return OrphanedChanges(
            vault: home,
            changes: [
                change(1, .limitExceeded, web), change(2, .earlierAccess, database, hasChangedSince: true),
                change(3, .invalid, group, isDelete: true),
            ],
            lostAccess: !refused, canSend: refused
        )
    }

    static func unreadable(_ vault: Vault) -> [UnreadableItem] {
        let host = Host(vaultID: vault.id, address: "web.example.test", label: "Web server")
        return [UnreadableItem(id: host.id, lastReadable: .host(host)), UnreadableItem(id: .random(), lastReadable: nil)]
    }

    // MARK: Verifications

    /// Me (Alex) checking Sam in `vault` (initiator), or Sam checking me (responder).
    static func verification(_ vault: Vault, initiator: Bool, status: APIVerificationStatus) -> APIVerification {
        APIVerification(
            id: "ver-1", vaultId: vault.id.rawValue, vaultName: vault.name,
            initiatorId: initiator ? me.userId : "u-sam", initiatorName: initiator ? me.name : "Sam Lee",
            responderId: initiator ? "u-sam" : me.userId, responderName: initiator ? "Sam Lee" : me.name,
            initiatorPublicKey: "", status: status, createdAt: date, expiresAt: expires
        )
    }

    /// An incoming request in another vault (vault switcher).
    static var incoming: APIVerification {
        APIVerification(
            id: "ver-in-1", vaultId: "0000000000000000000000bb", vaultName: "Platform Team", initiatorId: "u-jordan",
            initiatorName: "Jordan Park", responderId: me.userId, responderName: me.name, initiatorPublicKey: "",
            status: .pending, createdAt: date, expiresAt: expires
        )
    }
}
#endif
