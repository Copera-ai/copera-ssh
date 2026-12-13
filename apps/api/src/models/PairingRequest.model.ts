import {
  getModelForClass,
  index,
  modelOptions,
  prop,
} from "@typegoose/typegoose";
import { TimeStamps } from "@typegoose/typegoose/lib/defaultClasses.js";
import { Types } from "mongoose";

import { IDeviceGrant } from "./subdocs.js";

export const STORED_PAIRING_STATUSES = [
  "pending",
  "responded",
  "revealed",
  "approved",
  "denied",
] as const;
export type StoredPairingStatus = (typeof STORED_PAIRING_STATUSES)[number];

/**
 * Commit-then-reveal device pairing (docs/E2E.md §5.3). Requests expire after
 * 10 min (`expiresAt`, `expired` is computed); the documents stay a day longer
 * for the hourly rate limit and so pollers can see `expired`.
 */
@modelOptions({
  schemaOptions: { collection: "pairing_requests", timestamps: true },
})
@index({ expiresAt: 1 }, { expireAfterSeconds: 24 * 60 * 60 })
@index({ userId: 1, createdAt: -1 })
@index({ userId: 1, deviceId: 1, status: 1 })
export class IPairingRequest extends TimeStamps {
  @prop({ type: () => Types.ObjectId, required: true })
  public userId!: Types.ObjectId;

  /** Requesting (new) device D. */
  @prop({ type: () => Types.ObjectId, required: true })
  public deviceId!: Types.ObjectId;

  @prop({ type: String, required: true })
  public devicePublicKey!: string;

  @prop({ type: String, required: true })
  public commitment!: string;

  @prop({ type: () => Types.ObjectId, default: null })
  public approverDeviceId!: Types.ObjectId | null;

  @prop({ type: String, default: null })
  public approverPublicKey!: string | null;

  /** `nD`, stored once it matched the commitment. */
  @prop({ type: String, default: null })
  public nonce!: string | null;

  @prop({ type: () => IDeviceGrant, _id: false, default: null })
  public grant!: IDeviceGrant | null;

  @prop({
    type: String,
    required: true,
    default: "pending",
    enum: STORED_PAIRING_STATUSES,
  })
  public status!: StoredPairingStatus;

  @prop({ type: Date, required: true })
  public expiresAt!: Date;
}

export const PairingRequest = getModelForClass(IPairingRequest);
