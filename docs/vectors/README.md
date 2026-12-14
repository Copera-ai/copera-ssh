# Test vectors for `docs/E2E.md` and `docs/E2E-vaults.md`

The Swift `VaultCrypto` package generates these files from fixed inputs; its tests fail if a
committed file differs from the generator by a single byte. A second, independent implementation
(any language) MUST load the same files and reproduce every case, positive and negative. Vectors
are never written or edited by hand.

This README plus `docs/E2E.md` and `docs/E2E-vaults.md` (§6–§9) is everything a checker needs: every operation (`op`) below says
exactly which inputs it takes, what it computes (with the spec section) and which outputs or
error it expects.

## Regenerating

```sh
cd apps/macos/Packages/TermioKit
TERMIO_WRITE_VECTORS=1 swift test --filter VaultCryptoTests   # rewrite every file, then verify it
swift test --filter VaultCryptoTests                          # verify only (CI): fails on any drift
```

One run is enough: with the variable set, every file is written once before any test reads one.
Existing files stay byte-identical unless the spec's format version changes; a revision that
adds an operation or label adds a new file instead (`pin-tofu.json`, v1 rev 2).

## File format

UTF-8 JSON, 2-space indent, trailing newline:

```jsonc
{
  "spec": "termio/v1",
  "file": "seal",                     // file name without .json
  "description": "…",                 // free text
  "cases": [
    {
      "name": "seal identity-private", // free text, unique within the file
      "op": "seal",                    // the operation to run, see below
      "input": { … },
      "output": { … }                  // positive case: every listed field must match
    },
    {
      "name": "flipped tag bit",
      "op": "open",
      "input": { … },
      "error": "authentication"        // negative case: no "output"
    }
  ]
}
```

- A case has exactly one of `output` and `error`.
- **Positive case:** run the op on `input`. It must succeed, and every field in `output` must equal
  the computed value. An empty `output` (`{}`) means "succeeds, nothing to compare".
- **Negative case:** the op must fail with exactly this error code (E2E.md §2): `invalid-input`,
  `unsupported-format`, `authentication`, `checksum`, `commitment`, `padding`,
  `untrusted-granter` or `stale-key-version`.
- **Encodings:**
  - Binary values are **lowercase hex** strings; `""` is the empty byte string.
  - ObjectIds (`…Id` fields other than `itemId`) are 24-char lowercase hex, as in API JSON.
    Use their 12 raw bytes in contexts and hashes.
  - `itemId` is 22-char canonical base64url, as in API JSON. Use its 16 raw bytes.
  - `keyVersion`-like fields and `length` are JSON integers.
  - Text (`recoveryKey`, `text`, `sas`, `code`, `json`, `label`, `info`, `readiness`, `status`)
    is a JSON string.
- **Randomness is always an input:**
  - `nonce`: a 12-byte GCM nonce, or a 32-byte protocol nonce in `pairing`/`invitation`.
  - `ephemeralPrivate` / `ephemeralPrivates`: ephemeral scalars.
  - Other `…Private` fields: long-term scalars (32-byte big-endian P-256 `d`).
  - Derive public keys from scalars yourself (65-byte uncompressed SEC1); outputs list them so you
    can check.
  - Expose these as test-only entry points; production code never takes a nonce or ephemeral.
- **Order of checks** (E2E.md §2, "Order of checks and which code wins"); every op follows it:
  1. Parse and validate **every** input before any cryptography. Each of these is
     `invalid-input` in every op, opens included:
     - an ObjectId that is not exactly 24 lowercase hex chars (uppercase hex is non-canonical);
     - an itemId that is not 22 canonical base64url chars for 16 bytes (no `=`, URL alphabet,
       zero unused bits);
     - a public key that is not 65 bytes, does not start with `0x04`, or is not on the curve;
     - a private scalar outside `1 … n−1`, where n is the P-256 group order;
     - a `keyVersion` outside `1 … 2³¹−1`;
     - a sealed value shorter than 29 bytes.
  2. For a sealed value: format byte ≠ `0x01` → `unsupported-format`, then GCM failure →
     `authentication`.
  3. After a successful open: bad item padding → `padding`; a plaintext of the wrong shape →
     `invalid-input`. Wrong shape means JSON that does not parse, an item without a string
     `kind`, or a pin plaintext that is not a valid 65-byte point.
  4. Writers: item JSON longer than 65,532 bytes → `padding`.
