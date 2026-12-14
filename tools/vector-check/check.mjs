#!/usr/bin/env node
// Independent checker for docs/vectors/*.json, written from docs/E2E.md and
// docs/vectors/README.md only (§6–§9 of the spec are in docs/E2E-vaults.md).
// Uses node:crypto exclusively; no dependencies.
// Run: node tools/vector-check/check.mjs [vectorsDir]
import crypto from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const VECTORS = process.argv[2] ?? path.resolve(here, "../../docs/vectors");

// ---------- errors ----------
class E2EError extends Error {
  constructor(code, why) {
    super(`${code}: ${why}`);
    this.code = code;
  }
}
const fail = (code, why) => {
  throw new E2EError(code, why);
};

// ---------- encodings (README "Encodings", E2E §2) ----------
const hex = (s) => {
  if (typeof s !== "string" || !/^([0-9a-f]{2})*$/.test(s))
    fail("invalid-input", `not lowercase hex: ${s}`);
  return Buffer.from(s, "hex");
};
const toHex = (b) => Buffer.from(b).toString("hex");
// E2E §2 "Ids as context": ObjectId = 24 lowercase hex -> 12 raw bytes; uppercase is non-canonical.
const oid = (s) => {
  if (typeof s !== "string" || !/^[0-9a-f]{24}$/.test(s))
    fail("invalid-input", `bad ObjectId ${s}`);
  return Buffer.from(s, "hex");
};
// E2E §2 "Binary in JSON": canonical base64url, no padding, unused trailing bits zero.
const b64uDecode = (s) => {
  if (
    typeof s !== "string" ||
    !/^[A-Za-z0-9_-]*$/.test(s) ||
    s.length % 4 === 1
  )
    fail("invalid-input", `bad base64url ${s}`);
  const b = Buffer.from(s, "base64url");
  if (b.toString("base64url") !== s)
    fail("invalid-input", `non-canonical base64url ${s}`);
  return b;
};
// E2E §2 / §8.1: item id = 16 random bytes, 22 base64url chars.
const itemId = (s) => {
  if (typeof s !== "string" || s.length !== 22)
    fail("invalid-input", `itemId must be 22 chars: ${s}`);
  const b = b64uDecode(s);
  if (b.length !== 16) fail("invalid-input", "itemId must be 16 bytes");
  return b;
};
const u32be = (n) => {
  const b = Buffer.alloc(4);
  b.writeUInt32BE(n);
  return b;
};
// E2E §2 "Integers": keyVersion valid range 1 … 2^31−1.
const keyVersionBytes = (kv) => {
  if (!Number.isSafeInteger(kv) || kv < 1 || kv > 0x7fffffff)
    fail("invalid-input", `keyVersion out of range: ${kv}`);
  return u32be(kv);
};

// ---------- primitives (E2E §2) ----------
const L = (name) => Buffer.from("termio/v1/" + name, "utf8");
const sha256 = (...parts) =>
  crypto.createHash("sha256").update(Buffer.concat(parts)).digest();
const hkdfRaw = (ikm, salt, info) =>
  Buffer.from(crypto.hkdfSync("sha256", ikm, salt, info, 32));
const HKDF = (ikm, name, salt = Buffer.alloc(0)) => hkdfRaw(ikm, salt, L(name));
const hashLabel = (label, ...parts) => sha256(L(label), ...parts);
const ctEqual = (a, b) => a.length === b.length && crypto.timingSafeEqual(a, b);

