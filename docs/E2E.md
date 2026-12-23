# Copera SSH — End-to-End Encryption Spec (v1, revision 2)

Status: normative. This file and [`docs/E2E-vaults.md`](E2E-vaults.md) (§6–§9) are one
specification; see the document map below. `VaultCrypto` (macOS) implements it and generates the vectors in
`docs/vectors/`. The server is Copera's API (closed source); its client contract is
`docs/api.md` + `docs/api-sharing.md`. Derived from the FileBase Drive spec (§2 conventions and
§5 device flows reused unchanged except for the `termio/v1/` prefix); differences are in §13.

**Revision 2** (2026-12) moves v1 from the standalone Termio server to Copera: sign-in is Copera
SSO, the account is a Copera workspace member, vaults are shared with people and teams of the
workspace, a `manager` role can grant and rotate, and pins are trust-on-first-use by default
with the v1 security-code exchange kept as an optional "Verify". No primitive, context or blob
format changes. One label is added (`pin-tofu`, §7.5) with its own vector file; the eleven v1
vector files are byte-identical. Protocol labels keep the `termio/v1/` prefix (Termio is the
project's code name) and never change.

Primitives (no third-party crypto): **AES-256-GCM**, **HKDF-SHA256**, **SHA-256**, **P-256 ECDH**.
HMAC-SHA256 is used only inside HKDF. macOS: CryptoKit. A future client (WebCrypto, Kotlin, C#)
must be implementable from this document and the vectors alone.

The words MUST, MUST NOT and SHOULD are normative.

## Document map

Section numbers are global across two files, so a reference like "§7.5" means the same section
wherever it appears (including inside the test vectors):

| Sections | File |
|---|---|
| §1–§5 (threat model, conventions, key hierarchy, account setup, devices), §10–§13 | `docs/E2E.md` (this file) |
| §6 Vaults, §7 Pins and verification, §8 Items, §9 Rotation and membership changes | [`docs/E2E-vaults.md`](E2E-vaults.md) |

Both files are normative and form one specification.

## 1. Threat model

Protected against: anyone who reads the server's database, backups or logs (including Copera),
and a server that tampers with, swaps or forges stored bytes. Copera's web app and API never
receive MK, VK, an identity private key or item plaintext; there is no web client for vaults.

| Server can see | Server cannot see |
|---|---|
| Workspace, member, team, device, vault, item, verification and pairing ids; member names and emails; **vault names** (§6.1); vault kind; access principals (which person or team has which role on which vault); member state (`pending` / `active`) and role; pin kind (`verified` / `tofu`); identity and device public keys; device names, platforms, IPs; `keyVersion`, `rev`, `seq`, timestamps; item count and total blob bytes per vault; blob sizes (plaintext padded to 64 B, §8.3); tombstones; how often and when each item changes; pairing and verification state | Item kinds, host addresses, labels, usernames, passwords, private keys, passphrases, known-host entries, group names and the group tree, tags, startup commands; any of MK, VK, recovery key, identity private keys |

Guarantees:
- Confidentiality of every item, and of every key above, against a **passive** server
  compromise (database, backups, logs), whatever the pin kinds.
- Integrity of each item blob: it cannot be modified, moved to another item id or moved to another
  vault without failing authentication (vault and item id are in the AAD). Presenting it under
  another `keyVersion` fails because each version has an independent random VK; `keyVersion` itself
  is not in the AAD.
- A client only accepts a vault key sealed by an identity it pinned: its own, or that of the
  granting owner or manager (§6.2), pinned on first use or after the security-code comparison
  (§7). The server cannot inject a key into a vault once both sides of a grant hold pins.
- After a member is removed, the server stops serving them ciphertext at once and nothing written
  after the next rotation is readable by them (§9).

**Membership is asserted by Copera.** Who belongs to the workspace and to each team is decided by
the server, and granting to `pending` members is automatic (§6.6). With `tofu` pins, an
**actively malicious** server could therefore add a member to a vault (who is then granted VK by
an owner's or manager's app) or substitute an identity key the first time a client pins it.
A `verified` pin (§7) restores the v1 guarantee for that pair: a key substitution between two
people who compared the security code is detected, as in v1. The UI shows each member as
Verified or Unverified.

Non-goals (state them in the README security section and the UI copy named below):
- **Availability and freshness.** The server can hide, delete or roll back any item to an older
  version, drop tombstones, withhold a rotation from a device that has never seen it (§9.4), delay
  grants, or refuse service.
- **Revoked devices that kept MK** can still open every grant made to the account's identity key,
  including future ones, if they obtain the ciphertext (§5.6). v1 has no MK or identity key rotation.
- **A device that has never seen a pin** (new, or wiped) cannot tell that the server deleted one; it
  pins on first use again (§7.6).
- **Compromised endpoints** (malware on the Mac, a malicious build).
- **An actively malicious server against unverified pairs** (above).
- **Removed members** keep everything they decrypted before removal.
- **Roles** (`viewer` / `editor` / `manager`) are enforced only by the server; every member holds VK.

## 2. Conventions (normative)

- **Labels.** Every HKDF info, AAD prefix and hash domain is `UTF8("termio/v1/" + name)`, written
  below as `L(name)`.
- **HKDF.** `HKDF(ikm, name, salt = empty)` = HKDF-SHA256 (RFC 5869) with `info = L(name)`,
  output 32 bytes. Empty salt = zero-length byte string (equal to 32 zero bytes per RFC 5869;
  CryptoKit `salt: Data()`, WebCrypto `new Uint8Array(0)`).
- **Integers.** `u32be(n)` = 4-byte unsigned big-endian. `keyVersion` is always encoded this way
  in crypto inputs; valid range 1 … 2³¹−1.
- **Ids as context.** Users, devices, vaults, teams, verifications and pairing requests use
  MongoDB ObjectIds: JSON carries 24 lowercase hex chars, crypto contexts use the **12 raw bytes**.
  **`userId` is the Copera workspace member id**: one per person per workspace, so the same person
  in two workspaces is two unrelated users with separate keys. Item ids are **16 random bytes**,
  JSON carries them as 22 base64url chars, contexts use the 16 raw bytes (§8.1). A decoder MUST
  reject ids of another length or non-canonical encoding (uppercase hex in an ObjectId is
  non-canonical).
- **Binary in JSON** is **base64url without padding**, canonical (no `=`, URL alphabet only,
  unused trailing bits zero; re-encoding must reproduce the input). Exception: OpenSSH text
  formats inside item JSON keep their own encodings (§8.2).
- **Sealed blob.** `seal(key, label, context, plaintext)` =
  `0x01 ‖ nonce(12, random) ‖ ciphertext ‖ tag(16)`, AES-256-GCM, `AAD = L(label) ‖ context`.
  `0x01` is the format byte; readers MUST reject any other value with `unsupported-format`.
  Overhead is 29 bytes. Random 96-bit nonces are safe: no key seals more than ~2³² messages.
- **P-256 public keys**: 65-byte uncompressed SEC1 `0x04 ‖ x ‖ y` (CryptoKit
  `x963Representation`, WebCrypto `raw`). Readers MUST check length, prefix and that the point is
  on the curve. **Private scalars**, when sealed: the 32-byte big-endian `d` (CryptoKit
  `rawRepresentation`; WebCrypto JWK `d`).
- **ECDH output** is the 32-byte x-coordinate (CryptoKit `SharedSecret` raw bytes via
  `withUnsafeBytes`, WebCrypto `deriveBits(…, 256)`). It is never used directly, only as HKDF input.
- **Comparisons** of MACs, hashes and commitments are constant-time.
- **JSON plaintexts** are parsed, never compared as bytes.
- **Error codes** (shared by implementations and vectors): `invalid-input`, `unsupported-format`,
  `authentication`, `checksum`, `commitment`, `padding`, `untrusted-granter`, `stale-key-version`.
  These are crypto outcomes, distinct from the API's HTTP error `code`s (`docs/api.md`).
- **Order of checks and which code wins.** Inputs are validated before any cryptography, so a
  malformed id, a non-canonical encoding, a public key of the wrong length or off the curve, a private
  scalar outside `1 … n−1`, a `keyVersion` out of range, or an unknown pin kind is `invalid-input`
  in **every** operation (including vault-grant and pin opens). Then a sealed value: wrong length →
  `invalid-input`, format byte → `unsupported-format`, GCM failure → `authentication`. After a
  successful open: bad padding → `padding`; plaintext that is not the expected shape (JSON that does
  not parse, an object without `kind`, a pin that is not a valid point) → `invalid-input`. Writers
  reject item JSON longer than 65,532 bytes with `padding`.

## 3. Key hierarchy

```
Recovery key rk (240-bit) ──HKDF "recovery-kek"──► recoveryKEK ──seals──► MK
Device key (P-256, Secure Enclave) ◄──device grant (ECDH)── MK                one grant per device
MK (256-bit, one per workspace membership)
 ├─HKDF "wrap"         → wrapKey: seals the identity private key and the pins
 └─HKDF "owner-proof"  → ownerProof (X-Key-Proof); the server stores SHA-256(ownerProof)
Identity key IK (P-256, one per membership; public on the server, private sealed under wrapKey)
 ◄──vault grant (ECDH ephemeral + static, authenticated by the granter's IK)── VK
Vault key VK (256-bit random, one per vault and keyVersion)
 └─HKDF "item"         → itemKey: seals every item of that vault at that keyVersion
```

### 3.1 Derivations

| Name | IKM | Salt | Result |
|---|---|---|---|
| `recovery-kek` | rk (30 B) | empty | recoveryKEK |
| `wrap` | MK | empty | wrapKey |
| `owner-proof` | MK | empty | ownerProof (32 B, used as bytes) |
| `item` | VK | empty | itemKey |
| `device-grant` | `ECDH(E, devicePub)` | `E_pub ‖ devicePub` | device grantKey (§5.2) |
| `vault-grant` | `ECDH(E, IK_m) ‖ ECDH(IK_g, IK_m)` (64 B) | `E_pub ‖ IK_g_pub ‖ IK_m_pub` | vault grantKey (§6.2) |

### 3.2 Sealed values

| Label | Key | Context (raw bytes) | Plaintext | Blob size |
|---|---|---|---|---|
| `mk-recovery` | recoveryKEK | userId (12) | MK (32) | 61 |
| `device-grant` | device grantKey | deviceId (12) | MK (32) | 61 |
| `identity-private` | wrapKey | userId (12) | IK scalar `d` (32) | 61 |
| `vault-grant` | vault grantKey | vaultId (12) ‖ userId (12) ‖ u32be(keyVersion) | VK (32) | 61 |
| `pin` | wrapKey of the pinning user | vaultId (12) ‖ subjectUserId (12) | subject's IK public key (65) | 94 |
| `pin-tofu` (rev 2) | wrapKey of the pinning user | vaultId (12) ‖ subjectUserId (12) | subject's IK public key (65) | 94 |
| `item` | itemKey | vaultId (12) ‖ itemId (16) | padded item (§8.3) | 93 + 64k |

### 3.3 Hash labels

| Label | Input after `L(label)` | Use |
|---|---|---|
| `recovery-check` | rk | recovery key checksum (§4.2) |
| `pair-commit` | devicePub ‖ nD | pairing commitment (§5.3) |
| `sas` | requestId ‖ devicePub ‖ E_pub ‖ nD | pairing SAS (§5.3) |
| `invite-commit` | inviteId ‖ vaultId ‖ IK_i_pub ‖ nI | verification commitment (§7.1) |
| `member-code` | inviteId ‖ vaultId ‖ IK_o_pub ‖ IK_i_pub ‖ nO ‖ nI | security code (§7.1) |

All of them are `SHA-256(L(label) ‖ input)`. In revision 2, `inviteId` is the verification id.

## 4. Account setup (first device)

### 4.1 Sign-in derives no keys

Copera SSO (OAuth 2.1 authorization code + PKCE, `docs/api.md`) authenticates the workspace
member; keys come only from devices and the recovery key. A stolen access or refresh token cannot
read a vault. Keys belong to the **workspace membership**: MK, recovery key, identity key and
devices are per `userId` (§2). After sign-in, `GET /session` tells the app whether the member has
a key bundle (`hasKeys`) and the app binds its device (`POST /devices`, §5.5):
- no bundle → first-device setup below, once per membership;
- a bundle → "Approve from another device" (pairing, §5.3) or "Use recovery key" (§5.4).

### 4.2 Recovery key

- 30 random bytes (240 bits) ‖ 20-bit checksum = 260 bits = **52 Crockford base32 chars**
  (`0123456789ABCDEFGHJKMNPQRSTVWXYZ`), shown as 13 groups of 4 joined by `-`.
- Checksum = first 20 bits of `SHA-256(L("recovery-check") ‖ rk)`. Bits are MSB-first: the 240
  key bits, then the 20 checksum bits, 5 bits per char.
- Decoder: input MUST be ASCII; uppercase; strip spaces, tabs, CR, LF and `-`; map `O→0`,
  `I→1`, `L→1`. Wrong length or an invalid char → `invalid-input` ("typo"); bad checksum →
  `checksum` ("typo"); a later failed unwrap → `authentication` ("wrong recovery key").
- 240 bits needs no password hashing.

### 4.3 Steps

1. Generate MK (32 random bytes), rk (30 random bytes), the identity key IK (software
   `P256.KeyAgreement.PrivateKey`), and the device key D (§5.1).
2. Compute `wrapKey`, `ownerProof`, `ownerProofHash = SHA-256(ownerProof)`.
3. Seal: `recoveryWrap = seal(recoveryKEK, "mk-recovery", userId, MK)`,
   `identityPrivateWrap = seal(wrapKey, "identity-private", userId, d_IK)`, and the device's own
   grant (§5.2) with a fresh ephemeral.
4. Show rk; the user MUST re-type 4 randomly chosen groups before continuing.
5. `PUT /keys/bundle` with `X-Key-Proof: b64url(ownerProof)` and the key bundle (§12.1). The
   server accepts the proof unchecked only on this first call (no hash stored yet) and stores the
   hash; it answers `409 KEYS_EXIST` if a bundle exists.
6. Create the personal vault (§6.3).

### 4.4 X-Key-Proof

Every endpoint that changes key material, vault access or vault membership crypto (marked ✱ in
`docs/api.md` and `docs/api-sharing.md`) requires `X-Key-Proof: b64url(ownerProof)`; the server compares `SHA-256` of it
with `ownerProofHash` in constant time. This stops a stolen access token from replacing the
recovery wrap, adding device grants, creating vaults, adding people, granting, pinning or
rotating. It is a bearer value the server itself sees, so it is **no** protection against the
server.

### 4.5 Verifying a freshly unwrapped MK

After opening a device grant or the recovery wrap, a device MUST:
1. check `SHA-256(HKDF(MK, "owner-proof")) == ownerProofHash` from `GET /keys/bundle`;
2. open `identityPrivateWrap` with `wrapKey` (context = own userId) and check that the public key
   derived from `d` equals `identityPublicKey` in the bundle.

Either failure means "keys do not belong to this account" (error code `authentication`): discard
MK, show an error, do not store anything. The authenticity of MK itself comes from the SAS (§5.3)
or the recovery key.

## 5. Devices

### 5.1 Storage on macOS

| Secret | Where |
|---|---|
| Device private key | Secure Enclave `SecureEnclave.P256.KeyAgreement` key created with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` + `.privateKeyUsage`; its `dataRepresentation` in the keychain. Software fallback on Macs without SE: `P256.KeyAgreement.PrivateKey`, raw scalar in the keychain with the same accessibility |
| MK | Keychain generic password, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, `kSecAttrSynchronizable = false` |
| OAuth access and refresh tokens | Keychain generic password, same accessibility. They authenticate only; they never unlock a key |
| IK private, VKs, item plaintext | Memory only. Re-derived from the cached sealed values after launch |
| Local cache (GRDB) | Sealed blobs, sealed grants and pins, ids, revs, cursors, outbox entries (sealed) — never plaintext |

On Windows the same secrets are stored as follows; everything else in this section applies unchanged:

| Secret | Where |
|---|---|
| Device private key | Non-exportable P-256 ECDH key in the TPM (CNG, Microsoft Platform Crypto Provider), current user. Software fallback without a usable TPM: raw scalar protected with DPAPI (current user) |
| MK, OAuth access and refresh tokens | Files protected with DPAPI (current user), in the app data folder, never roamed |
| Local cache (SQLite) | Sealed values only, as on macOS |

Plaintext credentials MUST NOT be written to disk by the app. They reach the SSH session in
memory, inside the app's own SSH client (`docs/transport.md`); that path is outside this spec.

### 5.2 Device grant

The server stores per device `publicKey` and `grant = {approverPublicKey: E_pub, wrap}`:
`grantKey = HKDF(ECDH(E, devicePub), "device-grant", salt = E_pub ‖ devicePub)`,
`wrap = seal(grantKey, "device-grant", deviceId, MK)`, `E` a fresh ephemeral key of the approver
(or of the device itself for a self-grant). The device opens it with `ECDH(devicePriv, E_pub)`.

### 5.3 Pairing (new device D, existing device A) — commit-then-reveal SAS

A bare `hash(devicePub)` code lets the server grind keys to match 6 digits; the commitment fixes
D's inputs before the server or A sees `E_pub`.

1. D creates its device key and `nD` (32 random bytes).
   `POST /keys/pairing {devicePublicKey, commitment = SHA-256(L("pair-commit") ‖ devicePub ‖ nD)}`.
   The server emits SSE `event: pairing` to the member's other devices.
2. A (holds MK) creates ephemeral `E`; `POST /keys/pairing/:id/respond {approverPublicKey: E_pub}`.
3. D, after seeing `E_pub`, `POST /keys/pairing/:id/reveal {nonce: nD}`. Server and A verify the
   commitment (`commitment` error on mismatch; A aborts).
4. Both show `SAS = u32be(SHA-256(L("sas") ‖ requestId ‖ devicePub ‖ E_pub ‖ nD)[0..4]) mod 10⁶`,
   zero-padded to 6 digits and shown as `"482 913"`. A asks: "Allow <device name>? Check these
   numbers match. It will be able to open all your vaults."
5. On Allow, A posts the grant built with that same `E` to `/approve` (✱). D opens it with
   `ECDH(devicePriv, E_pub)` using the `E_pub` it **kept locally at step 3** (never re-read from
   the server), then runs §4.5.

Requests expire after 10 min; at most 5 per member per hour; deny or expiry leaves no grant. A
request is single-shot: after a reveal, a retry starts a new request with a new `nD`.

### 5.4 Recovery-key path

"Use recovery key" on D → `GET /keys/bundle` → decode rk → open `recoveryWrap` → §4.5 → D grants
itself (`PUT /keys/device` ✱). Rotating the recovery key (`PUT /keys/recovery` ✱) needs MK; the old
key stops working (the server keeps only the new wrap).

When rotating, the client keeps the new rk in memory until the outcome is known. If
`PUT /keys/recovery` ends without an answer, it MUST read `GET /keys/bundle` and compare
`recoveryWrap` with the one it sent: equal → the change succeeded, show the new key; equal to the
previous one → send the same wrap again; neither → another device changed it, say so and show no key.
If that cannot be settled now, the client MUST show the new key and say: "We could not confirm the
change. Keep both your previous recovery key and this one until this app confirms which one works." It
MUST NOT end the action with only an error. It keeps the wrap it sent (sealed data, not rk) and
settles the question at the next sync.

### 5.5 Devices and OAuth grants; sign-out

Each device is bound to exactly one OAuth grant (one sign-in: a refresh-token family) at a time.
`POST /devices` binds the calling grant to a device: a new one, or the device whose `deviceId` the
app kept from an earlier sign-in on this Mac when that device's old grant is dead.

- **Session ended** (the app was revoked in Copera, the refresh token expired or was rejected):
  the app is signed out but keeps MK, the device key and the cache. Signing in again on the same
  Mac re-binds the same device; it needs no pairing and no recovery key.
- **Sign-out** (the user's action): `DELETE /devices/current` deletes the device and its device
  grant and revokes its OAuth grant; the app then deletes MK and the device key from the keychain,
  clears in-memory keys and plaintext, and deletes the GRDB cache (warn first if the outbox is not
  empty). Signing in again on that Mac is a new device (pairing or recovery key).
- Signing in as a **different `userId`** (another workspace or person) on the same Mac wipes the
  previous member's local keys and cache first, as on sign-out. If that member has unsynced changes
  (outbox or kept, E2E-vaults §9.3), the app MUST first ask "You have N unsynced changes from
  <account>. They will be deleted if you continue."; cancelling ends the new sign-in and leaves the
  previous member's keys, cache and changes untouched. Until the app knows which member a sign-in
  belongs to, it MUST NOT open the cached account with it.

### 5.6 Revocation and its limit

`DELETE /devices/:id` deletes the device and its device grant and revokes its OAuth grant. A
revoked device that copied MK can still derive wrapKey, open the identity private key and
therefore open every vault grant to this member, including future ones, if it ever gets the
ciphertext (server breach or collusion). UI copy on revoke: "This device can no longer sign in. If
it may have been compromised, anything it could read should be treated as exposed." v1 has no
MK/IK rotation (§13).

## 10. Moving and copying items between vaults

- **Copy**: open with the source VK, give the plaintext a **new item id**, seal under the
  destination VK and destination vault id, `PUT` it to the destination.
- **Move**: copy as above, then tombstone the source item. Not atomic across vaults: the client
  writes the destination first, so a failure leaves a duplicate, never a loss. Moving a group
  moves its whole subtree; every moved item gets a new id and `parentId` values are rewritten
  to the new ids.
- **References never cross vaults.** For each moved host: `parentId` is set to the chosen
  destination group or removed (root). If its `keyId` (or a `jumpHostIds` entry, or an inherited
  key) points to an item in the source vault, the client asks: "Also copy key <label> to
  <vault>?" — Yes copies the key (new id) and rewrites `keyId`; No removes `keyId`. When reading,
  a reference that does not resolve inside the same vault is treated as unset ("Key not
  available") but kept in the JSON.
- Copying into a shared vault makes the plaintext visible to all its members; the dialog says so.

## 11. Server validation (no plaintext needed)

The server MUST check, and never parse a blob:
- Base64url canonical; ids well formed (24 hex / 22 base64url).
- Exact lengths: public keys 65 B, on P-256; `wrap`, `recoveryWrap`, `identityPrivateWrap`
  61 B; pins 94 B; `ownerProofHash` 32 B; nonces 32 B; commitments 32 B.
- Every sealed value starts with `0x01`. Item blob: `93 ≤ len ≤ 65,565` and
  `(len − 29) mod 64 = 0`.
- The caller's OAuth token is for the SSH resource with scope `access_ssh`, and the caller is an
  active, non-guest member of the token's workspace. Every record belongs to that workspace.
- Roles and states of §6.1. Non-members get `400 NOT_FOUND` (the vault's existence is not
  revealed). Pins: only the caller's own (`pinner = caller`), about a member of the vault other
  than the caller; `kind` is `verified` or `tofu`.
- `baseRev` matches (`409 VERSION_CONFLICT`); `keyVersion` equals the vault's current one
  (`409 KEY_VERSION_MISMATCH`); for a grant: `grant.keyVersion` current, `grant.userId` the
  target, `grant.granterId == caller`, the caller an active owner or manager, the target `pending`
  with a key bundle, and no `rotationPending`.
- `X-Key-Proof` on every ✱ route.
- The pairing and verification state machines, commitments (§5.3, §7.1), `round`, expiries, rate
  limits (pairing 5/h per member; verifications 20/day per vault).
- Rotation completeness and `pendingUserIds` rules (§9.2); limits: per vault 10,000 live items,
  32 MiB of live blob bytes (so that a rotation always fits its 48 MiB request) and 50,000 item
  rows including tombstones; 50 shared vaults owned per member; 10 open event streams per member.
- Error bodies use the envelope and codes of `docs/api.md`.

## 12. API data model appendix

The base path is `/public/v1/ssh`. JSON, camelCase. `b64` = base64url without padding; `oid` =
24-hex ObjectId; `iid` = 22-char item id; times are RFC 3339 UTC strings. ✱ = `X-Key-Proof`
required. These are the crypto-relevant shapes; the exhaustive contract (every route, field,
limit and error) is `docs/api.md` and `docs/api-sharing.md`, which match them field for field.

### 12.1 Keys and devices

```jsonc
// KeyBundle — GET /keys/bundle (400 NOT_FOUND before setup); PUT /keys/bundle ✱ adds the device fields
{ "identityPublicKey": "b64(65)", "identityPrivateWrap": "b64(61)",
  "recoveryWrap": "b64(61)", "ownerProofHash": "b64(32)", "createdAt": "…" }
// PUT /keys/bundle body = KeyBundle without createdAt + "devicePublicKey": "b64(65)", "deviceGrant": DeviceGrant
// DeviceGrant
{ "approverPublicKey": "b64(65)", "wrap": "b64(61)" }
// PUT /keys/device ✱ { "publicKey": "b64(65)", "grant": DeviceGrant };  PUT /keys/recovery ✱ { "recoveryWrap": "b64(61)" }
// PairingRequest: devicePublicKey b64(65), commitment b64(32), approverPublicKey b64(65)|null,
//   nonce b64(32)|null, grant DeviceGrant|null (docs/api.md)
```

### 12.2 Vaults, members and pins

```jsonc
// VaultGrant
{ "userId": "oid", "keyVersion": 1, "granterId": "oid",
  "ephemeralPublicKey": "b64(65)", "wrap": "b64(61)" }
// POST /vaults ✱ { "id": "oid", "name": "…", "kind": "personal|shared", "grant": VaultGrant }
// Member (crypto fields; GET /vaults/:id/members)
{ "userId": "oid", "role": "owner|manager|editor|viewer", "state": "pending|active",
  "identityPublicKey": "b64(65)|null",   // null: no key bundle yet
  "grant": VaultGrant|null,              // only in the caller's own record
  "pin": Pin|null }                      // the caller's own pin about this member
// Pin
{ "kind": "verified|tofu", "pin": "b64(94)", "updatedAt": "…" }
// POST /vaults/:id/members/:userId/grant ✱ { "grant": VaultGrant }
// PUT /vaults/:id/pins/:subjectId ✱ { "kind": "verified|tofu", "pin": "b64(94)" }
// POST /vaults/:id/rotate ✱
{ "fromKeyVersion": 1, "keyVersion": 2, "grants": [VaultGrant], "pendingUserIds": ["oid"],
  "items": [{ "id": "iid", "baseRev": 7, "blob": "b64" }] }
```

### 12.3 Verifications

```jsonc
// Verification (initiator = v1 "owner", responder = v1 "invitee", id = inviteId of §7.1)
{ "id": "oid", "vaultId": "oid", "initiatorId": "oid", "responderId": "oid",
  "initiatorPublicKey": "b64(65)", "responderPublicKey": "b64(65)|null", "round": 1,
  "commitment": "b64(32)|null", "initiatorNonce": "b64(32)|null", "responderNonce": "b64(32)|null",
  "status": "pending|accepted|responded|revealed|completed|declined|cancelled|expired", … }
// POST /verifications/:id/accept { "commitment": "b64(32)" }       (responder)
// POST /verifications/:id/respond { "round": 1, "nonce": "b64(32)" }  (initiator)
// POST /verifications/:id/reveal  { "round": 1, "nonce": "b64(32)" }  (responder; 400 on mismatch)
// POST /verifications/:id/confirm ✱ { "round": 1, "pin": "b64(94)" } (either; a verified pin)
```

### 12.4 Items

```jsonc
// ItemEnvelope (GET /vaults/:id/changes?cursor=N → { "items": [ItemEnvelope], "cursor": N, "hasMore": false })
{ "id": "iid", "vaultId": "oid", "rev": 3, "seq": 812, "keyVersion": 1,
  "blob": "b64|null", "deleted": false, "updatedAt": "…" }
// PUT /vaults/:id/items/:itemId { "baseRev": 0, "keyVersion": 1, "blob": "b64" }   (baseRev 0 = create)
// DELETE /vaults/:id/items/:itemId { "baseRev": 3 }  → tombstone, blob null
// POST /vaults/:id/items/batch { "keyVersion": 1, "ops": [{ "id": "iid", "baseRev": 0, "blob": "b64|null", "deleted": false }] }
```

## 13. Design notes (deviations and fixes)

Fixes to the original Termio design this spec was written from:
1. **Static security code replaced by commit-then-reveal (§7).** A code over two identity keys the
   server already knows can be ground offline by the server choosing two substitute keys
   (birthday search; even 40 bits is 2²⁰ work). The exchange carries a commitment and two nonces,
   which makes 6 digits sound and matches the pairing UX.
2. **Vault grants are authenticated (§6.2).** A grant made with an ephemeral key alone would let
   anyone, including the server, grant a VK it knows or fabricate a "rotation"; clients would then
   seal new secrets under a server-known key. The static ECDH with the granter's IK, plus pins
   (§7.5), closes this. Cost: one more ECDH and one pin per pair.
3. **keyVersion rollback.** Added `localMaxKeyVersion` and the rule that live items under an old
   `keyVersion` are invalid (§8.4). This also stops a removed member, with server help, from
   injecting items sealed under the old VK.
4. **Vault names are plaintext.** People must see the vault name before holding VK (a `pending`
   vault). Listed as server-visible in §1.
5. **Vault ids are client-generated ObjectIds** so the creating grant can bind the id in one
   atomic call. Server checks format and uniqueness.
6. **Padding uses a u32 length prefix + zero bytes** (verifiable, unambiguous).
7. **Tombstones drop the blob**; rotation re-seals raw padded bytes so unknown data survives.
8. **X-Key-Proof** is documented as protection against access-token theft only.

Revision 2 (Copera):
9. **Identity = Copera workspace member id; keys per membership** (§2, §4.1). Fits Copera's
   tokens (one workspace per sign-in), workspace isolation and offboarding. Same person in two
   workspaces = two key sets.
10. **Devices are bound to OAuth grants** (§5.5): revoking the app signs a Mac out without losing
    its device grant; explicit sign-out and device removal also revoke the grant.
11. **Sharing by access principals with server-materialized members** (§6.5) and automatic
    grants by any owner or manager (§6.6). The `manager` role removes the single-owner bottleneck
    and gives owner succession (§9.5) a target.
12. **Trust on first use by default** (§7.6), with the v1 exchange as optional verification. The
    new label `pin-tofu` keeps the trust level inside the authenticated blob. This weakens the
    guarantee against an actively malicious server for unverified pairs (§1); verified pairs keep
    the v1 guarantee.
13. **Removal is enforced by the server immediately and by cryptography at the next rotation**
    (§9.1), which any owner or manager device performs. `pendingUserIds` lets a rotation proceed
    when a member's key changed.
14. **Verification calls carry `round`** so that `respond`, `reveal` and `confirm` bind to the
    round the caller read.
15. **No 404 or 410 statuses** at Copera's edge: missing or hidden resources are `400 NOT_FOUND`
    and expired requests are `409` with the same codes as before (`docs/api.md`).

From Drive: prefix `termio/v1/`; removed content chunks, names, name HMAC, shares, drops, E2E
migration/turn-off, the web device, "remember this browser", `/desktop/authorize` shortcut and
account reset; MK has no `keyVersion` (not rotated in v1; vault `keyVersion` is a different
thing); added the identity key (same pattern as Drive's drop key: public on server, scalar
sealed under wrapKey), vaults, pins, verifications, items. Pairing, device grant, recovery key
encoding, owner proof and the sealed-blob format are byte-for-byte Drive's.
