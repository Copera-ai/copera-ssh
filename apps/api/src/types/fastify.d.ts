import "fastify";

declare module "fastify" {
  interface FastifyRequest {
    /** Set by the auth hook on every non-public route. */
    user?: AuthUser;
  }
  interface FastifyContextConfig {
    /** Route skips the bearer-token check. */
    public?: boolean;
    /**
     * ✱ route (docs/E2E.md §4.4): `X-Key-Proof` must hash to the account's
     * stored `ownerProofHash`. Checked by `keyProofHook` after auth.
     */
    keyProof?: boolean;
  }
}

export interface AuthUser {
  id: string;
  email: string;
  /** Session (refresh-token family) id. */
  sessionId: string;
  deviceId: string;
}