// seal(key, label, context, plaintext) = 0x01 ‖ nonce(12) ‖ ct ‖ tag(16), AAD = L(label) ‖ context
function seal(key, label, context, plaintext, nonce) {
  if (key.length !== 32) fail("invalid-input", "key must be 32 bytes");
  if (nonce.length !== 12) fail("invalid-input", "nonce must be 12 bytes");
  const c = crypto.createCipheriv("aes-256-gcm", key, nonce);
  c.setAAD(Buffer.concat([L(label), context]));
  const ct = Buffer.concat([c.update(plaintext), c.final()]);
  return Buffer.concat([Buffer.from([1]), nonce, ct, c.getAuthTag()]);
}
// README "Check order for open": len < 29 → invalid-input; byte0 ≠ 1 → unsupported-format; GCM → authentication.
function open(key, label, context, blob) {
  if (blob.length < 29)
    fail("invalid-input", `blob of ${blob.length} bytes < 29`);
  if (blob[0] !== 0x01) fail("unsupported-format", `format byte ${blob[0]}`);
  if (key.length !== 32) fail("invalid-input", "key must be 32 bytes");
  const nonce = blob.subarray(1, 13),
    ct = blob.subarray(13, blob.length - 16),
    tag = blob.subarray(blob.length - 16);
  try {
    const d = crypto.createDecipheriv("aes-256-gcm", key, nonce);
    d.setAAD(Buffer.concat([L(label), context]));
    d.setAuthTag(tag);
    return Buffer.concat([d.update(ct), d.final()]);
  } catch {
    fail("authentication", "GCM tag mismatch");
  }
}

// ---------- P-256 (E2E §2) ----------
const P = 0xffffffff00000001000000000000000000000000ffffffffffffffffffffffffn;
const B = 0x5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604bn;
const N = 0xffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551n;
const big = (b) => BigInt("0x" + (toHex(b) || "0"));
// "Readers MUST check length, prefix and that the point is on the curve."
function decodePub(pub) {
  if (pub.length !== 65)
    fail("invalid-input", `public key length ${pub.length}`);
  if (pub[0] !== 0x04) fail("invalid-input", `public key prefix ${pub[0]}`);
  const x = big(pub.subarray(1, 33)),
    y = big(pub.subarray(33));
  if (x >= P || y >= P) fail("invalid-input", "coordinate ≥ p");
  const lhs = (y * y) % P,
    rhs = (((((x * x) % P) * x - 3n * x + B) % P) + P) % P;
  if (lhs !== rhs) fail("invalid-input", "point not on P-256");
  return pub;
}
function scalar(d) {
  if (d.length !== 32) fail("invalid-input", "scalar must be 32 bytes");
  const v = big(d);
  if (v === 0n || v >= N) fail("invalid-input", "scalar out of range");
  return d;
}
const ecdhFor = (d) => {
  const e = crypto.createECDH("prime256v1");
  e.setPrivateKey(scalar(d));
  return e;
};
const pubOf = (d) => ecdhFor(d).getPublicKey(null, "uncompressed");
// ECDH output = 32-byte x-coordinate.
const ECDH = (d, pub) => {
  decodePub(pub);
  try {
    return ecdhFor(d).computeSecret(pub);
  } catch (e) {
    fail("invalid-input", `ECDH: ${e.message}`);
  }
};

// ---------- recovery key (E2E §4.2) ----------
const CROCKFORD = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
function rkEncode(rk) {
  if (rk.length !== 30) fail("invalid-input", "rk must be 30 bytes");
  const chk = hashLabel("recovery-check", rk);
  // 240 key bits then the first 20 checksum bits, MSB-first, 5 bits per char.
  const bits = (big(rk) << 20n) | (big(chk.subarray(0, 3)) >> 4n);
  const chars = [];
  for (let i = 51; i >= 0; i--)
    chars.push(CROCKFORD[Number((bits >> BigInt(i * 5)) & 31n)]);
  const s = chars.join("");
  return s.match(/.{4}/g).join("-");
}
function rkDecode(text) {
  // "input MUST be ASCII; uppercase; strip spaces, tabs, CR, LF and -; map O→0, I→1, L→1."
  if ([...text].some((c) => c.charCodeAt(0) > 0x7f))
    fail("invalid-input", "non-ASCII");
  const s = text
    .toUpperCase()
    .replace(/[ \t\r\n-]/g, "")
    .replace(/O/g, "0")
    .replace(/[IL]/g, "1");
  if (s.length !== 52) fail("invalid-input", `length ${s.length}`);
  let bits = 0n;
  for (const ch of s) {
    const v = CROCKFORD.indexOf(ch);
    if (v < 0) fail("invalid-input", `invalid char ${ch}`);
    bits = (bits << 5n) | BigInt(v);
  }
  const rk = Buffer.from((bits >> 20n).toString(16).padStart(60, "0"), "hex");
  const want = Number(bits & 0xfffffn);
  const chk = hashLabel("recovery-check", rk);
  const got = Number(big(chk.subarray(0, 3)) >> 4n);
  if (!ctEqual(u32be(want), u32be(got)))
    fail("checksum", "recovery checksum mismatch");
  return rk;
}

