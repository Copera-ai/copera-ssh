# Client sync engine (APIKit + SyncKit)

How the macOS app talks to the API and keeps vaults in sync. Normative crypto: `docs/E2E.md`;
routes: `docs/api.md`. Code: `apps/macos/Packages/TermioKit/Sources/{APIKit,SyncKit}`.

## Configuration

| What | Where |
| --- | --- |
| API base URL | Info.plist key **`TermioAPIBaseURL`** (`APIConfiguration.infoPlistKey`), e.g. `https://api.example.com/api` (ends with `/api`). Empty or missing → `APIConfiguration.fromBundle().baseURL == nil` and every call throws `APIClientError.notConfigured`. |
| Tokens | `KeychainTokenStore` (service `dev.christiancuri.Termio.auth`, account `tokens`, `AfterFirstUnlockThisDeviceOnly`; protocol constants). Tests: `InMemoryTokenStore`. |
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
  `API` (`APIVault`, `APIMember`, `APIInvitation`, …); binary fields are base64url strings.
- Bearer on every route, `X-Key-Proof` on ✱ routes (`proof:` parameter = raw ownerProof).
- `401` → one refresh (single-flight across tasks; skipped when another task already rotated the
  tokens) → one retry. `409 REFRESH_RACE` → re-read the newest tokens and retry. A rejected refresh
  clears the tokens, calls `onSignedOut` and throws `APIClientError.notSignedIn`.
- `APIError { status, code: APIErrorCode, message, rev, keyVersion, conflicts, retryAfter }`; every
  enum decodes unknown values as `.unknown`.
- `syncEvents()`: SSE `/sync/events` as `AsyncStream<SyncEvent>` (`connected`, `disconnected`,
  `vault`, `membership`, `invite`, `pairing`); reconnects with backoff (1 s → 30 s, jitter, honours
  `retry:`), drops the stream after 60 s without bytes, refreshes on `401`.

## Account lifecycle (`AccountSession`, actor)

`state: AccountState` + `updates()`:

| State | Screen | Calls |
| --- | --- | --- |
| `.signedOut` | Sign in / Create account | `signIn(email:password:)`, `register(email:password:name:)` |
| `.needsKeySetup` | First device: recovery key | `beginAccountSetup()` → `RecoveryKeyConfirmation { recoveryKey, groupsToConfirm }`: show the key (13 groups), then ask for the listed groups (0-based) → `completeAccountSetup(confirmedGroups: [index: typed])` (`recoveryConfirmationMismatch` on a typo). Uploads the bundle, stores MK, creates the personal vault (on the first sync, so an interrupted setup repairs itself). |
| `.needsDeviceApproval` | "Approve from another device" or "Use recovery key" | `makePairingRequest()` (below) or `recover(recoveryKey:)` (`recoveryKeyTypo` / `wrongRecoveryKey` / `keysDoNotMatchAccount`) |
| `.ready` | The app | `repository`, `devices()`, `revokeDevice(id:)`, `rotateRecoveryKey()` (show the returned key once), `openPairingRequests()`, `makePairingApproval(for:)`, `signOut(force:)` |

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
  `invitation`/`pairing`/`membership`/`statusChanged`/`signedOut`.

### Status per vault: `status(of:)` / `statuses()` → `VaultSyncStatus`

| `phase` | UI |
| --- | --- |
| `synced` / `syncing` | normal / spinner |
| `offline` | "Offline — N changes will sync later" (`pendingChanges`) |
| `waitingForKey` | "Waiting for new key": last accepted items, read-only, marked stale (`showsStaleItems`) |
| `waitingForVerification` | "Waiting for verification" (shared vault without a usable owner pin; not usable) |
| `keyRolledBack` | "This vault's key was rolled back by the server" (read-only) |
| `rotating` | "Rotating keys…" |
| `error(message)` | error badge |

`readOnly` is true for viewers and the three key states; writes throw
`VaultRepositoryError.readOnly` (viewer), `SyncError.waitingForKey` or `SyncError.readOnly`.

### Refused changes (§9.3)

`orphanedChanges()` → `[OrphanedChanges { vault, items, lostAccess }]`: "You no longer have access
to <vault>. N unsynced changes" (`lostAccess`) or "You can only view <vault>" (viewer), with
**Copy to another vault** → `copyOrphanedChanges(of:to:)` and **Discard** →
`discardOrphanedChanges(of:)`.

