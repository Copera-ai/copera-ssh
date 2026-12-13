# Phase 1 — transport spikes (results)

Run on 2026-12-13: macOS 27.0 (arm64), Swift 6.4.2, client `/usr/bin/ssh` **OpenSSH_10.3p1,
LibreSSL 3.3.6**, server Debian trixie **OpenSSH_10.0p2** in Docker (`deploy/dev-sshd/`). All code
is throwaway under `apps/macos/Spikes/`; `apps/macos/Spikes/run-all.sh` runs every spike
(`S6_BENCH=1` adds the 1 GB benchmark). Last full run: all seven PASS.

```sh
docker compose -f deploy/compose.dev.yml up -d --build sshd sshd-legacy
apps/macos/Spikes/run-all.sh
docker compose -f deploy/compose.dev.yml stop sshd sshd-legacy
```

| Spike | Verdict | The fact that matters most |
| --- | --- | --- |
| S1 askpass | PASS | Only the agent's `ssh-add -c` confirm sets `SSH_ASKPASS_PROMPT`. Host-key prompts, passwords, passphrases and keyboard-interactive all arrive **without a hint**, so they are classified by their text. Cancel does not abort ssh. |
| S2 agent | PASS | `ssh-add -` reads a private key from **stdin** on 10.3. Speaking the agent protocol from Swift also works, and that is the production path. |
| S3 known hosts | PASS | The per-session temp file works. A changed key fails before auth with exit 255 and a fixed stderr text. |
| S4 SwiftTerm | PASS | Use our own `openpty` + `posix_spawn` wrapper. It needs a tiny `TIOCSCTTY` trampoline, or SIGWINCH never reaches ssh. Metal changes nothing. |
| S5 stages | PASS | `-v -E` + `LocalCommand` give clean stages. A ControlMaster **mux client never runs LocalCommand**. |
| S6 SFTP | PASS | Our pipelined v3 client does 430/445 MB/s (up/down), about 2× `/usr/bin/sftp`. The mux needs no second auth. |
| S7 legacy | PASS | Five `+` options connect. The failure line names exactly what is missing. |
| S8 libssh2 | not run | Not needed: S1, S2 and S6 all have a working path. |

**Gate decision: proceed with the OpenSSH transport.** The reasons are at the end.

---

## Rules every ssh invocation must follow (found across the spikes)

1. **`-F none` alone does not isolate us from `~/.ssh`.** Without an `IdentityFile`, ssh still
   probes the default identities `~/.ssh/id_*` (it reads their public halves). This happens even
   with `PubkeyAuthentication=no`, as `-v` shows. Always pass either
   `-o IdentityFile=none` or an explicit `-o IdentitiesOnly=yes -o IdentityFile=<pub>` (an explicit
   file replaces the defaults). Also pass `-o UserKnownHostsFile=<ours>` and
   `-o GlobalKnownHostsFile=/dev/null`.
2. **The first value wins.** For `-o` options *and* `-p`, ssh keeps the first value it sees. Build
   the argument list once, from the most specific setting to the least. Never append an
   "override" at the end.
3. **Explicit environment only.** Pass `PATH=/usr/bin:/bin:/usr/sbin:/sbin`, `HOME`, `USER`,
   `LANG`, `TERM`, `SSH_ASKPASS`, `SSH_ASKPASS_REQUIRE=force`, `TERMIO_ASKPASS_SOCK` and
   `TERMIO_ASKPASS_TOKEN`. Leave out `SSH_AUTH_SOCK`, `DISPLAY` and `SHELL`: `LocalCommand` then
   runs through `/bin/sh`.
4. **Unix socket paths have a 104-byte limit.** `$TMPDIR` is 49 characters. ssh adds 17 more
   while it binds a ControlPath. See S6 for the path scheme.
5. **sshd 10.x `PerSourcePenalties`.** Repeated failed logins block the whole source address for
   a while; on Docker that is every client. Real servers do this too. When the app sees the same
   host fail fast, the UI should say "server is rate-limiting" and not report a wrong password.
   The dev sshd sets `PerSourcePenalties no` so tests stay deterministic.

---

## S1 — askpass round trip — PASS

`apps/macos/Spikes/S1-askpass/` contains:
- `termio-askpass`, the helper.
- `askpass-host`, which plays the app: it owns the socket, spawns ssh and answers from a rules
  file. S3, S5 and S7 reuse it.

`./run.sh` runs 13 checks.

