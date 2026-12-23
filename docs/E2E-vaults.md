# Copera SSH — End-to-End Encryption Spec (v1, revision 2): vaults

Status: normative. Second part of the specification that starts in [`docs/E2E.md`](E2E.md),
which holds the threat model (§1), conventions and error codes (§2), key hierarchy and labels
(§3), account setup (§4), devices (§5), moving items (§10), server validation (§11), the API data
model appendix (§12) and design notes (§13). Section numbers are global across both files; every
§ reference below that is not in this file points to `docs/E2E.md`. The client contract is
`docs/api.md` + `docs/api-sharing.md`.

## 6. Vaults

### 6.1 What the server stores

Per vault: `id`, `workspaceId`, `name` (**plaintext**, see §13), `kind` (`personal` | `shared`),
`ownerId`, `keyVersion`, `changeSeq`, `rotationPending`, live item count and bytes, timestamps.
Per **access principal** (§6.5): `principalType` (`user` | `team`), `principalId`, `role`.
Per **member**: `userId`, `role`, `state` (`pending` | `active`), the current `grant`, whether it
was ever granted. Per **pin** (§7.5): `(vault, pinner, subject)`, `kind`, the 94-byte blob.

Roles, highest first: `owner` (exactly one), `manager`, `editor`, `viewer`.

| Action | Needs |
|---|---|
| Read items, member list, access list | active member |
| Write items | `editor` or higher, active |
| Add, change or remove access; grant; rotate; rename | `manager` or higher, active |
| Give the `manager` role; transfer ownership; delete the vault | `owner` |

A `pending` member reads only the vault's metadata and its own member record. Copera workspace
admins get no implicit access to any vault.

### 6.2 Vault grant (authenticated)

Granter `g` (an active owner or manager) gives `VK` at `keyVersion` to member `m` (possibly `g`):

```
E                = fresh ephemeral P-256 key (never reused)
ikm              = ECDH(E, IK_m_pub) ‖ ECDH(IK_g_priv, IK_m_pub)          64 bytes
grantKey         = HKDF(ikm, "vault-grant", salt = E_pub ‖ IK_g_pub ‖ IK_m_pub)
wrap             = seal(grantKey, "vault-grant", vaultId ‖ userId_m ‖ u32be(keyVersion), VK)
grant            = {userId: m, keyVersion, granterId: g, ephemeralPublicKey: E_pub, wrap}
```

