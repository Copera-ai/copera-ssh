import { KEY_PROOF_HEADER } from "@termio/common";
import type { FastifyReply, FastifyRequest } from "fastify";

import { proofMatches } from "../infra/e2e.js";
import { HTTP403Error } from "../infra/http-errors.js";
import { KeyBundle } from "../models/KeyBundle.model.js";

export function keyProofHeader(request: FastifyRequest): string | undefined {
  const header = request.headers[KEY_PROOF_HEADER];
  return Array.isArray(header) ? header[0] : header;
}

export const invalidKeyProof = () =>
  new HTTP403Error("Missing or invalid X-Key-Proof", "INVALID_KEY_PROOF");

/**
 * ✱ routes (`config.keyProof`): `SHA-256(X-Key-Proof)` must equal the
 * account's `ownerProofHash` (constant time). No bundle yet → refused too.
 * Runs as a preHandler, after the auth hook set `request.user`.
 */
export async function keyProofHook(
  request: FastifyRequest,
  _reply: FastifyReply,
): Promise<void> {
  if (!request.routeOptions.config?.keyProof) return;
  if (!request.user) throw invalidKeyProof();
  const proof = keyProofHeader(request);
  if (!proof) throw invalidKeyProof();
  const bundle = await KeyBundle.findOne(
    { userId: request.user.id },
    { ownerProofHash: 1 },
  ).lean();
  if (!bundle || !proofMatches(proof, bundle.ownerProofHash)) {
    throw invalidKeyProof();
  }
}
