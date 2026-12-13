import { MEMBER_ROLES, type MemberRole } from "@termio/common";
import {
  getModelForClass,
  index,
  modelOptions,
  prop,
} from "@typegoose/typegoose";
import { TimeStamps } from "@typegoose/typegoose/lib/defaultClasses.js";
import { Types } from "mongoose";

export const STORED_INVITATION_STATUSES = [
  "pending",
  "accepted",
  "responded",
  "revealed",
  "completed",
  "declined",
  "cancelled",
] as const;
export type StoredInvitationStatus =
  (typeof STORED_INVITATION_STATUSES)[number];

/**
 * Commit-then-reveal member invitation (docs/E2E.md §7). `expired` and round
 * expiry are computed from `expiresAt` / `roundExpiresAt`; documents are
 * swept 30 days after `expiresAt`.
 */
@modelOptions({
  schemaOptions: { collection: "invitations", timestamps: true },
})
@index({ expiresAt: 1 }, { expireAfterSeconds: 30 * 24 * 60 * 60 })
@index({ vaultId: 1, createdAt: -1 })
@index({ inviteeId: 1, status: 1 })
@index({ inviterId: 1, status: 1 })
export class IInvitation extends TimeStamps {
  @prop({ type: () => Types.ObjectId, required: true })
  public vaultId!: Types.ObjectId;

  /** The vault owner. */
  @prop({ type: () => Types.ObjectId, required: true })
  public inviterId!: Types.ObjectId;

  @prop({ type: String, required: true })
  public inviteeEmail!: string;

  @prop({ type: () => Types.ObjectId, required: true })
  public inviteeId!: Types.ObjectId;

  @prop({ type: String, required: true, enum: MEMBER_ROLES })
  public role!: MemberRole;

  /** Owner's identity key at invitation time. */
  @prop({ type: String, required: true })
  public ownerPublicKey!: string;

  @prop({ type: String, default: null })
  public inviteePublicKey!: string | null;

  @prop({ type: String, default: null })
  public commitment!: string | null;

  @prop({ type: String, default: null })
  public ownerNonce!: string | null;

  @prop({ type: String, default: null })
  public inviteeNonce!: string | null;

  @prop({
    type: String,
    required: true,
    default: "pending",
    enum: STORED_INVITATION_STATUSES,
  })
  public status!: StoredInvitationStatus;

  @prop({ type: Date, required: true })
  public expiresAt!: Date;

  @prop({ type: Date, default: null })
  public roundExpiresAt!: Date | null;
}

export const Invitation = getModelForClass(IInvitation);