- `seal(key, label, context, plaintext)` and `open(…)` always mean E2E.md §2: format byte `0x01`,
  then the nonce, then ciphertext ‖ tag, with `AAD = UTF8("termio/v1/" + label) ‖ context`.

## Fixed inputs

Every value is spelled out in each case's `input`. This table is for orientation only.

| Name | Value |
|---|---|
| MK (owner account) | `000102…1f` |
| MK (invitee account, used by pins sealed by the invitee) | `808182…9f` |
| VK (keyVersion 1) / VK' (keyVersion 2) | `202122…3f` / `404142…5f` |
| rk / second rk ("wrong key", contains `0` and `1` when encoded) | `606162…7d` / `08` × 30 |
| userId owner / invitee | `65a000000000000000000001` / `65a000000000000000000002` |
| deviceId A / D | `65a000000000000000000011` / `65a000000000000000000012` |
| vaultId / other vaultId | `65a000000000000000000021` / `65a000000000000000000022` |
| inviteId / pairing requestId | `65a000000000000000000031` / `65a000000000000000000041` |
| itemId / other itemId | `AAECAwQFBgcICQoLDA0ODw` (bytes `00…0f`) / bytes `f0…ff` |
| Scalars: identity owner, identity invitee, device A, device D | `11`×32, `22`×32, `33`×32, `44`×32 |
| Ephemeral scalars | `51`×32, `52`×32, `53`×32, `54`×32 |
| Protocol nonces nD / nO / nI | `a0…bf` / `c0…df` / `e0…ff` (some cases change the last byte) |
| P-256 order n (invalid scalar, in negatives) | `ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551` |
| Malformed ids in negatives | uppercase `65A0…`, 22-hex-char `65a0…00`, itemId `AAECAwQFBgcICQoLDA0ODx` (non-zero unused bits) |
| GCM nonces | `000000000000000000000001`, `…02`, … one distinct value per seal within a file |

## Operations per file

`L(x)` = `UTF8("termio/v1/" + x)`. `HKDF(ikm, name, salt)` = HKDF-SHA256 with info `L(name)`, 32 output bytes, empty salt unless given.

### `hkdf.json` (§3.1)

| op | input | output |
|---|---|---|
| `hkdf` | `ikm`, `info` (the full label text, e.g. `"termio/v1/wrap"`), `salt` (always `""`) | `okm` = HKDF-SHA256(ikm, salt, info), 32 B |
| `sha256` | `data` (= ownerProof) | `hash` = SHA-256(data) (= ownerProofHash) |

### `seal.json` (§2, §3.2)

| op | input | output / error |
|---|---|---|
| `seal` | `key` (32 B), `label` (name without prefix), `context`, `nonce` (12 B), `plaintext` | `blob`. Also check that `open` of `blob` returns `plaintext`. There is one case per label of §3.2 |
| `open` | `key`, `label`, `context`, `blob` | negatives only |

Check order for `open`:
1. `len(blob) < 29` → `invalid-input`.
2. First byte ≠ `0x01` → `unsupported-format`.
3. GCM failure → `authentication`.

### `recovery.json` (§4.2)

| op | input | output / error |
|---|---|---|
| `encode` | `rk` (30 B) | `recoveryKey`: 52 Crockford chars in 13 groups of 4 joined by `-` (ASCII hyphen). `recoveryKEK` = HKDF(rk, "recovery-kek") |
| `decode` | `text` (user input) | `rk`. Typos: `checksum` or `invalid-input` (rules of §4.2) |
| `wrap` | `rk`, `userId`, `mk`, `nonce` | `recoveryKEK`, `recoveryWrap` = seal(recoveryKEK, "mk-recovery", userId, MK) (61 B) |
| `unwrap` | `rk`, `userId`, `recoveryWrap` | `mk`. A wrong rk or wrong userId → `authentication` |

Encoding details for `recovery.json`:
- **Checksum:** the first 20 bits (MSB-first) of `SHA-256(L("recovery-check") ‖ rk)`, i.e.
  `h[0] << 12 | h[1] << 4 | h[2] >> 4`.
- **Bit stream:** the 240 key bits, then the 20 checksum bits; each run of 5 bits, MSB-first,
  indexes the alphabet `0123456789ABCDEFGHJKMNPQRSTVWXYZ`.
