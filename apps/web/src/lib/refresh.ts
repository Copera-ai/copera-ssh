import type { AuthSession } from '@termio/common';

import { errorCodeOf, statusOf } from './api-error';

export interface RefresherDeps {
  /** POST /auth/refresh. Throws the axios error on failure. */
  post: (refreshToken: string) => Promise<AuthSession>;
  /** Re-reads the persisted refresh token (another tab may have rotated it). */
  latestRefreshToken: () => Promise<string | null>;
  /** Stores the new session. */
  onSession: (session: AuthSession) => void;
  wait?: (ms: number) => Promise<void>;
}

/** How long to look for a token another tab stored after a REFRESH_RACE. */
export const RACE_RETRY_DELAYS = [0, 300, 1000];

/**
 * Refresh tokens are single use and reusing a spent one revokes the whole
 * session. So one refresh runs at a time per tab (callers share the same
 * promise), and `409 REFRESH_RACE` (the token was rotated < 30 s ago by
 * another tab) retries with the newest persisted token instead of failing.
 */
export function createRefresher(deps: RefresherDeps) {
  const wait =
    deps.wait ??
    ((ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms)));
  let inFlight: Promise<string> | null = null;

  async function exchange(refreshToken: string): Promise<string> {
    const session = await deps.post(refreshToken);
    deps.onSession(session);
    return session.accessToken;
  }

  async function rotate(refreshToken: string): Promise<string> {
    try {
      return await exchange(refreshToken);
    } catch (error) {
      if (statusOf(error) !== 409 || errorCodeOf(error) !== 'REFRESH_RACE') {
        throw error;
      }
      for (const delay of RACE_RETRY_DELAYS) {
        await wait(delay);
        const latest = await deps.latestRefreshToken();
        if (latest && latest !== refreshToken) return exchange(latest);
      }
      throw error;
    }
  }

  return function refresh(refreshToken: string): Promise<string> {
    inFlight ??= rotate(refreshToken).finally(() => {
      inFlight = null;
    });
    return inFlight;
  };
}
