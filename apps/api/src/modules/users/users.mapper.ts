import type { User } from "@termio/common";
import type { Types } from "mongoose";

export interface UserDoc {
  _id: Types.ObjectId;
  email: string;
  name: string;
  passwordHash: string;
  createdAt?: Date;
}

export function toUser(doc: UserDoc, hasKeys: boolean): User {
  return {
    id: doc._id.toString(),
    email: doc.email,
    name: doc.name,
    hasKeys,
    createdAt: (doc.createdAt ?? new Date()).toISOString(),
  };
}