- **Decoder steps, in order:**
  1. Any byte ≥ 0x80 (non-ASCII) → `invalid-input`.
  2. Uppercase.
  3. Remove space, tab, CR, LF and `-`.
  4. Map `O→0`, `I→1`, `L→1`. Lowercase `o`, `i`, `l` work because step 2 uppercases first.
  5. A char not in the alphabet (e.g. `U`) → `invalid-input`.
  6. Not exactly 52 chars → `invalid-input`.
  7. Checksum mismatch → `checksum`.

### `identity.json` (§4.3, §4.5)

| op | input | output / error |
|---|---|---|
| `wrap` | `mk`, `userId`, `identityPrivate` (scalar), `nonce` | `wrapKey` = HKDF(MK,"wrap"); `identityPublicKey`; `ownerProof` = HKDF(MK,"owner-proof"); `ownerProofHash`; `identityPrivateWrap` = seal(wrapKey, "identity-private", userId, d) |
| `verify` | `mk`, `userId`, `identityPublicKey`, `identityPrivateWrap`, `ownerProofHash` (the server bundle) | `identityPrivate`. Any failure of §4.5 → `authentication` |

`verify` runs §4.5:
1. Check SHA-256(ownerProof) = `ownerProofHash`.
2. Open the wrap with userId as context.
3. Check that the public key derived from `d` equals `identityPublicKey`.

### `device-grant.json` (§5.2)

| op | input | output / error |
|---|---|---|
| `grant` | `mk`, `deviceId`, `devicePrivate` (derive devicePub from it), `ephemeralPrivate` (E), `nonce` | `devicePublicKey`; `approverPublicKey` = E_pub; `sharedSecret` = ECDH x-coordinate (32 B); `grantKey` = HKDF(sharedSecret, "device-grant", salt = E_pub ‖ devicePub); `wrap` = seal(grantKey, "device-grant", deviceId, MK) |
| `open` | `devicePrivate`, `deviceId`, `approverPublicKey`, `wrap` | `mk`. Malformed inputs → `invalid-input`: an off-curve key, a scalar of 0 or n, an uppercase id. GCM failure → `authentication` |

For `open`, the salt uses `approverPublicKey ‖ (public key of devicePrivate)`.

### `pairing.json` (§5.3)

| op | input | output / error |
|---|---|---|
| `commitment` | `devicePublicKey`, `nonce` (nD, 32 B) | `commitment` = SHA-256(L("pair-commit") ‖ devicePub ‖ nD) |
| `verifyCommitment` | `devicePublicKey`, `nonce`, `commitment` | `{}`. Mismatch → `commitment` (constant-time compare) |
| `sas` | `requestId`, `devicePublicKey`, `approverPublicKey`, `nonce` | `digest` = SHA-256(L("sas") ‖ requestId(12) ‖ devicePub ‖ E_pub ‖ nD); `sas` = u32be(digest[0..4]) mod 10⁶, zero-padded to 6 digits, written as 3 digits, one ASCII space (U+0020), 3 digits (`"022 850"`). At least one case starts with `0` |

### `vault-grant.json` (§6.2)

| op | input | output / error |
|---|---|---|
| `grant` | `vaultId`, `granterId`, `granterPrivate` (IK_g), `userId` (member m), `memberPublicKey` (IK_m_pub), `keyVersion`, `vk`, `ephemeralPrivate`, `nonce` | `granterPublicKey`; `ephemeralPublicKey`; `context` = vaultId ‖ userId ‖ u32be(keyVersion); `ikm` = ECDH(E, IK_m) ‖ ECDH(IK_g, IK_m) (64 B); `grantKey` = HKDF(ikm, "vault-grant", salt = E_pub ‖ IK_g_pub ‖ IK_m_pub); `wrap` = seal(grantKey, "vault-grant", context, VK) |
| `open` | `vaultId`, `userId`, `keyVersion`, `memberPrivate`, `granterPublicKey` (the trust-anchor key: own IK or the pinned owner key), `ephemeralPublicKey`, `wrap` | `vk`. Malformed inputs → `invalid-input` (step 1 above). GCM failure → `authentication` |
| `context` | `vaultId`, `userId`, `keyVersion` | `context`, `keyVersionBytes` (u32be). A keyVersion outside 1 … 2³¹−1, or a malformed id → `invalid-input` |

