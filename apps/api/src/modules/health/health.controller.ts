import type { HealthResponse } from "@termio/common";
import { Controller, GET } from "fastify-decorators";

import { Env } from "../../infra/env.js";
import { APP_VERSION } from "../../infra/version.js";

@Controller("/api")
export default class HealthController {
  @GET("/health", { config: { public: true } })
  async health(): Promise<HealthResponse> {
    return {
      ok: true,
      version: APP_VERSION,
      registrationOpen: Env.REGISTRATION_MODE === "open",
    };
  }
}
