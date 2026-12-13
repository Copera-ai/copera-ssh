import type { AuthSession, User } from '@termio/common';
import { create } from 'zustand';
import { persist } from 'zustand/middleware';

const STORAGE_KEY = 'portal-auth';

interface AuthState {
  user: User | null;
  /** Access token: memory only, never persisted. */
  token: string | null;
  /** Persisted so a reload keeps the session (single use, rotated). */
  refreshToken: string | null;
  /** Device hint for the next sign-in (docs/api.md, Devices). */
  deviceId: string | null;
  setSession: (session: AuthSession) => void;
  setUser: (user: User) => void;
  clear: () => void;
}

export const useAuthStore = create<AuthState>()(
  persist(
    (set) => ({
      user: null,
      token: null,
      refreshToken: null,
      deviceId: null,
      setSession: ({ user, accessToken, refreshToken, deviceId }) =>
        set({ user, token: accessToken, refreshToken, deviceId }),
      setUser: (user) => set({ user }),
      clear: () => set({ user: null, token: null, refreshToken: null }),
    }),
    {
      name: STORAGE_KEY,
      partialize: ({ user, refreshToken, deviceId }) => ({
        user,
        refreshToken,
        deviceId,
      }),
    },
  ),
);

export const isSignedIn = (state: AuthState) => state.refreshToken !== null;

/**
 * Tabs share the persisted refresh token. When another tab rotates it or
 * signs out, re-read it so this tab never spends a stale one.
 */
export function syncAuthAcrossTabs() {
  window.addEventListener('storage', (event) => {
    if (event.key === STORAGE_KEY) void useAuthStore.persist.rehydrate();
  });
}
