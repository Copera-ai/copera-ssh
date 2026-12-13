import SSHTransport
import Testing

@Suite struct ConnectionTrackTests {
    @Test func startsOnConnectNode() {
        let track = ConnectionTrack(stage: nil, showsHostKeyStep: false, waitingForUser: false)
        #expect(track.nodes.map(\.step) == [.connect, .shell])
        #expect(track.nodes.map(\.state) == [.active, .pending])
        #expect(track.fill == 0)
        #expect(!track.failed)
    }

    @Test func hostKeyNodeAppearsAndTakesOverWhileAuthenticating() {
        let track = ConnectionTrack(stage: .authenticating(method: "password"), showsHostKeyStep: true, waitingForUser: false)
        #expect(track.nodes.map(\.step) == [.connect, .hostKey, .shell])
        #expect(track.nodes.map(\.state) == [.done, .active, .pending])
        #expect(track.fill == 0.5)
    }

    @Test func promptMarksActiveNodeAsWaiting() {
        let track = ConnectionTrack(stage: .hostKey(keyType: "ED25519", fingerprint: "SHA256:x"), showsHostKeyStep: true, waitingForUser: true)
        #expect(track.nodes[1].waitsForUser)
        #expect(!track.nodes[0].waitsForUser)
    }

    @Test func shellCompletesTrack() {
        let track = ConnectionTrack(stage: .shell, showsHostKeyStep: false, waitingForUser: false)
        #expect(track.nodes.allSatisfy { $0.state == .done })
        #expect(track.fill == 1)
    }

    @Test func failureTurnsEverythingRed() {
        let track = ConnectionTrack(stage: .failed(.timeout), showsHostKeyStep: true, waitingForUser: false)
        #expect(track.failed)
        #expect(track.nodes.allSatisfy { $0.state == .failed })
        #expect(track.fill == 1)
    }
}

@Suite struct SessionStateMappingTests {
    @Test func beforeFirstShell() {
        #expect(SessionStateMapping.state(stage: .resolving, hadShell: false, problem: false) == .connecting)
        #expect(SessionStateMapping.state(stage: .failed(.timeout), hadShell: false, problem: false) == .failed)
        #expect(SessionStateMapping.state(stage: nil, hadShell: false, problem: true) == .failed)
    }

    @Test func afterShell() {
        #expect(SessionStateMapping.state(stage: .shell, hadShell: true, problem: false) == .connected)
        #expect(SessionStateMapping.state(stage: .failed(.closedByRemote), hadShell: true, problem: false) == .disconnected)
        #expect(SessionStateMapping.state(stage: .connecting(address: nil), hadShell: true, problem: false) == .disconnected)
    }

    @Test func toastOnlyAfterShellWhileNotConnected() {
        #expect(!SessionStateMapping.showsToast(stage: .failed(.timeout), hadShell: false))
        #expect(SessionStateMapping.showsToast(stage: .failed(.timeout), hadShell: true))
        #expect(!SessionStateMapping.showsToast(stage: .shell, hadShell: true))
        #expect(!SessionStateMapping.showsToast(stage: .closed(exitCode: 0), hadShell: true))
    }
}
