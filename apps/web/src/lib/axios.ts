import type { AuthSession } from '@termio/common';
import axios, { type AxiosError, type InternalAxiosRequestConfig } from 'axios';
import { config } from 'src/config';
import { useAuthStore } from 'src/stores/auth.store';

import { statusOf } from './api-error';
import { createRefresher } from './refresh';

export const api = axios.create({
  baseURL: config.apiUrl,
  headers: { 'Content-Type': 'application/json' },
});

/** Public routes: never carry a bearer nor trigger a refresh. */
const AUTH_ROUTE = /^\/?(auth\/(login|register|refresh)|health)$/;

export const refreshAccessToken = createRefresher({
  post: async (refreshToken) =>
    (await api.post<AuthSession>('/auth/refresh', { refreshToken })).data,
  latestRefreshToken: async () => {
    await useAuthStore.persist.rehydrate();
    return useAuthStore.getState().refreshToken;
  },
  onSession: (session) => useAuthStore.getState().setSession(session),
});

/** Signed out for good (refresh failed with 401): drop the local session. */
let onSignedOut: () => void = () => useAuthStore.getState().clear();
export function setSignedOutHandler(handler: () => void) {
  onSignedOut = handler;
}

/** A valid access token, refreshing first when there is none in memory. */
export async function accessToken(): Promise<string | null> {
  const { token, refreshToken } = useAuthStore.getState();
  if (token) return token;
  if (!refreshToken) return null;
  try {
    return await refreshAccessToken(refreshToken);
  } catch (error) {
    if (statusOf(error) === 401) onSignedOut();
    throw error;
  }
}

api.interceptors.request.use(async (cfg) => {
  if (AUTH_ROUTE.test(cfg.url ?? '')) return cfg;
  const token = await accessToken();
  if (token) cfg.headers.Authorization = `Bearer ${token}`;
  return cfg;
});

type RetriableConfig = InternalAxiosRequestConfig & { _retry?: boolean };

api.interceptors.response.use(
  (response) => response,
  async (error: AxiosError) => {
    const original = error.config as RetriableConfig | undefined;
    if (
      !original ||
      statusOf(error) !== 401 ||
      original._retry ||
      AUTH_ROUTE.test(original.url ?? '')
    ) {
      throw error;
    }
    original._retry = true;

    const { token, refreshToken } = useAuthStore.getState();
    // A concurrent refresh already replaced the token this request carried.
    if (token && original.headers.Authorization !== `Bearer ${token}`) {
      original.headers.Authorization = `Bearer ${token}`;
      return api(original);
    }
    if (!refreshToken) {
      onSignedOut();
      throw error;
    }
    try {
      const fresh = await refreshAccessToken(refreshToken);
      original.headers.Authorization = `Bearer ${fresh}`;
      return api(original);
    } catch (refreshError) {
      if (statusOf(refreshError) === 401) onSignedOut();
      throw error;
    }
  },
);