// ---------- device grant (E2E §5.2) ----------
function deviceGrant({ mk, deviceId, devicePrivate, ephemeralPrivate, nonce }) {
  const devPub = pubOf(devicePrivate),
    ePub = pubOf(ephemeralPrivate);
  const shared = ECDH(ephemeralPrivate, devPub);
  const grantKey = HKDF(shared, "device-grant", Buffer.concat([ePub, devPub]));
  return {
    devicePublicKey: devPub,
    approverPublicKey: ePub,
    sharedSecret: shared,
    grantKey,
    wrap: seal(grantKey, "device-grant", deviceId, mk, nonce),
  };
}
function deviceOpen({ devicePrivate, deviceId, approverPublicKey, wrap }) {
  const devPub = pubOf(devicePrivate);
  const shared = ECDH(devicePrivate, approverPublicKey);
  const grantKey = HKDF(
    shared,
    "device-grant",
    Buffer.concat([approverPublicKey, devPub]),
  );
  return open(grantKey, "device-grant", deviceId, wrap);
}

// ---------- vault grant (E2E §6.2) ----------
const vaultContext = (vaultId, userId, kv) =>
  Buffer.concat([vaultId, userId, keyVersionBytes(kv)]);
function vaultGrant({
  vaultId,
  granterPrivate,
  userId,
  memberPublicKey,
  keyVersion,
  vk,
  ephemeralPrivate,
  nonce,
}) {
  const gPub = pubOf(granterPrivate),
    ePub = pubOf(ephemeralPrivate);
  decodePub(memberPublicKey);
  const ikm = Buffer.concat([
    ECDH(ephemeralPrivate, memberPublicKey),
    ECDH(granterPrivate, memberPublicKey),
  ]);
  const grantKey = HKDF(
    ikm,
    "vault-grant",
    Buffer.concat([ePub, gPub, memberPublicKey]),
  );
  const context = vaultContext(vaultId, userId, keyVersion);
  return {
    granterPublicKey: gPub,
    ephemeralPublicKey: ePub,
    context,
    ikm,
    grantKey,
    wrap: seal(grantKey, "vault-grant", context, vk, nonce),
  };
}
function vaultOpen({
  vaultId,
  userId,
  keyVersion,
  memberPrivate,
  granterPublicKey,
  ephemeralPublicKey,
  wrap,
}) {
  const mPub = pubOf(memberPrivate);
  const ikm = Buffer.concat([
    ECDH(memberPrivate, ephemeralPublicKey),
    ECDH(memberPrivate, granterPublicKey),
  ]);
  const grantKey = HKDF(
    ikm,
    "vault-grant",
    Buffer.concat([ephemeralPublicKey, granterPublicKey, mPub]),
  );
  return open(
    grantKey,
    "vault-grant",
    vaultContext(vaultId, userId, keyVersion),
    wrap,
  );
}

