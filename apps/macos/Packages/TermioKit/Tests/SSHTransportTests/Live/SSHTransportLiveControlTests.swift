import Darwin
import Foundation
@testable import SSHTransport
import Testing

/// Standalone control connections for the SFTP pane (no terminal tab). Nested in the serialized
/// live suite because the tests share the dev sshd's `authorized_keys`.
extension SSHTransportLiveTests {
    @Suite struct ControlConnections {
        /// Lists `/` through the control socket with the stock sftp client (`ssh -s sftp` underneath).
        /// BatchMode + no identities: it can only work by joining the socket, never by logging in.
        func listRoot(_ connection: ControlConnection, in dir: String) throws -> (Int32, String) {
            let batch = dir + "/batch"
            try "ls /\n".write(toFile: batch, atomically: true, encoding: .utf8)
            let common = [
                "-F", "none", "-o", "ControlPath=\(connection.controlPath)", "-o", "ControlMaster=no", "-o", "BatchMode=yes",
                "-o", "IdentityFile=none", "-o", "IdentityAgent=none", "-o", "UserKnownHostsFile=/dev/null",
                "-o", "GlobalKnownHostsFile=/dev/null",
            ]
            let (check, _) = Spawner.run("/usr/bin/ssh", common + ["-O", "check", connection.destination])
            #expect(check == 0, "ssh -O check")
            return Spawner.run("/usr/bin/sftp", common + ["-P", String(connection.port), "-b", batch, connection.destination])
        }

        func processes(matching needle: String) -> [String] {
            Spawner.run("/usr/bin/pgrep", ["-fl", needle]).1.split(separator: "\n").map(String.init)
        }

        func exercise(_ request: ConnectionRequest) async throws {
            let (transport, paths) = Live.transport()
            defer { TransportPaths.remove(paths.root) }
            let connection = try await transport.openControlConnection(request)
            let ready = await connection.waitUntilReady()
            #expect(ready == .shell, "\(ready) \(connection.logLines.suffix(6))")
            #expect(connection.logLines.contains { $0.contains("Authenticated to") })
            let (status, listing) = try listRoot(connection, in: paths.root)
            #expect(status == 0)
            #expect(listing.contains("etc") && listing.contains("usr"), "\(listing)")
            let pid = try #require(connection.processID)
            await connection.disconnect()
            #expect(connection.stage.isFinal)
            #expect(!TestSupport.processExists(pid))
            #expect(access(connection.controlPath, F_OK) != 0, "control socket removed")
            await transport.shutdown()
            #expect(await TestSupport.eventually { processes(matching: paths.root).isEmpty }, "\(processes(matching: paths.root))")
        }

        @Test func standaloneWithPassword() async throws {
            try await exercise(Live.request(user: "pw", password: Live.password, startup: "should-be-ignored"))
        }

        @Test func standaloneWithKey() async throws {
            let key = try SSHPrivateKey.generate(.ed25519, comment: "termio-live-control")
            try Live.authorize([key.authorizedKeysLine])
            try await exercise(Live.request(user: "key", identity: .key(key)))
        }

        @Test func independentOfATerminalTab() async throws {
            let (transport, paths) = Live.transport()
            defer { TransportPaths.remove(paths.root) }
            let tab = try await transport.open(Live.request(user: "pw", password: Live.password))
            #expect(await tab.waitForStage { $0 == .shell })
            let connection = try await transport.openControlConnection(Live.request(user: "pw", password: Live.password))
            #expect(await connection.waitUntilReady() == .shell)
            #expect(connection.controlPath != tab.controlPath)
            await tab.disconnect()
            #expect(try listRoot(connection, in: paths.root).0 == 0, "SFTP survives the tab closing")
            await transport.shutdown()
        }

        @Test func failureIsReportedLikeATerminal() async throws {
            let (transport, paths) = Live.transport()
            defer { TransportPaths.remove(paths.root) }
            let connection = try await transport.openControlConnection(Live.request(user: "pw"), responder: ScriptedResponder())
            #expect(await connection.waitUntilReady() == .failed(.cancelled))
            await transport.shutdown()
        }
    }
}
