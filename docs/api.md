# Copera SSH sync API (client contract)

The Copera SSH app (this repository) syncs end-to-end encrypted vaults through
Copera's API. **The server is closed source; this document and
[`api-sharing.md`](api-sharing.md) are its contract.** A server change that is
not reflected here is a bug, and so is a client that relies on anything not
written here. Crypto shapes and rules come from `docs/E2E.md` and
`docs/E2E-vaults.md` (v1, revision 2) and match them field for field.

- This file: conventions, sign-in (OAuth), errors, limits, session, devices,
  keys, pairing, directory, items and events.
- [`api-sharing.md`](api-sharing.md): vaults, access, members, grants, pins,
  rotation, ownership and verifications.

## Conventions

- **Origin.** `<origin>` is the Copera API origin (`https://api.copera.ai`;
  development builds use `https://api-dev.copera.ai`, local runs any origin).
  Sync routes live under **`<origin>/public/v1/ssh`**; every path below is
  relative to it unless it starts with `/oauth`.
- **JSON everywhere** (`Content-Type: application/json`), camelCase, UTF-8.
  Unknown request fields and unknown query parameters are rejected
  (`400 VALIDATION_ERROR`); clients MUST ignore unknown response fields.
- **Auth.** `Authorization: Bearer <accessToken>` on every route. The token
  MUST come from the `copera-ssh` OAuth client for the SSH resource with scope
  `access_ssh` (below); any other Copera credential (personal access token,
  integration key, a token for another resource) is refused with `403
  FORBIDDEN`. The token names one workspace member; there is no workspace
  header.
- **✱** = also requires `X-Key-Proof: b64url(ownerProof)` (`docs/E2E.md`
  §4.4). The server compares `SHA-256(proof)` with the stored `ownerProofHash`
  in constant time. Missing or wrong → `403 INVALID_KEY_PROOF`; no key bundle
  yet → `409 KEYS_NOT_SET_UP` (except the first `PUT /keys/bundle`).
- **Types used below.** `oid` = ObjectId, 24 lowercase hex chars (members,
  teams, devices, vaults, verifications, pairing requests). `iid` = item id,
  22 canonical base64url chars (16 bytes). `b64(n)` = canonical base64url
  without padding of exactly `n` bytes (`b64` alone: length per route).
  Times are RFC 3339 UTC strings (`"2026-12-14T10:00:00.000Z"`). `int` = JSON
  integer. `X|null` = field always present, may be `null`.
- **The server never parses a sealed blob.** It validates encoding, exact
  lengths, the `0x01` format byte, P-256 points (65 bytes, `0x04` prefix, on
  the curve), membership, role, state, `keyVersion` and `baseRev` only
  (`docs/E2E.md` §11).
- **Body limits.** 1 MiB per request, except `POST /vaults/:id/items/batch`
  (15 MB) and `POST /vaults/:id/rotate` (48 MiB). Larger → `413
  PAYLOAD_TOO_LARGE`.
- **Device binding.** Every route except `GET /session`, `POST /devices` and
  the directory requires the calling OAuth grant to be bound to a device
  (`POST /devices`), otherwise `409 DEVICE_NOT_REGISTERED`.
- **Availability.** The routes exist only for workspaces where Copera SSH is
  enabled (`403 FEATURE_DISABLED`) and only for active, non-guest members.
  Workspace admins get no implicit access to vaults.
- **Roles** (per vault, highest first): `owner`, `manager`, `editor`,
  `viewer`. "manager+" = owner or manager; "editor+" = owner, manager or
  editor. Member **state**: `pending` (no grant yet) or `active`. Unless a
  route says otherwise, vault routes need an `active` member; a `pending`
  member gets `403 PENDING_MEMBER` (checked before any role check, so a
  pending manager also gets it); a non-member gets `400 NOT_FOUND`.

## Sign-in (OAuth 2.1, authorization code + PKCE)

Public client `copera-ssh`, no client secret. The app runs this flow; Copera's
web app shows the consent page, where the user **picks the workspace**.

1. Create `code_verifier` (32 random bytes, base64url), `code_challenge =
   base64url(SHA-256(code_verifier))`, and `state` (32 random bytes,
   base64url).
2. Listen on `127.0.0.1`, any free port, path `/oauth/callback`, GET only.
   `redirect_uri = http://127.0.0.1:<port>/oauth/callback` (the server
   accepts any port for this client; `http://[::1]:<port>/oauth/callback` is
   also registered).