### Prompts seen from OpenSSH 10.3 (`SSH_ASKPASS_PROMPT` in brackets)

| Situation | argv[1] | hint |
| --- | --- | --- |
| Password | `pw@127.0.0.1's password: ` | unset |
| Keyboard-interactive (PAM) | `(kbd@127.0.0.1) Password: ` then `(kbd@127.0.0.1) Verification code: ` (two separate helper runs) | unset |
| Key passphrase (`-i file`) | `Enter passphrase for key '/path/k': ` | unset |
| Passphrase in `ssh-add` (stdin key) | `Enter passphrase for (stdin): ` | unset |
| Unknown host key | `The authenticity of host '[127.0.0.1]:2222 ([127.0.0.1]:2222)' can't be established.\nED25519 key fingerprint is: SHA256:….\nThis key is not known by any other names.\nAre you sure you want to continue connecting (yes/no/[fingerprint])? ` | **unset** |
| Agent confirm (`ssh-add -c` key) | `Allow use of key s1c?\nKey fingerprint SHA256:….` (run by the **agent**, not by ssh) | `confirm` |
| FIDO touch notice (not testable here) | `Confirm user presence for key …` | `none` (upstream `readpass.c`) |

### Behaviour

- **Host-key prompt.** The reply `yes` accepts the key. The key's own fingerprint string is also
  accepted. `no` or a cancel gives `Host key verification failed.` and exit 255.
- **Wrong password.** ssh asks again with the *identical* prompt, after stderr prints
  `Permission denied, please try again.` and the server waits about 2.7 s. After
  `NumberOfPasswordPrompts` (3) wrong answers: `Permission denied (…).` and exit 255.
  Keyboard-interactive restarts the whole round (Password, then Verification code) on a failure.
- **Cancel (helper exits 1).** ssh treats it as an empty answer and **asks again** (3 times for a
  password, 3 rounds for kbd-interactive) before giving up. A cancelled passphrase only skips that
  key, and auth moves on to the next method.
- **Prompt timing.** The first prompt arrives about 35 ms after spawn on localhost. The helper adds
  no measurable latency.

### Classify by text (first match wins; `hint == "confirm"` beats all of these)

1. `continue connecting (yes/no` → **hostKeyUnknown**. Parse `(\S+) key fingerprint is: (SHA256:\S+)` and `authenticity of host '([^']+)'`.
2. `^Enter passphrase for (key '(.+)'|\(stdin\))` → **passphrase**.
3. `^\((.+)@(.+)\) (.*)$` → **keyboardInteractive** (name = the part after the parenthesis).
4. `'s password: $` → **password**.
5. Anything else → **generic** (free-text field with the raw prompt).

A prompt that repeats within one ssh process is a **retry**. The app then discards the stored
answer and shows "wrong password".

### Production design (SSHTransport, AskpassHelper)

- **Bundled helper:** `Termio.app/Contents/Helpers/termio-askpass` (Swift, no dependencies, about
  40 lines like `Sources/termio-askpass/main.swift`). ssh runs it via `SSH_ASKPASS` with
  `SSH_ASKPASS_REQUIRE=force`.
- **Wire format:** one JSON line each way over `AF_UNIX`/`SOCK_STREAM`, one exchange per connection.
  - Request:
    ```
    {"v":1,"token":"<64 hex>","prompt":"<argv[1]>","hint":"confirm"|"none"|null,"parentPID":<ppid>,"event":null|"authenticated"}
    ```
  - Response: `{"reply":"<text>"}`, or `{"reply":null}` for cancel. On cancel the helper exits 1.
    Otherwise it prints the reply followed by `\n` and exits 0. The helper never logs replies.
- **One listener for the whole app.** `AskpassServer` lives in an `actor` with a socket accept
  loop on a background thread. Each session gets its own random 32-byte token
  (`TERMIO_ASKPASS_TOKEN`), and the token maps to the session.
  - The server checks `getpeereid` uid == our uid, then compares the token in constant time.
  - The socket goes in a 0700 directory under `$TMPDIR` (short name, e.g. `$TMPDIR/termio/a`).
- **Session API:**
  ```swift
  enum AuthPrompt { case hostKeyUnknown(host: String, keyType: String, fingerprint: String)
                    case password(user: String, host: String, isRetry: Bool)
                    case passphrase(keyPath: String?, isRetry: Bool)
                    case keyboardInteractive(name: String, prompt: String, isRetry: Bool)
                    case confirm(text: String), notice(text: String), generic(String) }
  protocol PromptResponder: Sendable { func answer(_ p: AuthPrompt) async -> String? }   // nil = cancel
  ```
  The vault answers the first `password`/`passphrase` silently. A retry, or a missing secret,
  goes to the UI.
