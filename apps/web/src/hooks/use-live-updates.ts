import { useQueryClient } from '@tanstack/react-query';
import { useEffect } from 'react';
import { config } from 'src/config';
import { accessToken } from 'src/lib/axios';
import { queryKeys } from 'src/lib/query-keys';
import { AuthService } from 'src/services/auth.service';

const RETRY_MS = [1_000, 3_000, 10_000, 30_000];

/**
 * Keeps vault, member and invitation lists fresh from `/sync/events`.
 * EventSource cannot send headers, so the access token goes in the query
 * (docs/api.md). When the stream closes (token expired, session revoked) it
 * gets a fresh token through the axios layer and reconnects with backoff;
 * a revoked session fails that refresh and signs the user out.
 */
export function useLiveUpdates(enabled: boolean) {
  const queryClient = useQueryClient();

  useEffect(() => {
    if (!enabled || typeof EventSource === 'undefined') return;
    let source: EventSource | null = null;
    let timer: ReturnType<typeof setTimeout> | undefined;
    let attempt = 0;
    let stopped = false;

    const refetchVaults = () =>
      queryClient.invalidateQueries({ queryKey: queryKeys.vaults.all });
    const refetchInvites = () =>
      queryClient.invalidateQueries({ queryKey: queryKeys.invites });

    const connect = async () => {
      let token: string | null;
      try {
        token = await accessToken();
      } catch {
        token = null;
      }
      if (stopped) return;
      if (!token) return scheduleRetry();
      const url = `${config.apiUrl}/sync/events?access_token=${encodeURIComponent(token)}`;
      source = new EventSource(url);
      source.onopen = () => {
        attempt = 0;
      };
      source.addEventListener('membership', () => {
        void refetchVaults();
        void refetchInvites();
      });
      source.addEventListener('invite', () => {
        void refetchInvites();
        void refetchVaults();
      });
      source.onerror = () => {
        // A transient drop reconnects by itself; a closed stream (401) does not.
        if (source?.readyState !== EventSource.CLOSED) return;
        source = null;
        scheduleRetry();
      };
    };

    const scheduleRetry = () => {
      if (stopped) return;
      const delay = RETRY_MS[Math.min(attempt, RETRY_MS.length - 1)] ?? 30_000;
      attempt += 1;
      timer = setTimeout(() => {
        void forceFreshToken().then(connect);
      }, delay);
    };

    void connect();
    return () => {
      stopped = true;
      clearTimeout(timer);
      source?.close();
    };
  }, [enabled, queryClient]);
}

/**
 * The stream was refused, most likely because the in-memory access token
 * expired: a cheap authenticated call lets the axios layer refresh it.
 */
async function forceFreshToken() {
  try {
    await AuthService.me();
  } catch {
    // Handled by the axios layer (signs out on a dead session).
  }
}
