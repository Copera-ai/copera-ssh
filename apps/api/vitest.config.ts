import { defineConfig } from "vitest/config";

// Unit tests only: nothing here touches MongoDB or the network. Placeholder
// values satisfy the env schema so the server can be built in-process.
export default defineConfig({
  test: {
    environment: "node",
    include: ["src/**/*.test.ts"],
    exclude: ["dist/**", "node_modules/**", "src/integration/**"],
    env: {
      NODE_ENV: "test",
      LOG_LEVEL: "silent",
      MONGODB_URI: "mongodb://127.0.0.1:27017/?replicaSet=rs0",
      JWT_SECRET: "test-jwt-secret-test-jwt-secret-test",
      ARGON2_PEPPER: "test-pepper-test-pepper-test-pepper",
    },
  },
});
