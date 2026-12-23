import { z } from "zod";

import {
  displayNameSchema,
  emailSchema,
  objectIdSchema,
  passwordSchema,
} from "./primitives.js";

export const DEVICE_PLATFORMS = ["macos", "windows", "web"] as const;
export type DevicePlatform = (typeof DEVICE_PLATFORMS)[number];

/** Identifies the client device a sign-in opens a session on. */
export const clientDeviceSchema = z.object({
  deviceName: z.string().trim().min(1).max(100),
  platform: z.enum(DEVICE_PLATFORMS),
  appVersion: z.string().trim().max(50).optional(),
  /**
   * The device id the client remembers from an earlier sign-in. Only a hint:
   * reused when it is this user's, same platform and still exists.
   */
  deviceId: objectIdSchema.optional(),
});
export type ClientDevice = z.infer<typeof clientDeviceSchema>;

export const registerRequestSchema = clientDeviceSchema.extend({
  email: emailSchema,
  password: passwordSchema,
  name: displayNameSchema,
});
export type RegisterRequest = z.infer<typeof registerRequestSchema>;

export const loginRequestSchema = clientDeviceSchema.extend({
  email: emailSchema,
  password: z.string().min(1).max(256),
});
export type LoginRequest = z.infer<typeof loginRequestSchema>;

export const refreshRequestSchema = z.object({
  refreshToken: z.string().min(16).max(256),
});
export type RefreshRequest = z.infer<typeof refreshRequestSchema>;

export const changePasswordRequestSchema = z.object({
  currentPassword: z.string().min(1).max(256),
  newPassword: passwordSchema,
});
export type ChangePasswordRequest = z.infer<typeof changePasswordRequestSchema>;

export const updateMeRequestSchema = z.object({ name: displayNameSchema });
export type UpdateMeRequest = z.infer<typeof updateMeRequestSchema>;

export interface User {
  id: string;
  email: string;
  name: string;
  /** Whether `PUT /keys/bundle` has run for this account. */
  hasKeys: boolean;
  createdAt: string;
}

/** Response of register, login and refresh. */
export interface AuthSession {
  user: User;
  /** JWT HS256, 15 min. `Authorization: Bearer <accessToken>`. */
  accessToken: string;
  /** Opaque, single use: every refresh returns a new one. */
  refreshToken: string;
  /** Access token lifetime in seconds. */
  expiresIn: number;
  deviceId: string;
}
