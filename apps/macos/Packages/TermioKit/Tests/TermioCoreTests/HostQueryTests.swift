import Foundation
@testable import TermioCore
import Testing

/// Prod › Database, Staging at the root; one host at the root, one per group.
private struct Tree {
    var builder = SnapshotBuilder()
    let prod: HostGroup
    let database: HostGroup
    let staging: HostGroup
    let web: Host
    let api: Host
    let primary: Host
    let stage: Host

    init() {
        prod = builder.group("Prod", created: Fixture.date(1))
        database = builder.group("Database", parent: prod.id, created: Fixture.date(2))
        staging = builder.group("Staging", created: Fixture.date(3))
        web = builder.host("Web", address: "web.example.com", tags: ["edge"], created: Fixture.date(10))
        api = builder.host("API", address: "api.example.com", parent: prod.id, tags: ["prod"], created: Fixture.date(11))
        primary = builder.host("db-primary", address: "192.0.2.12", parent: database.id, tags: ["prod", "db"], created: Fixture.date(12))
        stage = builder.host("Stage", address: "198.51.100.20", parent: staging.id, created: Fixture.date(13))
    }

    var snapshot: VaultSnapshot { builder.snapshot }
}

struct HostQueryListingTests {
    @Test func rootFlattensHostsAndListsTopLevelGroups() {
        let tree = Tree()
        let listing = HostQuery.listing(tree.snapshot, location: nil, sort: .nameAscending)
        #expect(listing.groups.map(\.id) == [tree.prod.id, tree.staging.id])
        #expect(listing.hosts.map(\.id) == [tree.api.id, tree.primary.id, tree.stage.id, tree.web.id])
        #expect(listing.breadcrumb.isEmpty)
    }

    /// Regression: a group whose parent is missing (dangling reference) still shows at the root.
    @Test func rootShowsGroupWithMissingParent() {
        var builder = SnapshotBuilder()
        let orphan = builder.group("Orphan", parent: .random())
        let top = builder.group("Top")
        let listing = HostQuery.listing(builder.snapshot, location: nil, sort: .nameAscending)
        #expect(listing.groups.map(\.id) == [orphan.id, top.id])
    }

    @Test func insideGroupShowsDirectChildrenOnly() {
        let tree = Tree()
        let listing = HostQuery.listing(tree.snapshot, location: tree.prod.id, sort: .nameAscending)
        #expect(listing.groups.map(\.id) == [tree.database.id])
        #expect(listing.hosts.map(\.id) == [tree.api.id])
        #expect(listing.breadcrumb.map(\.id) == [tree.prod.id])

        let nested = HostQuery.listing(tree.snapshot, location: tree.database.id)
        #expect(nested.groups.isEmpty)
        #expect(nested.hosts.map(\.id) == [tree.primary.id])
        #expect(nested.breadcrumb.map(\.id) == [tree.prod.id, tree.database.id])
    }

    @Test func searchMatchesLabelCaseInsensitivelyAndHidesGroups() {
        let tree = Tree()
        let listing = HostQuery.listing(tree.snapshot, location: nil, search: "  DB-PRIM ")
        #expect(listing.groups.isEmpty)
        #expect(listing.hosts.map(\.id) == [tree.primary.id])
    }

