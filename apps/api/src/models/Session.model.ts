import {
  getModelForClass,
  index,
  modelOptions,
  prop,
} from "@typegoose/typegoose";
import { TimeStamps } from "@typegoose/typegoose/lib/defaultClasses.js";
import { Types } from "mongoose";

/**
 * One sign-in on one device: the refresh-token family. Access tokens carry
 * its id (`sid`) and the auth hook refuses them once it is revoked or gone,
 * so logout, device removal and reuse detection take effect immediately.
 */
@modelOptions({ schemaOptions: { collection: "sessions", timestamps: true } })
@index({ userId: 1, deviceId: 1 })
@index({ deviceId: 1 })
// Swept once the last refresh token of the family has expired.
@index({ expiresAt: 1 }, { expireAfterSeconds: 0 })
export class ISession extends TimeStamps {
  @prop({ type: () => Types.ObjectId, required: true })
  public userId!: Types.ObjectId;

  @prop({ type: () => Types.ObjectId, required: true })
  public deviceId!: Types.ObjectId;

  @prop({ type: Date, required: true })
  public expiresAt!: Date;

  @prop({ type: Date, default: null })
  public revokedAt!: Date | null;
}

export const Session = getModelForClass(ISession);