// ---------- items (E2E §8.3, §8.4) ----------
const MAX_PADDED = 65536;
function pad(content) {
  // E2E §2 "Order of checks": writers reject item JSON longer than 65,532 bytes with `padding`.
  if (4 + content.length > MAX_PADDED)
    fail("padding", `content ${content.length} > 65532`);
  const p = (64 - ((4 + content.length) % 64)) % 64;
  return {
    padded: Buffer.concat([u32be(content.length), content, Buffer.alloc(p)]),
    p,
  };
}
function unpad(padded) {
  if (padded.length < 4 || padded.length % 64 !== 0)
    fail("padding", `length ${padded.length}`);
  if (padded.length > MAX_PADDED) fail("padding", "too long");
  const len = padded.readUInt32BE(0);
  if (4 + len > padded.length) fail("padding", "length prefix beyond buffer");
  for (let i = 4 + len; i < padded.length; i++)
    if (padded[i] !== 0) fail("padding", "non-zero padding byte");
  return padded.subarray(4, 4 + len);
}
const itemKey = (vk) => HKDF(vk, "item");
const itemCtx = (vaultId, iid) => Buffer.concat([vaultId, iid]);

// ---------- dispatch ----------
const deepEqual = (a, b) =>
  JSON.stringify(canon(a)) === JSON.stringify(canon(b));
const canon = (v) =>
  Array.isArray(v)
    ? v.map(canon)
    : v && typeof v === "object"
      ? Object.fromEntries(
          Object.keys(v)
            .sort()
            .map((k) => [k, canon(v[k])]),
        )
      : v;
// Convert computed Buffers to the vectors' hex convention.
const enc = (v) =>
  Buffer.isBuffer(v) || v instanceof Uint8Array
    ? toHex(v)
    : Array.isArray(v)
      ? v.map(enc)
      : v && typeof v === "object"
        ? Object.fromEntries(Object.entries(v).map(([k, x]) => [k, enc(x)]))
        : v;
const sixDigits = (digest) => {
  const s = String(digest.readUInt32BE(0) % 1_000_000).padStart(6, "0");
  return `${s.slice(0, 3)} ${s.slice(3)}`;
};

// E2E §7.5 (v1 rev 2): the pin kind selects the label; anything else is invalid-input.
const PIN_LABELS = { verified: "pin", tofu: "pin-tofu" };
const pinLabel = (kind) =>
  Object.hasOwn(PIN_LABELS, kind)
    ? PIN_LABELS[kind]
    : fail("invalid-input", `unknown pin kind ${kind}`);

