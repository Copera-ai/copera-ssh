import type { FastifyReply, FastifyRequest } from "fastify";
import { Types } from "mongoose";

import { HTTP401Error } from "../infra/http-errors.js";
import { isTokenExpiredError, verifyAccessToken } from "../infra/jwt.js";
import { Session } from "../models/Session.model.js";

// EventSource cannot send headers, so this route also accepts ?access_token=.
// Request logs print the path only, never the query string.
const QUERY_TOKEN_ROUTES = new Set(["/api/sync/events"]);

function extractToken(request: FastifyRequest): string {
  const header = request.headers.authorization;
  if (header?.startsWith("Bearer ")) return header.slice(7).trim();
  if (
    request.routeOptions.url &&
    QUERY_TOKEN_ROUTES.has(request.routeOptions.url)
  ) {
    const query = request.query as { access_token?: unknown } | undefined;
    if (typeof query?.access_token === "string") return query.access_token;
  }
  return "";
}

/**
 * Bearer JWT → `request.user`. Fails closed: every route not marked
 * `config.public` needs a valid token whose session is still live, so
 * logout, device removal, password change and refresh-token reuse cut
 * access immediately instead of after the 15-minute token lifetime.
 */
export async function authHook(
  request: FastifyRequest,
  _reply: FastifyReply,
): Promise<void> {
  if (request.method === "OPTIONS") return;
  // Unknown routes fall through to the 404 handler.
  if (!request.routeOptions.url) return;
  if (request.routeOptions.config?.public) return;

  const token = extractToken(request);
  if (!token)
    throw new HTTP401Error("Missing authorization header", "UNAUTHORIZED");

  let payload: Awaited<ReturnType<typeof verifyAccessToken>>;
  try {
    payload = await verifyAccessToken(token);
  } catch (error) {
    throw isTokenExpiredError(error)
      ? new HTTP401Error("Expired session", "SESSION_EXPIRED")
      : new HTTP401Error("Invalid session", "INVALID_SESSION");
  }
  if (!Types.ObjectId.isValid(payload.sid)) {
    throw new HTTP401Error("Invalid session", "INVALID_SESSION");
  }
  const live = await Session.exists({
    _id: new Types.ObjectId(payload.sid),
    revokedAt: null,
    expiresAt: { $gt: new Date() },
  });
  if (!live) throw new HTTP401Error("Invalid session", "INVALID_SESSION");

  request.user = {
    id: payload.sub,
    email: payload.email,
    sessionId: payload.sid,
    deviceId: payload.did,
  };
}
