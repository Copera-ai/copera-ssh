// API contract types and zod schemas, one file per module. docs/api.md is
// the human-readable side; change both together.
export * from "./auth.js";
export * from "./devices.js";
export * from "./errors.js";
export * from "./invites.js";
export * from "./items.js";
export * from "./keys.js";
export * from "./primitives.js";
export * from "./sync.js";
export * from "./vaults.js";

export interface HealthResponse {
  ok: true;
  version: string;
  /** `POST /auth/register` is accepted (`REGISTRATION_MODE=open`). */
  registrationOpen: boolean;
}
