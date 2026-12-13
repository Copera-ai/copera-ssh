import type { FastifyReply, FastifyRequest } from "fastify";
import { Controller, POST, PUT } from "fastify-decorators";

import { requireUser } from "../../hooks/require-user.js";
import { Env } from "../../infra/env.js";
import { FixedWindowLimiter } from "../../infra/limiter.js";
import { HOUR, MINUTE, perUser } from "../../infra/rate-limits.js";
import {
  changePasswordBody,
  loginBody,
  refreshBody,
  registerBody,
} from "./auth.schemas.js";
import { AuthService } from "./auth.service.js";

const FIFTEEN_MINUTES = 15 * MINUTE;

/** Password spraying (many emails from one IP), on top of IP+email. */
const loginPerIp = new FixedWindowLimiter(50, FIFTEEN_MINUTES);

function bodyEmail(request: FastifyRequest): string {
  const body = request.body as { email?: unknown } | undefined;
  return typeof body?.email === "string"
    ? body.email.trim().toLowerCase().slice(0, 254)
    : "";
}

@Controller("/api/auth")
export default class AuthController {
  @POST("/register", {
    config: {
      public: true,
      rateLimit: { max: Env.REGISTER_RATE_LIMIT, timeWindow: HOUR },
    },
  })
  async register(req: FastifyRequest, reply: FastifyReply) {
    const body = registerBody.parse(req.body);
    return reply.status(201).send(await AuthService.register(body));
  }

  @POST("/login", {
    config: {
      public: true,
      rateLimit: {
        max: 10,
        timeWindow: FIFTEEN_MINUTES,
        keyGenerator: (req: FastifyRequest) => `${req.ip}|${bodyEmail(req)}`,
      },
    },
  })
  async login(req: FastifyRequest) {
    loginPerIp.consume(req.ip, "Too many sign-in attempts, try again later");
    return AuthService.login(loginBody.parse(req.body));
  }

  @POST("/refresh", {
    config: { public: true, rateLimit: { max: 60, timeWindow: MINUTE } },
  })
  async refresh(req: FastifyRequest) {
    const { refreshToken } = refreshBody.parse(req.body);
    return AuthService.refresh(refreshToken);
  }

  @POST("/logout")
  async logout(req: FastifyRequest, reply: FastifyReply) {
    const user = requireUser(req);
    await AuthService.logout(user.id, user.deviceId);
    return reply.status(204).send();
  }

  @PUT("/password", { config: { rateLimit: perUser(10, HOUR) } })
  async password(req: FastifyRequest, reply: FastifyReply) {
    const user = requireUser(req);
    await AuthService.changePassword(user, changePasswordBody.parse(req.body));
    return reply.status(204).send();
  }
}
