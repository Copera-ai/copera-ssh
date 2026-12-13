# Termio API contract

Source of truth for types: `packages/common/src/contracts`. This document
describes routes and behavior. Change both together **before** touching any
client (`apps/web`, `apps/macos` `APIKit`). Crypto shapes come from
`docs/E2E.md` §12 and match it field for field.

- Base path: `/api`. JSON everywhere (`Content-Type: application/json`).
- Auth: `Authorization: Bearer <accessToken>` on every route except those
  marked **public**. ✱ = also requires `X-Key-Proof: b64url(ownerProof)`
  (`docs/E2E.md` §4.4); the server compares `SHA-256(proof)` with the stored
  `ownerProofHash` in constant time. Missing or wrong → `403 INVALID_KEY_PROOF`.
- Dates: RFC 3339 UTC strings. User, device, vault, invitation and pairing
  ids: 24 lowercase hex chars (ObjectId). Item ids: 22 base64url chars
  (16 bytes). Binary: canonical base64url without padding (`b64`).
- The server never parses a sealed blob: it validates encoding, exact
  lengths, the `0x01` format byte, P-256 points (on the curve), membership,
  role, `keyVersion` and `baseRev` only (`docs/E2E.md` §11).
- Body limit 1 MiB, except `POST /vaults/:id/items/batch` (48 MiB) and
  `POST /vaults/:id/rotate` (128 MiB).

## Errors

Every non-2xx body is `ApiError`:

```jsonc
{ "statusCode": 409, "error": "Conflict", "message": "…",
  "code": "VERSION_CONFLICT",   // present whenever a client must branch
  "rev": 4 }                    // extra fields per code, below
```

| Code | Status | Meaning / extra fields |
| --- | --- | --- |
| `VALIDATION_ERROR` | 400 | Body, params or query failed validation |
| `UNAUTHORIZED` | 401 | Missing bearer token |
| `INVALID_SESSION` | 401 | Bad token, revoked session or deleted device: sign in again |
| `SESSION_EXPIRED` | 401 | Access token expired: call `/auth/refresh` |
| `INVALID_CREDENTIALS` | 401 | Wrong email or password |
| `REFRESH_RACE` | 409 | This refresh token was rotated < 30 s ago by a concurrent call: use the newest token you have |
| `REGISTRATION_CLOSED` | 403 | `REGISTRATION_MODE=closed` |
| `EMAIL_TAKEN` | 409 | Account exists |
| `WRONG_PASSWORD` | 403 | `currentPassword` is wrong |
| `FORBIDDEN` | 403 | Not allowed (e.g. not your device / request) |
| `OWNER_ONLY` | 403 | Owner-only vault operation |
| `READ_ONLY` | 403 | Viewer tried to write |
| `NOT_FOUND` | 404 | Missing, or a vault you are not a member of |
| `RATE_LIMITED` | 429 | `Retry-After` header set |
| `INVALID_KEY_PROOF` | 403 | ✱ route without a matching `X-Key-Proof` |
| `KEYS_EXIST` | 409 | `PUT /keys/bundle` after setup |
| `KEYS_NOT_SET_UP` | 409 | Needs a key bundle first (caller or invitee) |
| `INVALID_KEY` | 400 | A public key is not a P-256 point |
| `PAIRING_STATE` | 409 | Pairing request is not in the state this call needs |
| `PAIRING_EXPIRED` | 410 | Pairing request expired (10 min) |
| `COMMITMENT_MISMATCH` | 400 | Revealed nonce does not open the commitment (pairing: request denied; invitation: round reset to `pending`) |
| `VAULT_EXISTS` | 409 | Vault id already used |
| `PERSONAL_VAULT_EXISTS` | 409 | Caller already has a personal vault |
| `PERSONAL_VAULT` | 400 | Personal vaults cannot be shared |
| `INVALID_GRANT` | 400 | Grant `userId` / `granterId` / `keyVersion` wrong for this call |
| `ALREADY_MEMBER` | 409 | Invitee is already a member, or has an open invitation |
| `USER_NOT_FOUND` | 404 | No account with that email |
| `INVITE_STATE` | 409 | Invitation is not in the state this call needs |
| `INVITE_EXPIRED` | 410 | Invitation expired (7 days) |
| `VERSION_CONFLICT` | 409 | Stale `baseRev`. Single item: `rev` (current, 0 = absent). Batch / rotate: `conflicts: [{id, rev}]` |
| `KEY_VERSION_MISMATCH` | 409 | Sealed under a `keyVersion` that is not current. `keyVersion` = current |
| `ROTATION_MISMATCH` | 409 | Rotation does not cover exactly the remaining members / live items: resync and retry |
| `LIMIT_EXCEEDED` | 413 | Per-vault item limit (`MAX_ITEMS_PER_VAULT`, default 10,000 live items) |
| `WRITE_CONFLICT` | 503 | Transaction retries exhausted; retry after `Retry-After` |

