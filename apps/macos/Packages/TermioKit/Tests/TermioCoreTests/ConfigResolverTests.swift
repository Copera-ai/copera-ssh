import Foundation
@testable import TermioCore
import Testing

struct ConfigResolverTests {
    @Test func defaultsWhenNothingIsSet() {
        var builder = SnapshotBuilder()
        let host = builder.host("Web")
        let config = builder.snapshot.effectiveConfig(for: host)
        #expect(config.port == 22)
        #expect(config.portSource == .defaultValue)
        #expect(config.username == nil && config.usernameSource == .unset)
        #expect(config.password == nil && config.passwordSource == .unset)
        #expect(config.keyID == nil && config.keySource == .unset)
    }

    @Test func hostValueWinsOverGroup() {
        var builder = SnapshotBuilder()
        let groupKey = builder.key("Group Key")
        let hostKey = builder.key("Host Key")
        let group = builder.group("Prod", port: 2200, username: "ops", password: "group-pw", keyID: groupKey.id)
        let host = builder.host(
            "Web", parent: group.id, port: 2222, username: "deploy", password: "host-pw", keyID: hostKey.id
        )
        let config = builder.snapshot.effectiveConfig(for: host)
        #expect(config.port == 2222 && config.portSource == .host)
        #expect(config.username == "deploy" && config.usernameSource == .host)
        #expect(config.password == "host-pw" && config.passwordSource == .host)
        #expect(config.keyID == hostKey.id && config.keySource == .host)
    }

    @Test func blankHostValuesAreInherited() {
        var builder = SnapshotBuilder()
        let group = builder.group("Prod", username: "ops", password: "group-pw")
        let host = builder.host("Web", parent: group.id, username: "   ", password: "")
        let config = builder.snapshot.effectiveConfig(for: host)
        #expect(config.username == "ops" && config.usernameSource == .group(group.id))
        #expect(config.password == "group-pw" && config.passwordSource == .group(group.id))
    }

    @Test func nearestGroupWins() {
        var builder = SnapshotBuilder()
        let outer = builder.group("Outer", port: 2200, username: "outer-user")
        let inner = builder.group("Inner", parent: outer.id, port: 2300)
        let host = builder.host("Web", parent: inner.id)
        let config = builder.snapshot.effectiveConfig(for: host)
        #expect(config.port == 2300 && config.portSource == .group(inner.id))
        #expect(config.username == "outer-user" && config.usernameSource == .group(outer.id))
    }

    @Test func inheritsThroughThreeLevels() {
        var builder = SnapshotBuilder()
        let key = builder.key("Deploy Key")
        let top = builder.group("Top", keyID: key.id)
        let middle = builder.group("Middle", parent: top.id, password: "middle-pw")
        let bottom = builder.group("Bottom", parent: middle.id, username: "bottom-user")
        let host = builder.host("Web", parent: bottom.id)
        let config = builder.snapshot.effectiveConfig(for: host)
        #expect(config.username == "bottom-user" && config.usernameSource == .group(bottom.id))
        #expect(config.password == "middle-pw" && config.passwordSource == .group(middle.id))
        #expect(config.keyID == key.id && config.keySource == .group(top.id))
        #expect(config.port == 22 && config.portSource == .defaultValue)
    }

    @Test func cycleTerminates() {
        var builder = SnapshotBuilder()
        var groupA = builder.group("A", username: "from-a")
        let groupB = builder.group("B", parent: groupA.id, port: 2200)
        groupA.parentID = groupB.id
        builder.snapshot.groups[groupA.id] = groupA
        let host = builder.host("Web", parent: groupA.id)

        let config = builder.snapshot.effectiveConfig(for: host)
        #expect(config.username == "from-a")
        #expect(config.port == 2200 && config.portSource == .group(groupB.id))
        let chain = ConfigResolver.ancestors(of: groupA.id, vault: builder.vaultID, groups: builder.snapshot.groups)
        #expect(chain.map(\.id) == [groupA.id, groupB.id])
    }

