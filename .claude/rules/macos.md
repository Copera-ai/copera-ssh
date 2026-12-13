---

paths:

- "apps/macos/**"

---

# macOS rules (apps/macos)

- XcodeGen: edit `project.yml`, never the generated project; `make gen`
  after adding files. `APP_NAME` / `BUNDLE_ID` come from `brand/brand.json`
  through the Makefile; Swift reads the name from `Bundle.main`
  (`AppBrand.displayName()`).
- Swift 6 strict concurrency, macOS 26, arm64. Closures called off the main
  thread (`Process` handlers, sockets, XPC, NSWorkspace) must be `@Sendable`:
  a MainActor-inheriting handler crashes at runtime.
- Thin app target (`Termio/`); all logic and tests in `Packages/TermioKit`,
  one module per capability. Add files only inside your module; every module
  is already declared in `Package.swift`. SwiftTerm stays inside
  `TerminalKit`, GRDB inside `SyncKit`.
- Swift Testing only. Live tests (real sshd, real API) are gated by env vars.
  Models mirror `packages/common` by hand; decode enums leniently (unknown
  value → default) so a new server value never breaks a list.
- Not sandboxed, hardened runtime on. Child processes get an explicit `PATH`
  (GUI apps don't inherit the login shell's). SSH runs as `/usr/bin/ssh -F
  none` with explicit `-o` options (plan §4.2).
- Plaintext secrets live in memory only; the GRDB cache stores sealed blobs.
  MK in the keychain (`AfterFirstUnlockThisDeviceOnly`), device key in the
  Secure Enclave.
- Verify: `make build test lint` (signed Debug, output masked), then
  `make run` for user-visible changes. Files ≤ 600 lines (split as
  `Type+Feature.swift`). Never print `.team-id`.
- Releases only when the owner asks (Phase 9: Sparkle, notarized DMG).