## Rate limits

Per process (single API instance). `429 RATE_LIMITED` with `Retry-After`.

| Route | Limit |
| --- | --- |
| `POST /auth/register` | 10 / hour / IP (`REGISTER_RATE_LIMIT`) |
| `POST /auth/login` | 10 / 15 min / (IP, email) and 50 / 15 min / IP |
| `POST /auth/refresh` | 60 / min / IP |
| `PUT /auth/password` | 10 / hour / user |
| `POST /keys/pairing` | 5 / hour / account (stored, spec §5.3) |
| Pairing `respond`/`reveal`/`approve`/`deny` | 30 / min / user |
| `POST /vaults/:id/invites` | 20 / day / vault (stored, spec §11) |
| Invitation state calls (`accept` … `cancel`), member grant | 30 / min / user |

## Health

| Method | Path | Auth | Response |
| --- | --- | --- | --- |
| GET | `/health` | public | `{ ok: true, version, registrationOpen }` — `registrationOpen` is true when `REGISTRATION_MODE=open` (the portal shows sign-up only then) |

## Auth

A sign-in opens a **session** (a refresh-token family) on a **device**.
Access tokens are JWT HS256, 15 min, and carry the session and device ids;
every authenticated request checks that the session is still live, so
logout, device removal, password change and refresh-token reuse take effect
immediately. Refresh tokens are opaque (256 bit), stored as SHA-256, single
use and valid 60 days; every refresh returns a new one.

**Reuse detection:** presenting an already-rotated refresh token revokes the
whole session (`401 INVALID_SESSION`), except within 30 s of its rotation,
which answers `409 REFRESH_RACE` and revokes nothing (two requests refreshed
at once: retry with the newest token).

| Method | Path | Auth | Body → Response |
| --- | --- | --- | --- |
| POST | `/auth/register` | public | `RegisterRequest` → `201 AuthSession` |
| POST | `/auth/login` | public | `LoginRequest` → `AuthSession` |
| POST | `/auth/refresh` | public | `{ refreshToken }` → `AuthSession` |
| POST | `/auth/logout` | bearer | — → `204` |
| PUT | `/auth/password` | bearer | `{ currentPassword, newPassword }` → `204` |

```jsonc
// RegisterRequest (403 REGISTRATION_CLOSED unless REGISTRATION_MODE=open)
{ "email": "…", "password": "≥ 10 chars", "name": "…",
  "deviceName": "MacBook Pro", "platform": "macos|web",
  "appVersion": "1.0.0",            // optional
  "deviceId": "oid" }               // optional hint, see below
// LoginRequest = same without name; password ≥ 1 char
// AuthSession
{ "user": User, "accessToken": "jwt", "refreshToken": "opaque",
  "expiresIn": 900, "deviceId": "oid" }
// User
{ "id": "oid", "email": "…", "name": "…", "hasKeys": false, "createdAt": "…" }
```

- **Devices.** Login reuses the device in `deviceId` when it exists, belongs
  to the user and has the same platform (name, app version and `lastSeenAt`
  are updated); otherwise it creates a new device. The id is a hint, never a
  credential: the device grant opens only with the device's private key.
- **Logout** = sign-out of this device (`docs/E2E.md` §5.5): deletes the
  current device, its grant, its sessions and its open pairing requests.
  Signing in again on that machine creates a new device.
- **Password change** requires `currentPassword` (`403 WRONG_PASSWORD`),
  then revokes every other session of the account (devices and grants stay).
