Bundled `termio-askpass` helper: forwards OpenSSH askpass prompts (and the `LocalCommand`
"authenticated" event) to the app over a Unix socket, authenticated by a per-session token.

The source lives in the TermioKit package so it builds and is tested with it:
`Packages/TermioKit/Sources/termio-askpass/main.swift` (SwiftPM product `termio-askpass`).
The app must copy the built binary to `Termio.app/Contents/Helpers/` and sign it
(see `docs/transport.md`, "App integration checklist").
