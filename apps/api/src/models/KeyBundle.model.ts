import {
  getModelForClass,
  index,
  modelOptions,
  prop,
} from "@typegoose/typegoose";
import { TimeStamps } from "@typegoose/typegoose/lib/defaultClasses.js";
import { Types } from "mongoose";

/** docs/E2E.md §4.3, §12.1. Opaque except for the proof hash compare. */
@modelOptions({
  schemaOptions: { collection: "key_bundles", timestamps: true },
})
@index({ userId: 1 }, { unique: true })
export class IKeyBundle extends TimeStamps {
  @prop({ type: () => Types.ObjectId, required: true })
  public userId!: Types.ObjectId;

  @prop({ type: String, required: true })
  public identityPublicKey!: string;

  @prop({ type: String, required: true })
  public identityPrivateWrap!: string;

  @prop({ type: String, required: true })
  public recoveryWrap!: string;

  /** SHA-256(ownerProof), b64url. Compared in constant time. */
  @prop({ type: String, required: true })
  public ownerProofHash!: string;
}

export const KeyBundle = getModelForClass(IKeyBundle);