- Passwords: argon2id (m = 19 MiB, t = 2, p = 1) with a server pepper,
  stored as `v1$<phc>`.
- When registration is closed, accounts are created on the server:
  `pnpm -F @termio/api run create-user -- --email a@b.c --name "A"`
  (prompts for the password on stdin).

## Me and devices

| Method | Path | Body → Response |
| --- | --- | --- |
| GET | `/me` | → `User` |
| PATCH | `/me` | `{ name }` → `User` |
| GET | `/devices` | → `Device[]` (most recently seen first) |
| DELETE | `/devices/:id` | → `204`. Deletes the device, its grant, its sessions and open pairings (`docs/E2E.md` §5.6). May be the current device |
| POST | `/devices/sign-out-all` | → `{ revoked: n }`. Revokes every session except the caller's; devices and grants stay |

```jsonc
// Device — listed when it has an active session or a grant
{ "id": "oid", "name": "…", "platform": "macos|web", "appVersion": "…|null",
  "lastSeenAt": "…", "createdAt": "…",
  "current": true, "hasGrant": true, "signedIn": true }
```

## Keys (`docs/E2E.md` §4, §5, §12.1–12.2)

| Method | Path | Body → Response |
| --- | --- | --- |
| GET | `/keys/bundle` | → `KeyBundle` (`404 NOT_FOUND` before setup) |
| PUT | `/keys/bundle` ✱ | `PutKeyBundleRequest` → `201 KeyBundle` |
| GET | `/keys/device` | → `{ deviceId, publicKey, grant }` of the calling device |
| PUT | `/keys/device` ✱ | `{ publicKey, grant: DeviceGrant }` → `DeviceKeys` |
| PUT | `/keys/recovery` ✱ | `{ recoveryWrap }` → `204` |
| GET | `/users/:id/identity` | → `{ userId, identityPublicKey }` |

```jsonc
// KeyBundle
{ "identityPublicKey": "b64(65)", "identityPrivateWrap": "b64(61)",
  "recoveryWrap": "b64(61)", "ownerProofHash": "b64(32)", "createdAt": "…" }
// PutKeyBundleRequest = KeyBundle without createdAt +
  "devicePublicKey": "b64(65)", "deviceGrant": DeviceGrant
// DeviceGrant
{ "approverPublicKey": "b64(65)", "wrap": "b64(61)" }
```

- First `PUT /keys/bundle`: no hash is stored yet, so the server checks
  `SHA-256(X-Key-Proof) == ownerProofHash` **from the body**, then stores the
  bundle and sets the calling device's `publicKey` + `grant` in one
  transaction. A second call → `409 KEYS_EXIST`.
- `PUT /keys/device` and `PUT /keys/recovery` need the bundle
  (`409 KEYS_NOT_SET_UP`). The old recovery wrap is replaced.
- `GET /users/:id/identity`: only for yourself, users you share a vault with,
  and counterparts of a non-cancelled, non-declined invitation. Anyone else,
  or no bundle → `404`.

### Pairing (`docs/E2E.md` §5.3)

| Method | Path | Who | Body → Response |
| --- | --- | --- | --- |
| POST | `/keys/pairing` | new device D | `{ devicePublicKey, commitment }` → `201 { id, expiresAt }` |
| GET | `/keys/pairing?status=open` | any device | → `{ items: PairingRequest[] }` (open, unexpired, newest first) |
| GET | `/keys/pairing/:id` | any device | → `PairingRequest` |
| POST | `/keys/pairing/:id/respond` | approver A (device with a grant, not D) | `{ approverPublicKey }` → `PairingRequest` |
| POST | `/keys/pairing/:id/reveal` | D | `{ nonce }` → `PairingRequest` |
| POST | `/keys/pairing/:id/approve` ✱ | the responding device A | `{ wrap }` → `PairingRequest` |
| POST | `/keys/pairing/:id/deny` | any device of the account | → `PairingRequest` |

```
pending ──respond──► responded ──reveal──► revealed ──approve──► approved
   └──────────────┴── deny / bad reveal ──────┴──► denied
any open state past expiresAt (10 min) ──► expired (computed)
```