### Move / copy (§10)

`transfer(_:)` (VaultRepository): destination written first, then the source tombstoned. The
dialog asks the key question ("Also copy key <label> to <vault>?" → `TransferRequest.keys`) and,
for shared destinations, warns that all members will see the plaintext.

## Sharing

| Call | Notes |
| --- | --- |
| `createSharedVault(name:)` | ✱, owner self-grant |
| `renameVault(_:to:)`, `deleteVault(_:)` | owner (`deleteVault` ✱) |
| `members(of:)` → `[VaultMemberInfo]` | `keyStatus`: `.verified`, `.keyChanged` ("<name>'s security key changed"), `.unverified`, `.me` |
| `setRole(_:for:in:)` | owner |
| `removeMember(_:from:)` | owner; removes then rotates (§9.2, retries on `409`). Dialog: "<name> will lose access to new changes. They may have kept copies of passwords and keys they could already see — rotate those credentials on your servers." |
| `leave(_:)` | member; the owner's app rotates on its next sync (`rotationPending`) |
| `rotateKeys(of:removing:)` | manual rotation |
| `invite(email:role:to:)`, `invitations()` | owner of a shared vault / incoming + outgoing |
| `cancelInvitation(_:)` | owner withdraws an open invitation without a flow |

### Invitation flows (`@MainActor @Observable`, one per invitation round)

Owner — `repository.ownerInvitationFlow(for:)`, `start()`: `waitingForInvitee` → (invitee accepts;
the flow answers with its nonce) `waitingForReveal` → `showCode(code)` → `confirmCodesMatch()`
(re-fetches the invitation and refuses if the round changed: `failed(.invitationRoundChanged)`) →
`granting` → `completed`. `codesDontMatch()` restarts the round; `cancelInvitation()`;
`closed(status)` when declined/cancelled/expired.

Invitee — `repository.inviteeInvitationFlow(for:)`: `invited` → `accept()` → `waitingForOwner` →
`showCode(code)` → `confirmCodesMatch()` → `waitingForOwnerGrant` → `completed` (owner pin stored,
vault syncs). `codesDontMatch()` → back to `invited`; `decline()`.

Both screens: "Compare this code with <name> over a call or in person. Only continue if it matches
exactly." "Codes don't match" explains that someone may be intercepting the invitation. If the app
quits between the invitee's "Codes match" and the owner's grant, the pin is lost: the vault shows
"Waiting for verification" and the owner must remove and re-invite (E2E §7.5, no in-place
re-verification in v1).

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
- The key is a keychain generic password, service `dev.christiancuri.Termio.keys`, account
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

### Live harness (two users against the real API)

`Tests/SyncKitTests/Live/LiveHarnessTests.swift`, skipped unless `TERMIO_LIVE_API=1`. It starts
nothing. Flow: registers two `*@termio.test` users, sets both up (software device keys, in-memory
key stores), pairs a second device for A (SAS on both sides), shares a vault through the invitation
with code comparison, writes every item kind on A and reads it decrypted on B and A's second
device, edits offline on both sides and merges a conflict, queues an offline edit on B, removes B
(rotation to `keyVersion` 2), checks B lost access and sees its pending edit as refused, then dumps
Mongo (binary fields as raw bytes) and asserts no plaintext marker is stored.

```sh
docker compose -f deploy/compose.dev.yml up -d mongo          # rs0 on 127.0.0.1:27017
source ~/.nvm/nvm.sh && nvm use
pnpm -F @termio/api build
cd apps/api && PORT=3100 REGISTRATION_MODE=open REGISTER_RATE_LIMIT=1000 \
  node --env-file-if-exists=.env dist/main.js &                # or: pnpm -F @termio/api dev (port 3000)
cd apps/macos/Packages/TermioKit
TERMIO_LIVE_API=1 TERMIO_LIVE_API_URL=http://127.0.0.1:3100/api \
  swift test --filter LiveHarnessTests
```

`TERMIO_LIVE_API_URL` defaults to `http://127.0.0.1:3000/api`, `TERMIO_LIVE_MONGO_DB` to
`termio-dev` (the database in `apps/api/.env`). Each run registers two accounts (the default
register limit is 10/hour/IP).