3. Open the system browser at:

   ```
   GET <origin>/oauth/authorize?response_type=code&client_id=copera-ssh
       &redirect_uri=<redirect_uri>&state=<state>
       &code_challenge=<code_challenge>&code_challenge_method=S256
       &resource=<origin>/ssh&scope=access_ssh
   ```

4. The browser returns to `<redirect_uri>?code=…&state=…` (or
   `?error=access_denied&state=…`). The listener checks the `Host` header,
   compares `state` in constant time, accepts one request only, answers with a
   self-contained HTML page (no remote assets) and gives up after 600 s.
5. Exchange the code (`Content-Type: application/x-www-form-urlencoded`):

   ```
   POST <origin>/oauth/token
   grant_type=authorization_code&code=<code>&redirect_uri=<redirect_uri>
   &code_verifier=<code_verifier>&client_id=copera-ssh&resource=<origin>/ssh
   ```

   → `200 { "access_token": "…", "token_type": "Bearer", "expires_in": 3600,
   "refresh_token": "…", "scope": "access_ssh", "resource": "<origin>/ssh" }`.
   Tokens are opaque strings (≤ 512 chars). Other response fields may be
   present; the app reads identities from `GET /session`, not from here.

6. **Refresh** 60 s before `expires_in` runs out, and once after any `401`:

   ```
   POST <origin>/oauth/token
   grant_type=refresh_token&refresh_token=<refresh_token>&client_id=copera-ssh
   ```

   Same response, with a **new** refresh token: the old one is dead at once
   and presenting it again revokes the whole sign-in (no grace window). The
   app MUST persist the new pair before using it and MUST NOT run two
   refreshes at once. Any `4xx` on refresh = the sign-in is over: the app is
   signed out but keeps its keys and cache (`docs/E2E.md` §5.5). Network
   errors and `5xx` keep the current pair and retry later, and so do `408`
   and `429` (transient, not a verdict on the refresh token).
7. **Revoke** (sign-out): `POST <origin>/oauth/revoke`, form body
   `token=<refresh_token>` → `200` whatever the token's state.

Access tokens live 1 h, refresh tokens 30 days from their issue. One sign-in
(one refresh-token family) is the **OAuth grant** a device is bound to.
Revoking "Copera SSH" in Copera's connected apps kills every grant of that
member; `DELETE /devices/:id` kills one.

## Errors

Every non-2xx response body is Copera's envelope:

```jsonc
{ "message": "human-readable, not for branching",
  "code": "VERSION_CONFLICT",   // always present on the routes of this contract
  "rev": 4 }                    // extra fields per code, listed below
```

Clients branch on `code`, never on `message`. Copera returns no `404` or
`410`: missing or hidden resources are `400 NOT_FOUND` and expired requests
are `409`. A `401` (any body) means the access token is missing, expired or
revoked: refresh once, then sign out if refresh fails.

