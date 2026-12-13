import type { FastifyRequest } from "fastify";

import { HTTP401Error } from "../infra/http-errors.js";
import type { AuthUser } from "../types/fastify.js";

export function requireUser(req: FastifyRequest): AuthUser {
  if (!req.user) throw new HTTP401Error("Unauthorized", "UNAUTHORIZED");
  return req.user;
}
