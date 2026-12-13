import type { AxiosAdapter, InternalAxiosRequestConfig } from 'axios';
import { useAuthStore } from 'src/stores/auth.store';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import { httpError, session } from '../test/fixtures';
import { api, setSignedOutHandler } from './axios';

type Handler = (config: InternalAxiosRequestConfig) => unknown;

/** Routes requests to a handler; a thrown AxiosError becomes the failure. */
function serve(handler: Handler) {
  const seen: { url: string; auth: string | undefined }[] = [];
  const adapter: AxiosAdapter = async (config) => {
    seen.push({
      url: config.url ?? '',
      auth: config.headers.Authorization as string | undefined,
    });
    const data = handler(config);
    return { data, status: 200, statusText: 'OK', headers: {}, config };
  };
  api.defaults.adapter = adapter;
  return seen;
}

describe('api client', () => {
  const signedOut = vi.fn();

  beforeEach(() => {
    localStorage.clear();
    useAuthStore.setState({
      user: session(1).user,
      token: null,
      refreshToken: 'refresh-1',
      deviceId: null,
    });
    signedOut.mockReset();
    setSignedOutHandler(signedOut);
  });

  afterEach(() => {
    api.defaults.adapter = undefined;
  });

  it('refreshes once for parallel requests after a reload', async () => {
    let refreshes = 0;
    const seen = serve((config) => {
      if (config.url === '/auth/refresh') {
        refreshes += 1;
        return session(2);
      }
      return { ok: true };
    });

    await Promise.all([
      api.get('/me'),
      api.get('/devices'),
      api.get('/vaults'),
    ]);
    expect(refreshes).toBe(1);
    expect(
      seen.filter((r) => r.url !== '/auth/refresh').map((r) => r.auth),
    ).toEqual(['Bearer access-2', 'Bearer access-2', 'Bearer access-2']);
    // The refresh call itself carries no bearer.
    expect(seen.find((r) => r.url === '/auth/refresh')?.auth).toBeUndefined();
    expect(useAuthStore.getState().refreshToken).toBe('refresh-2');
    // Only the refresh token is persisted, never the access token.
    expect(localStorage.getItem('portal-auth')).not.toContain('access-2');
  });

  it('refreshes and retries once on 401 SESSION_EXPIRED', async () => {
    useAuthStore.setState({ token: 'access-1' });
    const seen = serve((config) => {
      if (config.url === '/auth/refresh') return session(2);
      if (config.headers.Authorization === 'Bearer access-1') {
        throw httpError(401, 'SESSION_EXPIRED', config);
      }
      return { ok: true };
    });

    const { data } = await api.get('/me');
    expect(data).toEqual({ ok: true });
    expect(seen.map((r) => [r.url, r.auth])).toEqual([
      ['/me', 'Bearer access-1'],
      ['/auth/refresh', undefined],
      ['/me', 'Bearer access-2'],
    ]);
    expect(signedOut).not.toHaveBeenCalled();
  });

  it('signs out when the refresh is refused with 401', async () => {
    useAuthStore.setState({ token: 'access-1' });
    serve((config) => {
      if (config.url === '/auth/refresh') {
        throw httpError(401, 'INVALID_SESSION', config);
      }
      throw httpError(401, 'SESSION_EXPIRED', config);
    });

    await expect(api.get('/me')).rejects.toMatchObject({
      response: { status: 401 },
    });
    expect(signedOut).toHaveBeenCalledTimes(1);
  });

  it('does not refresh on a failed login', async () => {
    let refreshes = 0;
    serve((config) => {
      if (config.url === '/auth/refresh') refreshes += 1;
      throw httpError(401, 'INVALID_CREDENTIALS', config);
    });
    await expect(api.post('/auth/login', {})).rejects.toBeDefined();
    expect(refreshes).toBe(0);
    expect(signedOut).not.toHaveBeenCalled();
  });
});

describe('public routes', () => {
  afterEach(() => {
    api.defaults.adapter = undefined;
  });

  it('reads /health without a bearer or a refresh, even with a stale session', async () => {
    useAuthStore.setState({ token: null, refreshToken: 'refresh-1' });
    const seen = serve((config) =>
      config.url === '/health'
        ? { ok: true, version: '0.1.0', registrationOpen: false }
        : session(2),
    );
    const { httpBackend } = await import('src/services/http.backend');

    await expect(httpBackend.health()).resolves.toMatchObject({
      registrationOpen: false,
    });
    expect(seen).toEqual([{ url: '/health', auth: undefined }]);
  });
});
