import { z } from "zod";

import {
  itemBlobB64,
  itemIdSchema,
  keyVersionSchema,
  revSchema,
} from "./primitives.js";

/** docs/E2E.md §8, §12.5. */
export interface ItemEnvelope {
  id: string;
  vaultId: string;
  rev: number;
  seq: number;
  keyVersion: number;
  /** null for tombstones. */
  blob: string | null;
  deleted: boolean;
  updatedAt: string;
}

/** GET /vaults/:id/changes?cursor=N&limit=M */
export const changesQuerySchema = z.object({
  cursor: z.coerce.number().int().min(0).default(0),
  limit: z.coerce.number().int().min(1).max(1000).default(500),
});
export type ChangesQuery = z.input<typeof changesQuerySchema>;

export interface ChangesResponse {
  items: ItemEnvelope[];
  /** Pass back as `cursor`; every seq ≤ it was delivered in full. */
  cursor: number;
  hasMore: boolean;
}

/** PUT /vaults/:id/items/:itemId (editor/owner). baseRev 0 = create. */
export const putItemRequestSchema = z.object({
  baseRev: revSchema,
  keyVersion: keyVersionSchema,
  blob: itemBlobB64,
});
export type PutItemRequest = z.infer<typeof putItemRequestSchema>;

/** DELETE /vaults/:id/items/:itemId → tombstone (blob dropped). */
export const deleteItemRequestSchema = z.object({ baseRev: revSchema.min(1) });
export type DeleteItemRequest = z.infer<typeof deleteItemRequestSchema>;

export const MAX_BATCH_OPS = 500;

export const batchOpSchema = z
  .object({
    id: itemIdSchema,
    baseRev: revSchema,
    blob: itemBlobB64.nullable(),
    deleted: z.boolean(),
  })
  .refine((op) => (op.deleted ? op.blob === null : op.blob !== null), {
    message: "deleted ops carry blob null; live ops carry a blob",
  })
  .refine((op) => !(op.deleted && op.baseRev === 0), {
    message: "Cannot delete an item that does not exist (baseRev 0)",
  });
export type BatchOp = z.infer<typeof batchOpSchema>;

/** POST /vaults/:id/items/batch — atomic: all ops or none. */
export const batchRequestSchema = z.object({
  keyVersion: keyVersionSchema,
  ops: z
    .array(batchOpSchema)
    .min(1)
    .max(MAX_BATCH_OPS)
    .refine((ops) => new Set(ops.map((op) => op.id)).size === ops.length, {
      message: "Duplicate item id in ops",
    }),
});
export type BatchRequest = z.infer<typeof batchRequestSchema>;

export interface BatchResponse {
  changeSeq: number;
  items: ItemEnvelope[];
}