| Code | Status | Meaning / extra fields |
| --- | --- | --- |
| `VALIDATION_ERROR` | 400 | Body, params or query failed validation (encoding, lengths, enums, unknown fields) |
| `INVALID_KEY` | 400 | A public key is not a P-256 point |
| `NOT_FOUND` | 400 | Missing, or a vault / record the caller may not see. `GET /keys/bundle` before setup |
| `COMMITMENT_MISMATCH` | 400 | Revealed nonce does not open the commitment (pairing: request denied; verification: round reset to `pending`) |
| `INVALID_GRANT` | 400 | Grant `userId` / `granterId` / `keyVersion` wrong for this call |
| `PERSONAL_VAULT` | 400 | Personal vaults cannot have access principals or verifications |
| `INVALID_PRINCIPAL` | 400 | Access principal is unknown, not in the workspace, a guest, inactive, or the vault owner |
| `FORBIDDEN` | 403 | Wrong credential type or scope, or not your device / request |
| `FEATURE_DISABLED` | 403 | Copera SSH is not enabled for this workspace |
| `INVALID_KEY_PROOF` | 403 | ✱ route without a matching `X-Key-Proof` |
| `PENDING_MEMBER` | 403 | Caller is a `pending` member of this vault (no grant yet) |
| `READ_ONLY` | 403 | Viewer tried to write |
| `MANAGER_ONLY` | 403 | Needs owner or manager |
| `OWNER_ONLY` | 403 | Needs the owner |
| `DEVICE_NOT_REGISTERED` | 409 | The calling sign-in has no device yet: `POST /devices` first |
| `KEYS_EXIST` | 409 | `PUT /keys/bundle` after setup |
| `KEYS_NOT_SET_UP` | 409 | Needs a key bundle first (caller, grant target or verification party) |
| `PAIRING_STATE` | 409 | Pairing request is not in the state this call needs |
| `PAIRING_EXPIRED` | 409 | Pairing request expired (10 min) |
| `VAULT_EXISTS` | 409 | Vault id already used |
| `PERSONAL_VAULT_EXISTS` | 409 | Caller already has a personal vault |
| `MEMBER_STATE` | 409 | Grant target is not `pending`, or transfer target is not `active` |
| `ROTATION_PENDING` | 409 | Rotate the vault before granting |
| `TEAM_MEMBER` | 409 | Leaving is not possible: membership also comes from a team. `teamIds: [oid]` |
| `OWNER_CANNOT_LEAVE` | 409 | The owner transfers ownership or deletes the vault instead |
| `VERIFICATION_OPEN` | 409 | An open verification already exists for this pair in this vault. `verificationId` |
| `VERIFICATION_STATE` | 409 | Verification is not in the state or `round` this call needs |
| `VERIFICATION_EXPIRED` | 409 | Verification expired (7 days) |
| `VERSION_CONFLICT` | 409 | Stale `baseRev`. Single item: `rev` (current, 0 = absent). Batch / rotate: `conflicts: [{id, rev}]` |
| `KEY_VERSION_MISMATCH` | 409 | Sealed or granted under a `keyVersion` that is not current. `keyVersion` = current |
| `ROTATION_MISMATCH` | 409 | Rotation does not cover exactly the active members / live items: resync and retry |
| `PAYLOAD_TOO_LARGE` | 413 | Request body over the route's limit |
| `LIMIT_EXCEEDED` | 413 | A stored limit. `limit`: `"items"` (10,000 live items per vault), `"bytes"` (32 MiB of live blobs per vault), `"access"` (100 access principals per vault), `"vaults"` (50 shared vaults owned per member, checked only on `POST /vaults`: an owner transfer or a succession can leave a member above 50, who then cannot create shared vaults until back under), `"rows"` (50,000 item rows per vault, tombstones included) |
| `RATE_LIMITED` | 429 | `Retry-After` header set |
| `WRITE_CONFLICT` | 503 | Transaction retries exhausted; retry after `Retry-After` |

## Rate limits

`429 RATE_LIMITED` with `Retry-After` (seconds). Request-rate limits count
per sign-in (one OAuth grant, so about one device). The two **stored** limits
count per member (pairing) and per vault (verifications), whatever the
device.

| Route | Limit |
| --- | --- |
| `POST /keys/pairing` | 5 / hour / member (stored, `docs/E2E.md` §5.3) |
| Pairing `respond` / `reveal` / `approve` / `deny` | 30 / min / sign-in |
| `POST /vaults/:id/verifications` | 20 / day / vault (stored, `docs/E2E.md` §11) |
| Verification state calls (`accept` … `confirm`), member grant | 30 / min / sign-in |
| `GET /directory/*` | 60 / min / sign-in |
| `/oauth/token`, `/oauth/revoke` | 60 / min (Copera's OAuth limits) |

## Session

| Method | Path | Body → Response |
| --- | --- | --- |
| GET | `/session` | → `Session` |

```jsonc
// Session
{ "userId": "oid",            // the workspace member id = E2E userId
  "workspaceId": "oid", "workspaceName": "…",
  "name": "…", "email": "…",
  "hasKeys": false,           // the member has a key bundle
  "deviceId": "oid|null" }    // device bound to this sign-in; null before POST /devices
```

The first call after sign-in. The app wipes its local cache only when
`userId` differs from the cached one (`docs/E2E.md` §5.5).

## Devices

| Method | Path | Body → Response |
| --- | --- | --- |
| POST | `/devices` | `RegisterDevice` → `201 Device` (new) or `200 Device` (existing or re-bound) |
| GET | `/devices` | → `{ items: Device[] }` (most recently seen first) |
| DELETE | `/devices/:id` | → `204` |
| DELETE | `/devices/current` | → `204` (sign-out) |
| POST | `/devices/sign-out-others` | → `{ revoked: int }` |

```jsonc
// RegisterDevice
{ "name": "MacBook Pro",       // 1–100 chars
  "platform": "macos",         // "macos" | "windows"
  "appVersion": "1.0.0",       // optional, ≤ 32 chars
  "deviceId": "oid" }          // optional: the device id this computer kept from an earlier sign-in
// Device
{ "id": "oid", "name": "…", "platform": "macos", "appVersion": "…|null",
  "lastSeenAt": "…", "createdAt": "…",
  "current": true,      // bound to the calling sign-in
  "hasGrant": true,     // holds a device grant (can open MK)
  "signedIn": true }    // its OAuth grant is alive
```

- **`POST /devices`** binds the calling OAuth grant to a device, in this
  order: (1) the grant already has a device → update `name` / `appVersion`,
  `200`; (2) `deviceId` names a device of the caller with the same platform
  whose OAuth grant is dead (revoked or expired) → re-bind it, keeping its
  `publicKey` and device grant, `200`; (3) otherwise create a device without
  key material, `201`. A `deviceId` that is unknown, someone else's, or still
  bound to a live grant is ignored (case 3). The id is a hint, never a
  credential: the device grant opens only with the device's private key.
- Every authenticated call updates the device's `lastSeenAt` (at most once a
  minute).
