import type { User as UserDto } from "@termio/common";

import { HTTP401Error } from "../../infra/http-errors.js";
import { KeyBundle } from "../../models/KeyBundle.model.js";
import { User } from "../../models/User.model.js";
import { toUser, type UserDoc } from "./users.mapper.js";

export async function getMe(userId: string): Promise<UserDto> {
  const [user, hasKeys] = await Promise.all([
    User.findById(userId).lean<UserDoc>(),
    KeyBundle.exists({ userId }),
  ]);
  if (!user) throw new HTTP401Error("Invalid session", "INVALID_SESSION");
  return toUser(user, !!hasKeys);
}

export async function updateMe(
  userId: string,
  patch: { name: string },
): Promise<UserDto> {
  const [user, hasKeys] = await Promise.all([
    User.findByIdAndUpdate(
      userId,
      { $set: { name: patch.name } },
      { returnDocument: "after" },
    ).lean<UserDoc>(),
    KeyBundle.exists({ userId }),
  ]);
  if (!user) throw new HTTP401Error("Invalid session", "INVALID_SESSION");
  return toUser(user, !!hasKeys);
}

export * as UsersService from "./users.service.js";
