import { createHash, randomBytes } from "node:crypto";

import type {
  AuthSession,
  ChangePasswordRequest,
  ClientDevice,
  LoginRequest,
  RegisterRequest,
} from "@termio/common";
import { Types } from "mongoose";

import { Env } from "../../infra/env.js";
import {
  HTTP401Error,
  HTTP403Error,
  HTTP409Error,
} from "../../infra/http-errors.js";
import { ACCESS_TOKEN_TTL_SECONDS, signAccessToken } from "../../infra/jwt.js";
import { createLogger } from "../../infra/logger.js";
import { isDuplicateKeyError } from "../../infra/mongoose.js";
import { Device } from "../../models/Device.model.js";
import { KeyBundle } from "../../models/KeyBundle.model.js";
import { RefreshToken } from "../../models/RefreshToken.model.js";
import { Session } from "../../models/Session.model.js";
import { User } from "../../models/User.model.js";
import { DevicesService } from "../devices/devices.service.js";
import { toUser, type UserDoc } from "../users/users.mapper.js";
import { hashPassword, verifyDummy, verifyPassword } from "./password.js";
import { classifyRevokedToken } from "./refresh-policy.js";
import { revokeSessions } from "./sessions.js";

const log = createLogger("auth");

export const REFRESH_TTL_MS = 60 * 24 * 60 * 60 * 1000;
const INVALID_CREDENTIALS = "Invalid email or password";

export function hashToken(token: string): string {
  return createHash("sha256").update(token).digest("hex");
}

async function issueRefreshToken(
  userId: Types.ObjectId,
  sessionId: Types.ObjectId,
): Promise<string> {
  const token = randomBytes(32).toString("base64url");
  const expiresAt = new Date(Date.now() + REFRESH_TTL_MS);
  await RefreshToken.create({
    userId,
    sessionId,
    tokenHash: hashToken(token),
    expiresAt,
  });
  // The family lives as long as its newest token.
  await Session.updateOne({ _id: sessionId }, { $set: { expiresAt } });
  return token;
}

async function sessionResponse(
  user: UserDoc,
  sessionId: Types.ObjectId,
  deviceId: Types.ObjectId,
): Promise<AuthSession> {
  const [accessToken, refreshToken, hasKeys] = await Promise.all([
    signAccessToken({
      sub: user._id.toString(),
      email: user.email,
      sid: sessionId.toString(),
      did: deviceId.toString(),
    }),
    issueRefreshToken(user._id, sessionId),
    KeyBundle.exists({ userId: user._id }),
  ]);
  return {
    user: toUser(user, !!hasKeys),
    accessToken,
    refreshToken,
    expiresIn: ACCESS_TOKEN_TTL_SECONDS,
    deviceId: deviceId.toString(),
  };
}

/**
 * Reuses the device the client remembers when it is this user's, same
 * platform and still exists; otherwise creates one. The id is only a hint:
 * the device grant opens only with the device's private key.
 */
async function resolveDevice(
  userId: Types.ObjectId,
  client: ClientDevice,
): Promise<Types.ObjectId> {
  const now = new Date();
  const fields = {
    name: client.deviceName,
    appVersion: client.appVersion ?? null,
    lastSeenAt: now,
  };
  if (client.deviceId) {
    const reused = await Device.findOneAndUpdate(
      {
        _id: new Types.ObjectId(client.deviceId),
        userId,
        platform: client.platform,
      },
      { $set: fields },
      { projection: { _id: 1 } },
    ).lean();
    if (reused) return reused._id;
  }
  const created = await Device.create({
    userId,
    platform: client.platform,
    ...fields,
  });
  return created._id;
}

async function startSession(
  user: UserDoc,
  client: ClientDevice,
): Promise<AuthSession> {
  const deviceId = await resolveDevice(user._id, client);
  const session = await Session.create({
    userId: user._id,
    deviceId,
    expiresAt: new Date(Date.now() + REFRESH_TTL_MS),
  });
  return sessionResponse(user, session._id, deviceId);
}

/** Creates the account (also used by the create-user CLI). */
export async function createUser(input: {
  email: string;
  password: string;
  name: string;
}): Promise<UserDoc> {
  if (await User.exists({ email: input.email })) {
    throw new HTTP409Error(
      "An account with this email already exists",
      "EMAIL_TAKEN",
    );
  }
  const passwordHash = await hashPassword(input.password, Env.ARGON2_PEPPER);
  try {
    const doc = await User.create({
      email: input.email,
      name: input.name,
      passwordHash,
    });
    log.info({ userId: doc._id.toString() }, "User created");
    return doc.toObject() as UserDoc;
  } catch (error) {
    if (isDuplicateKeyError(error)) {
      throw new HTTP409Error(
        "An account with this email already exists",
        "EMAIL_TAKEN",
      );
    }
    throw error;
  }
}

