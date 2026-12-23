# Copera SSH design language

Layout and interaction follow the plan (`docs/plan.md` §7–§8, local only).
Everything visual is our own: no assets, icons, fonts or copy from any other
product. Icons are SF Symbols (macOS) and lucide (web); the UI font is the
system font. Dark theme only in v1.

## Brand

The display name comes from `brand/brand.json`; never hard-code it. Swift reads
it with `AppBrand.displayName()`.

## Tokens (macOS: `apps/macos/Termio/Design/DesignTokens.swift`)

### Colour (`Palette`)

| Token                    | Hex       | Use                                                  |
| ------------------------ | --------- | ---------------------------------------------------- |
| `sessionShell`           | `#141525` | Session / connecting screen background               |
| `chrome`                 | `#141825` | Tab bar (title bar)                                  |
| `base`                   | `#1B1C2C` | Content area, panel body, lists                      |
| `surface`                | `#222635` | Sidebar, header strips, panel cards, menus, modals   |
| `card`                   | `#242535` | Grid cards                                           |
| `hover`                  | `#2C2F40` | Card / row hover, disabled button fill               |
| `selected`               | `#36394B` | Selected sidebar item, active session tab            |
| `searchFill`             | `#36394D` | Search / quick-connect field                         |
| `secondaryButton`        | `#343746` | Secondary buttons on `surface`                       |
| `secondaryButtonOnShell` | `#26293A` | Secondary buttons on `sessionShell`                  |
| `tabActive`/`tabInactive`| `#272B38` / `#1F202D` | Home tabs                                |
| `inputBorder`            | `#393C4B` | 1 pt field outline                                   |
| `divider`                | `#2E2F3E` | Panel header and section lines                       |
| `muted`                  | `#505367` | Pending step, scrollbar, neutral fills               |
| `chip`                   | `#505368` | Tag chips                                            |
| `textSecondary`          | `#898E9D` | Subtitles, dimmed tabs, captions                     |
| `textPlaceholder`        | `#535668` | Empty fields in panels                               |
| `textDisabled`           | `#575A6B` | Disabled labels                                      |
| `accent`/`accentHover`   | `#1C86F6` / `#59A3F9` | Primary buttons, selection outline, focus |
| `link`                   | `#2790FF` | Breadcrumb links, "Create …" rows                    |
| `success`/`successFill`  | `#1CAC5C` / `#182E2E` | Connecting session tab                    |
| `danger`                 | `#E54457` | Remove buttons, failed track, disconnected dot       |
| `tileHost`/`tileGroup`/`tileKey` | `#0B4A72` / `#094468` / `#0C4063` | Entity icon tiles  |

### Type (`Typo`, system font)

| Style                     | Size / weight        |
| ------------------------- | -------------------- |
| body, inputs              | 14 regular           |
| card title, nav, tabs     | 14 medium            |
| buttons                   | 14 semibold          |
| card subtitle             | 11.5 regular         |
| caption                   | 12 regular           |
| section / panel title     | 15 bold              |
| empty-state title         | 17 semibold          |
| dialog heading            | 18 bold              |

### Shape and spacing (`Metrics`, `Radius`)

| What                         | Value                                     |
| ---------------------------- | ----------------------------------------- |
| Window default / minimum     | 1280 × 800 / 960 × 560                    |
| Tab bar / tab height         | 50 / 30, tabs start at x = 82, 6 gap      |
| Home tab active / inactive   | 139 / 80 wide                             |
| Session tab active / inactive| 240 / 180 wide                            |
| Sidebar                      | 184 wide, items 36 high on a 44 pitch     |
| Header strip / toolbar only  | 101 / 56 high                             |
| Card                         | 60 high, radius 12, tile 40 (radius 10)   |
| Grid                         | columns ≥ 300 pt, 11 × 13 gaps, 31 margin |
| Details panel                | 340 wide, header 58, cards radius 12, 20 padding, 16 margins |
| Controls                     | 36 high, radius 8; small 30; fields gap 10 |
| Menu rows                    | 40 high, popover radius 10                |
| Modal                        | 500 wide, radius 16, header 75            |

Motion: panel slide 250 ms, tab resize 150 ms, view cross-fades ~180 ms.

## Component inventory (`apps/macos/Termio`)

