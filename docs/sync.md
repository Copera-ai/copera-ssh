# Client sync engine (APIKit + SyncKit)

How the macOS app talks to the API and keeps vaults in sync. Normative crypto: `docs/E2E.md`;
routes: `docs/api.md` and `docs/api-sharing.md`. Code: `apps/macos/Packages/TermioKit/Sources/{APIKit,SyncKit}`.

## Configuration

| What | Where |
| --- | --- |
| Copera origin | Info.plist key **`TermioAPIBaseURL`** (`APIConfiguration.infoPlistKey`), set from the `TERMIO_API_BASE_URL` build setting (Debug `https://api-dev.copera.ai`, Release `https://api.copera.ai`); the `TERMIO_API_BASE_URL` environment variable overrides it at run time. Routes live under `<origin>/public/v1/ssh`, OAuth under `<origin>/oauth`. Missing or invalid → every call throws `APIClientError.notConfigured`. |
| Tokens | `KeychainTokenStore` (service `ai.copera.ssh.auth`, account `tokens`, `AfterFirstUnlockThisDeviceOnly`; protocol constants). Tests: `InMemoryTokenStore`. |
| MK + device key | `KeychainKeyStore` (VaultCrypto). Tests: `InMemoryKeyStore`. |
| Cache | `~/Library/Application Support/<bundle id>/sync.sqlite` (dir `0700`, files `0600`), `SyncCache.defaultDirectory()`. Sealed blobs only. |

App wiring:

```swift
let api = APIClient(configuration: .fromBundle(), tokenStore: KeychainTokenStore(),
                    onSignedOut: { /* show sign-in */ })
let session = AccountSession(api: api, keyStore: KeychainKeyStore(),
                             options: .init(appVersion: version))
try await session.restore()                 // on launch
for await state in await session.updates() { /* route screens */ }
let repository = await session.repository   // a VaultRepository once state == .ready
```

`SyncedVaultRepository` implements TermioCore's `VaultRepository`, so `VaultStore` uses it
unchanged in place of `InMemoryVaultRepository`.

## APIKit

- `TermioAPI` (protocol) / `APIClient`: one method per route in `docs/api.md`. DTOs are prefixed
  `API` (`APIVault`, `APIMember`, `APIAccessEntry`, `APIVerification`, …); binary fields are
  base64url strings. Lists arrive wrapped in `{items}` and are unwrapped; the directory returns
  `APIPage { items, nextCursor }`.
- Bearer on every route, `X-Key-Proof` on ✱ routes (`proof:` parameter = raw ownerProof).
- Sign-in is "Sign in with Copera" (OAuth code + PKCE S256, loopback redirect on `127.0.0.1`,
  `APIClient.signIn`). The rotating refresh token is persisted before use; refresh runs single
  flight 60 s before expiry and once on `401`. A `4xx` refresh answer other than `408`/`429` means
  the grant is dead: tokens cleared, `onSignedOut` called, `APIClientError.notSignedIn` thrown
  (keys and cache are kept).
- `APIError { status, code: APIErrorCode, message, rev, keyVersion, conflicts, teamIds,
  verificationId, limit, retryAfter }`; every enum decodes unknown values as `.unknown`.
- `syncEvents()`: SSE `events` as `AsyncStream<SyncEvent>` (`connected`, `disconnected`,
  `vault`, `membership`, `verification` (with `round`), `pairing`); reconnects with backoff (1 s → 30 s, jitter, honours
  `retry:` and `Retry-After`; the backoff resets only after a stream stayed open 30 s, so a server
  that closes streams at once, e.g. more than 10 per member, is not hammered), drops the stream after 60 s without bytes, refreshes on `401`.

## Account lifecycle (`AccountSession`, actor)

`state: AccountState` + `updates()`:

| State | Screen | Calls |
| --- | --- | --- |
| `.signedOut` | Welcome: "Sign in with Copera" | `signIn(openURL:)` (then `GET /session` and `POST /devices`) |
| `.needsKeySetup` | First device: recovery key | `beginAccountSetup()` → `RecoveryKeyConfirmation { recoveryKey, groupsToConfirm }`: show the key (13 groups), then ask for the listed groups (0-based) → `completeAccountSetup(confirmedGroups: [index: typed])` (`recoveryConfirmationMismatch` on a typo). Uploads the bundle, stores MK, creates the personal vault (on the first sync, so an interrupted setup repairs itself). |
| `.needsDeviceApproval` | "Approve from another device" or "Use recovery key" | `makePairingRequest()` (below) or `recover(recoveryKey:)` (`recoveryKeyTypo` / `wrongRecoveryKey` / `keysDoNotMatchAccount`) |
| `.ready` | The app | `repository`, `devices()`, `revokeDevice(id:)`, `rotateRecoveryKey()` (show the returned key once; a lost answer is settled as in §5.4), `openPairingRequests()`, `makePairingApproval(for:)`, `signOut(force:)` |

