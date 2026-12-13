import { DEVICE_PLATFORMS, type DevicePlatform } from "@termio/common";
import {
  getModelForClass,
  index,
  modelOptions,
  prop,
} from "@typegoose/typegoose";
import { TimeStamps } from "@typegoose/typegoose/lib/defaultClasses.js";
import { Types } from "mongoose";

import { IDeviceGrant } from "./subdocs.js";

@modelOptions({ schemaOptions: { collection: "devices", timestamps: true } })
@index({ userId: 1, lastSeenAt: -1 })
export class IDevice extends TimeStamps {
  @prop({ type: () => Types.ObjectId, required: true })
  public userId!: Types.ObjectId;

  @prop({ type: String, required: true })
  public name!: string;

  @prop({ type: String, required: true, enum: DEVICE_PLATFORMS })
  public platform!: DevicePlatform;

  @prop({ type: String, default: null })
  public appVersion!: string | null;

  @prop({ type: Date, required: true, default: () => new Date() })
  public lastSeenAt!: Date;

  /** Device P-256 public key (b64url, 65 B); null until key setup/pairing. */
  @prop({ type: String, default: null })
  public publicKey!: string | null;

  /** MK sealed to `publicKey`; null until approved. */
  @prop({ type: () => IDeviceGrant, _id: false, default: null })
  public grant!: IDeviceGrant | null;
}

export const Device = getModelForClass(IDevice);