const ops = {
  hkdf: {
    hkdf: (i) => ({
      okm: hkdfRaw(hex(i.ikm), hex(i.salt), Buffer.from(i.info, "utf8")),
    }),
    sha256: (i) => ({ hash: sha256(hex(i.data)) }),
  },
  seal: {
    seal: (i) => {
      const key = hex(i.key),
        ctx = hex(i.context),
        pt = hex(i.plaintext);
      const blob = seal(key, i.label, ctx, pt, hex(i.nonce));
      const back = open(key, i.label, ctx, blob);
      if (!back.equals(pt)) throw new Error("open(seal(x)) != x");
      return { blob };
    },
    open: (i) => ({
      plaintext: open(hex(i.key), i.label, hex(i.context), hex(i.blob)),
    }),
  },
  recovery: {
    encode: (i) => ({
      recoveryKey: rkEncode(hex(i.rk)),
      recoveryKEK: HKDF(hex(i.rk), "recovery-kek"),
    }),
    decode: (i) => ({ rk: rkDecode(i.text) }),
    wrap: (i) => {
      const kek = HKDF(hex(i.rk), "recovery-kek");
      return {
        recoveryKEK: kek,
        recoveryWrap: seal(
          kek,
          "mk-recovery",
          oid(i.userId),
          hex(i.mk),
          hex(i.nonce),
        ),
      };
    },
    unwrap: (i) => ({
      mk: open(
        HKDF(hex(i.rk), "recovery-kek"),
        "mk-recovery",
        oid(i.userId),
        hex(i.recoveryWrap),
      ),
    }),
  },
  identity: {
    wrap: (i) => {
      const mk = hex(i.mk),
        d = scalar(hex(i.identityPrivate));
      const wrapKey = HKDF(mk, "wrap"),
        ownerProof = HKDF(mk, "owner-proof");
      return {
        wrapKey,
        identityPublicKey: pubOf(d),
        ownerProof,
        ownerProofHash: sha256(ownerProof),
        identityPrivateWrap: seal(
          wrapKey,
          "identity-private",
          oid(i.userId),
          d,
          hex(i.nonce),
        ),
      };
    },
    // E2E §4.5: any failure → authentication.
    verify: (i) => {
      const mk = hex(i.mk);
      if (!ctEqual(sha256(HKDF(mk, "owner-proof")), hex(i.ownerProofHash)))
        fail("authentication", "ownerProofHash mismatch");
      const d = open(
        HKDF(mk, "wrap"),
        "identity-private",
        oid(i.userId),
        hex(i.identityPrivateWrap),
      );
      let pub;
      try {
        pub = pubOf(d);
      } catch {
        fail("authentication", "unwrapped scalar invalid");
      }
      if (!ctEqual(pub, hex(i.identityPublicKey)))
        fail("authentication", "derived public key differs from bundle");
      return { identityPrivate: d };
    },
  },
  "device-grant": {
    grant: (i) =>
      deviceGrant({
        mk: hex(i.mk),
        deviceId: oid(i.deviceId),
        devicePrivate: hex(i.devicePrivate),
        ephemeralPrivate: hex(i.ephemeralPrivate),
        nonce: hex(i.nonce),
      }),
    open: (i) => ({
      mk: deviceOpen({
        devicePrivate: hex(i.devicePrivate),
        deviceId: oid(i.deviceId),
        approverPublicKey: hex(i.approverPublicKey),
        wrap: hex(i.wrap),
      }),
    }),
  },
  pairing: {
    commitment: (i) => ({
      commitment: hashLabel(
        "pair-commit",
        decodePub(hex(i.devicePublicKey)),
        hex(i.nonce),
      ),
    }),
    verifyCommitment: (i) => {
      const c = hashLabel(
        "pair-commit",
        decodePub(hex(i.devicePublicKey)),
        hex(i.nonce),
      );
      if (!ctEqual(c, hex(i.commitment)))
        fail("commitment", "pairing commitment mismatch");
      return {};
    },
    sas: (i) => {
      const digest = hashLabel(
        "sas",
        oid(i.requestId),
        decodePub(hex(i.devicePublicKey)),
        decodePub(hex(i.approverPublicKey)),
        hex(i.nonce),
      );
      return { digest, sas: sixDigits(digest) };
    },
  },
  "vault-grant": {
    grant: (i) =>
      vaultGrant({
        vaultId: oid(i.vaultId),
        granterPrivate: hex(i.granterPrivate),
        userId: oid(i.userId),
        memberPublicKey: hex(i.memberPublicKey),
        keyVersion: i.keyVersion,
        vk: hex(i.vk),
        ephemeralPrivate: hex(i.ephemeralPrivate),
        nonce: hex(i.nonce),
      }),
    open: (i) => ({
      vk: vaultOpen({
        vaultId: oid(i.vaultId),
        userId: oid(i.userId),
        keyVersion: i.keyVersion,
        memberPrivate: hex(i.memberPrivate),
        granterPublicKey: hex(i.granterPublicKey),
        ephemeralPublicKey: hex(i.ephemeralPublicKey),
        wrap: hex(i.wrap),
      }),
    }),
    context: (i) => ({
      context: vaultContext(oid(i.vaultId), oid(i.userId), i.keyVersion),
      keyVersionBytes: keyVersionBytes(i.keyVersion),
    }),
  },
  pin: {
    seal: (i) => {
      const wrapKey = HKDF(hex(i.mk), "wrap");
      const pin = seal(
        wrapKey,
        "pin",
        Buffer.concat([oid(i.vaultId), oid(i.subjectUserId)]),
        decodePub(hex(i.subjectPublicKey)),
        hex(i.nonce),
      );
      if (pin.length !== 94) throw new Error(`pin length ${pin.length}`);
      return { wrapKey, pin };
    },
    open: (i) => {
      const pt = open(
        HKDF(hex(i.mk), "wrap"),
        "pin",
        Buffer.concat([oid(i.vaultId), oid(i.subjectUserId)]),
        hex(i.pin),
      );
      return { subjectPublicKey: decodePub(pt) };
    },
    status: (i) => ({
      status: ctEqual(hex(i.pinnedPublicKey), hex(i.publishedPublicKey))
        ? "matches"
        : "key-changed",
    }),
  },
  // v1 rev 2, E2E §7.5: kind "verified" -> label "pin", kind "tofu" -> label "pin-tofu".
  "pin-tofu": {
    seal: (i) => {
      const label = pinLabel(i.kind);
      const wrapKey = HKDF(hex(i.mk), "wrap");
      const pin = seal(
        wrapKey,
        label,
        Buffer.concat([oid(i.vaultId), oid(i.subjectUserId)]),
        decodePub(hex(i.subjectPublicKey)),
        hex(i.nonce),
      );
      if (pin.length !== 94) throw new Error(`pin length ${pin.length}`);
      return { wrapKey, pin };
    },
    open: (i) => {
      const label = pinLabel(i.kind);
      const pt = open(
        HKDF(hex(i.mk), "wrap"),
        label,
        Buffer.concat([oid(i.vaultId), oid(i.subjectUserId)]),
        hex(i.pin),
      );
      return { subjectPublicKey: decodePub(pt) };
    },
  },
  invitation: {
    commitment: (i) => ({
      commitment: hashLabel(
        "invite-commit",
        oid(i.inviteId),
        oid(i.vaultId),
        decodePub(hex(i.inviteePublicKey)),
        hex(i.inviteeNonce),
      ),
    }),
    verifyCommitment: (i) => {
      const c = hashLabel(
        "invite-commit",
        oid(i.inviteId),
        oid(i.vaultId),
        decodePub(hex(i.inviteePublicKey)),
        hex(i.inviteeNonce),
      );
      if (!ctEqual(c, hex(i.commitment)))
        fail("commitment", "invitation commitment mismatch");
      return {};
    },
    code: (i) => {
      const digest = hashLabel(
        "member-code",
        oid(i.inviteId),
        oid(i.vaultId),
        decodePub(hex(i.ownerPublicKey)),
        decodePub(hex(i.inviteePublicKey)),
        hex(i.ownerNonce),
        hex(i.inviteeNonce),
      );
      return { digest, code: sixDigits(digest) };
    },
  },
  item: {
    pad: (i) => {
      const fill = hex(i.fill);
      if (fill.length !== 1) fail("invalid-input", "fill must be 1 byte");
      if (!Number.isSafeInteger(i.length) || i.length < 0)
        fail("invalid-input", "bad length");
      const { padded, p } = pad(Buffer.alloc(i.length, fill[0]));
      const out = {
        paddedLength: padded.length,
        paddingLength: p,
        paddedSha256: sha256(padded),
      };
      if (padded.length <= 256) out.padded = padded;
      return out;
    },
    unpad: (i) => ({ content: unpad(hex(i.padded)) }),
    seal: (i) => {
      keyVersionBytes(i.keyVersion);
      const k = itemKey(hex(i.vk));
      const { padded } = pad(Buffer.from(i.json, "utf8"));
      return {
        itemKey: k,
        padded,
        blob: seal(
          k,
          "item",
          itemCtx(oid(i.vaultId), itemId(i.itemId)),
          padded,
          hex(i.nonce),
        ),
      };
    },
    open: (i) => {
      keyVersionBytes(i.keyVersion);
      const padded = open(
        itemKey(hex(i.vk)),
        "item",
        itemCtx(oid(i.vaultId), itemId(i.itemId)),
        hex(i.blob),
      );
      // E2E §2: after a successful open, bad padding → padding; JSON that does not parse or
      // an object without (string) `kind` → invalid-input.
      const text = unpad(padded);
      let v;
      try {
        v = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(text));
      } catch (e) {
        fail("invalid-input", `item plaintext is not JSON: ${e.message}`);
      }
      if (
        !v ||
        typeof v !== "object" ||
        Array.isArray(v) ||
        typeof v.kind !== "string"
      )
        fail("invalid-input", "item without string kind");
      return { json: v };
    },
  },
  rotation: {
    rotate: (i) => {
      const vaultId = oid(i.vaultId),
        oldKey = itemKey(hex(i.vk)),
        newKey = itemKey(hex(i.newVk));
      keyVersionBytes(i.keyVersion);
      if (i.newKeyVersion !== i.keyVersion + 1)
        fail("invalid-input", "newKeyVersion must be keyVersion + 1");
      const nonces = i.nonces.map(hex);
      if (nonces.length !== i.items.length + i.recipients.length)
        fail("invalid-input", "nonce count");
      if (i.ephemeralPrivates.length !== i.recipients.length)
        fail("invalid-input", "ephemeral count");
      const items = i.items.map((it, k) => {
        const ctx = itemCtx(vaultId, itemId(it.itemId));
        const padded = open(oldKey, "item", ctx, hex(it.blob));
        unpad(padded); // validity check only; bytes are re-sealed unchanged
        return {
          itemId: it.itemId,
          padded,
          blob: seal(newKey, "item", ctx, padded, nonces[k]),
        };
      });
      const grants = i.recipients.map((r, j) => {
        const g = vaultGrant({
          vaultId,
          granterPrivate: hex(i.ownerPrivate),
          userId: oid(r.userId),
          memberPublicKey: hex(r.publicKey),
          keyVersion: i.newKeyVersion,
          vk: hex(i.newVk),
          ephemeralPrivate: hex(i.ephemeralPrivates[j]),
          nonce: nonces[i.items.length + j],
        });
        return {
          userId: r.userId,
          keyVersion: i.newKeyVersion,
          granterId: i.ownerId,
          ephemeralPublicKey: g.ephemeralPublicKey,
          wrap: g.wrap,
        };
      });
      return { items, grants };
    },
    checkItem: (i) => {
      if (i.itemKeyVersion < i.vaultKeyVersion)
        fail("stale-key-version", "item older than vault");
      return {};
    },
    classifyItem: (i) => {
      if (i.itemKeyVersion < Math.max(i.vaultKeyVersion, i.localMaxKeyVersion))
        fail("stale-key-version", "item older than max(vault, localMax)");
      return {
        readiness:
          i.itemKeyVersion > i.localMaxKeyVersion
            ? "awaiting-newer-grant"
            : "openable",
      };
    },
    acceptGrant: (i) => {
      if (i.keyVersion < i.localMaxKeyVersion)
        fail("stale-key-version", "grant older than localMax");
      return {
        localMaxKeyVersion: Math.max(i.keyVersion, i.localMaxKeyVersion),
      };
    },
  },
};