| Component                         | File                              |
| --------------------------------- | --------------------------------- |
| `IconTile`, `AppButtonStyle`, `IconButton`, `SectionTitle`, `EmptyStateView`, `MenuRow`, `popoverSurface` | `Design/Components.swift` |
| Tab bar, home tabs, vault-switcher chevron | `TabBar/TabBarView.swift`  |
| Session tab (states, context menu) | `TabBar/SessionTabView.swift`    |
| In-window menus (anchor preference), vault switcher | `App/RootView.swift` |
| Sidebar, split button, view/sort controls | `Vaults/VaultsView.swift`  |
| Search / quick-connect strip      | `Vaults/HostsHeaderStrip.swift`   |
| `ItemCard`, responsive `CardGrid` | `Vaults/ItemCard.swift`           |
| Hosts grid, breadcrumb, Create-host empty state | `Vaults/HostsContent.swift` |
| Context menus (host, group, key, known host) | `Vaults/ContextMenus.swift` |
| Tag filter (rename / delete)      | `Vaults/TagFilterPopover.swift`   |
| Keychain, Known Hosts             | `Vaults/KeychainViews.swift`      |
| Panel scaffold, save indicator, vault selector | `Details/DetailsPanel.swift` |
| Fields: input, picker row, type-ahead, chips, theme thumbnail | `Details/Fields.swift` |
| Host / Group details              | `Details/HostDetailsForm.swift`, `Details/GroupDetailsForm.swift` |
| Sub-panels (key picker, theme list, new key), key details | `Details/SubPanels.swift` |
| Confirm modal                     | `Modals/ConfirmModal.swift`       |
| New-tab page, fallback session placeholder | `Session/NewTabPage.swift`, `Session/ConnectingPlaceholder.swift` |
| Session tab: connecting column, then terminal + toast | `Connect/SessionScreen.swift` |
| Connecting column states (prompt, missing username, failure + log, changed host key, legacy offer) | `Connect/ConnectingScreen.swift` |
| Shared connection pieces: `ConnectionHeader`, `ConnectionTrackView`, `ConnectionLogCard`, `ConnectionMessage`, `FingerprintText` (also used by the SFTP pane) | `Connect/ConnectionComponents.swift` |
| `PromptCard` (unknown host key, password + Save password to host, passphrase, keyboard-interactive, confirm, notice) | `Connect/PromptCard.swift` |
| Disconnected toast (countdown ring, Reconnect ↵, Close terminal, X) | `Connect/DisconnectedToast.swift` |
| Settings window (Terminal: font, size, default theme, scrollback, keepalive; Account: devices + revoke, approve a new device, new recovery key, sign out; Updates: automatic checks, Check Now, version + build) | `Settings/SettingsView.swift`, `Settings/TerminalPreferences.swift`, `Settings/AccountSettingsPane.swift`, `Updates/UpdatesSettingsPane.swift` |
| Account gate (full window: loading, welcome with Local only, sign in / register, recovery key show + re-type, approve this Mac with SAS or recovery key) | `Account/AccountGateView.swift`, `Account/AccountSetupScreens.swift`, `Account/AccountComponents.swift` |
| Account sheets (approve a device: incoming → code → approved/denied; notice toast; unsynced sign-out alert) | `Account/AccountSheets.swift` |
| Sharing (vault switcher: New shared vault…, incoming invitations; Members: roles, key status, invite, remove, leave; invitation code comparison for owner and invitee; orphaned changes Copy to…/Discard) | `Sharing/`, `TabBar/VaultSwitcherMenu.swift` |
| Vault banners (rotate now, waiting for new key, view only, refused changes, save errors) and the sidebar sync footer | `Vaults/VaultBanners.swift`, `Vaults/SyncStatusFooter.swift` |

App-side logic that needs no UI lives in `Termio/Logic/` (imports only Foundation, TermioCore,
SSHTransport, SFTPKit, APIKit, SyncKit) and is tested by the hostless `TermioLogicTests` target (`TermioTests/`,
run by `make test` after the package tests). The SSH helpers `termio-askpass` and `termio-pty`
are built from the package sources as Xcode tool targets and copied, signed with the app's
identity and hardened runtime, into `Contents/Helpers` (`project.yml`).

