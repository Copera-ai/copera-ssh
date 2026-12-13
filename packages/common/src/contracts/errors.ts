/**
 * Every non-2xx response. `code` is present when a client must branch on the
 * reason (see docs/api.md "Error codes"); some codes add fields, listed on
 * `ApiErrorExtras`.
 */
export interface ApiError extends ApiErrorExtras {
  statusCode: number;
  error: string;
  message: string;
  code?: ApiErrorCode;
}

export interface ApiErrorExtras {
  /** KEY_VERSION_MISMATCH: the vault's current keyVersion. */
  keyVersion?: number;
  /** VERSION_CONFLICT on a single item: its current rev (0 = absent). */
  rev?: number;
  /** VERSION_CONFLICT on batch / rotate: every item whose baseRev is stale. */
  conflicts?: { id: string; rev: number }[];
}

export const API_ERROR_CODES = [
  "VALIDATION_ERROR",
  "UNAUTHORIZED",
  "INVALID_CREDENTIALS",
  "INVALID_SESSION",
  "SESSION_EXPIRED",
  "REFRESH_RACE",
  "REGISTRATION_CLOSED",
  "EMAIL_TAKEN",
  "WRONG_PASSWORD",
  "FORBIDDEN",
  "NOT_FOUND",
  "RATE_LIMITED",
  "INVALID_KEY_PROOF",
  "KEYS_EXIST",
  "KEYS_NOT_SET_UP",
  "INVALID_KEY",
  "PAIRING_STATE",
  "PAIRING_EXPIRED",
  "COMMITMENT_MISMATCH",
  "VAULT_EXISTS",
  "PERSONAL_VAULT_EXISTS",
  "PERSONAL_VAULT",
  "INVALID_GRANT",
  "OWNER_ONLY",
  "READ_ONLY",
  "ALREADY_MEMBER",
  "USER_NOT_FOUND",
  "INVITE_STATE",
  "INVITE_EXPIRED",
  "VERSION_CONFLICT",
  "KEY_VERSION_MISMATCH",
  "ROTATION_MISMATCH",
  "LIMIT_EXCEEDED",
  "WRITE_CONFLICT",
] as const;

export type ApiErrorCode = (typeof API_ERROR_CODES)[number];