- Requires the account's key bundle (`409 KEYS_NOT_SET_UP`) and a calling
  device without a grant (`409 PAIRING_STATE`). At most 5 requests per
  account per hour (`429`). A new request denies D's older open requests.
- Reveal checks `SHA-256("termio/v1/pair-commit" ‖ devicePub ‖ nonce) ==
  commitment` (constant time). A mismatch denies the request
  (`400 COMMITMENT_MISMATCH`): single-shot, retry with a new request.
- Approve stores `grant = { approverPublicKey (from respond), wrap }` on D
  and sets D's `publicKey = devicePublicKey`, atomically.
- Every change emits SSE `pairing` (the full `PairingRequest`) to the
  account's streams.

```jsonc
// PairingRequest
{ "id": "oid", "deviceId": "oid", "deviceName": "…", "devicePublicKey": "b64(65)",
  "commitment": "b64(32)", "approverDeviceId": "oid|null", "approverPublicKey": "b64(65)|null",
  "nonce": "b64(32)|null", "grant": DeviceGrant|null,
  "status": "pending|responded|revealed|approved|denied|expired", "expiresAt": "…" }
```

## Vaults and members (`docs/E2E.md` §6, §9, §12.3)

| Method | Path | Who | Body → Response |
| --- | --- | --- | --- |
| GET | `/vaults` | member | → `Vault[]` (each with `me`) |
| POST | `/vaults` ✱ | any | `{ id, name, kind, grant }` → `201 Vault` |
| GET | `/vaults/:id` | member | → `Vault` |
| PATCH | `/vaults/:id` | owner | `{ name }` → `Vault` |
| DELETE | `/vaults/:id` ✱ | owner | → `204` (members, grants, items, invitations) |
| GET | `/vaults/:id/members` | member | → `Member[]` |
| PATCH | `/vaults/:id/members/:userId` | owner | `{ role: "editor|viewer" }` → `Member` |
| DELETE | `/vaults/:id/members/:userId` | owner | → `204`, sets `rotationPending` |
| DELETE | `/vaults/:id/members/me` | non-owner member | → `204` (leave), sets `rotationPending` |
| POST | `/vaults/:id/members/:userId/grant` ✱ | owner | `{ inviteId, grant, memberPin }` → `Member` |
| PUT | `/vaults/:id/members/me/pin` ✱ | non-owner member | `{ ownerPin }` → `Member` |
| POST | `/vaults/:id/rotate` ✱ | owner | `RotateVaultRequest` → `{ keyVersion, changeSeq }` |

```jsonc
// VaultGrant
{ "userId": "oid", "keyVersion": 1, "granterId": "oid",
  "ephemeralPublicKey": "b64(65)", "wrap": "b64(61)" }
// Vault
{ "id": "oid", "name": "…", "kind": "personal|shared", "ownerId": "oid", "keyVersion": 1,
  "changeSeq": 0, "rotationPending": false, "memberCount": 1,
  "createdAt": "…", "updatedAt": "…", "me": Member }
// Member
{ "userId": "oid", "email": "…", "name": "…", "role": "owner|editor|viewer",
  "identityPublicKey": "b64(65)|null", "joinedAt": "…",
  "grant": VaultGrant|null,     // only in the caller's own record
  "ownerPin": "b64(94)|null",   // only to that member
  "memberPin": "b64(94)|null" } // only to the owner
// RotateVaultRequest
{ "fromKeyVersion": 1, "keyVersion": 2, "removeUserIds": ["oid"],
  "grants": [VaultGrant], "items": [{ "id": "iid", "baseRev": 7, "blob": "b64" }] }
```

- Vaults of which the caller is not a member answer `404 NOT_FOUND`.
- **Create:** the client generates the id (ObjectId). Checks: the caller has
  a key bundle, `grant.userId == grant.granterId == caller`,
  `grant.keyVersion == 1`, id unused (`409 VAULT_EXISTS`), at most one
  personal vault (`409 PERSONAL_VAULT_EXISTS`). The caller becomes the only
  member, `owner`, holding the grant.
- Exactly one owner, never transferable in v1; the owner cannot leave
  (delete the vault instead) nor be removed or re-roled.