- **`DELETE /devices/:id`**: a device of the caller (`400 NOT_FOUND`
  otherwise). Deletes the device, its device grant and its open pairing
  requests, and revokes its OAuth grant (`docs/E2E.md` §5.6). May be the
  current device.
- **`DELETE /devices/current`**: the same for the calling device. The
  caller's access and refresh tokens stop working.
- **`POST /devices/sign-out-others`**: revokes the OAuth grants bound to the
  caller's other devices. Devices and their device grants stay: each can sign
  in again and re-bind without pairing. `revoked` = grants revoked.
- `GET /devices` lists devices that hold a grant or are signed in.

## Keys (`docs/E2E.md` §4, §5, §12.1)

| Method | Path | Body → Response |
| --- | --- | --- |
| GET | `/keys/bundle` | → `KeyBundle` (`400 NOT_FOUND` before setup) |
| PUT | `/keys/bundle` ✱ | `PutKeyBundle` → `201 KeyBundle` |
| GET | `/keys/device` | → `DeviceKeys` of the calling device |
| PUT | `/keys/device` ✱ | `{ publicKey: b64(65), grant: DeviceGrant }` → `DeviceKeys` |
| PUT | `/keys/recovery` ✱ | `{ recoveryWrap: b64(61) }` → `204` |
| GET | `/users/:id/identity` | → `{ userId: oid, identityPublicKey: b64(65) }` |

```jsonc
// KeyBundle
{ "identityPublicKey": "b64(65)", "identityPrivateWrap": "b64(61)",
  "recoveryWrap": "b64(61)", "ownerProofHash": "b64(32)", "createdAt": "…" }
// PutKeyBundle = KeyBundle without createdAt +
  "devicePublicKey": "b64(65)", "deviceGrant": DeviceGrant
// DeviceGrant
{ "approverPublicKey": "b64(65)", "wrap": "b64(61)" }
// DeviceKeys
{ "deviceId": "oid", "publicKey": "b64(65)|null", "grant": DeviceGrant|null }
```

- **First `PUT /keys/bundle`**: no hash is stored yet, so the server checks
  `SHA-256(X-Key-Proof) == ownerProofHash` **from the body**, then stores the
  bundle and sets the calling device's `publicKey` + `grant` in one
  transaction. A second call → `409 KEYS_EXIST`. Afterwards the server emits
  `membership` / `grant-needed` for every vault where the caller is `pending`.
- `PUT /keys/device` and `PUT /keys/recovery` need the bundle
  (`409 KEYS_NOT_SET_UP`). The old recovery wrap is replaced.
- `GET /users/:id/identity`: only for yourself, members of a vault you are a
  member of (any state), and the other party of a verification you are part
  of. Anyone else, or no bundle → `400 NOT_FOUND`.

### Pairing (`docs/E2E.md` §5.3)