- **When the user cancels, the app sends SIGTERM to ssh.** It does not rely on exit 1 from the
  helper, because ssh would ask again. Keep `NumberOfPasswordPrompts` at its default of 3, so the
  user can retype a password without a reconnect.

---

## S2 — vault key into a private agent, nothing on disk — PASS

`apps/macos/Spikes/S2-agent/` contains a Swift agent-protocol client, an `openssh-key-v1` parser
and `run.sh` (48 checks).

### `ssh-add -` from stdin works on 10.3

Upstream `ssh-add.c` `add_file()` maps `-` to `STDIN_FILENO` and skips the permission check; the
man page simply doesn't document it. It worked for ed25519, RSA-4096 and ECDSA-P256, and each key
then logged in with:

```
-o IdentityAgent=<sock> -o IdentitiesOnly=yes -o IdentityFile=<pub>
```

The passphrase key was unlocked through askpass with the prompt `Enter passphrase for (stdin): `.
While `ssh-add` waited, `lsof` showed fd 0 as a PIPE and no regular file.

### Agent protocol from Swift works (production path)

Frames are `u32 len | u8 type | body`.

| Message | Body |
| --- | --- |
| ADD_IDENTITY (17) | `string keytype`, key fields, `string comment` |
| ADD_ID_CONSTRAINED (25) | same as 17, then `u8 1, u32 seconds` (lifetime) |
| REMOVE_IDENTITY (18) | `string pubblob` |
| REMOVE_ALL (19) | (empty) |
| REQUEST_IDENTITIES (11) | reply 12 |

The agent answers SUCCESS (6) or FAILURE (5). Key fields by key type:

| Key type | Fields |
| --- | --- |
| ed25519 | `string pk(32)`, `string sk(64 = seed‖pk)` |
| RSA | `mpint n, e, d, iqmp, p, q` |
| ECDSA | `string "nistp256"`, `string Q(65)`, `mpint d` |

Fingerprints match `ssh-keygen -l`.

**Decrypting passphrase keys in the app needs `bcrypt_pbkdf`** (Blowfish, about 250 lines plus
tables) followed by aes256-ctr from CommonCrypto. Estimate: 1–2 days, in Phase 6. Until then,
`ssh-add -` with askpass covers encrypted keys.

### Removal, lifetime and lifecycle

- `ssh-add -D`, REMOVE_ALL, `-t 2` and the lifetime constraint all work. After the lifetime, the
  agent lists nothing and signing fails.
- **An agent started with `-D` survives the app being SIGKILLed.** It becomes an orphan (ppid 1)
  and its socket stays. SIGTERM unlinks the socket; SIGKILL leaves it stale, and the next bind then
  fails with `Address already in use`.
- **Fix: start the agent in command mode with a lifeline pipe.**
  ```sh
  ssh-agent -a SOCK /bin/sh -c 'echo $SSH_AGENT_PID; exec cat'
  ```
  The app holds the write end of `cat`'s stdin. When the app dies, `cat` exits. The agent notices
  that its child exited (it checks every 10 s) and removes its socket. Measured: gone 10 s after
  the app was SIGKILLed.
  - The write end must be close-on-exec, so ssh children never inherit it.
- `ssh-add` looks for `(stdin)-cert.pub` in its working directory, so run it in a private one.

### Production design (`SSHTransport.AgentManager`)

```swift
actor SSHAgent {
  func start() async throws -> String                  // socket path
  func add(_ key: OpenSSHPrivateKey, lifetime: Duration?) async throws  // ADD_ID_CONSTRAINED
  func remove(publicKey: Data) async throws
  func removeAll() async throws
  func stop() async                                     // REMOVE_ALL, SIGTERM, close lifeline
}
```

- **Startup:** one agent per app run. `start()` deletes any stale socket, then spawns
  `/usr/bin/ssh-agent -a <short path>` in command mode with the lifeline pipe.
- **Adding keys:** keys are added on demand when a session needs them, with a lifetime (default
  none, configurable).
- **Teardown:** `removeAll()` on vault lock, `stop()` on quit.
- **Sessions** pass `-o IdentityAgent=<sock> -o IdentitiesOnly=yes -o IdentityFile=<pub>`. The
  `.pub` file is public data, written 0600 in the session's temp dir.
