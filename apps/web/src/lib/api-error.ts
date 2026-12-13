import type { ApiError, ApiErrorCode } from '@termio/common';
import axios from 'axios';

/** The `ApiError` body of a failed request, or null for anything else. */
export function apiErrorOf(error: unknown): ApiError | null {
  if (!axios.isAxiosError(error)) return null;
  const data = error.response?.data as Partial<ApiError> | undefined;
  if (!data || typeof data !== 'object' || typeof data.message !== 'string') {
    return null;
  }
  return {
    ...data,
    statusCode: data.statusCode ?? error.response?.status ?? 0,
    error: data.error ?? '',
    message: data.message,
  };
}

export function errorCodeOf(error: unknown): ApiErrorCode | undefined {
  return apiErrorOf(error)?.code;
}

export function statusOf(error: unknown): number | undefined {
  return axios.isAxiosError(error) ? error.response?.status : undefined;
}

/** Copy for the codes the portal can run into; the rest use the server text. */
const MESSAGES: Partial<Record<ApiErrorCode, string>> = {
  INVALID_CREDENTIALS: 'Wrong email or password.',
  INVALID_SESSION: 'Your session ended. Sign in again.',
  SESSION_EXPIRED: 'Your session expired. Sign in again.',
  REGISTRATION_CLOSED:
    'Sign-up is closed on this server. Ask its administrator for an account.',
  EMAIL_TAKEN: 'An account with this email already exists.',
  WRONG_PASSWORD: 'Your current password is not correct.',
  RATE_LIMITED: 'Too many attempts. Wait a moment and try again.',
  FORBIDDEN: 'You are not allowed to do that.',
  OWNER_ONLY: 'Only the owner of this vault can do that.',
  NOT_FOUND: 'Not found. It may have been removed.',
  USER_NOT_FOUND: 'There is no account with this email.',
  ALREADY_MEMBER:
    'This person is already a member or already has an open invitation.',
  PERSONAL_VAULT: 'Personal vaults cannot be shared.',
  KEYS_NOT_SET_UP:
    'Set up encryption in the Mac app before sharing this vault.',
  INVITE_STATE: 'This invitation changed in the meantime. Refresh and retry.',
  INVITE_EXPIRED: 'This invitation has expired.',
  WRITE_CONFLICT: 'The server is busy. Try again in a moment.',
};

/** Human message for any error thrown by the API layer. */
export function errorMessage(
  error: unknown,
  fallback = 'Something went wrong. Try again.',
): string {
  const apiError = apiErrorOf(error);
  if (apiError) {
    return (apiError.code && MESSAGES[apiError.code]) || apiError.message;
  }
  if (axios.isAxiosError(error)) {
    if (!error.response)
      return 'Cannot reach the server. Check your connection.';
    if (error.response.status >= 500)
      return 'The server had a problem. Try again.';
    return fallback;
  }
  return fallback;
}