Package logic lives in `TermioCore`: models and item JSON (`Models.swift`,
`ItemDocument.swift`), `ConfigResolver`, `HostQuery` (listing, search, sort,
subtitles), `QuickConnectTarget`, `TerminalTheme` (+ catalog: Dracula default,
Nord, Solarized Dark/Light, Gruvbox Dark, Tokyo Night, Catppuccin Mocha),
`SessionTabs` (tab state), `VaultStore` (main-actor façade with debounced
auto-save) and `VaultRepository`.

## Seams for later phases

| Phase | Seam | Where |
| ----- | ---- | ----- |
| 5 | Done: `SessionManager` implements both session seams. One `SessionRuntime` per tab holds the `ConnectionPlan` (host → groups → defaults, `Logic/ConnectionPlan.swift`), a `PromptBroker` (the transport's `PromptResponder`), a `ConnectionDriving` (`ConnectionController`, or a fake in DEBUG) and a `TerminalSessionView` that survives tab switches and reconnects. `AppServices` owns the one `OpenSSHTransport` (helpers in `Contents/Helpers`), the vault-backed `VaultKnownHostsStore` and `TerminalPreferences`; quitting shuts the transport down. Stage → tab state in `Logic/SessionStateMapping.swift`; a clean `exit` closes the tab. | `Termio/Connect/`, `App/AppServices.swift`, `App/Seams+Live.swift` |
| 6 | Done: `KeyForms` implements `KeyFormProviding` — New Key (`Paste | Import | Generate`, keys stored as OpenSSH text + authorized_keys line, passphrase saved only on request), key details (fingerprint, copy/export public key, add/change/remove passphrase), and Known Hosts › Import, which parses `~/.ssh/known_hosts` only on click and imports only after a confirm listing the entries (`Logic/KnownHostsFile.swift`). | `Termio/Keychain/`, `Logic/KeyImport.swift`, `Logic/KeyErrorText.swift` |
| 7 | Done: `AccountModel` (@MainActor @Observable) wraps SyncKit's `AccountSession` (`APIClient(.fromBundle())`, keychain token + key stores) and mirrors pairing/invitation flows into plain state; `restore()` runs on launch. `VaultStore` reads through `RoutingVaultRepository`: the in-memory vaults in Local only mode, `session.repository` once `.ready` (a swap emits a vault-less change). "Sign in to sync" from Local only moves the local personal vault into the account's personal vault (`Logic/LocalVaultMigration.swift`, ids kept). `TermioAPIBaseURL` comes from `TERMIO_API_BASE_URL` (Debug `http://127.0.0.1:3000/api`, Release the public API). Without a provisioning profile (no application identifier) the keychain items go to the login keychain instead of the data-protection keychain. | `Termio/Account/`, `Termio/Sharing/`, `Logic/RoutingVaultRepository.swift`, `Logic/AccountCopy.swift` |
| 8 | Done: `SFTPContent` (`content(hosts:)`, `open(host:)` for Connect ▸ with SFTP) keeps an `SFTPWorkspace` alive across tab switches: two panes over SFTPKit's `BrowserModel`, each remote pane owning a `ControlConnection` (same prompt UI as the session tab), Actions/row/empty-area menus, drag and drop, transfer panel with conflict prompt. Every pair of panes copies (upload, download, server → server on one or two hosts, local → local through a client-less queue); finished rows report skipped symlinks. | `Termio/SFTP/`, `Logic/SFTPFormat.swift`, `Logic/SFTPPaneLogic.swift` |
| 9 | Done: Sparkle updater (see Updates and releases below), Settings › Updates, app menu "Check for Updates…". | `Termio/Updates/`, `scripts/`, `Branding/` |

## Updates and releases

- **Feed.** Sparkle 2 reads `SUFeedURL = https://github.com/<repo>/releases/latest/download/appcast.xml`
  (`<repo>` from `brand/brand.json`), so the repo must be public. Every release carries the full
  appcast. `SUEnableAutomaticChecks` on, `SUScheduledCheckInterval` 3600 (hourly); `Updater`
  adds one background check ~30 s after launch.
- **Key.** EdDSA private key in the login keychain, account `termio` (protocol constant), backup
  `~/Desktop/termio-sparkle.key` for the vault. The public key lives in the gitignored
  `apps/macos/.sparkle-public-key`; `make build` and `scripts/release.sh` pass it as the
  `SPARKLE_PUBLIC_KEY` build setting (`SUPublicEDKey`). Without it the placeholder
  `SPARKLE_PUBLIC_KEY_NOT_SET` stays, the updater is off and Settings › Updates says so; Release
  builds refuse the placeholder. Debug builds never start the updater unless
  `TERMIO_DEBUG_FEED_URL` points at a test feed. `make sparkle-key` (owner, once) creates the key.
- **Release.** `make release VERSION=x.y.z`: archive, Developer ID export (app, Sparkle,
  `Contents/Helpers`, hardened runtime), verification, DMG with `Branding/` background
  (`make dmg-background` redraws it), notarize (profile from `$NOTARY_PROFILE`, else
  `.notary-profile`, else `copera-notary`), staple, Gatekeeper, zip, `sign_update`, appcast.
  `make publish VERSION=x.y.z` tags, pushes and runs `gh release create`. `DRY_RUN=1` on both runs
  the local steps and stops before the first network call.

## Debug automation (DEBUG builds)

Distributed notification `<bundle id>.debug` with a command string as `object`
(`section keychain`, `group <name>`, `host <label>`, `sub themePicker`,
`scroll bottom`, `overlay vaultSwitcher`, `confirm <label>`, `newtab`,
`connect <label>`, `hittest x y`, …; full list in `Termio/Debug/DebugChannel.swift`).
Session commands (`Debug/DebugChannel+Session.swift`): `connstate connecting|hostkey|password|passwordRetry|passphrase|kbd|username|failed|failedLegacy|hostKeyChanged|toast|terminal`
opens a session tab driven by a fake connection (no server), `settings` opens the Settings
window, `closeTabs` closes every session tab. Feature commands live in
`Debug/DebugChannel+<Feature>.swift`.
Live commands (`Debug/DebugChannel+Live.swift`, real ssh against the dev sshd): `devhost`,
`devkey`, `answer`, `answersave`, `trust save|once|reject`, `send <text>`, `action
startover|legacy|replacekey|reconnect|close`, `username`, `pubkey`, `quick`. Keychain
(`keyform …`, `keyDetail`, `knownHostsImport` with the `TermioDebugKnownHostsPath` default) and
SFTP (`sftp fixture|host|actions|queue demo|upload|download|renameto|confirmdelete|…`) commands are
listed in their files' headers. Quit with `osascript -e 'tell application "<name>" to quit'`
(SIGTERM skips the transport shutdown).
Account (`Debug/DebugChannel+Account.swift`, real API): `acct local|signin|login|register|setup|confirm|recover|pair|approveStart|approve|deny|devices|revoke|rotateRecovery|signout|dump <path>` and `share new|invite|accept|match|mismatch|close|members|remove|leave|rotate|sync`.
Fakes without a server: `fake welcome|signin|register|recovery|recoveryConfirm|approveWaiting|approveCode|approveFailed|recover|incoming|confirm|approved|signoutGuard|devices|rotated|error|notice|localStoreUnavailable [missing|mismatch|unreadable]|reset` (`+AccountFakes`; `localStoreUnavailable` shows the gate without touching disk and its "Start over" only dismisses it) and `vfake members|ownerWaiting|ownerCode|inviteeInvited|inviteeCode|completed|failed|closed|rotation|waitingKey|readonly|orphaned|orphanedSheet|newVault|incoming|status <phase> [n]|reset` (`+VaultFakes`).
`sftpdrop finder|pane|cd|connect …` feeds the panes' drop handler the same item providers Finder and a row drag produce (`+SFTPDrop`).
`-TermioDebugProfile <name>` gives an instance its own keychain items, sync cache, saved mode and debug notification (`<bundle id>.debug.<name>`): a second device or a second user on one Mac.
"Local only" store in DEBUG: by default the vaults are invented demo data in memory (screenshots and tools rely on it; nothing reaches disk). Launching with `-TermioDebugEmpty YES` or any `-TermioDebugProfile` opens the real encrypted on-disk store instead (`LocalVaultRepository` in the profile's cache directory, key in the profile's keychain item), without demo data. Release builds always use the on-disk store. Demo data is invented
(RFC 5737 addresses, `example.com`).