    @Test func missingKeyIsUnsetAndWalkContinues() {
        var builder = SnapshotBuilder()
        let key = builder.key("Group Key")
        let group = builder.group("Prod", keyID: key.id)
        let host = builder.host("Web", parent: group.id, keyID: .random())
        let config = builder.snapshot.effectiveConfig(for: host)
        #expect(config.keyID == key.id)
        #expect(config.keySource == .group(group.id))
    }

    @Test func keyOfAnotherVaultIsUnsetAndWalkContinues() {
        var builder = SnapshotBuilder()
        let foreign = builder.key("Foreign Key", vault: .random())
        let local = builder.key("Local Key")
        let outer = builder.group("Outer", keyID: local.id)
        let inner = builder.group("Inner", parent: outer.id, keyID: foreign.id)
        let host = builder.host("Web", parent: inner.id, keyID: foreign.id)
        let config = builder.snapshot.effectiveConfig(for: host)
        #expect(config.keyID == local.id)
        #expect(config.keySource == .group(outer.id))
    }

    @Test func groupKeyMissingFallsBackToUnset() {
        var builder = SnapshotBuilder()
        let group = builder.group("Prod", keyID: .random())
        let host = builder.host("Web", parent: group.id)
        let config = builder.snapshot.effectiveConfig(for: host)
        #expect(config.keyID == nil && config.keySource == .unset)
    }

    @Test func ancestorsStopAtMissingOrForeignGroup() {
        var builder = SnapshotBuilder()
        let foreign = HostGroup(vaultID: .random(), name: "Foreign")
        builder.snapshot.groups[foreign.id] = foreign
        let child = builder.group("Child", parent: foreign.id)
        let orphan = builder.group("Orphan", parent: .random())
        let groups = builder.snapshot.groups
        #expect(ConfigResolver.ancestors(of: child.id, vault: builder.vaultID, groups: groups).map(\.id) == [child.id])
        #expect(ConfigResolver.ancestors(of: orphan.id, vault: builder.vaultID, groups: groups).map(\.id) == [orphan.id])
        #expect(ConfigResolver.ancestors(of: nil, vault: builder.vaultID, groups: groups).isEmpty)
    }

    @Test func groupHasSSHDefaults() {
        let vault = VaultID.random()
        #expect(!HostGroup(vaultID: vault, name: "Empty", username: "  ").hasSSHDefaults)
        #expect(HostGroup(vaultID: vault, name: "Port", port: 2200).hasSSHDefaults)
        #expect(HostGroup(vaultID: vault, name: "Key", keyID: .random()).hasSSHDefaults)
    }
}

struct ModelTests {
    @Test func displayNameFallsBackToAddress() {
        let vault = VaultID.random()
        #expect(Host(vaultID: vault, address: "192.0.2.1", label: "Web").displayName == "Web")
        #expect(Host(vaultID: vault, address: "192.0.2.1", label: "  ").displayName == "192.0.2.1")
        #expect(Host(vaultID: vault, address: "192.0.2.1").displayName == "192.0.2.1")
    }

    @Test func keyTypeDisplayName() {
        let vault = VaultID.random()
        func name(_ type: String) -> String { KeyItem(vaultID: vault, label: "K", keyType: type).typeDisplayName }
        #expect(name("ssh-ed25519") == "ED25519")
        #expect(name("ecdsa-sha2-nistp256") == "ECDSA")
        #expect(name("ssh-rsa") == "RSA")
        #expect(name("rsa-sha2-512") == "RSA")
        #expect(name("sk-ssh-ed25519@openssh.com") == "SK-SSH-ED25519@OPENSSH.COM")
    }

    @Test func nonBlank() {
        let blank: String? = " \n"
        let padded: String? = "  web "
        let none: String? = nil
        #expect(blank.nonBlank == nil)
        #expect(padded.nonBlank == "web")
        #expect(none.nonBlank == nil)
    }
}
