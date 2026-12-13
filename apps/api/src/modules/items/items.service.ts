import type {
  BatchResponse,
  ChangesResponse,
  ItemEnvelope,
} from "@termio/common";
import type { ClientSession } from "mongoose";

import { Env } from "../../infra/env.js";
import { Events } from "../../infra/events.js";
import { HTTP409Error, HTTP413Error } from "../../infra/http-errors.js";
import { withTransaction } from "../../infra/mongoose.js";
import { Item } from "../../models/Item.model.js";
import { Vault } from "../../models/Vault.model.js";
import {
  loadMembership,
  memberIds,
  type VaultDoc,
} from "../vaults/vaults.access.js";
import { type ItemDoc, toItemEnvelope } from "./items.mapper.js";
import { cutPage } from "./items.paging.js";

export async function changes(
  userId: string,
  vaultId: string,
  cursor: number,
  limit: number,
): Promise<ChangesResponse> {
  // Read the counter first: every seq ≤ it is already committed.
  const { vault } = await loadMembership(vaultId, userId, "read");
  const latest = vault.changeSeq;
  const docs = await Item.find({
    vaultId: vault._id,
    seq: { $gt: cursor, $lte: latest },
  })
    .sort({ seq: 1, _id: 1 })
    .limit(limit + 1)
    .lean<ItemDoc[]>();
  const cut = cutPage(docs, limit, cursor, latest);
  if (cut.kind === "whole-seq") {
    const whole = await Item.find({ vaultId: vault._id, seq: cut.seq })
      .sort({ _id: 1 })
      .lean<ItemDoc[]>();
    return {
      items: whole.map(toItemEnvelope),
      cursor: cut.seq,
      hasMore: cut.seq < latest,
    };
  }
  return {
    items: cut.page.map(toItemEnvelope),
    cursor: cut.cursor,
    hasMore: cut.hasMore,
  };
}

export interface WriteOp {
  id: string;
  baseRev: number;
  /** Raw blob bytes, null for a tombstone. */
  blob: Buffer | null;
  deleted: boolean;
}

/**
 * Applies `ops` atomically under one new `seq` (docs/E2E.md §8, §11):
 * membership + write role, `keyVersion` current (when given), every `baseRev`
 * current, live-item limit. Re-deleting a tombstone at its rev is a no-op.
 */
async function write(
  userId: string,
  vaultId: string,
  keyVersion: number | null,
  ops: WriteOp[],
  isBatch = false,
): Promise<{ changeSeq: number; items: ItemDoc[]; vault: VaultDoc }> {
  const { vault: outside } = await loadMembership(vaultId, userId, "write");
  const result = await withTransaction(async (session: ClientSession) => {
    const { vault } = await loadMembership(vaultId, userId, "write", session);
    if (keyVersion !== null && keyVersion !== vault.keyVersion) {
      throw new HTTP409Error(
        `The vault is at keyVersion ${vault.keyVersion}`,
        "KEY_VERSION_MISMATCH",
        { keyVersion: vault.keyVersion },
      );
    }
    const existing = await Item.find({
      vaultId: vault._id,
      itemId: { $in: ops.map((op) => op.id) },
    })
      .session(session)
      .lean<ItemDoc[]>();
    const byId = new Map(existing.map((doc) => [doc.itemId, doc]));

    const conflicts: { id: string; rev: number }[] = [];
    let newLive = 0;
    const changed: WriteOp[] = [];
    const unchanged: ItemDoc[] = [];
    for (const op of ops) {
      const doc = byId.get(op.id);
      const rev = doc?.rev ?? 0;
      if (rev !== op.baseRev) {
        conflicts.push({ id: op.id, rev });
        continue;
      }
      if (op.deleted && doc?.deleted) {
        unchanged.push(doc);
        continue;
      }
      if (!op.deleted && (!doc || doc.deleted)) newLive++;
      if (op.deleted && doc && !doc.deleted) newLive--;
      changed.push(op);
    }
    if (conflicts.length > 0) {
      throw new HTTP409Error(
        "The item changed; fetch changes and retry",
        "VERSION_CONFLICT",
        isBatch ? { conflicts } : { rev: conflicts[0]!.rev },
      );
    }
    if (changed.length === 0)
      return { changeSeq: vault.changeSeq, items: unchanged, vault };
    if (newLive > 0) {
      const live = await Item.countDocuments({
        vaultId: vault._id,
        deleted: false,
      }).session(session);
      if (live + newLive > Env.MAX_ITEMS_PER_VAULT) {
        throw new HTTP413Error(
          `A vault holds at most ${Env.MAX_ITEMS_PER_VAULT} items`,
          "LIMIT_EXCEEDED",
        );
      }
    }

    const seq = vault.changeSeq + 1;
    await Vault.updateOne(
      { _id: vault._id },
      { $set: { changeSeq: seq } },
      { session },
    );
    const now = new Date();
    await Item.bulkWrite(
      changed.map((op) => ({
        updateOne: {
          filter: { vaultId: vault._id, itemId: op.id },
          update: {
            $set: {
              rev: op.baseRev + 1,
              seq,
              keyVersion: vault.keyVersion,
              blob: op.deleted ? null : op.blob,
              deleted: op.deleted,
              updatedAt: now,
            },
          },
          upsert: op.baseRev === 0,
        },
      })),
      { session, ordered: true },
    );
    const written = await Item.find({
      vaultId: vault._id,
      itemId: { $in: changed.map((op) => op.id) },
    })
      .session(session)
      .lean<ItemDoc[]>();
    return { changeSeq: seq, items: [...written, ...unchanged], vault };
  }, outside._id.toString());

  if (result.changeSeq !== result.vault.changeSeq) {
    Events.publish(await memberIds(result.vault._id), "vault", {
      vaultId: result.vault._id.toString(),
      changeSeq: result.changeSeq,
    });
  }
  return result;
}

export async function put(
  userId: string,
  vaultId: string,
  itemId: string,
  body: { baseRev: number; keyVersion: number; blob: string },
): Promise<ItemEnvelope> {
  const { items } = await write(userId, vaultId, body.keyVersion, [
    {
      id: itemId,
      baseRev: body.baseRev,
      blob: Buffer.from(body.blob, "base64url"),
      deleted: false,
    },
  ]);
  return toItemEnvelope(items[0]!);
}

export async function remove(
  userId: string,
  vaultId: string,
  itemId: string,
  baseRev: number,
): Promise<ItemEnvelope> {
  const { items } = await write(userId, vaultId, null, [
    { id: itemId, baseRev, blob: null, deleted: true },
  ]);
  return toItemEnvelope(items[0]!);
}

export async function batch(
  userId: string,
  vaultId: string,
  body: {
    keyVersion: number;
    ops: {
      id: string;
      baseRev: number;
      blob: string | null;
      deleted: boolean;
    }[];
  },
): Promise<BatchResponse> {
  const { changeSeq, items } = await write(
    userId,
    vaultId,
    body.keyVersion,
    body.ops.map((op) => ({
      id: op.id,
      baseRev: op.baseRev,
      blob: op.blob === null ? null : Buffer.from(op.blob, "base64url"),
      deleted: op.deleted,
    })),
    true,
  );
  const order = new Map(body.ops.map((op, index) => [op.id, index]));
  items.sort((a, b) => order.get(a.itemId)! - order.get(b.itemId)!);
  return { changeSeq, items: items.map(toItemEnvelope) };
}

export * as ItemsService from "./items.service.js";
