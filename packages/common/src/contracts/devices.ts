import type { DevicePlatform } from "./auth.js";

export interface Device {
  id: string;
  name: string;
  platform: DevicePlatform;
  appVersion: string | null;
  lastSeenAt: string;
  createdAt: string;
  /** The device of the session making this request. */
  current: boolean;
  /** Holds a device grant (can open the account's keys). */
  hasGrant: boolean;
  /** Has at least one active session. */
  signedIn: boolean;
}