- `restore()` works offline when the keychain holds MK and the cache holds the bundle (§4.5 is
  re-checked against the cached bundle); `user` is then filled from the cache.
- `signOut(force: false)` throws `unsyncedChanges(n)` when the outbox is not empty: warn ("N changes
  have not synced and will be lost"), then call with `force: true`. Deletes the server device, MK,
  device key, tokens and the cache.
- `revokeDevice` copy: "This device can no longer sign in. If it may have been compromised, anything
  it could read should be treated as exposed."

### Pairing (`@MainActor @Observable`)

New device — `DevicePairingRequestFlow`: `start()` → `waitingForApprover` ("Open the app on a
device where you're signed in") → `showCode("482 913")` ("Check that the numbers match on your other
device") → `approved` (session becomes `.ready`). `failed(.pairingDenied | .pairingExpired |
.commitmentMismatch | …)`; `cancel()` denies. A retry is a new flow.

Approving device — `DevicePairingApprovalFlow(for: request)` (requests from
`openPairingRequests()` or `SyncNotification.pairing` with status `pending`): `incoming(deviceName)`
→ `start()` → `waitingForReveal` → `confirm(code, deviceName)`: "Allow <device name>? Check these
numbers match. It will be able to open all your vaults." → `approve()` / `deny()` → `approved` /
`denied`.

## Vaults and sync (`SyncedVaultRepository`, actor)

- Plaintext only in memory: the cache holds sealed envelopes, sealed grants (every key version
  seen), pins, cursors, `localMaxKeyVersion` and the sealed outbox. On unlock the snapshot is
  rebuilt from the cache (works offline), then `start()` runs SSE + a 30 s retry timer + a full sync.
- Writes (`save`, `remove`, tags, `transfer`) apply TermioCore's rules, diff the snapshot, seal
  each changed item under the current key into the outbox (one entry per item, coalesced) and push
  with `baseRev`. Tags are a sealed `tagList` item (an unknown kind to older clients).
- Pull: `changes?cursor=` per vault until `hasMore == false`; SSE `vault` events pull that vault,
  `membership` refreshes the vault list.
- Conflicts: a newer server version is merged into the pending edit per top-level field (local
  wins on the same field; unknown fields included; a local edit revives a remote delete; a local
  delete stays a delete), re-sealed, retried with the new `baseRev`.
- A write whose answer was lost counts as possibly applied until a pull settles it; deleting such an
  item still queues a tombstone (§8.5).
- The cursor, like all sync state, advances in memory only after the page is stored in the cache.
- `localMaxKeyVersion` and the remembered pins belong to the vault id: they outlive a removal and apply
  again when the vault comes back (§6.4, §7.5). Only a local wipe deletes them.
- A live item that does not open is kept with its `rev` and blob, counted as "can't be read", and only a
  person restores or deletes it (§8.4).
- `KEY_VERSION_MISMATCH` → re-fetch the member record, open the new grant, rebase, re-seal.
- Items under a newer key than our grant (`classifyItem` → `.awaitingNewerGrant`): the member record
  is re-fetched once; if still old the vault shows **Waiting for new key** and the cursor stays
  before the item. Meanwhile the snapshot keeps the last accepted items (each checked when it was
  received), read-only and marked stale (`status.showsStaleItems`); writes throw
  `SyncError.waitingForKey(vault)` ("This vault was re-keyed; changes are paused until this Mac
  receives the new key"). When the grant arrives the re-sealed items replace them. Envelopes
  *received* under an older version than `max(vault keyVersion, localMaxKeyVersion)` are never
  applied, and once caught up any cached envelope older than that is hidden (§8.4).
- `syncNow()`: full sync, returns when done (pull-to-refresh).
- `changes()` (VaultRepository) for item changes; `notifications()` for
  `verification`/`pairing`/`membership`/`ownerChanged`/`statusChanged`/`signedOut`.

### Status per vault: `status(of:)` / `statuses()` → `VaultSyncStatus`

| `phase` | UI |
| --- | --- |
| `synced` / `syncing` | normal / spinner |
| `offline` | "Offline — N changes will sync later" (`pendingChanges`) |
| `waitingForKey` | "Waiting for new key": last accepted items, read-only, marked stale (`showsStaleItems`) |
| `waitingForAccess` | "Waiting for access": this user is a `pending` member; an owner or manager app must grant (no items) |
| `granterKeyChanged(userId)` | "<name>'s security key changed": the grant comes from a granter whose pinned key changed; not opened |
| `keyRolledBack` | "This vault's key was rolled back by the server" (read-only); ends when a grant at `localMaxKeyVersion` or newer opens |
| `rotating` | "Rotating keys…" |
| `error(message)` | error badge |

`readOnly` is true for viewers and the key/access states; writes throw
`VaultRepositoryError.readOnly` (viewer), `SyncError.waitingForKey` or `SyncError.readOnly`.

### Refused changes (§9.3)

`orphanedChanges()` → `[OrphanedChanges { vault, items, lostAccess }]`: "You no longer have access
to <vault>. N unsynced changes" (`lostAccess`) or "You can only view <vault>" (viewer), with
**Copy to another vault** → `copyOrphanedChanges(of:to:)` and **Discard** →
`discardOrphanedChanges(of:)`.

The same holds for every lasting refusal (`LIMIT_EXCEEDED`, `VALIDATION_ERROR`, `PAYLOAD_TOO_LARGE`),
shown with its reason and "Try again". Refused changes are rebased by later pulls, and changes kept
from an earlier membership survive the vault coming back and wait for the person's choice. None is
dropped without that choice, and a vault that holds one is not shown as fully synced.

### Move / copy (§10)

`transfer(_:)` (VaultRepository): destination written first, then the source tombstoned. The
dialog asks the key question ("Also copy key <label> to <vault>?" → `TransferRequest.keys`) and,
for shared destinations, warns that all members will see the plaintext.

## Sharing (`docs/api-sharing.md`, `docs/E2E-vaults.md`)

Access is declared as principals (a person or a Copera team) with a role `manager`, `editor` or
`viewer`; the server turns them into members, `pending` until an owner or manager device grants
them, then `active`.

| Call | Notes |
| --- | --- |
| `createSharedVault(name:)` | ✱, owner self-grant |
| `renameVault(_:to:)`, `deleteVault(_:)` | manager+ / owner (✱) |
| `transferOwnership(of:to:)` | owner, ✱; the previous owner stays as a manager |
| `role(in:)`, `memberState(in:)` | from the cached member record |
| `access(of:)`, `addAccess`, `changeAccess`, `removeAccess` | principals (✱ except remove); only the owner manages `manager` entries |
| `members(of:)` → `[VaultMemberInfo]` | `state`, `sources`, `keyStatus`: `.me`, `.verified`, `.unverified` (TOFU pin or none), `.keyChanged`, `.notSetUp` |
| `leave(_:)` | direct principals only (`TEAM_MEMBER` with `teamIds`); the owner gets `OWNER_CANNOT_LEAVE`; a pending member may leave |
| `rotateKeys(of:)` | manager+, §9.2; key-changed members go in `pendingUserIds`, except the owner (never) and, in a manager's rotation, other managers: then it stops with `securityKeyChanged`. Items that do not authenticate are carried with the same blob; `ROTATION_MISMATCH` re-reads the vault from cursor 0 |
| `directoryMembers`, `directoryTeams` | cursor paged picker data |
| `verifications()`, `startVerification(with:in:)`, `verificationFlow(for:)` | optional security code (§7) |

Engine: after `rotatePendingVaults` (vaults with `rotationPending` where this user is an active
owner or manager), `grantPendingMembers` grants every `pending` member with a key bundle to the key
in this user's pin about them; without a pin, on the server or remembered, it first stores a `tofu`
pin (§7.6). Members whose pinned key changed are skipped. Opening this user's own grant checks the granter is an owner or
manager and opens it with this user's pin about the granter (TOFU on first use). Pins open only
under the label of their reported kind; a `verified` pin is never overwritten by a `tofu` one. The
device remembers every pin it opened or wrote and chooses between it and the server's in the order of
§7.5; only a person can forget one ("Forget security key…").

### Verification flow (`@MainActor @Observable`, `VerificationFlow`)

One class for both roles (initiator = the one who started it). States: `incoming` (responder,
`accept()` / `decline()`) → `waitingForOther` → `showCode(digits)` → `confirmCodesMatch()` ✱
(re-fetches first; a changed id, vault, person, key, commitment, round or nonce →
`failed(.verificationRoundChanged)`) →
`waitingForOtherConfirm` → `completed` (both pins `verified`). `codesDontMatch()` restarts the
round; after a lost request or answer the flow continues from the server's status with the same nonce
(§7.2); `cancel()` (initiator); `ended(status)` when declined, cancelled or expired. Copy: "Compare
this code with <name> over a call or in person. Only continue if it matches exactly."

## Errors

`SyncError`, `APIError`, `APIClientError` and `LocalVaultError` conform to `LocalizedError`:
show `error.localizedDescription` as is (English, never contains keys or plaintext).

## Local-only vaults ("Use without an account")

`LocalVaultRepository` (actor, `VaultRepository`) keeps vaults on this Mac with no network:

```swift
let local = try LocalVaultRepository()            // ~/Library/Application Support/<bundle id>/local.sqlite
// tests: LocalVaultRepository(directory: tmp, keyStore: InMemoryLocalVaultKeyStore(), initialVaults: [...])
try await local.addVault(vault); try await local.renameVault(id, to:); try await local.deleteVault(id)
// "Sign in to sync": copy vaults()/snapshot(of:) into the account, then
try await local.wipe()                            // deletes local.sqlite and the local key
```

- Same cache format as the synced cache (`SyncCache`, file `local.sqlite`, dir `0700`, files
  `0600`): every item is sealed with `ItemCipher` under a random 256-bit local key, and the vault
  list (names included) is sealed too. Nothing is plaintext on disk.
- The key is a keychain generic password, service `ai.copera.ssh.keys`, account
  `local-vault-key` (`.<profile>` per app profile), `AfterFirstUnlockThisDeviceOnly`, not
  synchronizable (`KeychainLocalVaultKeyStore(profile:)`; protocol constants).
- A new store gets `initialVaults` (default: one "Personal") and a new key. An existing store
  without its key throws `LocalVaultError.keyMissing`; a key that does not open it throws
  `.keyMismatch`. Nothing is wiped automatically: the UI explains and offers "Start over"
  (`LocalVaultRepository.deleteStore()` then a new repository).
- Same TermioCore edit rules (`SnapshotRules`/`VaultEdits`) as `SyncedVaultRepository`.

## Tests

```sh
cd apps/macos/Packages/TermioKit
swift test --filter 'APIKitTests|SyncKitTests'     # no network: URLProtocol stub + in-memory fake server
```

### Live harness (two members against a Copera backend)

`Tests/SyncKitTests/Live/LiveHarnessTests.swift`, skipped unless `TERMIO_LIVE_API=1`. It starts
nothing and opens no browser: it signs in with Copera tokens minted elsewhere for two workspace
members without keys (A, a second grant of A for its second device, and B). Flow: sets both up
(software device keys, in-memory key stores), pairs A's second device (SAS on both sides), shares a
vault with B as a principal and verifies the security code, writes every item kind on A and reads
it on B and A's second device, merges an offline conflict, queues an offline edit on B, removes B
(rotation to `keyVersion` 2) and checks B lost access and sees its pending edit as refused.

```sh
cd apps/macos/Packages/TermioKit
TERMIO_LIVE_API=1 TERMIO_LIVE_API_ORIGIN=https://api-dev.copera.ai \
  TERMIO_LIVE_ACCESS_TOKEN=… TERMIO_LIVE_REFRESH_TOKEN=… \
  TERMIO_LIVE_A2_ACCESS_TOKEN=… TERMIO_LIVE_A2_REFRESH_TOKEN=… \
  TERMIO_LIVE_B_ACCESS_TOKEN=… TERMIO_LIVE_B_REFRESH_TOKEN=… \
  swift test --filter LiveHarnessTests
```

`TERMIO_LIVE_API_ORIGIN` defaults to `http://127.0.0.1:8081`. With `TERMIO_LIVE_MONGO_URI` set
(the backend's database, needs `mongosh`), the run also dumps every stored document and asserts no
plaintext marker is in it, with the shared vault id as positive control.