`IK_m_pub` is the key in the granter's own pin for `m` (§7.5), never the server's current
`identityPublicKey`. Member `m` opens the grant with
`ikm = ECDH(IK_m_priv, E_pub) ‖ ECDH(IK_m_priv, IK_g_pub)`, where `IK_g_pub` is **not** taken from
the server but from its trust anchor:
- `g == m` (own vault, or a granter's grant to itself): its own IK.
- otherwise: the key in **its own pin for `g`** in this vault, of either kind, chosen as in §7.5.
  `untrusted-granter` when there is no pin for `g`, the pin does not open under the label of its
  kind or is malformed, `g` is not an owner or manager in the vault's member list, or the grant
  fails to authenticate with the pinned key; the vault is shown as "Waiting for access" and is
  not used. A failing **self**-grant (`g == m`) is `authentication`; a grant opened as a self-grant
  whose `granterId` is not the member is not a self-grant and is `untrusted-granter`. The bare seal
  primitive always reports `authentication`; `untrusted-granter` is produced by the trust-anchor
  layer.

When `m` has no pin for `g` yet, neither on the server nor remembered (§7.5), it creates a `tofu` pin
from `g`'s current `identityPublicKey` first (§7.6). Only a holder of `IK_g_priv` (or `IK_m_priv`) can build a grant that opens with a
given pinned key, so the server cannot substitute a VK it knows once the pin exists. The context
binds vault, member and version, so a grant cannot be replayed to another vault, member or
`keyVersion`. The granter's role comes from the server's member list: a manager who was demoted or
removed after granting does not invalidate the grants they made; the next rotation replaces them.

### 6.3 Creating a vault

1. Client generates the vault id as a standard ObjectId (§13), VK (32 random bytes),
   `keyVersion = 1`, and its self-grant (§6.2 with `g = m = self`).
2. `POST /vaults` ✱ `{id, name, kind, grant}`. The server checks `grant.userId == caller`,
   `grant.granterId == caller`, `grant.keyVersion == 1`, the id is unused, and that the caller
   has no other `personal` vault when `kind = personal`. The caller is the owner and only member,
   `active`.

A personal vault has a single member and cannot have access principals. Deleting a vault
(`DELETE /vaults/:id` ✱, owner only) deletes its access, members, grants, pins, verifications and
items.

### 6.4 Opening vaults on a device

On each sync the client fetches its vaults with its own member record. For each `active` one:
resolve the trust anchor, open the grant, derive `itemKey`, and record `localMaxKeyVersion[vaultId]
= max(previous, grant.keyVersion)` (persisted in the cache). A grant with
`keyVersion < localMaxKeyVersion` → `stale-key-version`: do not use it, show "This vault's key
was rolled back by the server" and do not write to the vault. A `pending` vault is shown as
"Waiting for access" with the names of its owner and managers.

`localMaxKeyVersion` belongs to the vault id, not to one membership. The client MUST keep it, together
with the remembered pins (§7.5), when the vault leaves the list, when this user is removed or becomes
`pending`, and when leftovers of the vault are discarded, and MUST apply it when the same id is listed
again. Only a local wipe (§5.5) deletes it. Vault ids are never reused and `keyVersion` only grows, so
a member who is removed and added back is never granted a lower version.

The rolled-back state ends by itself when the server offers a grant with
`keyVersion ≥ localMaxKeyVersion` that opens.

### 6.5 Access principals and members

```
access principal (user|team, role)      declared by an owner/manager, stored in plaintext
        │  server reconcile (on every change, on read, and periodically)
        ▼
member: pending (no grant)  ──granter device online──►  active (grant at current keyVersion)
        ▲                                                     │
        └── no longer in the desired set: record deleted at once, rotationPending = true
```

- An **access principal** is a person (`user`, a workspace member id) or a Copera team (`team`)
  with a role `manager`, `editor` or `viewer`. The owner is never a principal; it is always a
  member.
- **Desired members** = the owner ∪ direct `user` principals ∪ the active, non-guest members of
  every `team` principal. A member's role is the highest across its sources. Guests and inactive
  workspace members are never members.
- A desired member without a record gets one in state `pending` (no grant). A member whose
  sources disappear (principal removed, removed from the team, team deleted, left or removed from
  the workspace, disabled, made a guest) loses its record at once (§9.1). A `user` principal
  whose person became inactive or a guest is kept, so re-activation makes them `pending` again;
  the principal of a deleted team is dropped.
- Copera membership changes take effect immediately. Safety nets for a missed change: a
  reconcile on read and on event-stream connect (at most once a minute per member) and a sweep
  every 5 minutes over vaults with team principals.
- Joining a vault never needs the joiner's action: their app opens the grant when it arrives.

### 6.6 Granting pending members

Any device of an active owner or manager, during sync, for each `pending` member that has a key
bundle (`identityPublicKey` non-null):
1. If the vault has `rotationPending`, rotate first (§9.2).
2. Take the member's key from the granter's own pin for that member (§7.5); if there is none, create a
   `tofu` pin from the member's current `identityPublicKey` (§7.6). If the pin does not match the
   current key ("key changed", §7.5), skip the member.
3. Build the §6.2 grant at the current `keyVersion` with `granterId = self` and
   `POST /vaults/:id/members/:userId/grant` ✱. The member becomes `active`.

Granting is automatic: it needs no click, only an owner's or manager's app that is open and
synced. A member without a key bundle ("Not set up yet") waits until they finish setup; the server
then signals granters (`grant-needed`). Two granters racing: the second gets `409` and resyncs.

## 7. Pins and verification

Pins are the trust anchors of §6.2: a member's sealed copy of another member's identity key.
By default they are created on first use (§7.6). **Verification** is optional: two members of a
vault compare a 6-digit code over a commit-then-reveal exchange, which makes 6 digits enough
(§7.3); both then store `verified` pins. It is the v1 invitation exchange, byte for byte, with
the initiator in the v1 "owner" role (`IK_o`, `nO`) and the responder in the "invitee" role
(`IK_i`, `nI`). Initiator `o`, responder `i`; both must have key bundles.

| Step | Who | Call | Server state |
|---|---|---|---|
| 1 | o | `POST /vaults/:id/verifications {userId: i}` | `pending` |
| 2 | i | creates `nI` (32 random B), `POST /verifications/:id/accept {commitment}` | `accepted`; server attaches `responderPublicKey` = i's `identityPublicKey` |
| 3 | o | creates `nO` (32 random B), `POST /verifications/:id/respond {round, nonce: nO}` | `responded` |
| 4 | i | after seeing `nO`: `POST /verifications/:id/reveal {round, nonce: nI}`; server verifies the commitment | `revealed` |
| 5 | both | compute and show the code; the two people compare it out of band (call, in person) | — |
| 6 | both | "Codes match" → `POST /verifications/:id/confirm` ✱ `{round, pin}`: the caller's `verified` pin for the other | `completed` once both confirmed |
| | | `round` binds each call to the round the caller read; the server rejects a call for another round. | |

When a flow starts, each app fixes the verification id, the vault id, the initiator id and the
responder id: the initiator from the person and vault it chose, the responder from the request its user
accepted. The code, the commitment check and the pin MUST use these fixed values, never those of a
later answer. Right before confirming, the app MUST fetch the verification again and abort if its id,
vault, either person, either public key, the commitment, the round or either nonce differs from what
it used for the code.

### 7.1 Commitment and code

```
commitment = SHA-256(L("invite-commit") ‖ inviteId ‖ vaultId ‖ IK_i_pub ‖ nI)
digest     = SHA-256(L("member-code") ‖ inviteId ‖ vaultId ‖ IK_o_pub ‖ IK_i_pub ‖ nO ‖ nI)
code       = u32be(digest[0..4]) mod 10⁶, zero-padded to 6 digits, shown "482 913"
```

`inviteId` is the verification id. Ids are 12 raw bytes, keys 65 bytes, nonces 32 bytes. Order is
by role (initiator key first), so no sorting is needed.

- The initiator app verifies the commitment against `IK_i_pub` (from the verification, which MUST
  equal the key in its pin for `i`, chosen as in §7.5, if it has one) and `nI` before showing a code;
  mismatch → `commitment`, abort.
- Each side uses **its own nonce from local memory**, never the server's echo of it.
- The responder uses `IK_o_pub` from the verification (likewise checked against its pin for `o`);
  the initiator uses its own IK.
- The responder reveals `nI` only after it has received `nO`, and accepts no second `nO` after
  revealing.

### 7.2 Single-shot rule

A round is one attempt. "Start over" (either side, or app restart that lost a local nonce)
calls `POST /verifications/:id/restart`, which clears commitment, both nonces and confirmations,
increments `round` and returns the verification to `pending`; the responder must accept again
with a fresh `nI`. The server MUST reject `respond` after `revealed`, a second `reveal`, and
`accept` outside `pending`. Verifications expire 7 days after creation; a round in
`accepted`/`responded`/`revealed` expires after 30 min (back to `pending`).

A lost request or answer does not end a round. The app reads the verification again and continues from
its status: if the server has not advanced (`accepted` for the initiator, `responded` for the
responder), it sends **the same nonce** again, never a new one for the same round; if the server is at
`revealed`, it checks the values it holds against the answer and shows the code. It restarts only when
its own nonce for the round is gone.

### 7.3 Why 6 digits are enough here

The server knows both identity keys in advance, so a static code over them alone would let it
search offline for two substitute keys whose codes collide (a birthday search on the code length:
2²⁰ work for a 40-bit code). With the exchange above, the value the initiator sees is fixed by
the server's commitment before the random `nO` exists, and the value the responder sees depends on
`nI`, which the server learns only after it has committed to what it sends the responder. A
substituting server therefore wins with probability 10⁻⁶ per attempt, and every failed attempt
shows the users different codes. This is the same argument as the pairing SAS.

### 7.4 UI copy (normative intent)

Both apps show: "Compare this code with <name> over a call or in person. Only continue if it
matches exactly." A mismatch button ("Codes don't match") on either side calls `restart` and
explains that someone may be intercepting the verification.

A client MUST NOT say that a person is verified because the server reports `completed`. It says so
only when its user confirmed the code of this round on this device, or when the pin that counts for
that person (§7.5) is `verified`, opens and matches their published key. Otherwise the verification
ends as failed.

### 7.5 Pins

A pin is a record `(vault, pinner, subject)` holding
`seal(wrapKey_pinner, L, vaultId ‖ subjectUserId, IK_subject_pub)` (94 B), at most one per
record. New devices of the pinner recover their pins from the server (same wrapKey). The server
can delete a pin or withhold it, but cannot forge one. A client therefore does not rely on the server
to remember pins for it ("Remembered pins", below).

| Kind | Label | Written |
|---|---|---|
| `verified` | `pin` (v1, unchanged) | only by `confirm` after the code comparison (§7) |
| `tofu` | `pin-tofu` (rev 2) | automatically, the first time the pinner needs the subject's key (§7.6) |

- **The label carries the trust level**, not the server's `kind` field: a client opens a pin
  with the label of the kind the server reports and shows the kind that opened. It never falls back
  to the other label, so the server cannot present a `tofu` pin as `verified`. A `tofu` pin that does
  not open is treated as absent; a `verified` one that does not open is "key changed".
- Before granting (§6.6) or rotating (§9.2), a granter MUST use the key from its pin for each
  member, never the server's current `identityPublicKey` for that user.
- **Key changed.** If a pinned key no longer equals the user's published `identityPublicKey`, the
  client shows "<name>'s security key changed" and stops granting to them and accepting grants
  from them in that vault. A pin is never replaced automatically. It is replaced only by a
  completed verification (`verified`), or after a person forgets it (below). Removing a member deletes
  the pins about them on the server (§9.1) but not the remembered ones: a member who comes back with
  the same key is trusted as before, and one who comes back with another key shows "key changed".
- A client MUST NOT overwrite a `verified` pin with a `tofu` one; the server refuses that
  downgrade by its `kind` field (`400 VALIDATION_ERROR`).

**Remembered pins.** A device keeps in its local cache the last pin it opened or wrote for each
`(vault, subject)`, with its kind: the *remembered pin*. It MUST store it every time a pin opens and
right after a successful `confirm`. The remembered pin outlives the vault leaving the list, the removal
of the member and the removal of this user. Only the person ("Forget security key", below) or a local
wipe (§5.5) deletes it.

When a client needs a subject's key, it MUST decide in this order:

1. The server returns a `verified` pin that does not open → key changed.
2. The server returns a `verified` pin that opens → this is the pin, and it becomes the remembered one.
3. There is a remembered pin → this is the pin, with its own kind, whatever the server returns (no
   pin, or a `tofu` pin for the same or another key). The client writes no pin.
4. The server returns a `tofu` pin that opens → this is the pin, and it becomes the remembered one.
5. Otherwise → trust on first use (§7.6).

The key of the pin chosen in steps 2 to 4 is then compared with the published `identityPublicKey`; a
difference is "key changed". A client MUST NOT write a `tofu` pin, or replace the remembered one with
it, while a remembered pin exists.

**Forgetting a key.** The way out of "key changed" is a person's decision. The client offers "Forget
security key…" on the member, never as part of another action, and says: "<name>'s security key is not
the one you accepted before. This should not happen, even when someone is removed and added again.
Talk to <name> before you continue." Confirming deletes the remembered pin on this device only; §7.6
then applies, and the member shows as Unverified until a new verification. If the server still holds a
pin that does not match, the member must also be removed and added again.

### 7.6 Trust on first use

When a client needs a subject's key in a vault and holds no pin for it, neither on the server nor
remembered (§7.5), it uses the key on first sight. This is the case of a granter about to grant a
`pending` member, or of a member opening a grant from a granter it has not pinned. It seals the
subject's current `identityPublicKey` from the vault's member list as a `tofu` pin,
`PUT /vaults/:id/pins/:subjectId` ✱ `{kind: "tofu", pin}`, and only then uses the key. The UI
marks such members "Unverified" and offers "Verify…" (§7). Own identity is never pinned.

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
  edit, and re-encode the whole map. A conflict between a local edit and a newer server version
  is merged per top-level field (fields the local edit did not touch take the server's value),
  unknown fields included. Preserved means the same JSON value: a number keeps every digit, also
  beyond 2⁵³.
- References (`parentId`, `keyId`, `jumpHostIds`) are item ids of the **same vault**.
- Strings are free text unless stated; integers are JSON integers. A field MUST NOT carry an integer
  beyond ±(2⁵³ − 1), which common JSON parsers round; use a string.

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
maximum matters because a rolled-back server may also report an old vault `keyVersion`: rotation
re-seals every live item (§9), so such a blob can only come from a removed member or a rolled-back
server. Writers MUST seal only under `localMaxKeyVersion`.

An item whose `keyVersion` is **higher** than the grant the client holds means a rotation the client
has not caught up with: it MUST re-fetch its member record and open the new grant (§6.4) before
applying that change, and MUST NOT advance the vault's sync cursor past an item it cannot open. If
the server still offers only the older grant, the vault is shown as "Waiting for new key" and is
read-only until a matching grant arrives. While waiting, the client keeps showing the plaintext it had
already accepted and cached before it learned of the newer version (read-only, marked stale); the
`stale-key-version` rule applies to item versions **received** after that point, so a rotation in
progress never makes a vault look empty.

**Unreadable items.** A live item at the vault's current `keyVersion` whose blob does not open under
that key, or whose plaintext is not a valid item (§8.2, §8.3), is *unreadable*. It is not an error of
the vault, and the cursor moves past it. (An item with a **higher** `keyVersion` is not unreadable: the
rule above applies, and the cursor stays.) The client MUST keep its id, `rev` and blob in the cache.
If it holds an earlier version that opened, it MUST keep that version too, with the key that opens it,
across rotations. It shows "N items in <vault> can't be read" and offers, to those who can write:
- "Restore the last readable version", when it has one: a normal write on top of the current `rev`;
- "Delete": a tombstone (below).

Both need a person's confirmation. A client MUST NOT delete, overwrite or restore an unreadable item by
itself.

Deleting an item writes a tombstone: `deleted: true`, `blob: null`; the server discards the
ciphertext.

An item that is moved in from outside the account (from "Local only" vaults) is never merged. When the
account already has another version under its id, or deleted it, the account's state stays and the
moved item gives way: it is added as a separate item with a new id. A known host that differs or was
deleted is not added at all, so that a removed host key is not trusted again.

### 8.5 Writes whose answer was lost

A write that ended without an answer from the server may have been applied. Until a pull or a later
answer settles it, the client MUST treat the item as possibly on the server:

- It remembers, sealed, every version it sent without an answer. If a pull then returns an item whose
  opened plaintext bytes equal one of them, that write succeeded: this version becomes the base of the
  waiting change, as if the answer had arrived. (Compare plaintext, not blobs: a rotation re-seals the
  same bytes.)
- Deleting such an item locally MUST queue a tombstone, even if the item was new. With no known `rev`
  it is sent with `baseRev: 0`. If the write had arrived, the answer is `409 VERSION_CONFLICT`, and the
  client pulls and deletes at the current `rev`. If it had not, the tombstone also stops a late
  arrival. If someone else has changed the item since, the usual rule applies: a local delete wins.

## 9. Rotation and membership changes

### 9.1 Trigger

The server removes a member's record as soon as the member leaves the desired set (§6.5): an
access principal is removed or downgraded away, the member leaves the team or the vault
(`DELETE /vaults/:id/members/me`, direct principals only), the team is deleted, or the member
leaves or is removed from the workspace, is disabled or becomes a guest. With the record it
deletes the member's grant, the pins the member wrote in that vault and the pins about the member,
and ends all of the member's event streams (not when the member left the vault itself). From then
on the server serves them no ciphertext. If the member ever held a grant, it sets
`rotationPending = true`.

The first owner or manager device to sync rotates (§9.2) and shows "Rotating keys…". Until the
rotation lands, a removed member who obtains new ciphertext despite the server (breach,
collusion) can still read it; granters SHOULD rotate immediately. With no owner or manager app
open, removals are already enforced by the server and only the re-key waits. An owner or manager
can also rotate at any time.

### 9.2 Granter steps

1. Sync the vault to its current `changeSeq`.
2. `VK' = 32 random bytes`, `kv' = keyVersion + 1`.
3. For every live item: if its blob authenticates, re-seal the **same padded plaintext bytes** under
   `itemKey(VK')` with a new nonce (no re-parsing, so unknown kinds and fields survive, and so does a
   plaintext this client cannot read). If it does not authenticate, *carry* it: list the item with its
   current `rev` as `baseRev` and **the same blob, byte for byte**. Carrying is automatic, so an
   unreadable item never delays a rotation. It stays unreadable (§8.4).
4. For every `active` member (including the granter): a new grant at `kv'` to the key in the
   granter's pin for that member (own IK for itself), `granterId = self`. Members whose pin shows
   "key changed" (§7.5) get no grant and are listed in `pendingUserIds`. The vault owner may
   never be listed, and only the owner may list a manager; when that leaves a member the granter
   cannot grant, the granter does not rotate and shows the key change, so that the owner (or a
   verification) resolves it.
5. `POST /vaults/:id/rotate` ✱ `{fromKeyVersion, keyVersion: kv', grants, pendingUserIds, items:
   [{id, baseRev, blob}]}`.

The server applies it in one transaction only if `fromKeyVersion` is current, `kv' =
fromKeyVersion + 1`, `grants` plus `pendingUserIds` cover exactly the `active` members,
`pendingUserIds` contains neither the owner nor (unless the caller is the owner) a manager, every
grant has `granterId = caller`, `items` cover exactly the live items, and every `baseRev` matches;
otherwise `409` and the granter retries from step 1. It bumps `rev` and `seq` of every re-sealed
item, keeps tombstones (no blob), replaces grants, moves `pendingUserIds` to `pending`, sets
`keyVersion = kv'`, clears `rotationPending`, and emits events to members. Two granters racing:
`fromKeyVersion` makes one win; the other resyncs.

A granter that gets `409 ROTATION_MISMATCH` MUST read the vault again from cursor 0 before it retries,
so that its list covers every live item.

### 9.3 Other clients (mid-edit or offline outbox)

A write sealed under the old version gets `409 KEY_VERSION_MISMATCH {keyVersion}`. The client:
fetches its new grant and opens it (§6.2, §6.4), pulls changes (every item has a new `rev`),
rebases each pending edit onto the fetched plaintext with the usual per-field merge, re-seals
under the new `itemKey`, and retries with the new `baseRev`. Outbox entries for a vault the user
was removed from (`400 NOT_FOUND`) or is `pending` in (`403 PENDING_MEMBER`) are kept and shown:
"You no longer have access to <vault>. N unsynced changes" with "Copy to another vault" (§10) or
"Discard".

**When the vault comes back.** Changes kept from an earlier membership MUST survive the vault being
listed again, with the keys that open them. They are not sent by themselves: other people may have
changed the same items, and the version they were based on is gone. The client keeps showing them and
offers "Send to <vault>" (if the user can write there), "Copy to another vault" and "Discard". Sending
shows which items have changed since; for each of them the person chooses whether to replace the
current version.

**Refused changes.** A write refused for another lasting reason (`READ_ONLY`, `LIMIT_EXCEEDED`,
`VALIDATION_ERROR`, `PAYLOAD_TOO_LARGE`) is kept, counted and shown with its reason and the choices "Try
again", "Copy to another vault" and "Discard". It is rebased by later pulls like a waiting change, so
that trying again, or editing the item again, uses the current `rev`.

A client MUST NOT drop a kept or refused change without a person's choice, and MUST NOT show the vault
as fully synced while it holds one.

### 9.4 Limits and UI copy

The removed person keeps everything they downloaded before removal. Remove-access dialog
(normative intent): "<name> will lose access to new changes. They may have kept copies of
passwords and keys they could already see — rotate those credentials on your servers."

A device that never saw the rotation can be served the old grant by a malicious server; the
item rule in §8.4 and `localMaxKeyVersion` limit the damage on devices that have seen it, but a
brand-new device with an empty cache cannot detect a full rollback (non-goal, §1).

### 9.5 Owner succession and transfer

- **Transfer**: the owner calls `POST /vaults/:id/owner` ✱ `{userId}` for an `active` member. The
  new owner keeps its grant; the previous owner stays as a `manager` through a direct principal.
  No rotation is needed.
- **Succession**: when the owner leaves the desired set (left or removed from the workspace,
  disabled, made a guest), ownership passes to the earliest-joined `active` manager, else editor,
  else viewer. The server sets `rotationPending` and emits `owner-changed`. A vault with no
  `active` member left (only `pending` ones, or none) is soft-deleted and `deleted` is sent to its
  members. A soft-removed member's personal vault and key bundle are kept until the member
  is permanently deleted, so a re-activated member regains them.
