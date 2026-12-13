#if DEBUG
import Foundation
import SSHTransport
import TermioCore

/// Live-test commands (real ssh against the dev sshd in `deploy/compose.dev.yml`), so a whole
/// session can be driven without synthetic mouse or keyboard events:
///
///     devhost <label> <port> <user> [password]   host on 127.0.0.1 in the current vault
///     devkey <host label> <key label>             assign a vault key to a host
///     answer <text>        answer the selected tab's (or connecting SFTP pane's) pending prompt (password, code, passphrase)
///     answersave <text>    same, with "Save password to host" ticked
///     trust save|once|reject   answer the unknown-host-key question
///     send <text>          type text + Return into the selected tab's terminal
///     action startover|legacy|replacekey|reconnect|close   press a connecting-screen button
///     username <name>      Continue & Save on the missing-username form
///     pubkey <key label> <path>   write the key's public line to a file (to authorize it on the dev sshd)
///     quick <text>         quick connect, e.g. `quick ssh pw@127.0.0.1 -p 2222`
///
/// Passwords given here end up in the unified log: use dev credentials only.
extension DebugChannelNSView {
    // A flat command table reads best as one switch; it is DEBUG-only test plumbing.
    // swiftlint:disable:next cyclomatic_complexity
    func runLive(_ verb: String, _ arg: String, model: AppModel) -> Bool {
        let words = arg.split(separator: " ").map(String.init)
        let manager = model.seams.sessionContent as? SessionManager
        var runtime: SessionRuntime? {
            guard case let .session(id) = model.tabs.selection else { return nil }
            return manager?.runtimes[id]
        }
        // The selected session tab's prompts, or the SFTP pane that is connecting.
        var broker: PromptBroker? {
            if model.tabs.selection == .sftp, let content = model.seams.sftpContent as? SFTPContent {
                return [content.workspace.right, content.workspace.left].compactMap(\.connector).first?.broker
            }
            return runtime?.broker
        }
        switch verb {
        case "devhost":
            guard words.count >= 3, let port = Int(words[1]) else { return true }
            let host = Host(
                vaultID: model.store.currentVaultID, address: "127.0.0.1", label: words[0], port: port,
                username: words[2] == "_" ? nil : words[2], password: words.count > 3 ? words[3] : nil
            )
            Task { await model.store.save(.host(host)) }
        case "devkey":
            let snapshot = model.snapshot
            let keyLabel = words.dropFirst().joined(separator: " ")
            guard words.count >= 2, var host = snapshot.hosts.values.first(where: { $0.displayName == words[0] }),
                  let key = snapshot.keys.values.first(where: { $0.label == keyLabel }) else { return true }
            host.keyID = key.id
            Task { await model.store.save(.host(host)) }
        case "pubkey":
            // The label may contain spaces: the path is the last word.
            guard let path = words.last, words.count >= 2 else { return true }
            let label = words.dropLast().joined(separator: " ")
            guard let key = model.snapshot.keys.values.first(where: { $0.label == label }) else { return true }
            try? (key.publicKey + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        case "quick": model.quickConnect(arg)
        case "answer": broker?.answer(arg)
        case "answersave": broker?.answer(arg, savePassword: true)
        case "trust":
            let decisions: [String: HostKeyDecision] = ["save": .trustAndSave, "once": .trustOnce, "reject": .reject]
            if let decision = decisions[arg] { broker?.decide(decision) }
        case "send": runtime?.terminal.send(text: arg + "\r")
        case "username": runtime?.provideUsername(arg, save: true)
        case "action":
            switch arg {
            case "startover": runtime?.start()
            case "legacy": runtime?.enableLegacyAndRetry()
            case "replacekey": runtime?.replaceHostKeyAndReconnect()
            case "reconnect": runtime?.reconnect()
            case "close": if case let .session(id) = model.tabs.selection { model.closeTab(id) }
            default: break
            }
        default:
            return false
        }
        return true
    }
}
#endif
