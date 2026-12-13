import type { AuthSession } from '@termio/common';
import { useAuthStore } from 'src/stores/auth.store';

import { queryClient } from './query-client';
import { queryKeys } from './query-keys';

export function startSession(session: AuthSession) {
  queryClient.clear();
  useAuthStore.getState().setSession(session);
  queryClient.setQueryData(queryKeys.me, session.user);
}

/** Drops the local session; the guards then send the user to /login. */
export function endSession() {
  useAuthStore.getState().clear();
  queryClient.clear();
}