- **Remove / leave** deletes the member record (with its grant and pins)
  immediately and sets `rotationPending = true`; the owner's app then rotates.
- **Grant** (invitation step 6): invitation `:inviteId` of this vault must be
  `revealed`, for `:userId`; `grant.userId == :userId`,
  `grant.granterId == owner`, `grant.keyVersion == vault.keyVersion`.
  Creates the member with the invitation's role and `memberPin`; the
  invitation becomes `completed`.
- **Pin**: the member stores `ownerPin` on its own record.
- **Rotate** (one transaction, `docs/E2E.md` §9.2), checked in this order:
  `fromKeyVersion == vault.keyVersion` (else `409 KEY_VERSION_MISMATCH`),
  `keyVersion == fromKeyVersion + 1` (`400 INVALID_GRANT`), every
  `removeUserIds` entry is a current non-owner member, `grants` hold exactly
  one grant per remaining member (owner included) with `keyVersion` = new,
  `granterId` = owner, `items` cover exactly the live items
  (`409 ROTATION_MISMATCH` otherwise), and every `baseRev` matches
  (`409 VERSION_CONFLICT` with `conflicts`). It then re-seals every item
  (`rev + 1`, one new `seq`), keeps tombstones, removes the members, replaces
  every grant, sets `keyVersion`, clears `rotationPending`, and emits SSE.

## Invitations (`docs/E2E.md` §7, §12.4)

| Method | Path | Who | Body → Response |
| --- | --- | --- | --- |
| POST | `/vaults/:id/invites` | owner of a shared vault | `{ email, role }` → `201 Invitation` |
| GET | `/invites` | any | → `{ incoming: Invitation[], outgoing: Invitation[] }` |
| GET | `/invites/:id` | inviter or invitee | → `Invitation` |
| POST | `/invites/:id/accept` | invitee | `{ commitment }` → `Invitation` |
| POST | `/invites/:id/respond` | owner | `{ nonce }` → `Invitation` |
| POST | `/invites/:id/reveal` | invitee | `{ nonce }` → `Invitation` |
| POST | `/invites/:id/restart` | either | → `Invitation` |
| POST | `/invites/:id/decline` | invitee | → `Invitation` |
| POST | `/invites/:id/cancel` | owner | → `Invitation` |

```
pending ─accept─► accepted ─respond─► responded ─reveal─► revealed ─grant─► completed
   ▲                  │                   │                   │
   └── restart, round expiry (30 min), bad reveal ────────────┘
open states ─decline─► declined   ─cancel─► cancelled   past expiresAt (7 d) ─► expired
```

```jsonc
// Invitation
{ "id": "oid", "vaultId": "oid", "vaultName": "…", "role": "editor|viewer",
  "inviterId": "oid", "inviterEmail": "…", "inviteeEmail": "…", "inviteeId": "oid|null",
  "ownerPublicKey": "b64(65)", "inviteePublicKey": "b64(65)|null",
  "commitment": "b64(32)|null", "ownerNonce": "b64(32)|null", "inviteeNonce": "b64(32)|null",
  "status": "pending|accepted|responded|revealed|completed|declined|cancelled|expired",
  "createdAt": "…", "expiresAt": "…", "roundExpiresAt": "…|null" }
```

- The email must belong to an existing account (`404 USER_NOT_FOUND`; no
  email is sent). Not yourself, not a current member, not someone with an
  open invitation to this vault (`409 ALREADY_MEMBER`). The owner needs a key
  bundle (`ownerPublicKey` is copied from it). 20 invitations per vault per
  day.
- `accept` only from `pending` and needs the invitee's key bundle
  (`409 KEYS_NOT_SET_UP`); the server attaches `inviteePublicKey` and starts a
  30-minute round (`roundExpiresAt`). `respond` only from `accepted`;
  `reveal` only from `responded` and checks
  `SHA-256("termio/v1/invite-commit" ‖ inviteId ‖ vaultId ‖ inviteePub ‖ nonce)`
  against the commitment — a mismatch returns `400 COMMITMENT_MISMATCH` and
  resets the round to `pending`. Anything else → `409 INVITE_STATE`.