// Which rule each op follows, printed with failures.
const SPEC = {
  "pin-tofu/seal":
    "E2E §7.5: seal(HKDF(MK,'wrap'), L(kind), vaultId ‖ subjectUserId, IK_pub); unknown kind -> invalid-input",
  "pin-tofu/open":
    "E2E §7.5: a pin opens only with the label of its kind; validate kind and ids first",
  "hkdf/hkdf":
    "E2E §2 HKDF: HKDF-SHA256 (RFC 5869), info = L(name), 32 B, empty salt",
  "seal/seal":
    "E2E §2 Sealed blob: 0x01 ‖ nonce ‖ ct ‖ tag, AAD = L(label) ‖ context",
  "seal/open": "README seal.json check order (len<29, format byte, GCM)",
  "recovery/encode":
    "E2E §4.2: 240 key bits then 20 checksum bits, MSB-first, 5 bits/char, 13×4 joined by -",
  "recovery/decode":
    "E2E §4.2 Decoder: ASCII; uppercase; strip; map O/I/L; length/char → invalid-input; checksum → checksum",
  "device-grant/open":
    "E2E §5.2; README: not on curve → invalid-input, other → authentication",
  "vault-grant/context": "E2E §2 Integers: keyVersion 1 … 2^31−1",
  "item/pad": "E2E §8.3 padded = u32be(len) ‖ json ‖ 0x00×p; max 65,536",
  "item/unpad": "E2E §8.3 reader checks; README unpad rules",
  "item/open": "E2E §2 Order of checks; README item open check order",
  "item/seal":
    "E2E §2 Order of checks: writers reject JSON > 65,532 with padding",
  "rotation/classifyItem": "README classifyItem rules (§8.4)",
};

