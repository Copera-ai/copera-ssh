import { z } from "zod";

import { createLogger } from "./logger.js";

const logger = createLogger("env");

const required = z.string().trim().min(1);

// Only the literal "true" enables a flag.
const flag = (fallback: boolean) =>
  z
    .string()
    .optional()
    .transform((value) =>
      value === undefined || value.trim() === ""
        ? fallback
        : value.trim().toLowerCase() === "true",
    );

const envSchema = z.object({
  PORT: z.coerce.number().int().positive().default(3000),
  NODE_ENV: z
    .enum(["development", "production", "test"])
    .default("development"),
  /** Comma-separated origins, or "*". Requests without Origin always pass. */
  CORS_ORIGIN: z.string().default("*"),
  /** Who may call POST /auth/register. Closed: use the create-user CLI. */
  REGISTRATION_MODE: z.enum(["open", "closed"]).default("closed"),
  /** Live (non-tombstone) items per vault (docs/E2E.md §11). */
  MAX_ITEMS_PER_VAULT: z.coerce.number().int().positive().default(10_000),
  /**
   * Behind exactly one reverse proxy that sets X-Forwarded-For to the real
   * client IP (see infra/client-ip.ts). Leave false when exposed directly.
   */
  TRUST_PROXY: flag(false),

  /** POST /auth/register attempts per IP per hour. */
  REGISTER_RATE_LIMIT: z.coerce.number().int().positive().default(10),
  /**
   * Window in which a just-rotated refresh token answers 409 REFRESH_RACE
   * instead of revoking the session (concurrent refresh). Tests shorten it.
   */
  REFRESH_GRACE_MS: z.coerce.number().int().min(0).default(30_000),

  MONGODB_URI: required,
  MONGODB_DB: z.string().trim().min(1).default("termio"),

  JWT_SECRET: required.min(32, "Use at least 32 characters"),
  /** Server pepper for argon2id (its `secret`). Never stored in the DB. */
  ARGON2_PEPPER: required.min(32, "Use at least 32 random characters"),
});

export type EnvConfig = z.infer<typeof envSchema>;

const parsed = envSchema.safeParse(process.env);

if (!parsed.success) {
  // Only field names and rule messages, never the values.
  logger.fatal(
    {
      issues: parsed.error.issues.map(
        (i) => `${i.path.join(".")}: ${i.message}`,
      ),
    },
    "Invalid environment variables",
  );
  process.exit(1);
}

export const Env: EnvConfig = parsed.data;
