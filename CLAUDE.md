# Copera SSH — guide for agents

Read [README.md](README.md) for what the product is. This file is how to work
on it. `AGENTS.md` is a symlink to this file (Codex and other agents). The
working plan is `docs/plan.md` (gitignored, local only).

## Layout

| Path               | What                                                                        |
| ------------------ | --------------------------------------------------------------------------- |
| `brand/brand.json` | Display name, slug, bundle id, URL scheme, repo: the single brand source    |
| `packages/common`  | `@termio/common`: API contract types + zod schemas (built with `tsc`)       |
| `apps/api`         | `@termio/api`: Fastify 5 + fastify-decorators + typegoose, zod env, pino    |
| `apps/web`         | `@termio/web`: account portal. Vite 8 + React 19 + Tailwind 4 + shadcn      |
| `apps/macos`       | Native app: XcodeGen, Swift 6, thin `Termio/` target + `Packages/TermioKit` |
| `deploy/`          | `compose.dev.yml` (local Mongo replica set; test sshd later)                |
| `docs/`            | `api.md` (contract), `E2E.md` + `vectors/` (crypto spec), `design.md`       |

`apps/macos` has no `package.json`; pnpm ignores it and it has its own
Makefile. TermioKit modules: `TermioCore`, `VaultCrypto`, `APIKit`,
`SyncKit` (GRDB), `SSHTransport`, `SFTPKit`, `TerminalKit` (SwiftTerm),
`UpdateKit`. They are all declared in `Package.swift` already: add files
inside your module's `Sources/<Module>` and `Tests/<Module>Tests`, do not
edit `Package.swift` unless a new dependency is truly required.

## Commands

```sh
source ~/.nvm/nvm.sh && nvm use      # Node 26 (.nvmrc); pnpm comes from packageManager
pnpm install
pnpm lint && pnpm type-check && pnpm test && pnpm build
pnpm -F @termio/api test             # one package
pnpm -F @termio/api exec vitest run src/modules/health   # one folder/file
pnpm dev                             # API :3000 + web :8080 (proxies /api)
docker compose -f deploy/compose.dev.yml up -d   # Mongo rs0 on 127.0.0.1:27017

cd apps/macos
make build      # xcodegen + signed Debug build (team from .team-id, masked)
make test       # swift test in Packages/TermioKit
make lint       # swiftlint --strict
make run        # quit the running copy, open the built one
```

## Ground rules

- **Contracts first.** `docs/api.md` + `packages/common/src/contracts` are
  the source of truth. Change both, rebuild common
  (`pnpm -F @termio/common build`), then update every client the change
  touches (web AND macOS `APIKit`).
- **Crypto spec first.** `docs/E2E.md` + `docs/vectors/` are normative; any
  change updates the spec and vectors before code.
- **Dependencies live in the catalogs** (`pnpm-workspace.yaml`). Apps
  reference `catalog:<group>`. Don't add packages casually: parallel agents
  must not fight over the lockfile.
- **Service modules** (API and web) re-export themselves as a namespace at the
  bottom of the file — `export * as AuthService from "./auth.service.js";` —
  and callers import it by name. Never `import * as AuthService from ...`.
- **Branding:** the product name comes from `brand/brand.json` (Makefile →
  `APP_NAME`/`BUNDLE_ID`; Vite `define` → `__BRAND__`; Swift reads
  `Bundle.main`). Never hard-code it in components or UI code. Protocol
  constants (crypto labels `termio/v1/...`, keychain services, the bundle id,
  the Sparkle account) are not branding and never change after release.
- **`.reference/` contains personal data** (real addresses, emails, names).
  It is gitignored. Never commit it, and never quote or copy any string from
  it into code, tests, fixtures, docs or commit messages. Use it for layout
  only. Before any push, grep the tree for its strings.
- **Legal:** copy the layout and interaction model of the reference app,
  never its assets: no logo, name, icons, illustrations, fonts or code. Do not
  unpack or read its app bundle. Icons: SF Symbols (macOS), lucide (web).
- **Secrets:** never print or commit them, nor the Apple team id
  (`apps/macos/.team-id`, gitignored), certificate names or Sparkle keys.
  Dev values in `apps/api/.env` (gitignored). Where every credential lives:
  `~/workspace/memories/termio/index.md` (pointers only, `infra-memory`
  skill).
- **Tests never touch the network.** Live/integration tests are gated by env
  vars. Key fixtures are generated during the test run, never real keys.
- **Commits:** only when the owner asks. Message = exact output of `ccm`
  (`git commit -m "$(ccm)"`), Conventional Commits, lowercase, ≤ 90 chars.
  No `Co-Authored-By` or any attribution trailer. husky runs biome +
  commitlint. No pushes, releases or deploys without the owner's go.
- Files ≤ 600 lines. Talk to the owner in pt-BR; code, comments, docs and
  commits in English.

## Verify before done

| Change      | Run                                                                                           |
| ----------- | --------------------------------------------------------------------------------------------- |
| any TS      | `pnpm lint && pnpm type-check`                                                                |
| common      | `pnpm -F @termio/common build` + type-check every consumer                                    |
| API         | `pnpm -F @termio/api test` (no network) + a live smoke against `compose.dev.yml` Mongo        |
| web         | `pnpm -F @termio/web build` + look at it in Chrome                                            |
| macOS       | `cd apps/macos && make build test lint`, then `make run` when behavior is user-visible        |
| crypto      | `make test` (VaultCrypto runs `docs/vectors/*.json`); vectors byte-identical unless versioned |
| deploy / CI | `actionlint .github/workflows/*.yml`, `docker compose -f deploy/compose.dev.yml config`       |
| any         | `git status` shows no `.reference/`, `.env`, `.team-id` or build output                       |

## Lessons

- **Mac and Windows always release together with the same version number**, even when one of them has no
  change, and every `v<x.y.z>` GitHub release has the files for both. Steps: `docs/windows-release.md`.