- **Fallback for encrypted keys** until bcrypt_pbkdf lands: pipe the vault blob to
  `ssh-add -` with the askpass environment.
- **In-process agent** (our own socket server signing with CryptoKit): not needed now. We would
  own RSA signing ourselves. Keep it as an option for per-use confirmation later.

---

## S3 — own known-hosts store — PASS

`apps/macos/Spikes/S3-known-hosts/run.sh` runs 11 checks against a throwaway sshd on `:2224`,
whose host keys it rotates.

- **Unknown key.** The prompt arrives through askpass. On "yes", ssh appends exactly one plain
  line, `[127.0.0.1]:2224 ssh-ed25519 AAAA…`, given `HashKnownHosts=no` (the default under
  `-F none`), and prints `Warning: Permanently added '[127.0.0.1]:2224' (ED25519) to the list of
  known hosts.` (to the `-E` log when one is set).
- **"Continue without saving"** means accept, then throw away the temp file. The next session asks
  again.
- **Known key rendered from the store:** no prompt. Hashed `|1|` entries also match.
  - **Bare `host` entries match any port.** ssh logs `checking without port identifier` and
    `found matching key w/out port`. Always render `[host]:port` for port ≠ 22, so one host's
    keys never vouch for another port.
- **Changed key** (rotated on the server, old line in the file):
  - No prompt and no auth attempt. Exit 255.
  - stderr (or the `-E` log) carries the fixed banner below, with the fingerprint replaced by
    `<fp>`; the full text is in `apps/macos/Spikes/S3-known-hosts/changed-key-stderr.txt`.
  - **Old fingerprint:** from our store. **New fingerprint:** parse the `SHA256:` line after
    `key sent by the remote host is`. **Key type:** parse `Offending (\S+) key in`.
  ```
  WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!
  The fingerprint for the ED25519 key sent by the remote host is
  SHA256:<fp>.
  Offending ED25519 key in /tmp/…/session_kh:1
  Host key for [127.0.0.1]:2224 has changed and you have requested strict checking.
  Host key verification failed.
  ```
- **`KnownHostsCommand` works too.** It is called twice: once as `[127.0.0.1]:2224 2224 NONE NONE`
  (to order host-key algorithms), then as `… ssh-ed25519 SHA256:…`. When it prints the store's
  lines, no file is needed.
  - However, ssh still *appends* newly accepted keys to `UserKnownHostsFile`. It also needs a
    helper round trip on every connect, and it puts a second, unrelated code path into
    `%`-token quoting.
  - **The temp file is simpler; use it.**

### Production design (`SSHTransport.KnownHostsSession`)

For each session:
1. Render the store's entries for `[host]:port` and its aliases (plain lines) into
   `<session dir>/known_hosts` (0600, dir 0700).
2. Pass `-o UserKnownHostsFile=<that> -o GlobalKnownHostsFile=/dev/null
   -o StrictHostKeyChecking=ask -o HashKnownHosts=no -o UpdateHostKeys=no`.
3. On `hostKeyUnknown`, show the dialog: "Add and continue" answers `yes` and marks the session
   `persistOnSuccess`; "Continue" answers `yes` too; "Cancel" sends SIGTERM to ssh.
4. After the stage reaches `authenticated`, diff the file against what was rendered. If
   `persistOnSuccess` is set, persist the new lines.
5. Delete the directory when the session ends.

Changed key: exit 255 plus the `REMOTE HOST IDENTIFICATION HAS CHANGED` marker in the log gives
`.hostKeyChanged(host, keyType, old, new)`. That is a blocking sheet with both fingerprints and
"Replace key and connect", which rewrites the store entry and reconnects. Never auto-replace.

---

## S4 — SwiftTerm 1.99.6 + PTY under Swift 6 — PASS

`apps/macos/Spikes/S4-swiftterm/` is an AppKit app driven by environment variables
(`S4_MODE`, `S4_PTY=own|local`, `S4_METAL=0|1`). It has no synthetic input and does not activate
itself; windows were captured with `screencapture -l`. Details and the full table are in its
`README.md`. `run.sh` runs 4 configurations, all PASS, with zero warnings in our code.

