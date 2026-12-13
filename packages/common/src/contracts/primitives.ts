import { z } from "zod";

/**
 * Wire primitives from docs/E2E.md §2 and §11. Platform-neutral (no Buffer):
 * the web portal and the API share them. The API adds the P-256
 * point-on-curve check, which needs `node:crypto`.
 */

const B64URL_ALPHABET =
  "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
const B64URL_VALUES = new Map(
  [...B64URL_ALPHABET].map((char, index) => [char, index] as const),
);

/**
 * Decodes canonical base64url without padding: URL alphabet only, no `=`,
 * unused trailing bits zero (re-encoding reproduces the input). Returns null
 * for anything else.
 */
export function decodeBase64Url(value: string): Uint8Array | null {
  if (value.length % 4 === 1) return null;
  const out = new Uint8Array(Math.floor((value.length * 6) / 8));
  let buffer = 0;
  let bits = 0;
  let index = 0;
  for (const char of value) {
    const sextet = B64URL_VALUES.get(char);
    if (sextet === undefined) return null;
    buffer = (buffer << 6) | sextet;
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      out[index++] = (buffer >> bits) & 0xff;
    }
  }
  // Leftover bits must be zero for the encoding to be canonical.
  if (bits > 0 && (buffer & ((1 << bits) - 1)) !== 0) return null;
  return out;
}

export function encodeBase64Url(bytes: Uint8Array): string {
  let out = "";
  let buffer = 0;
  let bits = 0;
  for (const byte of bytes) {
    buffer = ((buffer << 8) | byte) & 0xffffff;
    bits += 8;
    while (bits >= 6) {
      bits -= 6;
      out += B64URL_ALPHABET[(buffer >> bits) & 0x3f];
    }
  }
  if (bits > 0) out += B64URL_ALPHABET[(buffer << (6 - bits)) & 0x3f];
  return out;
}

/** Sealed-blob format byte (`0x01 ‖ nonce(12) ‖ ciphertext ‖ tag(16)`). */
export const SEAL_FORMAT = 0x01;
/** Nonce + tag + format byte. */
export const SEAL_OVERHEAD = 29;
/** Uncompressed SEC1 P-256 point. */
export const PUBLIC_KEY_SIZE = 65;
/** `seal(…, 32-byte key)`: device/vault grant wraps, recovery and identity wraps. */
export const WRAP_SIZE = 61;
/** `seal(wrapKey, "pin", …, 65-byte public key)`. */
export const PIN_SIZE = 94;
export const HASH_SIZE = 32;
export const NONCE_SIZE = 32;
export const ITEM_ID_SIZE = 16;
/** Item blob bounds: one 64-byte padded block … 65,536 padded bytes. */
export const ITEM_BLOB_MIN = 93;
export const ITEM_BLOB_MAX = 65_565;
export const ITEM_PAD = 64;
export const MAX_KEY_VERSION = 2 ** 31 - 1;

type Size = number | { min: number; max: number };

/** Canonical base64url decoding to exactly `size` bytes (or a range). */
export const b64Bytes = (
  size: Size,
  check?: (bytes: Uint8Array) => boolean,
) => {
  const [min, max] =
    typeof size === "number" ? [size, size] : [size.min, size.max];
  const what = min === max ? `${min}` : `${min}-${max}`;
  return z.string().superRefine((value, ctx) => {
    const bytes = decodeBase64Url(value);
    if (!bytes) {
      ctx.addIssue({
        code: "custom",
        message: "Expected canonical base64url without padding",
      });
      return;
    }
    if (bytes.length < min || bytes.length > max) {
      ctx.addIssue({
        code: "custom",
        message: `Expected base64url of ${what} bytes`,
      });
      return;
    }
    if (check && !check(bytes)) {
      ctx.addIssue({ code: "custom", message: "Invalid value" });
    }
  });
};

const sealedCheck = (bytes: Uint8Array) => bytes[0] === SEAL_FORMAT;

/** `seal(…)` output of `size` bytes with format byte 0x01. */
export const sealedB64 = (size: Size) =>
  b64Bytes(size, sealedCheck).describe("sealed");

/** 65-byte `0x04 ‖ x ‖ y`. The API also checks the point is on P-256. */
export const publicKeyB64 = b64Bytes(
  PUBLIC_KEY_SIZE,
  (bytes) => bytes[0] === 0x04,
);
export const wrapB64 = sealedB64(WRAP_SIZE);
export const pinB64 = sealedB64(PIN_SIZE);
export const hashB64 = b64Bytes(HASH_SIZE);
export const nonceB64 = b64Bytes(NONCE_SIZE);
export const commitmentB64 = b64Bytes(HASH_SIZE);

/** Item blob: `93 ≤ len ≤ 65,565`, `(len − 29) mod 64 = 0`, format 0x01. */
export const itemBlobB64 = b64Bytes(
  { min: ITEM_BLOB_MIN, max: ITEM_BLOB_MAX },
  (bytes) =>
    bytes[0] === SEAL_FORMAT && (bytes.length - SEAL_OVERHEAD) % ITEM_PAD === 0,
);

/** 24 lowercase hex chars. */
export const objectIdSchema = z
  .string()
  .regex(/^[0-9a-f]{24}$/, "Expected a 24-char lowercase hex id");

/** 16 random bytes as 22 base64url chars. */
export const itemIdSchema = z
  .string()
  .length(22, "Expected a 22-char item id")
  .pipe(b64Bytes(ITEM_ID_SIZE));

export const keyVersionSchema = z.number().int().min(1).max(MAX_KEY_VERSION);
export const revSchema = z.number().int().min(0).max(Number.MAX_SAFE_INTEGER);

export const emailSchema = z
  .string()
  .trim()
  .toLowerCase()
  .max(254)
  .pipe(z.email("Invalid email"));

export const displayNameSchema = z
  .string()
  .trim()
  .min(1, "Name is required")
  .max(100);

export const passwordSchema = z
  .string()
  .min(10, "Password must have at least 10 characters")
  .max(256);
