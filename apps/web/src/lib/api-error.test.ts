import { AxiosError, AxiosHeaders } from 'axios';
import { describe, expect, it } from 'vitest';

import { httpError } from '../test/fixtures';
import { apiErrorOf, errorCodeOf, errorMessage, statusOf } from './api-error';

describe('api errors', () => {
  it('reads the ApiError body, code and status', () => {
    const error = httpError(403, 'WRONG_PASSWORD');
    expect(statusOf(error)).toBe(403);
    expect(errorCodeOf(error)).toBe('WRONG_PASSWORD');
    expect(apiErrorOf(error)).toMatchObject({
      statusCode: 403,
      code: 'WRONG_PASSWORD',
    });
  });

  it('maps known codes to portal copy', () => {
    expect(errorMessage(httpError(401, 'INVALID_CREDENTIALS'))).toBe(
      'Wrong email or password.',
    );
    expect(errorMessage(httpError(404, 'USER_NOT_FOUND'))).toBe(
      'There is no account with this email.',
    );
    expect(errorMessage(httpError(403, 'REGISTRATION_CLOSED'))).toMatch(
      /Sign-up is closed/,
    );
  });

  it('falls back to the server message for unmapped codes', () => {
    expect(errorMessage(httpError(400, 'VALIDATION_ERROR'))).toBe('HTTP 400');
    expect(errorMessage(httpError(400))).toBe('HTTP 400');
  });

  it('explains network and server failures', () => {
    const config = { headers: new AxiosHeaders() };
    const offline = new AxiosError('Network Error', 'ERR_NETWORK', config);
    expect(errorMessage(offline)).toMatch(/Cannot reach the server/);

    const crash = new AxiosError('boom', 'ERR_BAD_RESPONSE', config, null, {
      status: 502,
      statusText: 'Bad Gateway',
      data: '<html>',
      headers: {},
      config,
    });
    expect(errorMessage(crash)).toMatch(/server had a problem/);
    expect(errorCodeOf(crash)).toBeUndefined();
    expect(errorMessage(new Error('x'), 'fallback')).toBe('fallback');
  });
});