- **Own wrapper beats `LocalProcessTerminalView`.**
  - The own wrapper is `openpty` + `posix_spawn` (`SETSID|CLOEXEC_DEFAULT|SETSIGDEF`) with an
    explicit environment, a read source on a private queue that feeds `view.feedSender`
    (Sendable), and the exit code delivered after the final drain.
  - `LocalProcessTerminalView` hides the bytes (no logging or tee), uses `forkpty` (the child
    inherits every fd that isn't close-on-exec), and `environment: nil` silently copies the app's
    environment.
- **Pitfall:** on Darwin, a `posix_spawn` child does not get the replica as its *controlling*
  tty, even with SETSID. ssh then never receives SIGWINCH. The fix is a 10-line trampoline
  (`ioctl(0, TIOCSCTTY)`, then `execv`). Keep the replica open in the parent until the spawn
  returns.
- **Resize:** remote `stty size` went from 35x112 to 45x147. The remote `trap WINCH` fired
  12–39 ms after `setContentSize`.
- **Heavy output.**

  | Workload | Time with SwiftTerm | Bare ssh to a pipe |
  | --- | --- | --- |
  | `yes \| head -n 2000000` (6 MB) | 208–260 ms | 45–60 ms |
  | `cat` of 20 MB base64 | 207–370 ms (about 80 MB/s) | 86–131 ms |

  Metal on or off makes no difference: the cost is parsing, and frames are coalesced. Metal is
  enabled with `try view.setUseMetal(true)` and is off by default. Leave it off in v1 and expose
  it as a setting later.
- **Rendering and input:**
  - **Character widths:** CJK and emoji take 2 cells; a ZWJ sequence takes 1 cell of width 2;
    combining marks stay in their cell.
  - **Truecolor:** stored and rendered.
  - **Mouse modes:** `ESC[?1000h` gives `.vt200`, `?1003h` gives `.anyEvent`, and DECRST turns it
    `.off`.
  - **Scrollback:** `TerminalOptions.scrollback`, and `changeScrollback(n)` at runtime.
  - **Selection:** `selectAll()` and `getSelection()`.
  - **IME:** `TerminalView` implements `NSTextInputClient` and draws marked text at the caret.
    This was checked by reading the code; no events were sent.
  - **Palette and font:** the Dracula palette goes through `installColors`; the font is a
    property.
  - **Exit code:** delivered correctly (`exit 3` gives 3).
  - **Typing text:** `send(txt:)`.
- **Swift 6 isolation:**
  - `TerminalViewDelegate` is `@MainActor`.
  - `LocalProcessDelegate` is not, and conforming a main-actor class to it fails to compile.
  - The clean pattern is to capture only `view.feedSender` in background closures (never the
    view) and to hop exit or state changes with `Task { @MainActor in … }`.
  - Wrap a `Mutex` in a final class to capture it.

### Production design (`TerminalKit`)

`TerminalSessionView` runs on the main actor. It owns a `TerminalView`, acts as its delegate, and
talks to a Sendable transport:

```swift
protocol TerminalTransport: Sendable {
  func start(cols: Int, rows: Int, output: @escaping @Sendable (UnsafeRawBufferPointer) -> Void,
             exit: @escaping @Sendable (Int32?) -> Void) throws
  func write(_ bytes: [UInt8]); func resize(cols: Int, rows: Int); func terminate()
}
```

- **First implementation:** `SSHProcessTransport` = `PTYProcess` + a bundled
  `termio-pty-exec` trampoline + `/usr/bin/ssh`.
- **Output** is fed through `feedSender` and never touches the main actor. A tee can feed
  "Show logs" or session recording.
- **Input and resize:** the delegate's `send` calls `write`, and `sizeChanged` calls `resize`.
- SwiftTerm stays inside TerminalKit. A future libssh2 transport implements the same protocol.

---

## S5 — stage detection, "authenticated" signal, startup command — PASS

`apps/macos/Spikes/S5-stages/run.sh` runs 16 checks against a throwaway sshd on `:2225`, which it
pauses.

**Signal:** `-o PermitLocalCommand=yes -o "LocalCommand=<helper> --event authenticated"`.
- It runs after auth, before the shell. ssh passes its environment to it, so the helper finds
  the socket and token, and the event arrives exactly once.
- Then the app typed `echo STARTUP-$((6*7)); exit 7\n` into the PTY: it ran once, and ssh exited
  with 7.
- Typed text sits in the tty buffer until the shell reads it, so it is echoed before the first
  prompt. For a cleaner look, wait for the first output after the event, as the reference app
  does.

**Log:** `-v -E <path>` sends *all* log output (including `Warning: Permanently added`) to the
file. A FIFO works too: the app reads it, so nothing lands on disk. Only the tty notices
`Connection to X closed.` and `… closed by remote host.` still go to stderr, which is the PTY.

**Stage markers, in order** (`debug1:` prefix):

| Stage | Log line |
| --- | --- |
| connecting | `Connecting to H [IP] port P.` |
| tcpConnected | `Connection established.` |
| banner | `Remote protocol version 2.0, remote software version …` |
| hostKey | `Server host key: <type> SHA256:…`, then `Host '…' is known and matches` or `Permanently added` |
| authenticating | `Authentications that can continue: <methods>` / `Next authentication method: <m>` |
| authenticated | `Authenticated to H ([IP]:P) using "<method>".` (the LocalCommand event arrives right after) |
| sessionOpen | `Entering interactive session.` |
| ended | `Exit status N` |

**Failures** (ssh exits 255 in every case; the last log/stderr line says why):

| Class | Line |
| --- | --- |
| dnsFailure | `ssh: Could not resolve hostname X: nodename nor servname provided, or not known` |
| connectionRefused | `ssh: connect to host X port P: Connection refused` |
| timeout | `Connection timed out during banner exchange` / `connect to host … Operation timed out` (`ConnectTimeout=3` gave up after 5 s; the server was frozen with `docker pause`) |
| authFailed | `X: Permission denied (<methods>).` (cancel looks the same) |
| hostKeyChanged | `REMOTE HOST IDENTIFICATION HAS CHANGED` … `Host key verification failed.` |
| hostKeyRejected | `Host key verification failed.` without the banner |
| negotiation | `Unable to negotiate with X port P: no matching <what> found. Their offer: …` (S7) |
| closedByRemote | stderr `Connection to X closed by remote host.`, no `Exit status` in the log |
| keepaliveTimeout | `Timeout, server X not responding.` (`ServerAliveInterval=2`, `CountMax=2`: detected 8 s after the pause started, which was 2 s into the session) |

A remote `exit 255` is told apart from an ssh failure by `Exit status 255` in the log.

**Mux clients never run LocalCommand.** A second tab to the same host attaches to the existing
ControlMaster: no prompts, no event, and the log shows `auto-mux: Trying existing master`. Treat
that line as `authenticated`.

### Production design (stage and failure state machine)

```swift
enum SessionStage { case starting, connecting, tcpConnected, hostKey, authenticating(method: String),
                    authenticated, sessionOpen, ended(exitStatus: Int32) }
enum SessionFailure: Error { case dnsFailure, connectionRefused, timeout, authFailed(methods: [String]),
                    hostKeyChanged(keyType: String, newFingerprint: String), hostKeyRejected,
                    negotiation(what: String, theirOffer: [String]), closedByRemote, keepaliveTimeout,
                    cancelled, unknown(lastLines: [String]) }
```

- **Reading the log:** a line reader on the `-E` FIFO advances the stage, and the stage only moves
  forward. Askpass events feed prompts. The LocalCommand event (or the mux marker) sets
  `authenticated`.
- **Startup command:** typed once, after `authenticated` and the first output byte.
- **On process exit:** take the exit code plus the last about 50 log lines and the PTY tail. If
  the status is 255 and the log has no `Exit status`, map it to `SessionFailure` with the table
  above. Otherwise the session ends with the remote's status.
- **Options for every session:** `-v -E <fifo> -o ConnectTimeout=15 -o ServerAliveInterval=30
  -o ServerAliveCountMax=3`. The log ring buffer also backs "Show logs".

---

## S6 — SFTP over the control socket — PASS

`apps/macos/Spikes/S6-sftp/` holds a Swift SFTP v3 client: an actor channel, pipelined
transfers, and zero warnings. `run.sh` runs the functional test with a 64 MiB SHA-256 round trip;
`S6_BENCH=1` adds the 1 GiB benchmark.

- **No second auth.** `ssh -o ControlPath=… -s <host> sftp` over a running master: the logging
  askpass ran once per master. `-O check` works.
- **Standalone.** SFTP with no master (`ControlMaster=auto -o ControlPersist=60`) creates one
  through the same askpass flow, with 1 prompt. A terminal opened later reuses it with no prompt.
- **Operations.** All work: INIT/VERSION, REALPATH, OPENDIR/READDIR/CLOSE, STAT/LSTAT,
  OPEN/READ/WRITE/CLOSE, MKDIR, RMDIR, REMOVE, RENAME, `posix-rename@openssh.com`, SETSTAT
  (chmod), SYMLINK/READLINK, `copy-data`. SHA-256 matches locally and against the server's
  `sha256sum`.
- **Throughput, 1 GiB, MB/s (up / down):**

  | Client | Up MB/s | Down MB/s |
  | --- | --- | --- |
  | ours 1 × 32K | 119 | 125 |
  | ours 16 × 32K | 301 | 367 |
  | ours 64 × 32K | 322 | 345 |
  | **ours 16 × 255K** (`limits` max) | **430** | **445** |
  | `/usr/bin/sftp` | 219 | 196 |
  | `scp` | 216 | 211 |

- **The master dies mid-transfer.**
  - **The tab's ssh is killed** while ControlPersist is on: the master has already forked into
    the background, so the transfer completes.
  - **`-O stop`:** the transfer finishes, then the master exits. A stopped master closes its
    socket, so `-O exit` can't reach it any more; kill it by pid.
  - **`-O exit`, SIGTERM to the master, or ControlPersist=no with the tab killed:** the pipe hits
    EOF, ssh exits 255, and every pending request fails as `connectionClosed`.
- **ControlPath.** When binding, ssh appends 17 characters to the path, so the path itself must
  stay under about 86 characters.
  - `$TMPDIR/termio/%C` is too long and fails *after* auth. Application Support is too long.
  - **Use `$TMPDIR/termio/c/<16 hex of SHA-256(user@host:port|jump chain)>`** (about 72
    characters). The directory is per-user and 0700.
  - Fallback: `/tmp/termio-<uid>/%C`, after checking the owner, mode 0700 and that it is not a
    symlink.
- **Server extensions offered:** `posix-rename`, `statvfs`, `fstatvfs`, `hardlink`, `fsync`,
  `lsetstat`, `limits` (256 KiB packets, 261120-byte reads and writes, 20475 handles),
  `expand-path`, `copy-data`, `home-directory`, `users-groups-by-id`.
  - **Use:** `limits` (chunk size), `posix-rename` (plain v3 RENAME fails if the target exists),
    `statvfs` (free space), `copy-data` (server-side duplicate), `home-directory` / `expand-path`
    (`~`), `users-groups-by-id` (owner names), `fsync` after uploads.
  - OpenSSH's SYMLINK takes its arguments in the reverse of the spec's order.

### Production design (`SFTPKit`)

- **Process:** `SFTPProcess` spawns `ssh <session options> -o ControlMaster=auto
  -o ControlPersist=60 -o ControlPath=<above> -s <host> sftp` with `posix_spawn`. Only stdin,
  stdout and stderr are inherited, and SIGPIPE is ignored.
  - A reader thread frames packets (`u32 len | u8 type | u32 id | …`).
  - A serial queue does the writes.
- **`actor SFTPChannel`:** holds `nextID` and `[UInt32: CheckedContinuation]`.
  - A request registers its continuation inside `withCheckedThrowingContinuation` (which runs on
    the actor), then writes.
  - Replies are delivered by a Task started inside the actor.
  - Encode and decode are `nonisolated`.
- **Transfers:** a task group keeps N requests in flight. The default is 16 × `limits.maxRead`
  (64 × 32K without `limits`). Downloads `pwrite` each reply at its offset and re-request short
  reads. Uploads `fsync`.
- **API:**
  ```swift
  actor SFTPClient {
    func list(_ path: String) async throws -> [SFTPEntry]
    func stat(_ path: String) async throws -> SFTPAttributes
    func download(_ remote: String, to local: URL, progress: @Sendable (Int64) -> Void) -> TransferTask
    func upload(_ local: URL, to remote: String, progress: @Sendable (Int64) -> Void) -> TransferTask
    func rename(_ from: String, _ to: String) async throws   // posix-rename when offered
    func chmod(_ path: String, _ mode: UInt32) async throws; func mkdir(_:) async throws; func remove(_:) async throws
  }
  ```
  `TransferTask` can be cancelled; cancelling closes the handle.
- **Errors:** SFTP status codes map to
  `SFTPError.noSuchFile/.permissionDenied/.failure(msg)/.unsupported/.connectionLost(exit, stderr)`.
  `connectionLost` offers "Reconnect", which re-runs the S1 auth flow.

---

## S7 — legacy server — PASS

`apps/macos/Spikes/S7-legacy/run.sh` runs 7 checks against `sshd-legacy` on `:2223`. That server
offers only `ssh-rsa`, `diffie-hellman-group14-sha1`, `aes128-cbc` and `hmac-sha1`. The client
(10.3) still compiles all four in (`ssh -Q`).

- **Default options fail one step at a time** (exit 255). Each failure line names exactly the
  missing piece:
  1. `Unable to negotiate with 127.0.0.1 port 2223: no matching key exchange method found. Their offer: diffie-hellman-group14-sha1,…`
  2. With the kex option added: `… no matching host key type found. Their offer: ssh-rsa`
  3. Then: `… no matching cipher found. Their offer: aes128-cbc`

  `hmac-sha1` is still in the client's default MACs.
- **These options connect:**
  ```
  -o KexAlgorithms=+diffie-hellman-group14-sha1 -o HostKeyAlgorithms=+ssh-rsa
  -o PubkeyAcceptedAlgorithms=+ssh-rsa -o Ciphers=+aes128-cbc -o MACs=+hmac-sha1
  ```
  - **Password login** worked; the log shows `kex: algorithm: diffie-hellman-group14-sha1`,
    `host key algorithm: ssh-rsa`, `aes128-cbc MAC: hmac-sha1`.
  - **RSA key without `PubkeyAcceptedAlgorithms=+ssh-rsa`:** the log shows `send_pubkey_test: no
    mutual signature algorithm`, then `Permission denied`. With it, the login succeeds (SHA-1
    signature).
- **The same options are harmless on a modern server:** `+` only appends, and
  `mlkem768x25519-sha256` is still chosen.

**Recommendation: a per-host "Legacy algorithms" toggle (off by default), offered from the
failure.** When the log has `Unable to negotiate … Their offer: X` (or `no mutual signature
algorithm`), the error view says which algorithm the server wants and offers "Enable legacy
algorithms for this host and retry". That button sets the toggle, which adds all five options
(only `+` entries, and only algorithms that `ssh -Q` lists).

Don't apply them automatically: an active attacker could fake a legacy-only offer to force a
downgrade. The user's explicit, per-host opt-in is the guard. It's also one click, and it only
happens once per host.

---

## S8 — libssh2 — not run

Its condition is not met: S1, S2 and S6 each have a working path. No build was attempted.

---

## Gate decision: proceed with the OpenSSH transport

Every mechanism in plan §4.2 works on OpenSSH 10.3p1:
- prompts through askpass with no PTY scraping;
- vault keys reach a private agent without touching disk;
- our own known-hosts store, with changed keys detected before auth;
- SwiftTerm with a clean Swift 6 pattern;
- deterministic stages and failure classes from `-v -E` + LocalCommand;
- an SFTP client that is about 2× faster than `/usr/bin/sftp` over the mux;
- legacy servers via explicit options.

libssh2 stays the documented fallback behind `Transport`; it is not needed for v1.

### Where the spikes refine or contradict plan §4.2 / §10

1. The plan says to classify by `SSH_ASKPASS_PROMPT` "wherever possible". In practice it is
   only set for agent confirm (`confirm`) and FIDO notices (`none`). **Host-key, password,
   passphrase and kbd-interactive prompts are classified by text** (S1 table).
2. **`-F none` is not enough isolation.** Add `-o IdentityFile=none` (or an explicit
   `IdentityFile` + `IdentitiesOnly`) and `GlobalKnownHostsFile=/dev/null`. Remember that options
   are first-wins.
3. **Cancel must send SIGTERM to ssh.** ssh re-asks after a failed askpass.
4. **The private agent must not be started with `-D`:** it outlives a crashed app. Use command
   mode with a lifeline pipe (S2). Adding keys from memory works both ways; production uses the
   agent protocol, with `ssh-add -` as the fallback for encrypted keys.
5. **Spawning ssh in a PTY needs a `TIOCSCTTY` trampoline helper** (S4), the second bundled
   helper next to askpass.
6. **"Authenticated" for tabs that join an existing ControlMaster** comes from
   `auto-mux: Trying existing master`, not from LocalCommand (S5).
7. **ControlPath:** `$TMPDIR/termio/c/<16-hex hash>`, not `%C` (S6).
8. **Known hosts:** always render `[host]:port` for port ≠ 22. A bare `host` line matches every
   port.

---

## App integration

The production transport is implemented (`SSHTransport`, `TerminalKit`, helpers `termio-askpass`
and `termio-pty`). What the app target must do — bundle and sign both helpers in
`Contents/Helpers`, create one `OpenSSHTransport`, drive each tab with a `ConnectionController`,
implement `PromptResponder` in the connecting screen, call `lock()`/`shutdown()` — is listed in
[transport.md](transport.md#app-integration-checklist), together with the deviations from the
designs above.
