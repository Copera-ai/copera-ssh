import {
  getModelForClass,
  index,
  modelOptions,
  prop,
} from "@typegoose/typegoose";
import { TimeStamps } from "@typegoose/typegoose/lib/defaultClasses.js";

@modelOptions({ schemaOptions: { collection: "users", timestamps: true } })
@index({ email: 1 }, { unique: true })
export class IUser extends TimeStamps {
  /** Lowercased and trimmed. */
  @prop({ type: String, required: true })
  public email!: string;

  @prop({ type: String, required: true })
  public name!: string;

  /** `v1$<argon2id PHC>` (pepper generation prefix). */
  @prop({ type: String, required: true })
  public passwordHash!: string;
}

export const User = getModelForClass(IUser);
