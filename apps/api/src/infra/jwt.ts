import { errors, jwtVerify, SignJWT } from "jose";

import { Env } from "./env.js";

export const ACCESS_TOKEN_TTL_SECONDS = 15 * 60;
const ALGORITHM = "HS256";
/** Protocol constant, not branding. */
const ISSUER = "termio";
const secret = new TextEncoder().encode(Env.JWT_SECRET);

export interface AccessTokenPayload {
  /** User id. */
  sub: string;
  email: string;
  /** Session (refresh-token family) id. */
  sid: string;
  /** Device id. */
  did: string;
}

export async function signAccessToken(
  payload: AccessTokenPayload,
): Promise<string> {
  return new SignJWT({
    email: payload.email,
    sid: payload.sid,
    did: payload.did,
  })
    .setProtectedHeader({ alg: ALGORITHM, typ: "JWT" })
    .setSubject(payload.sub)
    .setIssuer(ISSUER)
    .setIssuedAt()
    .setExpirationTime(`${ACCESS_TOKEN_TTL_SECONDS}s`)
    .sign(secret);
}

export async function verifyAccessToken(
  token: string,
): Promise<AccessTokenPayload> {
  const { payload } = await jwtVerify(token, secret, {
    algorithms: [ALGORITHM],
    issuer: ISSUER,
  });
  const { sub, email, sid, did } = payload;
  if (
    typeof sub !== "string" ||
    typeof email !== "string" ||
    typeof sid !== "string" ||
    typeof did !== "string"
  ) {
    throw new Error("Malformed token");
  }
  return { sub, email, sid, did };
}

export function isTokenExpiredError(error: unknown): boolean {
  return error instanceof errors.JWTExpired;
}
