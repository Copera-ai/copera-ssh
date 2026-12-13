import { z } from "zod";

import {
  itemBlobB64,
  itemIdSchema,
  keyVersionSchema,
  objectIdSchema,
  pinB64,
  publicKeyB64,
  revSchema,
  wrapB64,
} from "./primitives.js";

/** docs/E2E.md §6, §9, §12.3. */
export const VAULT_KINDS = ["personal", "shared"] as const;
export type VaultKind = (typeof VAULT_KINDS)[number];

export const VAULT_ROLES = ["owner", "editor", "viewer"] as const;
export type VaultRole = (typeof VAULT_ROLES)[number];

/** Roles an owner can give (there is exactly one owner). */
export const MEMBER_ROLES = ["editor", "viewer"] as const;
export type MemberRole = (typeof MEMBER_ROLES)[number];

export const vaultNameSchema = z.string().trim().min(1).max(100);

export const vaultGrantSchema = z.object({
  userId: objectIdSchema,
  keyVersion: keyVersionSchema,
  granterId: objectIdSchema,
  ephemeralPublicKey: publicKeyB64,
  wrap: wrapB64,
});
export type VaultGrant = z.infer<typeof vaultGrantSchema>;

export interface Member {
  userId: string;
  email: string;
  name: string;
  role: VaultRole;
  /** The user's current published identity key (null before key setup). */
  identityPublicKey: string | null;
  joinedAt: string;
  /** Only in the caller's own record. */
  grant: VaultGrant | null;
  /** Only to that member (own record). */
  ownerPin: string | null;
  /** Only to the owner. */
  memberPin: string | null;
}

export interface Vault {
  id: string;
  name: string;
  kind: VaultKind;
  ownerId: string;
  keyVersion: number;
  changeSeq: number;
  rotationPending: boolean;
  memberCount: number;
  createdAt: string;
  updatedAt: string;
  /** The caller's own member record. */
  me: Member;
}

/** POST /vaults ✱ */
export const createVaultRequestSchema = z.object({
  id: objectIdSchema,
  name: vaultNameSchema,
  kind: z.enum(VAULT_KINDS),
  grant: vaultGrantSchema,
});
export type CreateVaultRequest = z.infer<typeof createVaultRequestSchema>;

/** PATCH /vaults/:id (owner) */
export const updateVaultRequestSchema = z.object({ name: vaultNameSchema });
export type UpdateVaultRequest = z.infer<typeof updateVaultRequestSchema>;

/** POST /vaults/:id/members/:userId/grant ✱ (owner, invitation in `revealed`) */
export const grantMemberRequestSchema = z.object({
  inviteId: objectIdSchema,
  grant: vaultGrantSchema,
  memberPin: pinB64,
});
export type GrantMemberRequest = z.infer<typeof grantMemberRequestSchema>;

/** PUT /vaults/:id/members/me/pin ✱ (non-owner member) */
export const putOwnerPinRequestSchema = z.object({ ownerPin: pinB64 });
export type PutOwnerPinRequest = z.infer<typeof putOwnerPinRequestSchema>;

/** PATCH /vaults/:id/members/:userId (owner) */
export const updateMemberRequestSchema = z.object({
  role: z.enum(MEMBER_ROLES),
});
export type UpdateMemberRequest = z.infer<typeof updateMemberRequestSchema>;

export const rotateItemSchema = z.object({
  id: itemIdSchema,
  baseRev: revSchema.min(1),
  blob: itemBlobB64,
});

/** POST /vaults/:id/rotate ✱ (owner) */
export const rotateVaultRequestSchema = z.object({
  fromKeyVersion: keyVersionSchema,
  keyVersion: keyVersionSchema,
  removeUserIds: z.array(objectIdSchema).max(1000).default([]),
  grants: z.array(vaultGrantSchema).min(1).max(1000),
  items: z.array(rotateItemSchema).max(100_000),
});
export type RotateVaultRequest = z.input<typeof rotateVaultRequestSchema>;

export interface RotateVaultResponse {
  keyVersion: number;
  changeSeq: number;
}
