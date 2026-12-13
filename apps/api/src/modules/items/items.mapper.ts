import type { ItemEnvelope } from "@termio/common";
import type { Types } from "mongoose";

import type { IItem } from "../../models/Item.model.js";

export type ItemDoc = IItem & { _id: Types.ObjectId };

/** Bytes of a stored blob: a Buffer, or a BSON Binary from `.lean()`. */
export function blobBytes(blob: unknown): Buffer {
  if (Buffer.isBuffer(blob)) return blob;
  const binary = blob as { value?: () => Uint8Array };
  if (typeof binary.value === "function") return Buffer.from(binary.value());
  throw new Error("Unexpected blob type");
}

/** The stored bytes, re-encoded exactly; tombstones have no blob. */
export function toItemEnvelope(doc: ItemDoc): ItemEnvelope {
  return {
    id: doc.itemId,
    vaultId: doc.vaultId.toString(),
    rev: doc.rev,
    seq: doc.seq,
    keyVersion: doc.keyVersion,
    blob:
      doc.blob && !doc.deleted
        ? blobBytes(doc.blob).toString("base64url")
        : null,
    deleted: doc.deleted,
    updatedAt: doc.updatedAt.toISOString(),
  };
}
