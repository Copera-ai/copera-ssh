import Darwin
import Foundation
@testable import SSHTransport
import Testing

/// Process and filesystem hygiene with real ssh. Nested in the serialized live suite: tests share
/// the dev sshd's `authorized_keys`, so nothing may run in parallel.
extension SSHTransportLiveTests {
    @Suite struct Hygiene {
        /// Processes whose command line mentions `needle` (pgrep -f).
        func processes(matching needle: String) -> [String] {
            let (_, out) = Spawner.run("/usr/bin/pgrep", ["-fl", needle])
            return out.split(separator: "\n").map(String.init)
        }

        @Test func disconnectLeavesNoProcessesOrFiles() async throws {
            let store = try await Live.trustedStore()
            let (transport, paths) = Live.transport(store: store)
            defer { TransportPaths.remove(paths.root) }
            let key = try SSHPrivateKey.generate(.ed25519)
            try Live.authorize([key.authorizedKeysLine])
            let session = try await transport.open(Live.request(user: "key", identity: .key(key)))
            #expect(await session.waitForStage { $0 == .shell })
            let pid = try #require(session.processID)
            let agentPIDs = await transport.agent.processIDs
            // The control master socket is up for SFTP.
            let control = try #require(session.controlPath)
            let (check, _) = Spawner.run("/usr/bin/ssh", ["-F", "none", "-o", "ControlPath=\(control)", "-O", "check", "key@127.0.0.1"])
            #expect(check == 0)
            #expect(!processes(matching: paths.root).isEmpty)

            await session.disconnect()
            #expect(session.stage == .closed(exitCode: nil) || session.stage.isFinal)
            #expect(!TestSupport.processExists(pid))
            #expect(access(control, F_OK) != 0)
            await transport.shutdown()
            #expect(await TestSupport.eventually { processes(matching: paths.root).isEmpty }, "\(processes(matching: paths.root))")
            #expect(!TestSupport.processExists(agentPIDs.lifeline))
            let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: paths.root + "/s")) ?? []
            #expect(leftovers.isEmpty, "session directories are deleted")
        }

        @Test func cancellingTheWaitingTaskDisconnects() async throws {
            let (transport, paths) = Live.transport()
            defer { TransportPaths.remove(paths.root) }
            let session = try await transport.open(Live.request(user: "pw", password: Live.password))
            #expect(await session.waitForStage { $0 == .shell })
            let pid = try #require(session.processID)
            let waiter = Task { await session.waitUntilFinished() }
            try await Task.sleep(for: .milliseconds(200))
            waiter.cancel()
            _ = await waiter.value
            #expect(await TestSupport.eventually { session.stage.isFinal && !TestSupport.processExists(pid) })
            #expect(transport.liveSessions.isEmpty)
            await transport.shutdown()
            #expect(await TestSupport.eventually { processes(matching: paths.root).isEmpty })
        }

        @Test func shutdownEndsEverySession() async throws {
            let (transport, paths) = Live.transport()
            defer { TransportPaths.remove(paths.root) }
            var pids: [pid_t] = []
            for _ in 0 ..< 2 {
                let session = try await transport.open(Live.request(user: "pw", password: Live.password))
                #expect(await session.waitForStage { $0 == .shell })
                pids.append(try #require(session.processID))
            }
            await transport.shutdown()
            #expect(pids.allSatisfy { !TestSupport.processExists($0) })
            #expect(await TestSupport.eventually { processes(matching: paths.root).isEmpty })
        }

        @Test func userSSHDirectoryIsNeverTouched() async throws {
            let home = NSHomeDirectory() + "/.ssh"
            let names = ["", "/config", "/known_hosts", "/id_ed25519", "/id_ed25519.pub", "/id_rsa", "/id_rsa.pub", "/id_ecdsa", "/id_ecdsa.pub"]
            // stat only (never list or read): access times before and after.
            func times() -> [String: Int] {
                var result: [String: Int] = [:]
                for name in names {
                    var info = stat()
                    if stat(home + name, &info) == 0 { result[name] = info.st_atimespec.tv_sec * 1_000_000_000 + info.st_atimespec.tv_nsec }
                }
                return result
            }
            let before = times()
            let key = try SSHPrivateKey.generate(.ed25519)
            try Live.authorize([key.authorizedKeysLine])
            let (transport, paths) = Live.transport()
            defer { TransportPaths.remove(paths.root) }
            let requests = [
                Live.request(user: "pw", password: Live.password, startup: "exit"),
                Live.request(user: "key", identity: .key(key), startup: "exit"),
            ]
            for request in requests {
                let session = try await transport.open(request)
                #expect(await session.waitUntilFinished() == .closed(exitCode: 0))
                #expect(!session.logLines.contains { $0.contains("/.ssh/") }, "ssh mentioned ~/.ssh in its log")
            }
            await transport.shutdown()
            #expect(times() == before)
        }

        @MainActor @Test func controllerReconnectsAfterARemoteDrop() async throws {
            let (transport, paths) = Live.transport()
            defer { TransportPaths.remove(paths.root) }
            let policy = ReconnectPolicy(initialDelay: .seconds(1), maxAttempts: 1)
            let controller = ConnectionController(transport: transport, request: Live.request(user: "pw", password: Live.password), policy: policy)
            controller.connect()
            #expect(await mainEventually { controller.stage == .shell })
            let first = try #require(controller.session)
            // Kill the server side of this login: ssh ends with 255 and no exit status.
            first.write(Array("kill -9 $PPID\n".utf8))
            #expect(await mainEventually { controller.reconnectCountdown != nil }, "\(String(describing: controller.stage)) \(controller.logLines.suffix(6))")
            #expect(await mainEventually(timeout: .seconds(10)) { controller.session !== first && controller.stage == .shell })
            #expect(controller.attempt == 0, "reset after the new session authenticated")
            await controller.disconnect()
            await transport.shutdown()
        }

        @MainActor func mainEventually(timeout: Duration = .seconds(10), _ condition: @MainActor () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + timeout
            while ContinuousClock.now < deadline {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return condition()
        }
    }
}
