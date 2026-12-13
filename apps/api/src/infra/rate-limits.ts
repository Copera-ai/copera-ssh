import type { FastifyRequest } from "fastify";

export const MINUTE = 60 * 1000;
export const HOUR = 60 * MINUTE;

/** Route `config.rateLimit` keyed by the signed-in user. */
export function perUser(max: number, timeWindow: number) {
  return {
    max,
    timeWindow,
    keyGenerator: (req: FastifyRequest) => `user:${req.user?.id ?? req.ip}`,
  };
}

/** State-machine calls (pairing, invitations): 30 / min / user. */
export const STATE_MACHINE_LIMIT = perUser(30, MINUTE);
