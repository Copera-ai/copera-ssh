import "reflect-metadata";

import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { buildServer } from "../../infra/server.js";

// No MongoDB here: every case is decided before the first query.
describe("auth routes (no database)", () => {
  let server: Awaited<ReturnType<typeof buildServer>>;

  beforeAll(async () => {
    server = await buildServer();
  });
  afterAll(async () => {
    await server.close();
  });

  it("refuses registration while REGISTRATION_MODE is closed (default)", async () => {
    const res = await server.inject({
      method: "POST",
      url: "/api/auth/register",
      payload: {
        email: "a@example.test",
        password: "long enough password",
        name: "A",
        deviceName: "Mac",
        platform: "macos",
      },
    });
    expect(res.statusCode).toBe(403);
    expect(res.json()).toMatchObject({ code: "REGISTRATION_CLOSED" });
  });

  it("validates bodies with the ApiError shape", async () => {
    const res = await server.inject({
      method: "POST",
      url: "/api/auth/login",
      payload: {
        email: "not-an-email",
        password: "x",
        deviceName: "M",
        platform: "linux",
      },
    });
    expect(res.statusCode).toBe(400);
    expect(res.json()).toMatchObject({
      statusCode: 400,
      error: "Bad Request",
      code: "VALIDATION_ERROR",
    });
  });

  it("fails closed without a bearer token", async () => {
    for (const url of [
      "/api/me",
      "/api/vaults",
      "/api/keys/bundle",
      "/api/sync/events",
    ]) {
      const res = await server.inject({ method: "GET", url });
      expect(res.statusCode).toBe(401);
      expect(res.json()).toMatchObject({ code: "UNAUTHORIZED" });
    }
  });

  it("rejects a forged token before touching the database", async () => {
    const res = await server.inject({
      method: "GET",
      url: "/api/me",
      headers: { authorization: "Bearer eyJhbGciOiJIUzI1NiJ9.e30.x" },
    });
    expect(res.statusCode).toBe(401);
    expect(res.json()).toMatchObject({ code: "INVALID_SESSION" });
  });
});
