# SSH transport and terminal (Phase 5, package side)

`SSHTransport` and `TerminalKit` in `apps/macos/Packages/TermioKit` implement the production
design from [spikes.md](spikes.md). This page lists the public API, where the code deviates from
the spikes, and what the app target must do to use it.

## Public API

| Type | Role |
| --- | --- |
| `OpenSSHTransport(helpers:knownHosts:paths:)` | One per app. Owns the askpass listener and the private `SSHAgent`. `connect(_:)` / `open(_:)` spawn ssh and return a session at once; `lock()` empties the agent; `shutdown()` ends every session, the agent and the listener |
| `ConnectionRequest` | The *effective* host config: host, port, username, vault `password`, `identity` (`SessionIdentity` cases `.key(any AgentIdentity)` / `.encrypted(passphrase:unlock:)`; the static factory `SessionIdentity.parsed(_ key: ParsedPrivateKey, passphrase:) throws` builds the right case — it is not a case, so don't `switch` on it), `startupCommand`, `legacyAlgorithms`, `keepalive`, `connectTimeout`, `terminal` (cols, rows, TERM), `multiplexing`, `keyLifetime`, `jumpHosts` (reserved, must be empty), `prompts` |
| `PromptResponder` | Implemented by the connecting screen. `respond(to: AuthPrompt) -> String?` (nil = cancel, ssh is terminated) and `confirmHostKey(UnknownHostKey) -> HostKeyDecision` (`.trustAndSave`, `.trustOnce`, `.reject`). Called off the main actor |
| `Session` (`OpenSSHSession`) | `PTYChannel` (`output` stream, `write`, `resize`) + `stage`, `stageUpdates()`, `logLines`, `logUpdates()`, `controlPath` (for SFTPKit), `disconnect()`, `waitUntilFinished()` (cancelling the waiting task disconnects) |
| `SessionStage` | `.resolving`, `.connecting(address:)`, `.hostKey(keyType:fingerprint:)`, `.authenticating(method:)`, `.authenticated`, `.shell`, `.failed(SSHFailure)`, `.closed(exitCode:)`; only moves forward |
| `SSHFailure` | `dns`, `refused`, `unreachable`, `timeout`, `authFailed(methods:)`, `hostKeyChanged(HostKeyChange)` (blocking; both fingerprints and the stored entry), `hostKeyRejected`, `negotiation(what:theirOffer:)` (`suggestsLegacyAlgorithms`), `closedByRemote`, `keepaliveTimeout`, `cancelled`, `setup`, `other(exitCode:lastLines:)`; `isTransient` drives auto-reconnect |
| `ControlConnection` | From `transport.openControlConnection(_ request:, responder:)`: the SFTP pane's own connection with no terminal (`ssh -N`, `RequestTTY=no`, `ControlMaster=yes`, `ControlPersist=no`, its own control socket independent of any tab). Same askpass/agent/known-hosts/stage/failure flow. `controlPath`, `destination` (`user@host`), `port`, `stage`, `stageUpdates()`, `logLines`, `logUpdates()`, `waitUntilReady()` (`.shell` once the socket accepts clients, else the final stage), `disconnect()`, `waitUntilFinished()`. Named "control" rather than "master" because of swiftlint `inclusive_language` |
| `PublicKeyFingerprint` | `sha256(of:)`, `md5(of:)`, `sha256(base64:)` for any public key blob, formatted like `ssh-keygen -l` |
| `KnownHostsStore` | `entries(host:port:)`, `save(_:)`, `remove(host:port:keyType:)`. `InMemoryKnownHostsStore` is the reference; the vault implements it later |
| `ReconnectPolicy` | Backoff (`delay(forAttempt:)`), `shouldReconnect(after:attempt:)`, `countdown(_:)` stream of seconds |
| `ConnectionController` | `@MainActor @Observable` view model for one tab: `stage`, `session`, `reconnectCountdown`, `logLines`, `connect()`, `reconnect()`, `cancelReconnect()`, `disconnect()`, `enableLegacyAlgorithmsAndRetry()`, `replaceHostKeyAndReconnect()`, `onSession`, `onLegacyAlgorithmsEnabled` |
| `SSHAgent` | The private agent (command mode + lifeline). `add(_:lifetime:)`, `remove(publicKeyBlob:)`, `removeAll()`, `stop()` |
| `HelperLocator` | Paths of `termio-askpass` and `termio-pty`; `.bundled()` = `<App>.app/Contents/Helpers` |
| `TerminalKit.TerminalSessionView` | AppKit view hosting SwiftTerm: `attach(session:)` (any `PTYChannel`), `apply(TerminalAppearance)` (theme from `TermioCore.TerminalTheme`, font, cursor, scrollback, bell, option-as-meta), copy/paste/select all/clear + context menu, `onTitleChange`, `onBell`, `onOutputFinished` |

Prompt flow: the vault password answers the first password prompt (and a keyboard-interactive
`Password:`) silently. A repeated prompt in the same ssh process is a retry
(`isRetry == true`): show "wrong password". Encrypted keys are decrypted in the app before ssh
starts: the vault passphrase is tried first, then `.passphrase(keyPath: nil, isRetry:)` up to
three times.

## Deviations from spikes.md

- **Multiplexing.** Terminal sessions default to `ControlMaster=yes`, `ControlPersist=no`
  (`Multiplexing.owner`): no background master outlives its tab, so `disconnect()` leaves no
  process. A second tab to the same server connects on its own. `.auto` (join a running master,
  no prompts) is available and tested; SFTPKit decides its own mode.
- **`Exit status -1`** in the log means the server never sent a status (the connection dropped);
  it is treated as no status, so the failure is classified (`closedByRemote`, `keepaliveTimeout`).
- **`Permission denied ()`**: after the last retry the server's method list may be empty;
  `authFailed(methods: [])` is valid.
- **Stage names** follow the requested API (`resolving` … `shell`) instead of the spike's
  `tcpConnected`/`sessionOpen`. The unknown-host question goes to `confirmHostKey`, not through the
  stage stream.
- **Encrypted keys** use the Keys module's `decrypt(passphrase:)` (bcrypt_pbkdf landed), not the
  `ssh-add -` fallback.
- **Public key file**: kept. `IdentitiesOnly=yes` + `IdentityFile=<session dir>/id.pub` is how ssh
  picks one agent key; without it ssh would offer every key in the agent. It is public data,
  written 0600 in the 0700 session directory and deleted with it.
- **Paths**: `$TMPDIR/termio/{a<pid>, g<pid>, s/<pid>-<8 hex>/, c/<16 hex>}` — the askpass and agent
  sockets carry the pid so two app instances (or test processes) don't collide. Fallback root
  `/tmp/termio-<uid>` when `$TMPDIR` is too long for the ControlPath.

## App integration checklist

1. **Bundle the helpers.** Build the SwiftPM products `termio-askpass` and `termio-pty` and copy
   them to `Termio.app/Contents/Helpers/` (XcodeGen: a dependency on the package products plus a
   "Copy Files" phase with destination `Wrapper`, subpath `Contents/Helpers`, *Code Sign On Copy*
   on). Both must be signed with the app's identity and hardened runtime for notarization; they
   need no entitlements.
2. **Create one transport** at launch:
   `OpenSSHTransport(helpers: .bundled(), knownHosts: <vault store>)`. Until the vault store
   exists, use `InMemoryKnownHostsStore`.
3. **Per tab**: build a `ConnectionRequest` from the resolved host (`ConfigResolver`), with the
   vault password and `try SessionIdentity.parsed(ParsedPrivateKey.parse(text), passphrase: vaultPassphrase)` (returns
   `.key` for an unencrypted key, `.encrypted` otherwise) for keys, and a `PromptResponder` owned by the connecting screen. Make a `ConnectionController`,
   call `connect()`, and in `onSession` call `terminalView.attach(session:)`. Pass the terminal's
   size in `request.terminal` (the view also reports it on attach).
4. **Connecting screen** renders `controller.stage`; implements `respond(to:)` (password,
   passphrase, keyboard-interactive, confirm, notice, generic) and `confirmHostKey(_:)` (Add and
   continue / Continue / Cancel). Hop to the main actor inside them.
5. **Error view** for `.failed`: "Show logs" = `controller.logLines`; `negotiation` → "Enable
   legacy algorithms for this host and retry" (`enableLegacyAlgorithmsAndRetry()`, persist the
   toggle in `onLegacyAlgorithmsEnabled`); `hostKeyChanged` → blocking sheet with both
   fingerprints and "Replace key and connect" (`replaceHostKeyAndReconnect()`).
