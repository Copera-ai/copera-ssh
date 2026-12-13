import type { VaultRole } from "@termio/common";
import type { ClientSession, Types } from "mongoose";

import { HTTP403Error, HTTP404Error } from "../../infra/http-errors.js";
import { toObjectId } from "../../infra/mongoose.js";
import { type IVault, Vault } from "../../models/Vault.model.js";
import {
  type IVaultMember,
  VaultMember,
} from "../../models/VaultMember.model.js";

export type VaultDoc = IVault & { createdAt?: Date; updatedAt?: Date };
export type MemberDoc = IVaultMember & {
  _id: Types.ObjectId;
  createdAt?: Date;
};

/** What a call needs from the caller's role (docs/E2E.md §11). */
export type Access = "read" | "write" | "owner";

/** Role guard: viewers read; editors and the owner write; owner-only ops. */
export function assertAccess(role: VaultRole, access: Access): void {
  if (access === "read") return;
  if (access === "owner" && role !== "owner") {
    throw new HTTP403Error("Only the vault owner can do this", "OWNER_ONLY");
  }
  if (access === "write" && role === "viewer") {
    throw new HTTP403Error("Viewers cannot change items", "READ_ONLY");
  }
}

export const vaultNotFound = () => new HTTP404Error("Vault not found");

/**
 * The vault and the caller's member record. Vaults the caller is not a
 * member of answer 404, so their existence is not revealed.
 */
export async function loadMembership(
  vaultId: string,
  userId: string,
  access: Access,
  session?: ClientSession,
): Promise<{ vault: VaultDoc; member: MemberDoc }> {
  const _id = toObjectId(vaultId);
  const userObjectId = toObjectId(userId);
  if (!_id || !userObjectId) throw vaultNotFound();
  // Sequential: operations inside one transaction must not run in parallel.
  const vault = await Vault.findById(_id)
    .session(session ?? null)
    .lean<VaultDoc>();
  const member = await VaultMember.findOne({
    vaultId: _id,
    userId: userObjectId,
  })
    .session(session ?? null)
    .lean<MemberDoc>();
  if (!vault || !member) throw vaultNotFound();
  assertAccess(member.role, access);
  return { vault, member };
}

/** User ids of every member of the vault (SSE fan-out). */
export async function memberIds(vaultId: Types.ObjectId): Promise<string[]> {
  const members = await VaultMember.find({ vaultId }, { userId: 1 }).lean();
  return members.map((m) => m.userId.toString());
}
