/**
 * Server-side checks for end-to-end encrypted material (docs/E2E.md §11).
 * The server never decrypts anything: it validates encodings, sizes and
 * curve points, compares proof hashes and verifies commitments.
 */
import {
  createHash,
  createPublicKey,
  type KeyObject,
  timingSafeEqual,
} from "node:crypto";

import { decodeBase64Url, HASH_SIZE, PUBLIC_KEY_SIZE } from "@termio/common";

import { HTTP400Error } from "./http-errors.js";

/**
 * Label prefix of every hash domain. Protocol constant, not branding: it
 * never changes with the product name.
 */
export const LABEL_PREFIX = "termio/v1/";

// DER SubjectPublicKeyInfo header for an uncompressed P-256 point.
const P256_SPKI_PREFIX = Buffer.from(
  "3059301306072a8648ce3d020106082a8648ce3d030107034200",
  "hex",
);

const b64 = (value: string) => Buffer.from(value, "base64url");

/** 65-byte uncompressed SEC1 point that lies on P-256. */
export function isP256PublicKey(value: string): boolean {
  const raw = decodeBase64Url(value);
  if (!raw || raw.length !== PUBLIC_KEY_SIZE || raw[0] !== 0x04) return false;
  let key: KeyObject;
  try {
    // OpenSSL rejects points that are not on the curve.
    key = createPublicKey({
      key: Buffer.concat([P256_SPKI_PREFIX, raw]),
      format: "der",
      type: "spki",
    });
  } catch {
    return false;
  }
  return key.asymmetricKeyDetails?.namedCurve === "prime256v1";
}

/** Throws `400 INVALID_KEY` unless every key is a P-256 point. */
export function assertPublicKeys(...keys: string[]): void {
  for (const key of keys) {
    if (!isP256PublicKey(key)) {
      throw new HTTP400Error("Not a P-256 public key", "INVALID_KEY");
    }
  }
}

export function constantTimeEqual(a: Uint8Array, b: Uint8Array): boolean {
  return a.length === b.length && timingSafeEqual(a, b);
}

/** `SHA-256(proof) == storedHash`, constant time. Both base64url. */
export function proofMatches(
  proof: string | undefined,
  storedHash: string,
): boolean {
  if (!proof) return false;
  const raw = decodeBase64Url(proof);
  if (!raw || raw.length !== HASH_SIZE) return false;
  const actual = createHash("sha256").update(raw).digest();
  return constantTimeEqual(actual, b64(storedHash));
}

/** `SHA-256(L(label) ‖ parts…)` (docs/E2E.md §3.3). */
export function labeledHash(label: string, ...parts: Uint8Array[]): Buffer {
  const hash = createHash("sha256").update(LABEL_PREFIX + label, "utf8");
  for (const part of parts) hash.update(part);
  return hash.digest();
}

/** Pairing: `SHA-256(L("pair-commit") ‖ devicePub ‖ nD) == commitment`. */
export function pairingCommitmentMatches(
  devicePublicKey: string,
  nonce: string,
  commitment: string,
): boolean {
  const expected = labeledHash("pair-commit", b64(devicePublicKey), b64(nonce));
  return constantTimeEqual(expected, b64(commitment));
}

/**
 * Invitation: `SHA-256(L("invite-commit") ‖ inviteId ‖ vaultId ‖ IK_i_pub ‖
 * nI) == commitment`; ids as their 12 raw bytes.
 */
export function inviteCommitmentMatches(input: {
  inviteId: string;
  vaultId: string;
  inviteePublicKey: string;
  nonce: string;
  commitment: string;
}): boolean {
  const expected = labeledHash(
    "invite-commit",
    Buffer.from(input.inviteId, "hex"),
    Buffer.from(input.vaultId, "hex"),
    b64(input.inviteePublicKey),
    b64(input.nonce),
  );
  return constantTimeEqual(expected, b64(input.commitment));
}

export * as E2E from "./e2e.js";