For `open`, `ikm` = ECDH(memberPriv, E_pub) ‖ ECDH(memberPriv, granterPub), and the salt uses
`ephemeralPublicKey ‖ granterPublicKey ‖ public key of memberPrivate`.

`grant` negatives are `invalid-input` and come from malformed inputs: keyVersion 0 or 2³¹, an
off-curve member key, granter scalar n, ephemeral scalar 0.

`open` is the bare primitive. Once the inputs are valid, every failure is the GCM step and so
`authentication`. That covers a different granter key, the wrong vaultId/userId/keyVersion, and
another member's key. Mapping to `untrusted-granter` happens in the trust-anchor layer of §6.2,
which these vectors do not model.

### `pin.json` (§7.5)

| op | input | output / error |
|---|---|---|
| `seal` | `mk` (of the pinning user), `vaultId`, `subjectUserId`, `subjectPublicKey`, `nonce` | `wrapKey` = HKDF(MK, "wrap"); `pin` = seal(wrapKey, "pin", vaultId ‖ subjectUserId, subjectPub) (94 B) |
| `open` | `mk`, `vaultId`, `subjectUserId`, `pin` | `subjectPublicKey`. Swapped subject or another account's MK → `authentication`. Malformed id → `invalid-input`. An authentic pin whose plaintext is not a valid 65-byte point → `invalid-input` (checked after the open) |
| `status` | `pinnedPublicKey`, `publishedPublicKey` | `status`: `"matches"` if they are byte-equal (constant-time), else `"key-changed"` |

The `memberPin` case is sealed with the owner MK `000102…1f`. The `ownerPin` case is sealed with
the invitee MK `808182…9f`.

### `pin-tofu.json` (§7.5, v1 rev 2)

Added by revision 2 as a new file so that the eleven files above stay byte-identical. Every case
carries `kind`: `"verified"` selects label `pin`, `"tofu"` selects label `pin-tofu`. Any other
`kind` is `invalid-input`, checked before any cryptography.

| op | input | output / error |
|---|---|---|
| `seal` | `kind`, `mk` (of the pinning user), `vaultId`, `subjectUserId`, `subjectPublicKey`, `nonce` | `wrapKey` = HKDF(MK, "wrap"); `pin` = seal(wrapKey, label(kind), vaultId ‖ subjectUserId, subjectPub) (94 B). The `verified` case uses the inputs of `pin.json`'s `memberPin` case and yields the same bytes |
| `open` | `kind`, `mk`, `vaultId`, `subjectUserId`, `pin` | `subjectPublicKey`. A pin opened with the other kind's label, a swapped subject or another account's MK → `authentication`. An authentic pin whose plaintext is not a valid 65-byte point → `invalid-input` |

### `invitation.json` (§7.1)

| op | input | output / error |
|---|---|---|
| `commitment` | `inviteId`, `vaultId`, `inviteePublicKey`, `inviteeNonce` | `commitment` = SHA-256(L("invite-commit") ‖ inviteId ‖ vaultId ‖ IK_i_pub ‖ nI) |
| `verifyCommitment` | the same + `commitment` | `{}`. Mismatch → `commitment` |
| `code` | `inviteId`, `vaultId`, `ownerPublicKey`, `inviteePublicKey`, `ownerNonce`, `inviteeNonce` | `digest` = SHA-256(L("member-code") ‖ inviteId ‖ vaultId ‖ IK_o_pub ‖ IK_i_pub ‖ nO ‖ nI); `code` formatted like the SAS (one ASCII space) |

One `code` case starts with `0`. The case named `nO and nI swapped …` has the two nonces
exchanged; its code differs from the case named `code`.

### `item.json` (§8.2–8.4)

| op | input | output / error |
|---|---|---|
| `pad` | `length` (int), `fill` (1 byte hex) | Content is `length` copies of the `fill` byte. Outputs: `paddedLength`; `paddingLength` (the number of zero bytes p); `paddedSha256` = SHA-256 of the whole padded buffer; and `padded` (full hex) only when `paddedLength` ≤ 256. `length` > 65,532 → `padding` |
| `unpad` | `padded` | `content`. Errors → `padding` |
| `seal` | `vk`, `keyVersion`, `vaultId`, `itemId`, `json` (the exact UTF-8 bytes to seal), `nonce` | `itemKey` = HKDF(VK, "item"); `padded` = pad(json); `blob` = seal(itemKey, "item", vaultId ‖ itemId, padded). Malformed id or keyVersion out of range → `invalid-input`. JSON over 65,532 bytes → `padding` |
| `open` | `vk`, `keyVersion`, `vaultId`, `itemId`, `blob` | `json`. Unpad, then **parse** and compare as JSON values, not bytes |

