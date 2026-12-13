import Foundation
import SSHTransport
import TermioCore
import Testing

@Suite struct KnownHostsFileTests {
    /// A syntactically valid key blob for `type` (random bytes, generated per run).
    private func blob(_ type: String) -> String {
        var data = Data()
        let name = Data(type.utf8)
        withUnsafeBytes(of: UInt32(name.count).bigEndian) { data.append(contentsOf: $0) }
        data.append(name)
        data.append(contentsOf: (0 ..< 32).map { _ in UInt8.random(in: 0 ... 255) })
        return data.base64EncodedString()
    }

    @Test func parsesHostListsPortsAndSkips() {
        let ed = blob("ssh-ed25519")
        let rsa = blob("ssh-rsa")
        let text = """
        # a comment

        alpha.test,10.0.0.5 ssh-ed25519 \(ed) trailing comment
        [beta.test]:2222 ssh-rsa \(rsa)
        [gamma.test] ssh-ed25519 \(ed)
        |1|c2FsdA==|aGFzaA== ssh-ed25519 \(ed)
        @cert-authority *.test ssh-ed25519 \(ed)
        @revoked delta.test ssh-ed25519 \(ed)
        *.wild.test,!neg.test ssh-ed25519 \(ed)
        broken-line-without-key
        epsilon.test ssh-ed25519 not-base64!!
        zeta.test ssh-rsa \(ed)
        [eta.test]:notaport ssh-ed25519 \(ed)
        alpha.test ssh-ed25519 \(ed)
        """
        let result = KnownHostsFile.parse(text)
        #expect(result.entries.map(\.hostPattern) == ["alpha.test", "10.0.0.5", "[beta.test]:2222", "gamma.test"])
        #expect(result.entries[2].port == 2222)
        #expect(result.entries[2].keyType == "ssh-rsa")
        #expect(result.hashed == 1)
        #expect(result.markers == 2)
        #expect(result.patterns == 2)
        // no key, bad base64, type mismatch, bad port
        #expect(result.invalid == 4)
        #expect(result.entries[0].fingerprint.hasPrefix("SHA256:"))
    }

    @Test func hostAndPort() {
        #expect(KnownHostsFile.hostAndPort("[h]:22")! == ("h", 22))
        #expect(KnownHostsFile.hostAndPort("[::1]:2200")! == ("::1", 2200))
        #expect(KnownHostsFile.hostAndPort("[h]:0") == nil)
        #expect(KnownHostsFile.hostAndPort("[]:22") == nil)
        #expect(KnownHostsFile.hostAndPort("h]") == nil)
    }

    @Test func skipsEntriesAlreadyInTheVault() {
        let key = blob("ssh-ed25519")
        let result = KnownHostsFile.parse("a.test ssh-ed25519 \(key)\n[b.test]:2022 ssh-ed25519 \(key)\n")
        let vault = VaultID.random()
        let existing = [KnownHostsFile.item(result.entries[1], vault: vault)]
        let new = KnownHostsFile.newEntries(result.entries, existing: existing)
        #expect(new.map(\.host) == ["a.test"])
        let message = KnownHostsImportCopy.message(fileName: "known_hosts", result: result, new: new)
        #expect(message.contains("1 entry from known_hosts"))
        #expect(message.contains("a.test  ED25519  SHA256:"))
        #expect(message.contains("1 already in the vault"))
    }

    @Test func emptyMessage() {
        let message = KnownHostsImportCopy.message(fileName: "f", result: KnownHostsParseResult(hashed: 3), new: [])
        #expect(message.contains("Nothing new"))
        #expect(message.contains("3 hashed hosts"))
    }

    @Test func debugPathOverride() throws {
        let defaults = try #require(UserDefaults(suiteName: "known-hosts-test-\(UUID().uuidString)"))
        defaults.set("/tmp/x-known-hosts", forKey: KnownHostsFile.debugPathKey)
        #expect(KnownHostsFile.sourceURL(defaults: defaults).path == "/tmp/x-known-hosts")
    }
}