| Method | Path | Who | Body → Response |
| --- | --- | --- | --- |
| POST | `/keys/pairing` | new device D | `{ devicePublicKey: b64(65), commitment: b64(32) }` → `201 { id, expiresAt }` |
| GET | `/keys/pairing?status=open` | any device | → `{ items: PairingRequest[] }` (open, unexpired, newest first) |
| GET | `/keys/pairing/:id` | any device | → `PairingRequest` |
| POST | `/keys/pairing/:id/respond` | approver A (device with a grant, not D) | `{ approverPublicKey: b64(65) }` → `PairingRequest` |
| POST | `/keys/pairing/:id/reveal` | D | `{ nonce: b64(32) }` → `PairingRequest` |
| POST | `/keys/pairing/:id/approve` ✱ | the responding device A | `{ wrap: b64(61) }` → `PairingRequest` |
| POST | `/keys/pairing/:id/deny` | any device of the member | → `PairingRequest` |

```
pending ──respond──► responded ──reveal──► revealed ──approve──► approved
   └──────────────┴── deny / bad reveal ──────┴──► denied
any open state past expiresAt (10 min) ──► expired (computed)
```

```jsonc
// PairingRequest
{ "id": "oid", "deviceId": "oid", "deviceName": "…", "devicePublicKey": "b64(65)",
  "commitment": "b64(32)", "approverDeviceId": "oid|null", "approverPublicKey": "b64(65)|null",
  "nonce": "b64(32)|null", "grant": DeviceGrant|null,
  "status": "pending|responded|revealed|approved|denied|expired",
  "createdAt": "…", "expiresAt": "…" }
```

- Requires the member's key bundle (`409 KEYS_NOT_SET_UP`) and a calling
  device without a grant (`409 PAIRING_STATE`). At most 5 requests per member
  per hour (`429`). A new request denies D's older open requests.
- Reveal checks `SHA-256("termio/v1/pair-commit" ‖ devicePub ‖ nonce) ==
  commitment` (constant time). A mismatch denies the request
  (`400 COMMITMENT_MISMATCH`): single-shot, retry with a new request.
- Approve stores `grant = { approverPublicKey (from respond), wrap }` on D
  and sets D's `publicKey = devicePublicKey`, atomically.
- A call on an expired request → `409 PAIRING_EXPIRED`; any other call in
  the wrong state → `409 PAIRING_STATE`.
- Every change emits SSE `pairing` (the full `PairingRequest`) to the
  member's streams.

## Directory (people and teams picker)

| Method | Path | Body → Response |
| --- | --- | --- |
| GET | `/directory/members?query=&cursor=&limit=` | → `{ items: DirectoryMember[], nextCursor: string\|null }` |
| GET | `/directory/teams?query=&cursor=&limit=` | → `{ items: DirectoryTeam[], nextCursor: string\|null }` |

```jsonc
// DirectoryMember: active, non-guest members of the caller's workspace (caller included)
{ "userId": "oid", "name": "…", "email": "…", "hasKeys": true }
// DirectoryTeam: every team of the caller's workspace
{ "teamId": "oid", "name": "…", "memberCount": 12 }  // active, non-guest participants
```

- `query` (optional, ≤ 100 chars): case-insensitive match on name or email
  (members) or name (teams). `limit` 1–100, default 50. `cursor` is opaque:
  pass `nextCursor` back unchanged; `null` = last page. Order: name, then id.

## Items and sync (`docs/E2E-vaults.md` §8, `docs/E2E.md` §12.4)

| Method | Path | Who | Body → Response |
| --- | --- | --- | --- |
| GET | `/vaults/:id/changes?cursor=N&limit=M` | active member | → `{ items: ItemEnvelope[], cursor: int, hasMore: bool }` |
| PUT | `/vaults/:id/items/:itemId` | editor+ | `{ baseRev: int, keyVersion: int, blob: b64 }` → `ItemEnvelope` |
| DELETE | `/vaults/:id/items/:itemId` | editor+ | `{ baseRev: int }` → `ItemEnvelope` (tombstone) |
| POST | `/vaults/:id/items/batch` | editor+ | `{ keyVersion: int, ops: BatchOp[] }` → `{ changeSeq: int, items: ItemEnvelope[] }` |

```jsonc
// ItemEnvelope
{ "id": "iid", "vaultId": "oid", "rev": 3, "seq": 812, "keyVersion": 1,
  "blob": "b64|null", "deleted": false, "updatedAt": "…" }
// BatchOp
{ "id": "iid", "baseRev": 0, "blob": "b64|null", "deleted": false }
```

