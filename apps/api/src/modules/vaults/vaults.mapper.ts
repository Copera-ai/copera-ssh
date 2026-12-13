import type { Member, Vault as VaultDto, VaultGrant } from "@termio/common";
import type { Types } from "mongoose";

import type { IVaultGrant } from "../../models/subdocs.js";
import type { MemberDoc, VaultDoc } from "./vaults.access.js";

export function toVaultGrant(
  grant: IVaultGrant | null | undefined,
): VaultGrant | null {
  if (!grant) return null;
  return {
    userId: grant.userId.toString(),
    keyVersion: grant.keyVersion,
    granterId: grant.granterId.toString(),
    ephemeralPublicKey: grant.ephemeralPublicKey,
    wrap: grant.wrap,
  };
}

export interface MemberProfile {
  email: string;
  name: string;
  identityPublicKey: string | null;
}

/**
 * Visibility (docs/E2E.md §12.3): the grant and `ownerPin` only in the
 * caller's own record, `memberPin` only to the owner.
 */
export function toMember(
  doc: MemberDoc,
  profile: MemberProfile | undefined,
  viewer: { userId: Types.ObjectId; isOwner: boolean },
): Member {
  const own = doc.userId.equals(viewer.userId);
  return {
    userId: doc.userId.toString(),
    email: profile?.email ?? "",
    name: profile?.name ?? "",
    role: doc.role,
    identityPublicKey: profile?.identityPublicKey ?? null,
    joinedAt: (doc.createdAt ?? new Date()).toISOString(),
    grant: own ? toVaultGrant(doc.grant) : null,
    ownerPin: own ? (doc.ownerPin ?? null) : null,
    memberPin: viewer.isOwner ? (doc.memberPin ?? null) : null,
  };
}

export function toVault(
  vault: VaultDoc,
  me: Member,
  memberCount: number,
): VaultDto {
  const createdAt = vault.createdAt ?? new Date();
  return {
    id: vault._id.toString(),
    name: vault.name,
    kind: vault.kind,
    ownerId: vault.ownerId.toString(),
    keyVersion: vault.keyVersion,
    changeSeq: vault.changeSeq,
    rotationPending: vault.rotationPending,
    memberCount,
    createdAt: createdAt.toISOString(),
    updatedAt: (vault.updatedAt ?? createdAt).toISOString(),
    me,
  };
}
