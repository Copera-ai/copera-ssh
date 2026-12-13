import {
  getModelForClass,
  index,
  modelOptions,
  prop,
} from "@typegoose/typegoose";
import { Types } from "mongoose";

/**
 * One sealed vault item (docs/E2E.md §8). The blob is stored as the exact
 * bytes the client sent and never parsed; tombstones drop it.
 */
@modelOptions({ schemaOptions: { collection: "items", timestamps: false } })
@index({ vaultId: 1, itemId: 1 }, { unique: true })
@index({ vaultId: 1, seq: 1 })
@index({ vaultId: 1, deleted: 1 })
export class IItem {
  @prop({ type: () => Types.ObjectId, required: true })
  public vaultId!: Types.ObjectId;

  /** 16 random bytes as 22 base64url chars. */
  @prop({ type: String, required: true })
  public itemId!: string;

  @prop({ type: Number, required: true })
  public rev!: number;

  @prop({ type: Number, required: true })
  public seq!: number;

  @prop({ type: Number, required: true })
  public keyVersion!: number;

  @prop({ type: Buffer, default: null })
  public blob!: Buffer | null;

  @prop({ type: Boolean, required: true, default: false })
  public deleted!: boolean;

  @prop({ type: Date, required: true })
  public updatedAt!: Date;
}

export const Item = getModelForClass(IItem);
