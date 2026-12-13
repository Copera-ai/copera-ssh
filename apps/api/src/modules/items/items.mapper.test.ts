import { randomBytes } from "node:crypto";

import mongoose, { Types } from "mongoose";
import { describe, expect, it } from "vitest";

import { toItemEnvelope } from "./items.mapper.js";

const base = {
  _id: new Types.ObjectId(),
  vaultId: new Types.ObjectId(),
  itemId: "AAAAAAAAAAAAAAAAAAAAAA",
  rev: 2,
  seq: 9,
  keyVersion: 1,
  deleted: false,
  updatedAt: new Date(0),
};

describe("toItemEnvelope", () => {
  it("returns the stored bytes exactly, from a Buffer or a BSON Binary", () => {
    const bytes = randomBytes(93);
    expect(toItemEnvelope({ ...base, blob: bytes }).blob).toBe(
      bytes.toString("base64url"),
    );
    const binary = new mongoose.mongo.Binary(bytes) as unknown as Buffer;
    expect(toItemEnvelope({ ...base, blob: binary }).blob).toBe(
      bytes.toString("base64url"),
    );
  });

  it("never returns a blob for a tombstone", () => {
    expect(
      toItemEnvelope({ ...base, blob: null, deleted: true }).blob,
    ).toBeNull();
  });
});
