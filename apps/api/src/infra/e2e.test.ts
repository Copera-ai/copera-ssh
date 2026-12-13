import { createECDH, createHash, randomBytes } from "node:crypto";

import { describe, expect, it } from "vitest";

import {
  inviteCommitmentMatches,
  isP256PublicKey,
  labeledHash,
  pairingCommitmentMatches,
  proofMatches,
} from "./e2e.js";

const b64 = (bytes: Uint8Array) => Buffer.from(bytes).toString("base64url");

function p256Public(): Buffer {
  const ecdh = createECDH("prime256v1");
  ecdh.generateKeys();
  return ecdh.getPublicKey(undefined, "uncompressed");
}

describe("P-256 public key check", () => {
  it("accepts a real uncompressed point", () => {
    expect(isP256PublicKey(b64(p256Public()))).toBe(true);
  });

  it("rejects a point that is not on the curve", () => {
    const key = p256Public();
    key[64] = key[64]! ^ 0x01; // flip a bit of y
    expect(isP256PublicKey(b64(key))).toBe(false);
  });

  it("rejects wrong length, prefix and encoding", () => {
    const key = p256Public();
    expect(isP256PublicKey(b64(key.subarray(0, 64)))).toBe(false);
    const compressedPrefix = Buffer.from(key);
    compressedPrefix[0] = 0x02;
    expect(isP256PublicKey(b64(compressedPrefix))).toBe(false);
    expect(isP256PublicKey(`${b64(key)}=`)).toBe(false);
    expect(isP256PublicKey(key.toString("base64"))).toBe(
      key.toString("base64") === b64(key),
    );
  });
});

describe("X-Key-Proof", () => {
  const proof = randomBytes(32);
  const hash = b64(createHash("sha256").update(proof).digest());

  it("matches SHA-256(proof)", () => {
    expect(proofMatches(b64(proof), hash)).toBe(true);
  });

  it("rejects another proof, a missing one or a malformed one", () => {
    expect(proofMatches(b64(randomBytes(32)), hash)).toBe(false);
    expect(proofMatches(undefined, hash)).toBe(false);
    expect(proofMatches(b64(proof.subarray(0, 31)), hash)).toBe(false);
    expect(proofMatches("not base64url!", hash)).toBe(false);
  });
});

describe("commitments (docs/E2E.md §3.3)", () => {
  it("prefixes every label with termio/v1/", () => {
    const expected = createHash("sha256")
      .update("termio/v1/pair-commit")
      .update("x")
      .digest();
    expect(labeledHash("pair-commit", Buffer.from("x"))).toEqual(expected);
  });

  it("verifies a pairing commitment", () => {
    const devicePub = p256Public();
    const nonce = randomBytes(32);
    const commitment = labeledHash("pair-commit", devicePub, nonce);
    expect(
      pairingCommitmentMatches(b64(devicePub), b64(nonce), b64(commitment)),
    ).toBe(true);
    expect(
      pairingCommitmentMatches(
        b64(devicePub),
        b64(randomBytes(32)),
        b64(commitment),
      ),
    ).toBe(false);
  });

  it("verifies an invitation commitment over raw id bytes", () => {
    const inviteId = "0123456789abcdef01234567";
    const vaultId = "89abcdef0123456789abcdef";
    const ik = p256Public();
    const nonce = randomBytes(32);
    const commitment = labeledHash(
      "invite-commit",
      Buffer.from(inviteId, "hex"),
      Buffer.from(vaultId, "hex"),
      ik,
      nonce,
    );
    const input = {
      inviteId,
      vaultId,
      inviteePublicKey: b64(ik),
      nonce: b64(nonce),
      commitment: b64(commitment),
    };
    expect(inviteCommitmentMatches(input)).toBe(true);
    expect(inviteCommitmentMatches({ ...input, vaultId: inviteId })).toBe(
      false,
    );
  });
});
