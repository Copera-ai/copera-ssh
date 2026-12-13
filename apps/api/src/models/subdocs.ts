import { prop } from "@typegoose/typegoose";
import { Types } from "mongoose";

/** docs/E2E.md §5.2: MK sealed to a device key. */
export class IDeviceGrant {
  @prop({ type: String, required: true })
  public approverPublicKey!: string;

  @prop({ type: String, required: true })
  public wrap!: string;
}

/** docs/E2E.md §6.2: VK sealed to a member's identity key. */
export class IVaultGrant {
  @prop({ type: () => Types.ObjectId, required: true })
  public userId!: Types.ObjectId;

  @prop({ type: Number, required: true })
  public keyVersion!: number;

  @prop({ type: () => Types.ObjectId, required: true })
  public granterId!: Types.ObjectId;

  @prop({ type: String, required: true })
  public ephemeralPublicKey!: string;

  @prop({ type: String, required: true })
  public wrap!: string;
}