- `respond`, `reveal` and the member grant apply only to the round the
  caller read (same commitment and nonces); a round restarted in between
  answers `409 INVITE_STATE`. The owner's app must re-fetch the invitation
  and check it still matches the round whose code was compared before
  granting.
- `restart` (either side, any open state) clears the commitment, both nonces,
  `inviteePublicKey` and the round, back to `pending`. A round past
  `roundExpiresAt` reads, and behaves, as `pending` the same way.
- Past `expiresAt` (7 days after creation) an open invitation reads
  `expired`; calls on it answer `410 INVITE_EXPIRED`.
- Every change emits SSE `invite` to both parties.

## Items and sync (`docs/E2E.md` §8, §12.5)

| Method | Path | Who | Body → Response |
| --- | --- | --- | --- |
| GET | `/vaults/:id/changes?cursor=N&limit=M` | member | → `{ items: ItemEnvelope[], cursor, hasMore }` |
| PUT | `/vaults/:id/items/:itemId` | editor, owner | `{ baseRev, keyVersion, blob }` → `ItemEnvelope` |
| DELETE | `/vaults/:id/items/:itemId` | editor, owner | `{ baseRev }` → `ItemEnvelope` (tombstone) |
| POST | `/vaults/:id/items/batch` | editor, owner | `{ keyVersion, ops }` → `{ changeSeq, items }` |
| GET | `/sync/events` | any | SSE stream |

```jsonc
// ItemEnvelope
{ "id": "iid", "vaultId": "oid", "rev": 3, "seq": 812, "keyVersion": 1,
  "blob": "b64|null", "deleted": false, "updatedAt": "…" }
// batch op
{ "id": "iid", "baseRev": 0, "blob": "b64|null", "deleted": false }
```

- **Cursor:** every write bumps the vault's `changeSeq` by one and stamps it
  as `seq` on each item it touched. `changes` returns items with
  `seq > cursor`, ascending, up to `limit` (default 500, max 1000); a page
  never splits a `seq`, so `cursor` in the response is always fully
  delivered. `cursor=0` is the full snapshot, tombstones included. Loop while
  `hasMore`.
- **Writes:** `keyVersion` must equal the vault's (`409 KEY_VERSION_MISMATCH`
  with `keyVersion`). `baseRev` must equal the item's current `rev`, 0 when it
  does not exist (`409 VERSION_CONFLICT` with `rev`); a tombstone can be
  revived with its `rev`. Each write sets `rev + 1`. Viewers get
  `403 READ_ONLY`. Blobs: `93 ≤ len ≤ 65,565`, `(len − 29) mod 64 = 0`, first
  byte `0x01`.
- **Delete** writes a tombstone: `deleted: true`, `blob: null`; the ciphertext
  is discarded. Deleting a tombstone with its current `rev` returns it as is.
- **Batch** (≤ 500 ops, distinct ids) is one transaction with one `seq`: any
  stale `baseRev` fails the whole batch with `conflicts`.
- At most `MAX_ITEMS_PER_VAULT` live items per vault (`413 LIMIT_EXCEEDED`).

### SSE `/sync/events`

`Authorization: Bearer` header, or `?access_token=<jwt>` for clients that
cannot set headers (EventSource). The stream sends `retry: 3000`, then one
`vault` event per vault of the caller (current `changeSeq`), then events as
they happen, and a `: ping` comment every 25 s. The server ends the stream
when its session is revoked (logout, device removal, password change,
refresh-token reuse); reconnecting then answers `401`.

```
event: vault        data: { "vaultId": "oid", "changeSeq": 12 }
event: membership   data: { "vaultId": "oid", "reason": "created|updated|deleted|member-added|member-removed|member-left|role-changed|pin-updated|rotated", "userId": "oid|null" }
event: invite       data: { "id": "oid", "vaultId": "oid", "status": "…" }
event: pairing      data: PairingRequest
```

- `vault` goes to every member when `changeSeq` moves (item writes, batch,
  rotation): pull `changes` from your cursor.
- `membership` goes to every member (and to the removed user) when a vault is
  created, renamed, deleted, rotated, or a member is added, removed, leaves,
  changes role or stores a pin: refetch `GET /vaults`.
- `invite` goes to the inviter and the invitee on every invitation change.
- `pairing` goes to every stream of the account.
