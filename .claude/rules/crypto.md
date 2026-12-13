---

paths:

- "docs/E2E.md"
- "docs/vectors/**"
- "apps/macos/Packages/TermioKit/Sources/VaultCrypto/**"
- "apps/macos/Packages/TermioKit/Tests/VaultCryptoTests/**"

---

# Crypto rules (E2E)

- `docs/E2E.md` is normative: HKDF labels (`termio/v1/...`), seal format
  (`0x01 ‖ nonce(12) ‖ ciphertext ‖ tag(16)`, AAD = `"termio/v1/" + label ‖
  context`), vault grants, item padding (64 B), rotation.
- Any change: update the spec, regenerate `docs/vectors/*.json`, and make
  `VaultCrypto` pass them (`make test`). Existing vectors stay byte-identical
  unless the format version changes.
- Only platform crypto (CryptoKit / Security). No third-party crypto.
- Labels, keychain service names and the bundle id are protocol constants,
  not branding: never rename them; say so in a comment where each is defined.
- The web portal never handles keys. The server only stores opaque blobs.
- Pairing and member grants must bind exactly what the user compared (SAS /
  security code); re-fetched requests must match before granting.
