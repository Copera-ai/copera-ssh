import { VAULT_ROLES, type VaultRole } from "@termio/common";
import {
  getModelForClass,
  index,
  modelOptions,
  prop,
} from "@typegoose/typegoose";
import { TimeStamps } from "@typegoose/typegoose/lib/defaultClasses.js";
import { Types } from "mongoose";

import { IVaultGrant } from "./subdocs.js";

/** docs/E2E.md §6.1, §7.5. `createdAt` is the member's `joinedAt`. */
@modelOptions({
  schemaOptions: { collection: "vault_members", timestamps: true },
})
@index({ vaultId: 1, userId: 1 }, { unique: true })
@index({ userId: 1 })
export class IVaultMember extends TimeStamps {
  @prop({ type: () => Types.ObjectId, required: true })
  public vaultId!: Types.ObjectId;

  @prop({ type: () => Types.ObjectId, required: true })
  public userId!: Types.ObjectId;

  @prop({ type: String, required: true, enum: VAULT_ROLES })
  public role!: VaultRole;

  /** VK at the vault's current keyVersion, sealed to this member. */
  @prop({ type: () => IVaultGrant, _id: false, default: null })
  public grant!: IVaultGrant | null;

  /** The member's sealed copy of the owner's identity key. */
  @prop({ type: String, default: null })
  public ownerPin!: string | null;

  /** The owner's sealed copy of this member's identity key. */
  @prop({ type: String, default: null })
  public memberPin!: string | null;
}

export const VaultMember = getModelForClass(IVaultMember);