`open` errors, in check order:
1. Malformed id or keyVersion → `invalid-input`.
2. GCM failure → `authentication`.
3. Bad padding → `padding`.
4. JSON that does not parse, or no string `kind` → `invalid-input`.

`padded` is `u32be(len) ‖ content ‖ zeros` up to the next multiple of 64.

`unpad` fails with `padding` when:
- the length is < 4 or not a multiple of 64;
- the buffer is longer than 65,536;
- `4 + len` is greater than the buffer length;
- any padding byte is non-zero (the empty buffer is one negative case).

`seal` covers five items:
- a `host` with every field, the reserved ones and an unknown `x-future` object;
- a `group`;
- a `key` (placeholder text, not a real key);
- a `knownHost`;
- an unknown kind `snippet`.

The `open` negatives include:
- another itemId, another vaultId, and VK' presented as keyVersion 2 (`authentication`);
- authentic blobs over a padded buffer with a non-zero padding byte (`padding`), JSON that does not
  parse, and an object without `kind` (both `invalid-input`).

### `rotation.json` (§9.2, §6.4, §8.4)

| op | input | output / error |
|---|---|---|
| `rotate` | `vaultId`, `ownerId`, `ownerPrivate`, `vk` + `keyVersion` (old), `newVk` + `newKeyVersion`, `items` [{`itemId`, `blob`}], `recipients` [{`userId`, `publicKey`}], `nonces` [12 B…], `ephemeralPrivates` [32 B…] | `items` [{`itemId`, `padded`, `blob`}], `grants` [{`userId`, `keyVersion`, `granterId`, `ephemeralPublicKey`, `wrap`}] |
| `checkItem` | `itemKeyVersion`, `vaultKeyVersion` | `{}`. If item < vault → `stale-key-version` |
| `classifyItem` | `itemKeyVersion`, `vaultKeyVersion`, `localMaxKeyVersion` | `readiness`: `"openable"` or `"awaiting-newer-grant"` |
| `acceptGrant` | `keyVersion`, `localMaxKeyVersion` | `localMaxKeyVersion` (the new value = `keyVersion`). If `keyVersion` < local max → `stale-key-version` |

**`rotate`, step by step:**
1. For item i: open `blob` with itemKey(vk) and context vaultId ‖ itemId. Re-seal the **same
   padded bytes** under itemKey(newVk) with `nonces[i]`. Output `padded` is those bytes, identical
   before and after.
2. For recipient j: build a vault grant (§6.2) with granter = `ownerPrivate`, granterId =
   `ownerId`, member = recipient, keyVersion = `newKeyVersion`, VK = `newVk`, E =
   `ephemeralPrivates[j]`, nonce = `nonces[len(items) + j]`.
3. **Nonce order:** all items first, in order, then all grants, in order. Every nonce is used
   exactly once.
4. `newKeyVersion` MUST equal `keyVersion + 1`; anything else is `invalid-input` (no vector).
5. **Output order:** `items` are in input order; `grants` are in `recipients` order. The owner is
   included as a recipient with its own key.
6. **Output encodings:** `itemId` is 22-char base64url; `padded`, `blob`, `ephemeralPublicKey` and
   `wrap` are hex; `userId` and `granterId` are 24-hex ObjectIds; `keyVersion` is an integer
   (= `newKeyVersion`).

**`classifyItem`** (§8.4). These are the same three outcomes as the spec's wording: stale means
`itemKeyVersion < max(vaultKeyVersion, localMaxKeyVersion)`.
- item < max(vaultKeyVersion, localMaxKeyVersion) → `stale-key-version`.
- else item > localMaxKeyVersion → `"awaiting-newer-grant"`. Re-fetch the grant and do not
  advance the cursor; this is not an error.
- else → `"openable"`.

## Conformance

An implementation conforms when every case in every file passes. Each new implementation adds its
own runner that dispatches on `op` and treats an unknown `op` as a failure.