    @Test func searchMatchesAddress() {
        let tree = Tree()
        #expect(HostQuery.listing(tree.snapshot, location: nil, search: "198.51.100").hosts.map(\.id) == [tree.stage.id])
        #expect(HostQuery.listing(tree.snapshot, location: nil, search: "EXAMPLE.COM", sort: .nameAscending).hosts.map(\.id)
            == [tree.api.id, tree.web.id])
    }

    @Test func searchIsDiacriticInsensitive() {
        var builder = SnapshotBuilder()
        let host = builder.host("Café Server", address: "cafe.example.com")
        #expect(HostQuery.listing(builder.snapshot, location: nil, search: "cafe server").hosts.map(\.id) == [host.id])
    }

    @Test func searchInsideGroupIsScopedToSubtree() {
        let tree = Tree()
        let inProd = HostQuery.listing(tree.snapshot, location: tree.prod.id, search: "db", sort: .nameAscending)
        #expect(inProd.groups.isEmpty)
        #expect(inProd.hosts.map(\.id) == [tree.primary.id])
        #expect(HostQuery.listing(tree.snapshot, location: tree.staging.id, search: "db").hosts.isEmpty)
        #expect(HostQuery.listing(tree.snapshot, location: tree.prod.id, search: "web").hosts.isEmpty)
    }

    @Test func blankSearchIsIgnored() {
        let tree = Tree()
        let listing = HostQuery.listing(tree.snapshot, location: nil, search: "   ")
        #expect(listing.groups.count == 2)
        #expect(listing.hosts.count == 4)
    }

    @Test func tagFilter() {
        let tree = Tree()
        let root = HostQuery.listing(tree.snapshot, location: nil, tag: "prod", sort: .nameAscending)
        #expect(root.groups.isEmpty)
        #expect(root.hosts.map(\.id) == [tree.api.id, tree.primary.id])
        let inProd = HostQuery.listing(tree.snapshot, location: tree.prod.id, tag: "prod")
        #expect(inProd.hosts.map(\.id) == [tree.api.id])
        let combined = HostQuery.listing(tree.snapshot, location: nil, search: "api", tag: "prod")
        #expect(combined.hosts.map(\.id) == [tree.api.id])
        #expect(HostQuery.listing(tree.snapshot, location: nil, tag: "missing").hosts.isEmpty)
    }

    @Test(arguments: [
        (ItemSort.nameAscending, ["alpha", "Bravo", "charlie"]),
        (.nameDescending, ["charlie", "Bravo", "alpha"]),
        (.newest, ["alpha", "charlie", "Bravo"]),
        (.oldest, ["Bravo", "charlie", "alpha"]),
    ])
    func hostSorts(_ sort: ItemSort, _ expected: [String]) {
        var builder = SnapshotBuilder()
        builder.host("alpha", created: Fixture.date(3))
        builder.host("Bravo", created: Fixture.date(1))
        builder.host("charlie", created: Fixture.date(2))
        #expect(HostQuery.listing(builder.snapshot, location: nil, sort: sort).hosts.map(\.displayName) == expected)
    }

    @Test(arguments: [
        (ItemSort.nameAscending, ["alpha", "Bravo", "charlie"]),
        (.nameDescending, ["charlie", "Bravo", "alpha"]),
        (.newest, ["alpha", "charlie", "Bravo"]),
        (.oldest, ["Bravo", "charlie", "alpha"]),
    ])
    func groupSorts(_ sort: ItemSort, _ expected: [String]) {
        var builder = SnapshotBuilder()
        builder.group("alpha", created: Fixture.date(3))
        builder.group("Bravo", created: Fixture.date(1))
        builder.group("charlie", created: Fixture.date(2))
        #expect(HostQuery.listing(builder.snapshot, location: nil, sort: sort).groups.map(\.name) == expected)
    }

    @Test func keySortUsesCreatedAt() {
        let vault = VaultID.random()
        let first = KeyItem(vaultID: vault, label: "b-key", keyType: "ssh-ed25519", metadata: ItemMetadata(createdAt: Fixture.date(1)))
        let second = KeyItem(vaultID: vault, label: "a-key", keyType: "ssh-ed25519", metadata: ItemMetadata(createdAt: Fixture.date(2)))
        #expect(HostQuery.sorted([first, second], by: .oldest).map(\.label) == ["b-key", "a-key"])
        #expect(HostQuery.sorted([first, second], by: .nameAscending).map(\.label) == ["a-key", "b-key"])
    }

    @Test func sortTitles() {
        #expect(ItemSort.allCases.map(\.title) == ["A-z", "Z-a", "Newest to oldest", "Oldest to newest"])
    }
}

