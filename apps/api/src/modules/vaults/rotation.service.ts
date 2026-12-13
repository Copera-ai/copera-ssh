import type { RotateVaultRequest, RotateVaultResponse } from "@termio/common";
import { Types } from "mongoose";

import { assertPublicKeys } from "../../infra/e2e.js";
import { Events } from "../../infra/events.js";
import { HTTP409Error } from "../../infra/http-errors.js";
import { withTransaction } from "../../infra/mongoose.js";
import { Item } from "../../models/Item.model.js";
import { Vault } from "../../models/Vault.model.js";
import { VaultMember } from "../../models/VaultMember.model.js";
import { checkRotation } from "./rotation.plan.js";
import { loadMembership, vaultNotFound } from "./vaults.access.js";
import { publishMembership } from "./vaults.service.js";

/**
 * ✱ Key rotation (docs/E2E.md §9.2) in one transaction: re-sealed items
 * (`rev + 1`, one new `seq`), tombstones kept, removed members dropped,
 * every grant replaced, `keyVersion` bumped, `rotationPending` cleared.
 */
export async function rotate(
  userId: string,
  vaultId: string,
  body: RotateVaultRequest,
): Promise<RotateVaultResponse> {
  const { vault } = await loadMembership(vaultId, userId, "owner");
  const input = { ...body, removeUserIds: body.removeUserIds ?? [] };
  assertPublicKeys(...input.grants.map((g) => g.ephemeralPublicKey));
  const blobs = input.items.map((item) => Buffer.from(item.blob, "base64url"));

  const result = await withTransaction(async (session) => {
    const current = await Vault.findById(vault._id).session(session).lean();
    if (!current) throw vaultNotFound();
    const members = await VaultMember.find(
      { vaultId: vault._id },
      { userId: 1 },
    )
      .session(session)
      .lean();
    const live = await Item.find(
      { vaultId: vault._id, deleted: false },
      { itemId: 1, rev: 1 },
    )
      .session(session)
      .lean();
    const plan = checkRotation(
      {
        ownerId: current.ownerId.toString(),
        keyVersion: current.keyVersion,
        memberIds: members.map((m) => m.userId.toString()),
        liveItems: new Map(live.map((i) => [i.itemId, i.rev])),
      },
      input,
    );

    const seq = current.changeSeq + 1;
    const now = new Date();
    const bumped = await Vault.updateOne(
      {
        _id: vault._id,
        keyVersion: input.fromKeyVersion,
        changeSeq: current.changeSeq,
      },
      {
        $set: {
          keyVersion: input.keyVersion,
          changeSeq: seq,
          rotationPending: false,
        },
      },
      { session },
    );
    if (bumped.modifiedCount !== 1) {
      throw new HTTP409Error(
        "The vault changed meanwhile; retry",
        "ROTATION_MISMATCH",
      );
    }
    if (input.items.length > 0) {
      const written = await Item.bulkWrite(
        input.items.map((item, index) => ({
          updateOne: {
            filter: {
              vaultId: vault._id,
              itemId: item.id,
              rev: item.baseRev,
              deleted: false,
            },
            update: {
              $set: {
                blob: blobs[index],
                keyVersion: input.keyVersion,
                rev: item.baseRev + 1,
                seq,
                updatedAt: now,
              },
            },
          },
        })),
        { session, ordered: true },
      );
      if (written.matchedCount !== input.items.length) {
        throw new HTTP409Error(
          "Some items changed; resync and retry",
          "ROTATION_MISMATCH",
        );
      }
    }
    const removed = input.removeUserIds.map((id) => new Types.ObjectId(id));
    if (removed.length > 0) {
      await VaultMember.deleteMany(
        { vaultId: vault._id, userId: { $in: removed } },
        { session },
      );
    }
    await VaultMember.bulkWrite(
      plan.remaining.map((memberId) => {
        const grant = plan.grants.get(memberId)!;
        return {
          updateOne: {
            filter: {
              vaultId: vault._id,
              userId: new Types.ObjectId(memberId),
            },
            update: {
              $set: {
                grant: {
                  userId: new Types.ObjectId(grant.userId),
                  keyVersion: grant.keyVersion,
                  granterId: new Types.ObjectId(grant.granterId),
                  ephemeralPublicKey: grant.ephemeralPublicKey,
                  wrap: grant.wrap,
                },
              },
            },
          },
        };
      }),
      { session },
    );
    return {
      keyVersion: input.keyVersion,
      changeSeq: seq,
      remaining: plan.remaining,
    };
  }, vault._id.toString());

  Events.publish(result.remaining, "vault", {
    vaultId: vault._id.toString(),
    changeSeq: result.changeSeq,
  });
  await publishMembership(vault._id, "rotated", null, input.removeUserIds);
  return { keyVersion: result.keyVersion, changeSeq: result.changeSeq };
}

export * as RotationService from "./rotation.service.js";