export async function register(input: RegisterRequest): Promise<AuthSession> {
  if (Env.REGISTRATION_MODE !== "open") {
    throw new HTTP403Error(
      "Registration is closed on this server",
      "REGISTRATION_CLOSED",
    );
  }
  const user = await createUser(input);
  return startSession(user, input);
}

export async function login(input: LoginRequest): Promise<AuthSession> {
  const user = await User.findOne({ email: input.email }).lean<UserDoc>();
  if (!user) {
    await verifyDummy(input.password, Env.ARGON2_PEPPER);
    throw new HTTP401Error(INVALID_CREDENTIALS, "INVALID_CREDENTIALS");
  }
  const ok = await verifyPassword(
    user.passwordHash,
    input.password,
    Env.ARGON2_PEPPER,
  );
  if (!ok) throw new HTTP401Error(INVALID_CREDENTIALS, "INVALID_CREDENTIALS");
  return startSession(user, input);
}

/**
 * Rotates a refresh token. A token that was already rotated means it leaked
 * or was replayed: the whole session is revoked, unless it was rotated within
 * the grace window (concurrent refresh), which answers 409 REFRESH_RACE.
 */
export async function refresh(token: string): Promise<AuthSession> {
  const now = new Date();
  const tokenHash = hashToken(token);
  const record = await RefreshToken.findOneAndUpdate(
    { tokenHash, revokedAt: null, expiresAt: { $gt: now } },
    { $set: { revokedAt: now, rotatedAt: now } },
  ).lean();

  if (!record) {
    const reused = await RefreshToken.findOne({ tokenHash }).lean();
    if (
      reused?.revokedAt &&
      classifyRevokedToken(reused, new Date(), Env.REFRESH_GRACE_MS) === "grace"
    ) {
      throw new HTTP409Error(
        "Refresh token was just rotated; retry with the latest token",
        "REFRESH_RACE",
      );
    }
    if (reused?.revokedAt) {
      await revokeSessions({ _id: reused.sessionId });
      log.warn(
        { userId: reused.userId.toString() },
        "Refresh token reuse detected, session revoked",
      );
    }
    throw new HTTP401Error("Invalid session", "INVALID_SESSION");
  }

  const session = await Session.findOneAndUpdate(
    { _id: record.sessionId, revokedAt: null },
    { $set: { updatedAt: now } },
  ).lean();
  if (!session) throw new HTTP401Error("Invalid session", "INVALID_SESSION");
  const [user] = await Promise.all([
    User.findById(record.userId).lean<UserDoc>(),
    Device.updateOne({ _id: session.deviceId }, { $set: { lastSeenAt: now } }),
  ]);
  if (!user) throw new HTTP401Error("Invalid session", "INVALID_SESSION");
  return sessionResponse(user, session._id, session.deviceId);
}

/** Sign-out (docs/E2E.md §5.5): forgets this device, its grant and sessions. */
export async function logout(userId: string, deviceId: string): Promise<void> {
  await DevicesService.removeDevice(userId, deviceId);
}

/** Needs the current password; revokes every other session of the account. */
export async function changePassword(
  caller: { id: string; sessionId: string },
  input: ChangePasswordRequest,
): Promise<void> {
  const user = await User.findById(caller.id).lean<UserDoc>();
  if (!user) throw new HTTP401Error("Invalid session", "INVALID_SESSION");
  const ok = await verifyPassword(
    user.passwordHash,
    input.currentPassword,
    Env.ARGON2_PEPPER,
  );
  // 403, not 401: a 401 means "session expired" to clients (refresh flow).
  if (!ok)
    throw new HTTP403Error("Current password is incorrect", "WRONG_PASSWORD");
  const passwordHash = await hashPassword(input.newPassword, Env.ARGON2_PEPPER);
  await User.updateOne({ _id: user._id }, { $set: { passwordHash } });
  await revokeSessions({
    userId: user._id,
    _id: { $ne: new Types.ObjectId(caller.sessionId) },
  });
}

export * as AuthService from "./auth.service.js";