6. **Reconnect bar**: `reconnectCountdown` (auto, transient failures only) and a "Reconnect"
   button (`reconnect()`); "Close" calls `disconnect()`.
7. **Stale files**: `OpenSSHTransport.init` calls `sweepStaleArtifacts()`, which removes askpass/agent
   sockets and session directories of dead app runs (their names carry the pid) and control
   sockets nobody listens on. It never signals a process. Call it again at any time.
8. **Lifecycle**: vault lock → `await transport.lock()`; app quit
   (`applicationShouldTerminate` → reply later) → `await transport.shutdown()`. If the app
   crashes, ssh gets SIGHUP from its PTY and the agent exits within 10 s via its lifeline.
9. **SFTP** (Phase 8): the SFTP pane owns a `ControlConnection`
   (`openControlConnection(request)`, then `waitUntilReady()`), shows its stage and failures like
   the connecting screen, and gives `controlPath`/`destination`/`port` to SFTPKit's
   `OpenSSHSubsystemChannel` with `sharing: .reuseExisting` (ControlMaster=no: no second auth).
   Closing the pane calls `disconnect()`, which removes the socket. A terminal tab's
   `session.controlPath` also works, but SFTP then dies with that tab.

## Tests

```sh
cd apps/macos/Packages/TermioKit
swift build && swift test --filter 'SSHTransportTests|TerminalKitTests'
docker compose -f deploy/compose.dev.yml up -d sshd sshd-legacy
TERMIO_LIVE_SSH=1 swift test --filter SSHTransportLiveTests
```

The live suite covers password, ed25519/RSA/ECDSA keys from memory, a passphrase key, two-step
keyboard-interactive, unknown host saved / trusted once / rejected, known host without a prompt,
changed host key, wrong password, cancel at a prompt, DNS failure, refused port, legacy host with
and without the toggle, the startup command running once, resize reaching `stty size`, joining
a control socket, standalone control connections (password and key) listing `/` over sftp
through the socket and leaving no process after `disconnect()`, a control connection surviving
the terminal tab closing, auto-reconnect after a remote drop, no processes or files left after
`disconnect()`/task cancellation/`shutdown()`, and `~/.ssh` untouched (no `/.ssh/` in the log,
unchanged atimes).
