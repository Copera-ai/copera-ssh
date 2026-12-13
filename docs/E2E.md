# Termio — End-to-End Encryption Spec (v1)

Status: normative. `VaultCrypto` (macOS) implements it and generates the vectors in
`docs/vectors/`. Derived from the FileBase Drive spec (§2 conventions and §5 device flows reused
unchanged except for the `termio/v1/` prefix); differences are listed in §13.

Primitives (no third-party crypto): **AES-256-GCM**, **HKDF-SHA256**, **SHA-256**, **P-256 ECDH**.
HMAC-SHA256 is used only inside HKDF. macOS: CryptoKit. A future client (WebCrypto, Kotlin, C#)
must be implementable from this document and the vectors alone.

The words MUST, MUST NOT and SHOULD are normative.

## 1. Threat model

Protected against: anyone who reads our MongoDB, backups or logs (including us), and an active
server that tampers with, swaps or forges stored bytes or the keys it hands out. The web portal
and the server never receive MK, VK, an identity private key or item plaintext.

| Server can see | Server cannot see |
|---|---|
| User, device, vault, item and invitation ids; emails and display names; **vault names** (§6.1); vault kind; who is a member of which vault and with which role; identity and device public keys; device names, platforms, IPs; `keyVersion`, `rev`, `seq`, timestamps; item count per vault; blob sizes (plaintext padded to 64 B, §8.3); tombstones; how often and when each item changes; pairing and invitation state | Item kinds, host addresses, labels, usernames, passwords, private keys, passphrases, known-host entries, group names and the group tree, tags, startup commands; any of MK, VK, recovery key, identity private keys |

Guarantees:
- Confidentiality of every item, and of every key above.
- Integrity of each item blob: it cannot be modified, moved to another item id or moved to another
  vault without failing authentication (vault and item id are in the AAD). Presenting it under
  another `keyVersion` fails because each version has an independent random VK; `keyVersion` itself
  is not in the AAD.
- A client only accepts a vault key that was sealed by an identity it verified: its own, or the
  vault owner's after the security-code comparison (§7). The server cannot inject a key it knows.
- After a member is removed, nothing written later is readable by them (§9).

Non-goals (state them in the README security section and the UI copy named below):
- **Availability and freshness.** The server can hide, delete or roll back any item to an older
  version, drop tombstones, withhold a rotation from a device that has never seen it (§9.4), or
  refuse service.
- **Revoked devices that kept MK** can still open every grant made to the account's identity key,
  including future ones, if they obtain the ciphertext (§5.6). v1 has no MK or identity key rotation.
- **Compromised endpoints** (malware on the Mac, a malicious build).
- **Membership integrity rests on the security code.** Members who skip or fake the comparison get
  no protection against a server that substitutes keys.
- **Removed members** keep everything they decrypted before removal.
- **Roles** (`viewer` / `editor`) are enforced only by the server; every member holds VK.

## 2. Conventions (normative)

- **Labels.** Every HKDF info, AAD prefix and hash domain is `UTF8("termio/v1/" + name)`, written
  below as `L(name)`.
- **HKDF.** `HKDF(ikm, name, salt = empty)` = HKDF-SHA256 (RFC 5869) with `info = L(name)`,
  output 32 bytes. Empty salt = zero-length byte string (equal to 32 zero bytes per RFC 5869;
  CryptoKit `salt: Data()`, WebCrypto `new Uint8Array(0)`).
- **Integers.** `u32be(n)` = 4-byte unsigned big-endian. `keyVersion` is always encoded this way
  in crypto inputs; valid range 1 … 2³¹−1.
- **Ids as context.** Users, devices, vaults, invitations and pairing requests use MongoDB
  ObjectIds: JSON carries 24 lowercase hex chars, crypto contexts use the **12 raw bytes**.
  Item ids are **16 random bytes**, JSON carries them as 22 base64url chars, contexts use the
  16 raw bytes (§8.1). A decoder MUST reject ids of another length or non-canonical encoding
  (uppercase hex in an ObjectId is non-canonical).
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
- **Order of checks and which code wins.** Inputs are validated before any cryptography, so a
  malformed id, a non-canonical encoding, a public key of the wrong length or off the curve, a private
  scalar outside `1 … n−1`, or a `keyVersion` out of range is `invalid-input` in **every** operation
  (including vault-grant and pin opens). Then a sealed value: wrong length → `invalid-input`, format
  byte → `unsupported-format`, GCM failure → `authentication`. After a successful open: bad padding →
  `padding`; plaintext that is not the expected shape (JSON that does not parse, an object without
  `kind`, a pin that is not a valid point) → `invalid-input`. Writers reject item JSON longer than
  65,532 bytes with `padding`.

## 3. Key hierarchy

```
Recovery key rk (240-bit) ──HKDF "recovery-kek"──► recoveryKEK ──seals──► MK
Device key (P-256, Secure Enclave) ◄──device grant (ECDH)── MK                one grant per device
MK (256-bit, one per account)
 ├─HKDF "wrap"         → wrapKey: seals the identity private key and the member pins
 └─HKDF "owner-proof"  → ownerProof (X-Key-Proof); the server stores SHA-256(ownerProof)
Identity key IK (P-256, one per account; public on the server, private sealed under wrapKey)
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
| `item` | itemKey | vaultId (12) ‖ itemId (16) | padded item (§8.3) | 93 + 64k |

### 3.3 Hash labels

| Label | Input after `L(label)` | Use |
|---|---|---|
| `recovery-check` | rk | recovery key checksum (§4.2) |
| `pair-commit` | devicePub ‖ nD | pairing commitment (§5.3) |
| `sas` | requestId ‖ devicePub ‖ E_pub ‖ nD | pairing SAS (§5.3) |
| `invite-commit` | inviteId ‖ vaultId ‖ IK_i_pub ‖ nI | invitation commitment (§7) |
| `member-code` | inviteId ‖ vaultId ‖ IK_o_pub ‖ IK_i_pub ‖ nO ‖ nI | security code (§7) |

All of them are `SHA-256(L(label) ‖ input)`.

## 4. Account setup (first device)

### 4.1 Sign-in derives no keys

Email + password authenticate the account; keys come only from devices and the recovery key. A
stolen password or JWT cannot read a vault. Setup runs once per account, on the first macOS
device after its first sign-in (the device already has a server `deviceId`).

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
   hash; it answers `409` if a bundle exists.
6. Create the personal vault (§6.3).

### 4.4 X-Key-Proof

Every endpoint that changes key material or vault membership crypto (marked ✱ in §12) requires
`X-Key-Proof: b64url(ownerProof)`; the server compares `SHA-256` of it with `ownerProofHash` in
constant time. This stops a stolen JWT from replacing the recovery wrap, adding device grants,
creating vaults, granting or rotating. It is a bearer value the server itself sees, so it is
**no** protection against the server.

### 4.5 Verifying a freshly unwrapped MK

After opening a device grant or the recovery wrap, a device MUST:
1. check `SHA-256(HKDF(MK, "owner-proof")) == ownerProofHash` from `GET /keys/bundle`;
2. open `identityPrivateWrap` with `wrapKey` (context = own userId) and check that the public key
   derived from `d` equals `identityPublicKey` in the bundle.

Either failure means "keys do not belong to this account" (error code `authentication`): discard
MK, show an error, do not store anything. The authenticity of MK itself comes from the SAS (§5.3) or the recovery key.

## 5. Devices

### 5.1 Storage on macOS

| Secret | Where |
|---|---|
| Device private key | Secure Enclave `SecureEnclave.P256.KeyAgreement` key created with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` + `.privateKeyUsage`; its `dataRepresentation` in the keychain. Software fallback on Macs without SE: `P256.KeyAgreement.PrivateKey`, raw scalar in the keychain with the same accessibility |
| MK | Keychain generic password, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, `kSecAttrSynchronizable = false` |
| IK private, VKs, item plaintext | Memory only. Re-derived from the cached sealed values after launch |
| Local cache (GRDB) | Sealed blobs, sealed grants and pins, ids, revs, cursors, outbox entries (sealed) — never plaintext |

Plaintext credentials MUST NOT be written to disk by the app; how they reach `ssh` is defined in
`docs/plan.md` §4.2 and is outside this spec.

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
   The server emits SSE `event: pairing` to the user's other devices.
2. A (holds MK) creates ephemeral `E`; `POST /keys/pairing/:id/respond {approverPublicKey: E_pub}`.
3. D, after seeing `E_pub`, `POST /keys/pairing/:id/reveal {nonce: nD}`. Server and A verify the
   commitment (`commitment` error on mismatch; A aborts).
4. Both show `SAS = u32be(SHA-256(L("sas") ‖ requestId ‖ devicePub ‖ E_pub ‖ nD)[0..4]) mod 10⁶`,
   zero-padded to 6 digits and shown as `"482 913"`. A asks: "Allow <device name>? Check these
   numbers match. It will be able to open all your vaults."
5. On Allow, A posts the grant built with that same `E` to `/approve` (✱). D opens it with
   `ECDH(devicePriv, E_pub)` using the `E_pub` it **kept locally at step 3** (never re-read from
   the server), then runs §4.5.

Requests expire after 10 min; at most 5 per account per hour; deny or expiry leaves no grant. A
request is single-shot: after a reveal, a retry starts a new request with a new `nD`.

### 5.4 Recovery-key path

"Use recovery key" on D → `GET /keys/bundle` → decode rk → open `recoveryWrap` → §4.5 → D grants
itself (`PUT /keys/device` ✱). Rotating the recovery key (`PUT /keys/recovery` ✱) needs MK; the old
key stops working (the server keeps only the new wrap).

### 5.5 Sign-out

Sign-out deletes MK and the device key from the keychain, clears in-memory keys and plaintext, and
deletes the GRDB cache (warn first if the outbox is not empty). The server deletes the device and
its grant. Signing in again on that Mac is a new device (pairing or recovery key).

### 5.6 Revocation and its limit

`DELETE /devices/:id` deletes the device, its grant and its sessions. A revoked device that copied
MK can still derive wrapKey, open the identity private key and therefore open every vault grant to
this account, including future ones, if it ever gets the ciphertext (server breach or collusion).
UI copy on revoke: "This device can no longer sign in. If it may have been compromised, anything
it could read should be treated as exposed." v1 has no MK/IK rotation (§13, open question).

## 6. Vaults

### 6.1 What the server stores

Per vault: `id`, `name` (**plaintext**, see §13), `kind` (`personal` | `shared`), `ownerId`,
`keyVersion`, `changeSeq`, `rotationPending`, timestamps. Per member: `userId`, `role`
(`owner` | `editor` | `viewer`), the current `grant`, `ownerPin`, `memberPin`. Exactly one member
is `owner`; only the owner grants, rotates, invites, changes roles and removes members in v1.

### 6.2 Vault grant (authenticated)

Granter `g` (the owner) gives `VK` at `keyVersion` to member `m` (possibly `g` itself):

```
E                = fresh ephemeral P-256 key (never reused)
ikm              = ECDH(E, IK_m_pub) ‖ ECDH(IK_g_priv, IK_m_pub)          64 bytes
grantKey         = HKDF(ikm, "vault-grant", salt = E_pub ‖ IK_g_pub ‖ IK_m_pub)
wrap             = seal(grantKey, "vault-grant", vaultId ‖ userId_m ‖ u32be(keyVersion), VK)
grant            = {userId: m, keyVersion, granterId: g, ephemeralPublicKey: E_pub, wrap}
```

Member `m` opens it with `ikm = ECDH(IK_m_priv, E_pub) ‖ ECDH(IK_m_priv, IK_g_pub)`, where
`IK_g_pub` is **not** taken from the server but from its trust anchor:
- `g == m` (own vault): its own IK.
- otherwise: the key in its `ownerPin` for this vault (§7.5). `untrusted-granter` when there is no
  pin, the pin does not open or is malformed, `grant.granterId` is not the vault owner, or the grant
  fails to authenticate with the pinned key; the vault is shown as "Waiting for verification" and is
  not used. A failing **self**-grant (`g == m`) is `authentication`; a grant opened as a self-grant whose
  `granterId` is not the member is not a self-grant and is `untrusted-granter`. The bare seal primitive always
  reports `authentication`; `untrusted-granter` is produced by the trust-anchor layer.

Only a holder of `IK_g_priv` (or `IK_m_priv`) can build a grant that opens, so the server cannot
substitute a VK it knows. The context binds vault, member and version, so a grant cannot be
replayed to another vault, member or `keyVersion` label.

### 6.3 Creating a vault

1. Client generates the vault id as a standard ObjectId (§13), VK (32 random bytes),
   `keyVersion = 1`, and its self-grant (§6.2 with `g = m = self`).
2. `POST /vaults` ✱ `{id, name, kind, grant}`. The server checks `grant.userId == caller`,
   `grant.granterId == caller`, `grant.keyVersion == 1`, the id is unused, and that the caller
   has no other `personal` vault when `kind = personal`.

A personal vault is a vault with a single member that cannot be shared (no invitations).
Deleting a vault (`DELETE /vaults/:id` ✱, owner only) deletes its members, grants and items.

### 6.4 Opening vaults on a device

On each sync the client fetches its vaults with its own member record. For each: resolve the
trust anchor, open the grant, derive `itemKey`, and record `localMaxKeyVersion[vaultId] =
max(previous, grant.keyVersion)` (persisted in the cache). A grant with
`keyVersion < localMaxKeyVersion` → `stale-key-version`: do not use it, show "This vault's key
was rolled back by the server" and do not write to the vault.

## 7. Adding a member

The invitation runs a commit-then-reveal exchange so a 6-digit code is enough (§13). Invitee `i`
must already have a key bundle. Owner `o`.

| Step | Who | Call | Server state |
|---|---|---|---|
| 1 | o | `POST /vaults/:id/invites {email, role}` | `pending` |
| 2 | i | creates `nI` (32 random B), `POST /invites/:id/accept {commitment}` | `accepted`; server attaches `inviteePublicKey` = i's `identityPublicKey` |
| 3 | o | creates `nO` (32 random B), `POST /invites/:id/respond {nonce: nO}` | `responded` |
| 4 | i | after seeing `nO`: `POST /invites/:id/reveal {nonce: nI}`; server verifies the commitment | `revealed` |
| 5 | both | compute and show the code; the two people compare it out of band (call, in person) | — |
| 6 | o | "Codes match" → `POST /vaults/:id/members/:userId/grant` ✱ `{inviteId, grant, memberPin}` | `completed`; member created |
| | | The server completes only the round that is current when it handles the call, and binds `respond` and `reveal` to the round the caller read. The owner's app MUST re-fetch the invitation right before granting and abort if its round or nonces differ from what it used for the code. | |
| 7 | i | "Codes match" → `PUT /vaults/:id/members/me/pin` ✱ `{ownerPin}` | member usable |

### 7.1 Commitment and code

```
commitment = SHA-256(L("invite-commit") ‖ inviteId ‖ vaultId ‖ IK_i_pub ‖ nI)
digest     = SHA-256(L("member-code") ‖ inviteId ‖ vaultId ‖ IK_o_pub ‖ IK_i_pub ‖ nO ‖ nI)
code       = u32be(digest[0..4]) mod 10⁶, zero-padded to 6 digits, shown "482 913"
```

Ids are 12 raw bytes, keys 65 bytes, nonces 32 bytes. Order is by role (owner key first), so no
sorting is needed.

- The owner app verifies the commitment against `IK_i_pub` (from the invitation) and `nI` before
  showing a code; mismatch → `commitment`, abort.
- Each side uses **its own nonce from local memory**, never the server's echo of it.
- The invitee uses `IK_o_pub` from the invitation; the owner uses its own IK.
- The invitee reveals `nI` only after it has received `nO`, and accepts no second `nO` after
  revealing.

### 7.2 Single-shot rule

A round is one attempt. "Start over" (either side, or app restart that lost a local nonce)
calls `POST /invites/:id/restart`, which clears commitment and both nonces and returns the
invitation to `pending`; the invitee must accept again with a fresh `nI`. The server MUST reject
`respond` after `revealed`, a second `reveal`, and `accept` outside `pending`. Invitations
expire 7 days after creation; a round in `accepted`/`responded`/`revealed` expires after 30 min
(back to `pending`).

### 7.3 Why 6 digits are enough here

The server knows both identity keys in advance, so a static code over them alone would let it
search offline for two substitute keys whose codes collide (a birthday search on the code length:
2²⁰ work for a 40-bit code). With the exchange above, the value the owner sees is fixed by
the server's commitment before the random `nO` exists, and the value the invitee sees depends on
`nI`, which the server learns only after it has committed to what it sends the invitee. A
substituting server therefore wins with probability 10⁻⁶ per attempt, and every failed attempt
shows the users different codes. This is the same argument as the pairing SAS.

### 7.4 UI copy (normative intent)

Both apps show: "Compare this code with <name> over a call or in person. Only continue if it
matches exactly." A mismatch button ("Codes don't match") on either side calls `restart` and
explains that someone may be intercepting the invitation.

### 7.5 Pins

- `memberPin = seal(wrapKey_o, "pin", vaultId ‖ userId_i, IK_i_pub)` — the owner's verified copy
  of the member's key. Before granting (invite or rotation), the owner MUST use the key from this
  pin, never the server's current `identityPublicKey` for that user.
- `ownerPin = seal(wrapKey_i, "pin", vaultId ‖ userId_o, IK_o_pub)` — the member's trust anchor
  for §6.2. New devices of either user recover the pins from the server (they hold the same
  wrapKey). The server can delete a pin but cannot forge one. A member whose pin is missing sees
  the vault as "Waiting for verification". v1 has no in-place re-verification (inviting a current
  member is `409 ALREADY_MEMBER`): the owner removes the member, which rotates the vault (§9), and
  invites them again.
- If a pinned key no longer equals the user's published `identityPublicKey`, the client shows
  "<name>'s security key changed" and stops granting to them / accepting grants from them.

## 8. Items

### 8.1 Item ids

16 random bytes, generated by the client (offline creation needs no server round trip),
base64url in JSON (22 chars). Chosen over a UUID string because the context is the raw bytes
either way and 128 random bits make collisions negligible. The server keys items by
`(vaultId, id)` and answers `409` if a create (`baseRev: 0`) hits an existing id.

### 8.2 Plaintext JSON (compact UTF-8, RFC 8259)

Rules for every kind:
- `kind` is required. Unknown `kind` values are **kept** in the cache, not shown, not modified,
  and still re-sealed on rotation (§9). They are not errors.
- Absent optional field = not set; `null` is read as absent; writers omit unset fields.
- **Unknown fields MUST be preserved**: clients decode into a map, overwrite the fields they
  edit, and re-encode the whole map. Conflict merge is per top-level field (`docs/plan.md` §4.6)
  and includes unknown fields.
- References (`parentId`, `keyId`, `jumpHostIds`) are item ids of the **same vault**.
- Strings are free text unless stated; integers are JSON integers.

**`host`**

| Field | Type | Req | Notes |
|---|---|---|---|
| `kind` | `"host"` | yes | |
| `address` | string | yes | hostname or IP literal |
| `label` | string | no | display name; absent → `address` |
| `comment` | string | no | |
| `port` | int 1–65535 | no | absent → inherited from groups, else 22 |
| `username` | string | no | absent → inherited |
| `password` | string | no | absent → inherited |
| `keyId` | item id | no | a `key` item; absent → inherited |
| `startupCommand` | string | no | |
| `parentId` | item id | no | a `group`; absent = vault root |
| `tags` | [string] | no | |
| `terminalTheme` | string | no | theme identifier |
| `jumpHostIds` | [item id] | no | reserved: ordered `host` chain |
| `agentForwarding` | bool | no | reserved |
| `env` | [{`name`: string, `value`: string}] | no | reserved, ordered |

**`group`**: `kind: "group"` (req), `name` string (req), `parentId` item id (opt; absent = root),
`port`, `username`, `password`, `keyId` (opt; SSH defaults inherited by descendants, nearest
group wins).

**`key`**: `kind: "key"` (req), `label` string (req), `keyType` string (req; OpenSSH algorithm
name: `ssh-ed25519`, `ecdsa-sha2-nistp256`, `ecdsa-sha2-nistp384`, `ecdsa-sha2-nistp521`,
`ssh-rsa`, others preserved), `privateKey` string (req; OpenSSH private key text,
`-----BEGIN OPENSSH PRIVATE KEY-----` …, possibly passphrase-protected), `publicKey` string (req;
`authorized_keys` line), `passphrase` string (opt; saved passphrase).

**`tagList`**: `kind: "tagList"` (req), `tags` [string] (req). At most one live `tagList` item per
vault; it holds the vault's tag registry (tags that exist even with no host using them). Clients
that do not know this kind keep it as an unknown kind (§8.2 rules).

**`knownHost`**: `kind: "knownHost"` (req), `hostPattern` string (req; host name, IP or OpenSSH
pattern, without port), `port` int (req, 22 by default), `keyType` string (req; e.g.
`ssh-ed25519`), `publicKey` string (req; the key blob in standard base64 as in `known_hosts`),
`addedAt` string (req; RFC 3339 UTC, e.g. `2026-12-13T10:00:00Z`).

### 8.3 Padding

```
padded = u32be(len(json)) ‖ json ‖ 0x00 × p      p = smallest ≥ 0 with (4 + len + p) mod 64 = 0
```

A reader MUST check `4 + len ≤ len(padded)`, `len(padded) mod 64 = 0`, and that every padding
byte is `0x00`; otherwise `padding`. Maximum `len(padded)` = 65,536 (so `len(json)` ≤ 65,532).
A length prefix is used instead of trailing whitespace so that the content boundary is explicit
and padding can be verified, not skipped by a lenient JSON parser.

Worked example: a 100-byte JSON → `4 + 100 = 104` → 24 zero bytes → 128-byte padded plaintext →
157-byte blob.

### 8.4 Sealing

`blob = seal(itemKey(VK at keyVersion), "item", vaultId ‖ itemId, padded)`. The envelope stores
`keyVersion` next to the blob (it is not inside). A reader selects VK by `keyVersion`; a lie
fails authentication. A reader MUST treat a live item whose `keyVersion` is lower than
`max(vault's current keyVersion, localMaxKeyVersion)` as invalid (`stale-key-version`) — the local
maximum matters because a rolled-back server may also report an old vault `keyVersion`: rotation re-seals every live item
(§9), so such a blob can only come from a removed member or a rolled-back server. Writers MUST
seal only under `localMaxKeyVersion`.

An item whose `keyVersion` is **higher** than the grant the client holds means a rotation the client
has not caught up with: it MUST re-fetch its member record and open the new grant (§6.4) before
applying that change, and MUST NOT advance the vault's sync cursor past an item it cannot open. If
the server still offers only the older grant, the vault is shown as "Waiting for new key" and is
read-only until a matching grant arrives. While waiting, the client keeps showing the plaintext it had
already accepted and cached before it learned of the newer version (read-only, marked stale); the
`stale-key-version` rule applies to item versions **received** after that point, so a rotation in
progress never makes a vault look empty.

Deleting an item writes a tombstone: `deleted: true`, `blob: null`; the server discards the
ciphertext.

## 9. Rotation on member removal

### 9.1 Trigger

The owner removes a member, or a member leaves (`DELETE /vaults/:id/members/me`, which sets
`rotationPending = true`; the owner's app rotates on its next sync and shows "Rotating keys…").
Until the rotation lands, a member who left can still read new writes if the server leaks them;
the owner app SHOULD rotate immediately.

### 9.2 Owner steps

1. Sync the vault to its current `changeSeq`.
2. `VK' = 32 random bytes`, `kv' = keyVersion + 1`.
3. For every live item: open the blob, re-seal the **same padded plaintext bytes** under
   `itemKey(VK')` with a new nonce (no re-parsing, so unknown kinds and fields survive).
4. For every remaining member (including the owner): a new grant at `kv'` to the key in the
   owner's `memberPin` (own IK for itself).
5. `POST /vaults/:id/rotate` ✱ `{fromKeyVersion, keyVersion: kv', removeUserIds, grants, items:
   [{id, baseRev, blob}]}`.

The server applies it in one transaction only if `fromKeyVersion` is current, `kv' =
fromKeyVersion + 1`, `grants` cover exactly the remaining members, `items` cover exactly the live
items, and every `baseRev` matches; otherwise `409` and the owner retries from step 1. It bumps
`rev` and `seq` of every re-sealed item, keeps tombstones (no blob), removes the members,
replaces grants, sets `keyVersion = kv'`, clears `rotationPending`, and emits SSE to members.

### 9.3 Other clients (mid-edit or offline outbox)

A write sealed under the old version gets `409 KEY_VERSION_MISMATCH {keyVersion}`. The client:
fetches its new grant and opens it (§6.2, §6.4), pulls changes (every item has a new `rev`),
rebases each pending edit onto the fetched plaintext with the usual per-field merge, re-seals
under the new `itemKey`, and retries with the new `baseRev`. Outbox entries for a vault the user
was removed from (`403`/`404`) are kept and shown: "You no longer have access to <vault>. N
unsynced changes" with "Copy to another vault" (§10) or "Discard".

### 9.4 Limits and UI copy

The removed person keeps everything they downloaded before removal. Remove-member dialog
(normative intent): "<name> will lose access to new changes. They may have kept copies of
passwords and keys they could already see — rotate those credentials on your servers."

A device that never saw the rotation can be served the old grant by a malicious server; the
item rule in §8.4 and `localMaxKeyVersion` limit the damage on devices that have seen it, but a
brand-new device with an empty cache cannot detect a full rollback (non-goal, §1).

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
- Caller is a member of the vault; writes need `editor` or `owner`; invite, grant, role change,
  removal, rotation and delete need `owner`; pin of `me` only.
- `baseRev` matches (`409 VERSION_CONFLICT`); `keyVersion` equals the vault's current one
  (`409 KEY_VERSION_MISMATCH`); `grant.keyVersion`, `grant.userId`, `grant.granterId == ownerId`.
- `X-Key-Proof` on every ✱ route.
- The pairing and invitation state machines, commitments (§5.3, §7.1), expiries, rate limits
  (pairing 5/h per account; invitations 20/day per vault).
- Rotation completeness (§9.2); per-vault limits (e.g. 10,000 live items, configurable).

## 12. API data model appendix

JSON, camelCase. `b64` = base64url without padding; `oid` = 24-hex ObjectId; `iid` = 22-char
item id; times are RFC 3339 UTC strings. ✱ = `X-Key-Proof` required. The exhaustive route list is
`docs/api.md`; these are the crypto-relevant shapes.

### 12.1 Keys and devices

```jsonc
// KeyBundle — GET /keys/bundle (404 before setup); PUT /keys/bundle ✱ adds the device fields
{ "identityPublicKey": "b64(65)", "identityPrivateWrap": "b64(61)",
  "recoveryWrap": "b64(61)", "ownerProofHash": "b64(32)", "createdAt": "…" }
// PUT /keys/bundle body = KeyBundle without createdAt +
  "devicePublicKey": "b64(65)", "deviceGrant": DeviceGrant
// DeviceGrant
{ "approverPublicKey": "b64(65)", "wrap": "b64(61)" }
// GET /keys/device → { "deviceId": "oid", "publicKey": "b64(65)|null", "grant": DeviceGrant|null }
// PUT /keys/device ✱ { "publicKey": "b64(65)", "grant": DeviceGrant }
// PUT /keys/recovery ✱ { "recoveryWrap": "b64(61)" }
// GET /users/:id/identity (members and invitees only) → { "userId": "oid", "identityPublicKey": "b64(65)" }
```

### 12.2 Pairing

```jsonc
// POST /keys/pairing { "devicePublicKey": "b64(65)", "commitment": "b64(32)" } → { "id": "oid", "expiresAt": "…" }
// POST /keys/pairing/:id/respond { "approverPublicKey": "b64(65)" }   (caller's device has a grant)
// POST /keys/pairing/:id/reveal  { "nonce": "b64(32)" }                (400 on commitment mismatch)
// POST /keys/pairing/:id/approve ✱ { "wrap": "b64(61)" }  |  POST /keys/pairing/:id/deny
// PairingRequest (GET /keys/pairing/:id, GET /keys/pairing?status=open, SSE event: pairing)
{ "id": "oid", "deviceId": "oid", "deviceName": "…", "devicePublicKey": "b64(65)",
  "commitment": "b64(32)", "approverDeviceId": "oid|null", "approverPublicKey": "b64(65)|null",
  "nonce": "b64(32)|null", "grant": DeviceGrant|null,
  "status": "pending|responded|revealed|approved|denied|expired", "expiresAt": "…" }
```

### 12.3 Vaults and members

```jsonc
// VaultGrant
{ "userId": "oid", "keyVersion": 1, "granterId": "oid",
  "ephemeralPublicKey": "b64(65)", "wrap": "b64(61)" }
// Vault (GET /vaults returns the caller's vaults with "me")
{ "id": "oid", "name": "…", "kind": "personal|shared", "ownerId": "oid", "keyVersion": 1,
  "changeSeq": 0, "rotationPending": false, "memberCount": 1,
  "createdAt": "…", "updatedAt": "…", "me": Member }
// POST /vaults ✱ { "id": "oid", "name": "…", "kind": "personal|shared", "grant": VaultGrant }
// Member (GET /vaults/:id/members)
{ "userId": "oid", "email": "…", "name": "…", "role": "owner|editor|viewer",
  "identityPublicKey": "b64(65)", "joinedAt": "…",
  "grant": VaultGrant|null,     // only in the caller's own record
  "ownerPin": "b64(94)|null",   // only to that member
  "memberPin": "b64(94)|null" } // only to the owner
// POST /vaults/:id/members/:userId/grant ✱ { "inviteId": "oid", "grant": VaultGrant, "memberPin": "b64(94)" }
// PUT  /vaults/:id/members/me/pin ✱ { "ownerPin": "b64(94)" }
// PATCH /vaults/:id/members/:userId { "role": "editor|viewer" }
// DELETE /vaults/:id/members/:userId  → owner removes (client then calls /rotate), or "me" leaves (sets rotationPending)
// POST /vaults/:id/rotate ✱
{ "fromKeyVersion": 1, "keyVersion": 2, "removeUserIds": ["oid"],
  "grants": [VaultGrant], "items": [{ "id": "iid", "baseRev": 7, "blob": "b64" }] }
  → { "keyVersion": 2, "changeSeq": 123 }
```

### 12.4 Invitations

```jsonc
// POST /vaults/:id/invites { "email": "…", "role": "editor|viewer" } → Invitation
// POST /invites/:id/accept  { "commitment": "b64(32)" }   (invitee)
// POST /invites/:id/respond { "nonce": "b64(32)" }        (owner)
// POST /invites/:id/reveal  { "nonce": "b64(32)" }        (invitee; 400 on commitment mismatch)
// POST /invites/:id/restart | /decline (invitee) | /cancel (owner)
// Invitation
{ "id": "oid", "vaultId": "oid", "vaultName": "…", "role": "editor|viewer",
  "inviterId": "oid", "inviterEmail": "…", "inviteeEmail": "…", "inviteeId": "oid|null",
  "ownerPublicKey": "b64(65)", "inviteePublicKey": "b64(65)|null",
  "commitment": "b64(32)|null", "ownerNonce": "b64(32)|null", "inviteeNonce": "b64(32)|null",
  "status": "pending|accepted|responded|revealed|completed|declined|cancelled|expired",
  "createdAt": "…", "expiresAt": "…", "roundExpiresAt": "…|null" }
```

### 12.5 Items

```jsonc
// ItemEnvelope (GET /vaults/:id/changes?cursor=N → { "items": [ItemEnvelope], "cursor": N, "hasMore": false })
{ "id": "iid", "vaultId": "oid", "rev": 3, "seq": 812, "keyVersion": 1,
  "blob": "b64|null", "deleted": false, "updatedAt": "…" }
// PUT /vaults/:id/items/:itemId { "baseRev": 0, "keyVersion": 1, "blob": "b64" }   (baseRev 0 = create)
// DELETE /vaults/:id/items/:itemId { "baseRev": 3 }  → tombstone, blob null
// POST /vaults/:id/items/batch { "keyVersion": 1, "ops": [{ "id": "iid", "baseRev": 0, "blob": "b64|null", "deleted": false }] }
```

## 13. Design notes (deviations and fixes)

From `docs/plan.md` §4.3:
1. **Static security code replaced by commit-then-reveal (§7).** A code over two identity keys the
   server already knows can be ground offline by the server choosing two substitute keys
   (birthday search; even 40 bits is 2²⁰ work). The invitation now carries a commitment and two
   nonces, which makes 6 digits sound and matches the pairing UX.
2. **Vault grants are authenticated (§6.2).** The plan's grant used only an ephemeral key, so
   anyone, including the server, could grant a VK it knows to a member or fabricate a "rotation";
   clients would then seal new secrets under a server-known key. The added static ECDH with the
   granter's IK, plus pins (§7.5), closes this. Cost: one more ECDH, two pin blobs per member.
3. **keyVersion rollback.** Added `localMaxKeyVersion` and the rule that live items under an old
   `keyVersion` are invalid (§8.4). This also stops a removed member, with server help, from
   injecting items sealed under the old VK.
4. **Vault names are plaintext** (the plan did not say). The invitee must see the vault name
   before holding VK, and the keyless portal lists vaults. Listed as server-visible in §1.
5. **Vault ids are client-generated ObjectIds** so the creating grant can bind the id in one
   atomic call. Server checks format and uniqueness.
6. **Padding uses a u32 length prefix + zero bytes** (verifiable, unambiguous).
7. **Tombstones drop the blob**; rotation re-seals raw padded bytes so unknown data survives.
8. **New endpoints** not in plan §6: `/invites/:id/respond|reveal|restart|cancel`,
   `PUT /vaults/:id/members/me/pin`, `GET /users/:id/identity`, member self-removal.
9. **X-Key-Proof** is documented as protection against JWT theft only.

From Drive: prefix `termio/v1/`; removed content chunks, names, name HMAC, shares, drops, E2E
migration/turn-off, the web device, "remember this browser", `/desktop/authorize` shortcut and
account reset; MK has no `keyVersion` (not rotated in v1; vault `keyVersion` is a different
thing); added the identity key (same pattern as Drive's drop key: public on server, scalar
sealed under wrapKey), vaults, pins, invitations, items. Pairing, device grant, recovery key
encoding, owner proof and the sealed-blob format are byte-for-byte Drive's.
