import { randomBytes } from "node:crypto";

import { defineConfig } from "vitest/config";

/**
 * Integration tests against a real MongoDB replica set, gated by
 * MONGODB_URI_TEST (e.g. the compose.dev.yml `mongo` service):
 *
 *   MONGODB_URI_TEST="mongodb://127.0.0.1:27017/?replicaSet=rs0" \
 *     pnpm -F @termio/api test:integration
 *
 * Each run uses a random database, dropped in globalSetup's teardown.
 */
const uri = process.env.MONGODB_URI_TEST ?? "";
const dbName = `termio_test_${randomBytes(4).toString("hex")}`;
// For globalSetup's teardown, which runs in this (main) process.
process.env.TERMIO_TEST_DB = dbName;

export default defineConfig({
  test: {
    environment: "node",
    include: ["src/integration/**/*.int.test.ts"],
    globalSetup: ["src/integration/global-setup.ts"],
    fileParallelism: false,
    testTimeout: 60_000,
    hookTimeout: 60_000,
    env: {
      NODE_ENV: "test",
      LOG_LEVEL: process.env.LOG_LEVEL ?? "silent",
      MONGODB_URI_TEST: uri,
      MONGODB_URI: uri || "mongodb://127.0.0.1:27017/?replicaSet=rs0",
      MONGODB_DB: dbName,
      REGISTRATION_MODE: "open",
      REFRESH_GRACE_MS: "1000",
      REGISTER_RATE_LIMIT: "1000",
      JWT_SECRET: randomBytes(32).toString("base64url"),
      ARGON2_PEPPER: randomBytes(32).toString("base64url"),
    },
  },
});
