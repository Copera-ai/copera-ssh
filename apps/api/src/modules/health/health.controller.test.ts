import "reflect-metadata";

import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { Env } from "../../infra/env.js";
import { buildServer } from "../../infra/server.js";

describe("GET /api/health", () => {
  let server: Awaited<ReturnType<typeof buildServer>>;

  beforeAll(async () => {
    server = await buildServer();
  });

  afterAll(async () => {
    await server.close();
  });

  it("answers without auth and without MongoDB", async () => {
    const res = await server.inject({ method: "GET", url: "/api/health" });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toMatchObject({ ok: true });
  });

  it("reports whether registration is open (closed by default)", async () => {
    const res = await server.inject({ method: "GET", url: "/api/health" });
    expect(res.json().registrationOpen).toBe(false);
    Env.REGISTRATION_MODE = "open";
    try {
      const open = await server.inject({ method: "GET", url: "/api/health" });
      expect(open.json().registrationOpen).toBe(true);
    } finally {
      Env.REGISTRATION_MODE = "closed";
    }
  });

  it("returns the ApiError shape for unknown routes", async () => {
    const res = await server.inject({ method: "GET", url: "/api/nope" });
    expect(res.statusCode).toBe(404);
    expect(res.json()).toMatchObject({ statusCode: 404, error: "Not Found" });
  });
});