- **Cursor:** every write bumps the vault's `changeSeq` by one and stamps it
  as `seq` on each item it touched. `changes` returns items with
  `seq > cursor`, ascending, up to `limit` (1–1000, default 500); a page
  never splits a `seq`, so `cursor` in the response is always fully
  delivered. `cursor=0` (also the default when `cursor` is absent) is the
  full snapshot, tombstones included. Loop while
  `hasMore`.
- **Writes:** `keyVersion` must equal the vault's (`409 KEY_VERSION_MISMATCH`
  with `keyVersion`). `baseRev` must equal the item's current `rev`, 0 when it
  does not exist (`409 VERSION_CONFLICT` with `rev`); a tombstone can be
  revived with its `rev`. Each write sets `rev + 1`. Viewers get
  `403 READ_ONLY`. Blobs: `93 ≤ len ≤ 65,565`, `(len − 29) mod 64 = 0`, first
  byte `0x01`.
- **Delete** writes a tombstone: `deleted: true`, `blob: null`; the ciphertext
  is discarded. Deleting a tombstone with its current `rev` returns it as is.
  Deleting an item that never existed (`baseRev: 0`) creates a tombstone at
  `rev` 1.
- **Batch** (1–500 ops, distinct ids; `deleted: true` requires `blob: null`
  and the reverse) is one transaction with one `seq`: any stale `baseRev`
  fails the whole batch with `conflicts`.
- **Quotas** per vault, checked after the write would apply: 10,000 live
  items, 32 MiB total live blob bytes and 50,000 item rows (live items plus
  tombstones) (`413 LIMIT_EXCEEDED`, `limit` `"items"`, `"bytes"` or
  `"rows"`). The byte quota keeps a full rotation under its
  48 MiB body limit.

## Events (SSE)

| Method | Path | Response |
| --- | --- | --- |
| GET | `/events` | `text/event-stream` |

Auth is the `Authorization: Bearer` header only; a query-string token
(`?access_token=`) is an unknown parameter (`400 VALIDATION_ERROR`). The
stream sends `retry: 3000`, then one `vault` event per vault where the caller
is `active` (current `changeSeq`), then events as they happen, and a `: ping`
comment every 15 s. The server ends the stream when the access token expires,
the OAuth grant or device is revoked, or the member loses access to the
workspace. When a member record is deleted by a removal (not when the member
leaves the vault itself), all of that member's streams end. A member has at
most 10 open streams: opening an 11th ends the oldest. A server-ended stream
is handled as usual: the client reconnects with backoff, with a fresh token
(after a refresh), and resyncs. Events are delivered at most once; after any reconnect the client
refetches `GET /vaults` and pulls `changes`.

```
event: vault         data: { "vaultId": "oid", "changeSeq": 12 }
event: membership    data: { "vaultId": "oid", "reason": "<reason>", "userId": "oid|null" }
event: verification  data: { "id": "oid", "vaultId": "oid", "status": "…", "round": 1 }
event: pairing       data: PairingRequest
```

`membership` reasons (each means: refetch `GET /vaults`, and the vault's
members when it is open):

| Reason | Sent to | When |
| --- | --- | --- |
| `created` | the creator's other devices | vault created |
| `updated` | all members, `pending` included | vault renamed |
| `deleted` | all members, `pending` included | vault deleted, or soft-deleted by succession with no `active` member left |
| `access-changed` | managers+ | an access principal was added, changed or removed |
| `member-added` | members | a member record was created (`pending`); `userId` |
| `grant-needed` | `active` owner and managers | a `pending` member with a key bundle exists; `userId` |
| `member-granted` | members | a `pending` member became `active`; `userId` |
| `member-removed` | members and the removed member | a member record was deleted; `userId` |
| `member-left` | members | a member left the vault; `userId` |
| `role-changed` | members | a member's effective role changed; `userId` |
| `pin-updated` | the pinner's devices | a pin of the caller was written; `userId` = subject |
| `rotated` | all members, `pending` included | rotation applied (followed by `vault`) |
| `owner-changed` | all members, `pending` included | ownership transferred or passed by succession; `userId` = new owner |

- `vault` goes to `active` members only, when `changeSeq` moves (item writes,
  batch, rotation): pull `changes` from your cursor.
- `verification` goes to both parties on every verification change.
- `pairing` goes to every stream of the member.
