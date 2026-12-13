Bundled `termio-pty` helper: makes the PTY replica the controlling terminal (`TIOCSCTTY`) and
execs ssh, which `posix_spawn` cannot do on Darwin (without it ssh never receives SIGWINCH).

The source lives in the TermioKit package: `Packages/TermioKit/Sources/termio-pty/main.swift`
(SwiftPM product `termio-pty`). The app must copy the built binary to
`Termio.app/Contents/Helpers/` and sign it (see `docs/transport.md`).
