import { randomBytes } from "node:crypto";

import {
  b64Bytes,
  batchRequestSchema,
  decodeBase64Url,
  encodeBase64Url,
  itemBlobB64,
  itemIdSchema,
  pinB64,
  wrapB64,
} from "@termio/common";
import { describe, expect, it } from "vitest";

const b64 = (bytes: Uint8Array) => Buffer.from(bytes).toString("base64url");
const sealed = (size: number, format = 0x01) => {
  const bytes = randomBytes(size);
  bytes[0] = format;
  return b64(bytes);
};

describe("canonical base64url (@termio/common)", () => {
  it("round-trips like Node's encoder for every length", () => {
    for (let n = 0; n < 70; n++) {
      const bytes = randomBytes(n);
      expect(encodeBase64Url(bytes)).toBe(b64(bytes));
      expect(Buffer.from(decodeBase64Url(b64(bytes))!)).toEqual(bytes);
    }
  });

  it("rejects padding, the standard alphabet and non-zero trailing bits", () => {
    expect(decodeBase64Url("AQ==")).toBeNull();
    expect(decodeBase64Url("a+b/")).toBeNull();
    expect(decodeBase64Url("AR")).toBeNull(); // 0x01 with a stray low bit
    expect(decodeBase64Url("AQ")).toEqual(new Uint8Array([1]));
    expect(decodeBase64Url("A")).toBeNull();
  });

  it("checks exact lengths", () => {
    const schema = b64Bytes(32);
    expect(schema.safeParse(b64(randomBytes(32))).success).toBe(true);
    expect(schema.safeParse(b64(randomBytes(31))).success).toBe(false);
  });
});

describe("sealed values (docs/E2E.md §11)", () => {
  it("wraps are 61 bytes with format 0x01", () => {
    expect(wrapB64.safeParse(sealed(61)).success).toBe(true);
    expect(wrapB64.safeParse(sealed(61, 0x02)).success).toBe(false);
    expect(wrapB64.safeParse(sealed(62)).success).toBe(false);
  });

  it("pins are 94 bytes", () => {
    expect(pinB64.safeParse(sealed(94)).success).toBe(true);
    expect(pinB64.safeParse(sealed(93)).success).toBe(false);
  });

  it("item blobs are 93 + 64k bytes up to 65,565", () => {
    expect(itemBlobB64.safeParse(sealed(93)).success).toBe(true);
    expect(itemBlobB64.safeParse(sealed(157)).success).toBe(true);
    expect(itemBlobB64.safeParse(sealed(65_565)).success).toBe(true);
    expect(itemBlobB64.safeParse(sealed(94)).success).toBe(false);
    expect(itemBlobB64.safeParse(sealed(29)).success).toBe(false);
    expect(itemBlobB64.safeParse(sealed(65_565 + 64)).success).toBe(false);
    expect(itemBlobB64.safeParse(sealed(157, 0x00)).success).toBe(false);
  });

  it("item ids are 16 bytes as 22 chars", () => {
    expect(itemIdSchema.safeParse(b64(randomBytes(16))).success).toBe(true);
    expect(itemIdSchema.safeParse(b64(randomBytes(17))).success).toBe(false);
  });

  it("batch ops must be consistent and distinct", () => {
    const id = b64(randomBytes(16));
    const ok = {
      keyVersion: 1,
      ops: [{ id, baseRev: 0, blob: sealed(93), deleted: false }],
    };
    expect(batchRequestSchema.safeParse(ok).success).toBe(true);
    expect(
      batchRequestSchema.safeParse({
        keyVersion: 1,
        ops: [ok.ops[0], ok.ops[0]],
      }).success,
    ).toBe(false);
    expect(
      batchRequestSchema.safeParse({
        keyVersion: 1,
        ops: [{ id, baseRev: 2, blob: sealed(93), deleted: true }],
      }).success,
    ).toBe(false);
  });
});
