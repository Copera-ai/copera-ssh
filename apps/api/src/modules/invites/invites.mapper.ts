import type { Invitation as InvitationDto } from "@termio/common";
import type { Types } from "mongoose";

import type { IInvitation } from "../../models/Invitation.model.js";
import { effectiveStatus, normalized } from "./invites.state.js";

export type InvitationDoc = IInvitation & {
  _id: Types.ObjectId;
  createdAt?: Date;
};

export function toInvitation(
  raw: InvitationDoc,
  context: { vaultName: string; inviterEmail: string },
  now: Date = new Date(),
): InvitationDto {
  const doc = normalized(raw, now);
  return {
    id: doc._id.toString(),
    vaultId: doc.vaultId.toString(),
    vaultName: context.vaultName,
    role: doc.role,
    inviterId: doc.inviterId.toString(),
    inviterEmail: context.inviterEmail,
    inviteeEmail: doc.inviteeEmail,
    inviteeId: doc.inviteeId?.toString() ?? null,
    ownerPublicKey: doc.ownerPublicKey,
    inviteePublicKey: doc.inviteePublicKey ?? null,
    commitment: doc.commitment ?? null,
    ownerNonce: doc.ownerNonce ?? null,
    inviteeNonce: doc.inviteeNonce ?? null,
    status: effectiveStatus(doc, now),
    createdAt: (doc.createdAt ?? now).toISOString(),
    expiresAt: doc.expiresAt.toISOString(),
    roundExpiresAt: doc.roundExpiresAt?.toISOString() ?? null,
  };
}