struct HostQueryPresentationTests {
    @Test func subtitleVariants() {
        var builder = SnapshotBuilder()
        let key = builder.key("Deploy Key")
        let group = builder.group("Ops", username: "ops")
        let bare = builder.host("Bare")
        let withUser = builder.host("User", username: "deploy")
        let withKey = builder.host("Key", keyID: key.id, tags: ["prod"])
        let both = builder.host("Both", username: "root", keyID: key.id, tags: ["prod", "web"])
        let inherited = builder.host("Inherited", parent: group.id)
        let dangling = builder.host("Dangling", keyID: .random())
        let snapshot = builder.snapshot
        #expect(HostQuery.subtitle(for: bare, in: snapshot) == "ssh")
        #expect(HostQuery.subtitle(for: withUser, in: snapshot) == "ssh, deploy")
        #expect(HostQuery.subtitle(for: withKey, in: snapshot) == "ssh, Deploy Key, prod")
        #expect(HostQuery.subtitle(for: both, in: snapshot) == "ssh, root, prod, web")
        #expect(HostQuery.subtitle(for: inherited, in: snapshot) == "ssh, ops")
        #expect(HostQuery.subtitle(for: dangling, in: snapshot) == "ssh")
    }

    @Test func hostCountText() {
        #expect(HostQuery.hostCountText(0) == "0 Hosts")
        #expect(HostQuery.hostCountText(1) == "1 Host")
        #expect(HostQuery.hostCountText(2) == "2 Hosts")
    }

    @Test func snapshotHostCountIncludesNestedHosts() {
        let tree = Tree()
        #expect(tree.snapshot.hostCount(in: tree.prod.id) == 2)
        #expect(tree.snapshot.hostCount(in: tree.database.id) == 1)
        #expect(tree.snapshot.hostCount(in: tree.staging.id) == 1)
        #expect(tree.snapshot.hostCount(in: .random()) == 0)
    }

    @Test func subtreeAndCycleDetection() {
        let tree = Tree()
        #expect(tree.snapshot.subtree(of: tree.prod.id) == [tree.prod.id, tree.database.id])
        #expect(tree.snapshot.wouldCreateCycle(group: tree.prod.id, newParent: tree.database.id))
        #expect(tree.snapshot.wouldCreateCycle(group: tree.prod.id, newParent: tree.prod.id))
        #expect(!tree.snapshot.wouldCreateCycle(group: tree.database.id, newParent: tree.staging.id))
        #expect(!tree.snapshot.wouldCreateCycle(group: tree.prod.id, newParent: nil))
    }

    @Test func searchRanking() {
        var builder = SnapshotBuilder()
        let addressPrefix = builder.host("Mail", address: "alpha.example.com")
        let contains = builder.host("Backup alpha", address: "198.51.100.3")
        let tagMatch = builder.host("Cache", address: "198.51.100.4", tags: ["alps-region"])
        let namePrefix = builder.host("Alpine", address: "192.0.2.5")
        builder.host("Nothing", address: "192.0.2.6")
        let hosts = Array(builder.snapshot.hosts.values)
        let result = HostQuery.search(hosts, query: " ALP ")
        #expect(result.map(\.id) == [namePrefix.id, addressPrefix.id, contains.id, tagMatch.id])
        #expect(HostQuery.search(hosts, query: "alp", limit: 2).map(\.id) == [namePrefix.id, addressPrefix.id])
    }

    @Test func emptySearchReturnsAllByName() {
        var builder = SnapshotBuilder()
        builder.host("charlie")
        builder.host("Alpha")
        builder.host("bravo")
        let names = HostQuery.search(Array(builder.snapshot.hosts.values), query: "").map(\.displayName)
        #expect(names == ["Alpha", "bravo", "charlie"])
    }

    @Test func matchesHelper() {
        let host = Host(vaultID: .random(), address: "web.example.com", label: "Web")
        #expect(HostQuery.matches(host, query: ""))
        #expect(HostQuery.matches(host, query: "WEB.EX"))
        #expect(!HostQuery.matches(host, query: "db"))
    }
}
