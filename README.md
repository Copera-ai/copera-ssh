<div align="center">

# Copera SSH

**An open-source SSH client for macOS and Windows with end-to-end encrypted vaults you can self-host.**

[![macOS 26+](https://img.shields.io/badge/macOS-26%2B-1C86F6?logo=apple&logoColor=white)](#requirements)
[![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-arm64-1C86F6)](#requirements)
[![Windows 11](https://img.shields.io/badge/Windows-11%20x64-1C86F6)](#requirements)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](https://www.swift.org)
[![.NET 10](https://img.shields.io/badge/.NET-10-512BD4?logo=dotnet&logoColor=white)](https://dotnet.microsoft.com)
[![Latest release](https://img.shields.io/github/v/release/Copera-ai/copera-ssh?color=1C86F6&label=macOS)](https://github.com/Copera-ai/copera-ssh/releases/latest)
[![License: AGPL-3.0](https://img.shields.io/badge/license-AGPL--3.0-lightgrey)](LICENSE)

<img src="docs/images/vaults.png" alt="The vaults window: Hosts, Keychain and Known Hosts in the sidebar, groups Home Lab, Staging and Production, and a grid of hosts such as api-1, db-primary and bastion" width="100%">

</div>

Hosts, groups, keys and known hosts live in vaults: a personal vault for you, shared vaults for
your team. Vaults sync between your computers through a small API you can run yourself, and the
server only ever stores sealed blobs: it never sees a host name, a username, a password or a key.

## Download

### macOS

**[Download the latest release](https://github.com/Copera-ai/copera-ssh/releases/latest)**: open
the `.dmg` and drag Copera SSH to Applications.

- Signed with a Developer ID and notarized by Apple, so it opens without Gatekeeper warnings.
- Updates itself through [Sparkle](https://sparkle-project.org), checking every hour. Turn
  automatic checks off in Settings › Updates, or use Copera SSH › Check for Updates… at any time.

### Windows

**[Download Copera-SSH-Windows-Setup.exe](https://github.com/Copera-ai/copera-ssh/releases/download/windows-feed/Copera-SSH-Windows-Setup.exe)**
and open it. It installs for your user only, asks for no administrator rights and starts the app.

- Signed, so Windows can show who published it. While the app is new, SmartScreen may still ask
  before opening it.
- Updates itself: it looks for a new version every hour and installs it when you click "Restart to
  update" or close the app. Turn automatic checks off in Settings.
- Uninstall it in Settings › Apps. Your vaults stay on the PC.

Both apps come out together with the same version number, and every
[release](https://github.com/Copera-ai/copera-ssh/releases) has the files for both.

On both systems the app works without an account ("Local only"); sign in when you want sync and
sharing.

### Requirements

| System  | Needs                                                           |
| ------- | --------------------------------------------------------------- |
| macOS   | macOS 26 (Tahoe) or later on an Apple Silicon Mac (M1 or newer) |
| Windows | Windows 11 on a 64-bit Intel or AMD PC (x64)                    |

The first Windows version was tested on Windows Server 2025, which shares its base with Windows 11
24H2. It was not tested on Windows on Arm, and Windows 10 is not supported.

## Features

- **Hosts and groups.** Organize hosts in nested groups; settings (user, port, key, theme,
  startup command) are inherited from the group and overridden per host. Search with ⌘K (Ctrl+K).
- **Tabs and a real terminal.** Every connection opens in a tab with themes (Dracula, Nord,
  Solarized, Gruvbox, Tokyo Night, Catppuccin), your font and scrollback. Disconnected sessions
  offer a one-keystroke reconnect.
- **Built on OpenSSH (macOS).** Connections run through the system's `/usr/bin/ssh`, so ciphers, host key
  checks and agent behavior are the ones you already trust. Prompts for passwords, passphrases,
  keyboard-interactive and unknown host keys appear inside the tab.
- **Keychain.** Paste, import or generate SSH keys (Ed25519, ECDSA, RSA, PuTTY PPK import), with
  optional saved passphrases. Import `~/.ssh/known_hosts` on request.
- **SFTP.** A two-pane file browser: local ↔ remote, remote ↔ remote across hosts, drag and
  drop, a transfer queue with conflict handling.
- **End-to-end encrypted sync.** Each vault has its own key; items are sealed with AES-256-GCM
  before they leave your computer. New devices are approved from an existing one with a short security
  code, or with your recovery key.
- **Shared vaults.** Invite members as editors or viewers, verify them with a security code,
  remove them and rotate the vault key.

### What differs on Windows

|                        | macOS                | Windows                                                                                   |
| ---------------------- | -------------------- | ----------------------------------------------------------------------------------------- |
| SSH and SFTP           | The system's OpenSSH | [SSH.NET](https://github.com/sshnet/SSH.NET), inside the app: keys never leave its memory |
| Terminal               | SwiftTerm            | [xterm.js](https://xtermjs.org) in WebView2                                               |
| Device key             | Secure Enclave       | The PC's TPM; without a usable one, a key protected by your Windows account (DPAPI)       |
| Shortcuts in a session | ⌘                    | Ctrl+Shift, because Ctrl with a letter belongs to the shell                               |
| Updates                | Sparkle              | [Velopack](https://velopack.io)                                                           |

Vaults, encryption and the server are the same, so a Mac and a PC can share an account. Neither app
offers jump hosts, port forwarding or your own SSH agent yet, and the Windows app does not support SSH
certificates or FIDO keys. [`docs/windows.md`](docs/windows.md) has
the details and what is not proven yet.

### Known limits

- **Junctions on Windows servers.** The app treats a junction as a link when the server tells it apart from
  a folder, as OpenSSH for Windows 9.5 does. Another version may answer the same for both. Copying a
  folder from such a server then also copies what its junctions lead to, and merging into a folder can
  write through them. Deleting a folder first tries to remove the junction itself, on every server.
- **Screen readers on Windows.** Screen readers cannot read the text of the terminal yet.

## Screenshots

### macOS

<table>
  <tr>
    <td width="50%"><img src="docs/images/terminal.png" alt="A session tab with the Dracula theme showing uptime, ls, df and systemctl output on a demo server"></td>
    <td width="50%"><img src="docs/images/hostkey.png" alt="Connecting screen asking to trust a new ED25519 host key, with its SHA256 fingerprint and Close, Continue and Add and continue"></td>
  </tr>
  <tr>
    <td align="center"><sub>Sessions in tabs, with your terminal theme</sub></td>
    <td align="center"><sub>Connection steps and host-key checks</sub></td>
  </tr>
  <tr>
    <td><img src="docs/images/sftp.png" alt="SFTP with a local pane and a server pane side by side and a transfer queue with an upload, a folder download and a large upload in progress"></td>
    <td><img src="docs/images/keychain.png" alt="Keychain with three keys and the details of an ED25519 key: fingerprint, public key with Copy and Export"></td>
  </tr>
  <tr>
    <td align="center"><sub>SFTP: two panes, drag and drop, transfer queue</sub></td>
    <td align="center"><sub>Keys: import, generate, export the public key</sub></td>
  </tr>
  <tr>
    <td colspan="2" align="center"><img src="docs/images/sharing.png" width="50%" alt="Inviting someone to the Shared Infra vault: a six-digit security code to compare, with Codes match and Codes don't match"></td>
  </tr>
  <tr>
    <td colspan="2" align="center"><sub>Shared vaults: compare a security code before access is granted</sub></td>
  </tr>
</table>

### Windows

<table>
  <tr>
    <td width="50%"><img src="docs/images/windows-vaults.png" alt="The vaults window on Windows: Hosts, Keychain and Known Hosts in the sidebar, three groups and a grid of hosts"></td>
    <td width="50%"><img src="docs/images/windows-terminal.png" alt="A session tab on Windows with the output of uptime, ls, df and systemctl on a demo server"></td>
  </tr>
  <tr>
    <td align="center"><sub>Hosts and groups</sub></td>
    <td align="center"><sub>Sessions in tabs</sub></td>
  </tr>
  <tr>
    <td><img src="docs/images/windows-hostkey.png" alt="Connecting on Windows: a new ECDSA host key with its SHA256 fingerprint and Close, Continue and Add and continue"></td>
    <td><img src="docs/images/windows-sftp.png" alt="SFTP on Windows with this PC and a server side by side and two uploads in the transfer list"></td>
  </tr>
  <tr>
    <td align="center"><sub>Host-key checks</sub></td>
    <td align="center"><sub>SFTP with the transfer queue</sub></td>
  </tr>
  <tr>
    <td><img src="docs/images/windows-keychain.png" alt="Keychain on Windows with three keys and the details of an ED25519 key"></td>
    <td><img src="docs/images/windows-sharing.png" alt="Verifying a member of a shared vault on Windows: a six-digit security code to compare"></td>
  </tr>
  <tr>
    <td align="center"><sub>Keys</sub></td>
    <td align="center"><sub>Comparing a security code</sub></td>
  </tr>
</table>

## Security model

- The server stores ciphertext, public keys and metadata needed for sync (ids, vault names,
  membership, timestamps, sizes). Item contents, group structure, credentials and every vault key
  stay on your devices.
- Primitives: AES-256-GCM, HKDF-SHA256, P-256 ECDH, from the system (CryptoKit on macOS, .NET and CNG on
  Windows), with no third-party crypto for the vaults. Vault and
  item ids are bound into each blob, so the server can't move or swap items undetected.
- A vault key is accepted only when it was sealed by an identity you verified: yours, or the
  vault owner's after comparing the security code.
- Your sign-in password is separate from your keys. The recovery key is shown once; keep it safe.
- Plaintext secrets live in memory only; the local cache holds sealed blobs, and the device key
  sits in the Secure Enclave, or in the TPM of a PC that has one.

The normative spec, threat model and test vectors are in [`docs/E2E.md`](docs/E2E.md) and
[`docs/vectors/`](docs/vectors/).

## Self-hosting the server

The API (Fastify + MongoDB) and the account portal ship as Docker images. The production setup
(Docker Compose behind Caddy, a Cloudflare Tunnel, MongoDB with a replica set for transactions)
is documented step by step in [`docs/deploy.md`](docs/deploy.md); the API contract is in
[`docs/api.md`](docs/api.md).

## Build from source

### macOS app

Requirements: macOS 26+, Apple Silicon, Xcode 26+ and an Apple Development signing identity.

```sh
brew install xcodegen swiftlint
echo "<your team id>" > apps/macos/.team-id   # gitignored; or export TEAM_ID
```

| Command (in `apps/macos`) | What it does                                                                 |
| ------------------------- | ---------------------------------------------------------------------------- |
| `make gen`                | Generate the Xcode project from `project.yml` (the project is not committed) |
| `make build`              | Signed Debug build (arm64) into `build/DerivedData`                          |
| `make run`                | `make build`, then open the app                                              |
| `make test`               | Package tests (`swift test`) and the app-side logic tests                    |
| `make lint`               | `swiftlint lint --strict`                                                    |
| `make clean`              | Remove `build/`, the generated project and the package build                 |

Debug builds are signed too (keychain items survive rebuilds) and talk to the local API at
`http://127.0.0.1:3000/api`. The Makefile reads the team id and never prints it.

### Windows app

Requirements: the .NET SDK of `windows/global.json`. Windows is needed only for the window itself
(`CoperaSSH.App`); everything below it builds and tests on macOS too.

```sh
cd windows
dotnet test CoperaSSH.Portable.slnf            # all but the window; also on macOS
dotnet build CoperaSSH.slnx -p:Platform=x64    # everything; Windows only
dotnet run --project src/CoperaSSH.App -p:Platform=x64 -- --demo   # invented data, nothing is saved
```

### API and web portal

Requirements: Node 26 (`.nvmrc`), pnpm and Docker.

```sh
pnpm install
docker compose -f deploy/compose.dev.yml up -d   # MongoDB replica set on 127.0.0.1:27017
cp apps/api/.env.example apps/api/.env            # then fill in the dev values
pnpm dev                                          # API on :3000, portal on :8080
pnpm lint && pnpm type-check && pnpm test && pnpm build
```

## Project structure

```
apps/macos/          Mac app (Swift 6, SwiftUI + AppKit, XcodeGen)
  Termio/            Thin app target: windows, sessions, SFTP, account, settings, updates
  Packages/TermioKit Logic and tests: TermioCore, VaultCrypto, APIKit, SyncKit,
                     SSHTransport, SFTPKit, TerminalKit
  Branding/          DMG background renderer
  scripts/           release.sh, publish.sh, sparkle-tools.sh, sparkle-key.sh
windows/             Windows app (C#, .NET 10, WinUI 3)
  src/CoperaSSH.App  The window; every other project runs without it: Desktop (view models),
                     Core, Crypto, Keys, Api, Sync, Ssh, Sftp, Terminal, Updates, Platform.Windows
  tests/             One test project per module, plus local SSH servers for the live tests
  scripts/           build.ps1, pack.sh, sign.sh, publish.sh
apps/api/            API: accounts, devices, vaults, encrypted sync (Fastify + MongoDB)
apps/web/            Account portal (holds no keys)
packages/common/     Shared API contract (types + zod schemas)
brand/brand.json     Product name, bundle id and repo: the single brand source
deploy/              Compose files, Caddyfile, deploy script
docs/                API contract, encryption spec + vectors, design and deploy notes
```

## Releasing

Release notes for both apps are in [`CHANGELOG.md`](CHANGELOG.md).

### macOS

Releases are tagged `v<x.y.z>` and published as GitHub Releases. The build number is the commit
count, so it always grows.

```sh
cd apps/macos
make release VERSION=0.2.0 DRY_RUN=1   # local checks; stops before the first network call
make release VERSION=0.2.0             # notarized DMG + zip + checksums + signed appcast.xml in build/release/dist
make publish VERSION=0.2.0             # tag, push the tag and create the GitHub release
```

Every release carries the full Sparkle appcast as an asset, so the app's feed is always
`https://github.com/Copera-ai/copera-ssh/releases/latest/download/appcast.xml`. Release notes come
from `RELEASE_NOTES` (a Markdown file) or a `## 0.2.0` section in `CHANGELOG.md`.

One-time setup:

- A Developer ID signing identity for your team (Xcode's cloud-managed signing works).
- A notarytool keychain profile (`xcrun notarytool store-credentials <profile> ...`); the name
  comes from `NOTARY_PROFILE`, else `apps/macos/.notary-profile`, else `copera-notary`.
- The Sparkle EdDSA key: `make sparkle-key` creates it in the login keychain, writes the public key
  to `apps/macos/.sparkle-public-key` (gitignored, read by every build) and exports a backup of the
  private key. Without that key, installed copies can never verify a new update.

See [`apps/macos/scripts/release.sh`](apps/macos/scripts/release.sh) and
[`apps/macos/scripts/publish.sh`](apps/macos/scripts/publish.sh) for every step.

### Windows

A Windows release is built by GitHub Actions, then signed, packed and published from a Mac. Its files
live in one prerelease with the fixed tag `windows-feed`, which must never become "latest": the Mac app
reads its updates from there. The steps, the first release and how to withdraw a version are in
[`docs/windows-release.md`](docs/windows-release.md).

## Acknowledgements

- [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) for the terminal view.
- [GRDB](https://github.com/groue/GRDB.swift) for the local cache.
- [Sparkle](https://sparkle-project.org) for updates on macOS.
- [SSH.NET](https://github.com/sshnet/SSH.NET), [Bouncy Castle](https://www.bouncycastle.org/csharp/),
  [xterm.js](https://xtermjs.org) and [Velopack](https://velopack.io) for the Windows app. Every
  component and its licence is in [`windows/THIRD-PARTY-NOTICES.txt`](windows/THIRD-PARTY-NOTICES.txt).
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) and [SwiftLint](https://github.com/realm/SwiftLint).

## License

[AGPL-3.0](LICENSE) © Christian Curi