let totalFail = 0;
const files = fs
  .readdirSync(VECTORS)
  .filter((f) => f.endsWith(".json"))
  .sort();
for (const f of files) {
  const doc = JSON.parse(fs.readFileSync(path.join(VECTORS, f), "utf8"));
  const name = f.replace(/\.json$/, "");
  const failures = [];
  let pass = 0;
  if (doc.spec !== "termio/v1" || doc.file !== name)
    failures.push(`header: spec=${doc.spec} file=${doc.file}`);
  const names = new Set();
  for (const [idx, c] of doc.cases.entries()) {
    const id = `#${idx} "${c.name}" (${c.op})`;
    const rule =
      SPEC[`${name}/${c.op}`] ?? `E2E/README section for ${name}.${c.op}`;
    const report = (msg) =>
      failures.push(`${id}: ${msg}\n      spec followed: ${rule}`);
    if (names.has(c.name)) report("duplicate case name");
    names.add(c.name);
    if ("output" in c === "error" in c) {
      report("case must have exactly one of output/error");
      continue;
    }
    const fn = ops[name]?.[c.op];
    if (!fn) {
      report("unknown op");
      continue;
    }
    let out, err;
    try {
      out = enc(fn(c.input));
    } catch (e) {
      err = e;
    }
    if ("error" in c) {
      if (!err)
        report(
          `expected error ${c.error}, but op succeeded with ${JSON.stringify(out).slice(0, 200)}`,
        );
      else if (err.code !== c.error)
        report(
          `expected error ${c.error}, got ${err.code ?? "exception"}: ${err.message}`,
        );
      else pass++;
      continue;
    }
    if (err) {
      report(
        `expected success, got ${err.code ?? "exception"}: ${err.message}`,
      );
      continue;
    }
    // item/open: README says "parse and compare as JSON values, not bytes"; the vector's `json` is text.
    const want = (k) =>
      name === "item" && c.op === "open" && k === "json"
        ? JSON.parse(c.output[k])
        : c.output[k];
    const bad = Object.keys(c.output).filter(
      (k) => !(k in out) || !deepEqual(out[k], want(k)),
    );
    if (bad.length)
      report(
        bad
          .map(
            (k) =>
              `${k}: computed ${JSON.stringify(out[k])} vs vector ${JSON.stringify(c.output[k])}`,
          )
          .join("; "),
      );
    else pass++;
  }
  totalFail += failures.length;
  console.log(`${f}: ${pass} passed, ${failures.length} failed`);
  for (const m of failures) console.log("  - " + m);
}
process.exitCode = totalFail ? 1 : 0;
