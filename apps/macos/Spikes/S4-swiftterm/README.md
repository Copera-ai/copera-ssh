# S4: SwiftTerm 1.99.6 + /usr/bin/ssh in a PTY

`./run.sh` builds (release, zero warnings in our code) and runs the self-tests against the
dev sshd (`pw@127.0.0.1:2222`). The app shows a window without activating; no synthetic events.
Env: `S4_MODE=resize|heavy|render|exit|all`, `S4_PTY=own|local`, `S4_METAL=0|1`,
`S4_CTTY=0` (spawn without the trampoline: shows the missing-SIGWINCH pitfall), `S4_SHOTS=<dir>`.

## Findings (2026-12-13, M-series, macOS 27, OpenSSH 10.3p1)

| Check | Result |
| --- | --- |
| Resize -> SIGWINCH -> remote | `stty size` 35x112 -> 45x147 after `setContentSize`; remote `trap WINCH` fires 12-39 ms after the resize |
| `yes \| head -n 2000000` (6 MB with CRLF) | 208-260 ms until parsed (CG and Metal, both PTY kinds); bare ssh to a pipe: 45-60 ms |
| `cat` 20 MB base64 | 207-370 ms (~80 MB/s); bare ssh: 86-131 ms |
| Metal | `try view.setUseMetal(true)` (off by default; `SWIFTTERM_METAL_LAYER=0` picks MTKView). No throughput difference: parse-bound, frames coalesced |
| Widths | CJK = 2, emoji = 2, ZWJ family = 1 cell of width 2, flag = 2, combining accent = 1 cell |
| Truecolor | `48;2;r;g;b` stored as `.trueColor`; gradient renders correctly |
| Mouse | remote `ESC[?1000h` -> `currentMouseMode == .vt200`; `?1003h` -> `.anyEvent`; DECRST -> `.off` |
| Scrollback | `TerminalOptions.scrollback = 5000` keeps 5000 + screen rows; `changeScrollback(1000)` trims to 1035 |
| Selection | `selectAll()` + `getSelection()` returns the buffer text |
| IME | `extension TerminalView: @MainActor NSTextInputClient`; marked text drawn as an overlay at the caret; Hangul composer built in |
| Exit | `exit 3` -> exit code 3 on the main actor (own: process source + waitpid after draining; local: `processTerminated`) |

## PTY: own wrapper (recommended) vs LocalProcessTerminalView

`LocalProcessTerminalView` works, but it hides the bytes (`dataReceived` is unavailable,
parsing runs on its IO thread), uses `forkpty` (child inherits every non-CLOEXEC fd), and
`environment: nil` silently builds an env from the app's. The own wrapper
(`PTYProcess.swift`) is a plain `TerminalView` + `openpty` + `posix_spawn`
(`SETSID | CLOEXEC_DEFAULT | SETSIGDEF | SETSIGMASK`), explicit env, a read source on a private
queue feeding `view.feedSender` (Sendable), and the exit code after the final drain.
Same speed in the tests.

Pitfall: on Darwin, opening the replica in a posix_spawn file action does not make it the
controlling tty, even with `POSIX_SPAWN_SETSID` (`tcgetpgrp` returns 0). ssh then never gets
SIGWINCH. Fix: a 10-line `S4PtyExec` trampoline (`ioctl(0, TIOCSCTTY)` + `execv`). Keep the
replica open in the parent until the spawn returns. If the last replica fd closes first, the
size resets to 0x0.
