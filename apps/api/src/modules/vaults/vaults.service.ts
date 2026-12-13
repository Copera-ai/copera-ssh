import type {
  CreateVaultRequest,
  MembershipReason,
  Vault as VaultDto,
} from "@termio/common";
import { Types } from "mongoose";

import { assertPublicKeys } from "../../infra/e2e.js";
import { Events } from "../../infra/events.js";
import { HTTP400Error, HTTP409Error } from "../../infra/http-errors.js";
import { isDuplicateKeyError, withTransaction } from "../../infra/mongoose.js";
import { Invitation } from "../../models/Invitation.model.js";
import { Item } from "../../models/Item.model.js";
import { Vault } from "../../models/Vault.model.js";
import { VaultMember } from "../../models/VaultMember.model.js";
import { requireBundle } from "../keys/keys.service.js";
import { loadProfiles } from "./profiles.js";
import {
  loadMembership,
  type MemberDoc,
  memberIds,
  type VaultDoc,
} from "./vaults.access.js";
import { toMember, toVault } from "./vaults.mapper.js";

/** SSE `membership` to every current member plus `extraUserIds`. */
export async function publishMembership(
  vaultId: Types.ObjectId,
  reason: MembershipReason,
  userId: Types.ObjectId | null,
  extraUserIds: string[] = [],
): Promise<void> {
  const ids = [...(await memberIds(vaultId)), ...extraUserIds];
  Events.publish(ids, "membership", {
    vaultId: vaultId.toString(),
    reason,
    userId: userId?.toString() ?? null,
  });
}

async function memberCounts(
  vaultIds: Types.ObjectId[],
): Promise<Map<string, number>> {
  const rows = await VaultMember.aggregate<{ _id: Types.ObjectId; n: number }>([
    { $match: { vaultId: { $in: vaultIds } } },
    { $group: { _id: "$vaultId", n: { $sum: 1 } } },
  ]);
  return new Map(rows.map((r) => [r._id.toString(), r.n]));
}

async function present(
  userId: string,
  pairs: { vault: VaultDoc; member: MemberDoc }[],
): Promise<VaultDto[]> {
  const viewer = new Types.ObjectId(userId);
  const [profiles, counts] = await Promise.all([
    loadProfiles([viewer]),
    memberCounts(pairs.map((p) => p.vault._id)),
  ]);
  return pairs.map(({ vault, member }) =>
    toVault(
      vault,
      toMember(member, profiles.get(userId), {
        userId: viewer,
        isOwner: member.role === "owner",
      }),
      counts.get(vault._id.toString()) ?? 1,
    ),
  );
}

export async function list(userId: string): Promise<VaultDto[]> {
  const members = await VaultMember.find({ userId: new Types.ObjectId(userId) })
    .sort({ createdAt: 1 })
    .lean<MemberDoc[]>();
  const vaults = await Vault.find({
    _id: { $in: members.map((m) => m.vaultId) },
  }).lean<VaultDoc[]>();
  const byId = new Map(vaults.map((v) => [v._id.toString(), v]));
  const pairs = members.flatMap((member) => {
    const vault = byId.get(member.vaultId.toString());
    return vault ? [{ vault, member }] : [];
  });
  return present(userId, pairs);
}

export async function get(userId: string, vaultId: string): Promise<VaultDto> {
  const pair = await loadMembership(vaultId, userId, "read");
  const [vault] = await present(userId, [pair]);
  return vault!;
}

/**
 * ✱ docs/E2E.md §6.3: client-generated id, self-grant at keyVersion 1, at
 * most one personal vault.
 */
export async function create(
  userId: string,
  body: CreateVaultRequest,
): Promise<VaultDto> {
  const caller = new Types.ObjectId(userId);
  await requireBundle(caller);
  const { grant } = body;
  if (
    grant.userId !== userId ||
    grant.granterId !== userId ||
    grant.keyVersion !== 1
  ) {
    throw new HTTP400Error(
      "The creating grant must be your own self-grant at keyVersion 1",
      "INVALID_GRANT",
    );
  }
  assertPublicKeys(grant.ephemeralPublicKey);
  const vaultId = new Types.ObjectId(body.id);
  const exists = () =>
    new HTTP409Error("A vault with this id already exists", "VAULT_EXISTS");
  const personalExists = () =>
    new HTTP409Error(
      "You already have a personal vault",
      "PERSONAL_VAULT_EXISTS",
    );
  if (await Vault.exists({ _id: vaultId })) throw exists();
  if (
    body.kind === "personal" &&
    (await Vault.exists({ ownerId: caller, kind: "personal" }))
  ) {
    throw personalExists();
  }
  try {
    await withTransaction(async (session) => {
      await Vault.create(
        [{ _id: vaultId, name: body.name, kind: body.kind, ownerId: caller }],
        { session },
      );
      await VaultMember.create(
        [
          {
            vaultId,
            userId: caller,
            role: "owner",
            grant: {
              userId: caller,
              keyVersion: 1,
              granterId: caller,
              ephemeralPublicKey: grant.ephemeralPublicKey,
              wrap: grant.wrap,
            },
          },
        ],
        { session },
      );
    });
  } catch (error) {
    if (isDuplicateKeyError(error)) {
      const pattern = (error as { keyPattern?: Record<string, unknown> })
        .keyPattern;
      throw pattern && "ownerId" in pattern ? personalExists() : exists();
    }
    throw error;
  }
  await publishMembership(vaultId, "created", caller);
  return get(userId, body.id);
}

/** Owner renames (plaintext on the server, docs/E2E.md §13.4). */
export async function rename(
  userId: string,
  vaultId: string,
  name: string,
): Promise<VaultDto> {
  const { vault } = await loadMembership(vaultId, userId, "owner");
  await Vault.updateOne({ _id: vault._id }, { $set: { name } });
  await publishMembership(vault._id, "updated", null);
  return get(userId, vaultId);
}

/** ✱ Owner deletes the vault with its members, grants, items and invitations. */
export async function remove(userId: string, vaultId: string): Promise<void> {
  const { vault } = await loadMembership(vaultId, userId, "owner");
  const formerMembers = await memberIds(vault._id);
  await withTransaction(async (session) => {
    await Vault.deleteOne({ _id: vault._id }, { session });
    await VaultMember.deleteMany({ vaultId: vault._id }, { session });
    await Item.deleteMany({ vaultId: vault._id }, { session });
    await Invitation.deleteMany({ vaultId: vault._id }, { session });
  }, vault._id.toString());
  Events.publish(formerMembers, "membership", {
    vaultId: vault._id.toString(),
    reason: "deleted",
    userId: null,
  });
}

export * as VaultsService from "./vaults.service.js";
