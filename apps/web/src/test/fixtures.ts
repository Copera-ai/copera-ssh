import type { AuthSession } from '@termio/common';
import {
  AxiosError,
  AxiosHeaders,
  type InternalAxiosRequestConfig,
} from 'axios';

export function session(n: number): AuthSession {
  return {
    user: {
      id: 'a'.repeat(24),
      email: 'someone@example.test',
      name: 'Someone',
      hasKeys: false,
      createdAt: '2026-01-01T00:00:00.000Z',
    },
    accessToken: `access-${n}`,
    refreshToken: `refresh-${n}`,
    expiresIn: 900,
    deviceId: 'b'.repeat(24),
  };
}

export function httpError(
  status: number,
  code?: string,
  config: InternalAxiosRequestConfig = { headers: new AxiosHeaders() },
): AxiosError {
  const data = {
    statusCode: status,
    error: 'Error',
    message: `HTTP ${status}`,
    code,
  };
  return new AxiosError(`HTTP ${status}`, 'ERR_BAD_RESPONSE', config, null, {
    status,
    statusText: String(status),
    data,
    headers: {},
    config,
  });
}
