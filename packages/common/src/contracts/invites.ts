import { z } from "zod";

import { commitmentB64, emailSchema, nonceB64 } from "./primitives.js";
import { MEMBER_ROLES, type MemberRole } from "./vaults.js";

/** docs/E2E.md §7, §12.4. */
export const INVITATION_STATUSES = [
  "pending",
  "accepted",
  "responded",
  "revealed",
  "completed",
  "declined",
  "cancelled",
  "expired",
] as const;
export type InvitationStatus = (typeof INVITATION_STATUSES)[number];

/** POST /vaults/:id/invites (owner, shared vault, existing account) */
export const createInvitationRequestSchema = z.object({
  email: emailSchema,
  role: z.enum(MEMBER_ROLES),
});
export type CreateInvitationRequest = z.infer<
  typeof createInvitationRequestSchema
>;

/** POST /invites/:id/accept (invitee, `pending` → `accepted`) */
export const acceptInvitationRequestSchema = z.object({
  commitment: commitmentB64,
});
export type AcceptInvitationRequest = z.infer<
  typeof acceptInvitationRequestSchema
>;

/** POST /invites/:id/respond (owner) and /reveal (invitee) */
export const invitationNonceRequestSchema = z.object({ nonce: nonceB64 });
export type InvitationNonceRequest = z.infer<
  typeof invitationNonceRequestSchema
>;

export interface Invitation {
  id: string;
  vaultId: string;
  vaultName: string;
  role: MemberRole;
  inviterId: string;
  inviterEmail: string;
  inviteeEmail: string;
  inviteeId: string | null;
  ownerPublicKey: string;
  inviteePublicKey: string | null;
  commitment: string | null;
  ownerNonce: string | null;
  inviteeNonce: string | null;
  status: InvitationStatus;
  createdAt: string;
  expiresAt: string;
  roundExpiresAt: string | null;
}

/** GET /invites */
export interface InvitationList {
  /** Invitations to the caller. */
  incoming: Invitation[];
  /** Invitations the caller sent (vaults they own). */
  outgoing: Invitation[];
}
