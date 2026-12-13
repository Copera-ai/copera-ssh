import type { ApiErrorCode, ApiErrorExtras } from "@termio/common";

/**
 * Every non-2xx body is `{ statusCode, error, message }` plus, when set, a
 * `code` and the extra fields of `ApiErrorExtras` (docs/api.md "Errors").
 */
export class HTTPError extends Error {
  public statusCode: number;
  public code?: ApiErrorCode;
  public extras?: ApiErrorExtras;
  /** Seconds, sent as `Retry-After`. */
  public retryAfter?: number;

  constructor(
    statusCode: number,
    message: string,
    code?: ApiErrorCode,
    extras?: ApiErrorExtras,
  ) {
    super(message);
    this.name = this.constructor.name;
    this.statusCode = statusCode;
    this.code = code;
    this.extras = extras;
  }
}

export class HTTP400Error extends HTTPError {
  constructor(message = "Bad Request", code?: ApiErrorCode) {
    super(400, message, code);
  }
}

export class HTTP401Error extends HTTPError {
  constructor(message = "Unauthorized", code?: ApiErrorCode) {
    super(401, message, code);
  }
}

export class HTTP403Error extends HTTPError {
  constructor(message = "Forbidden", code: ApiErrorCode = "FORBIDDEN") {
    super(403, message, code);
  }
}

export class HTTP404Error extends HTTPError {
  constructor(message = "Not Found", code: ApiErrorCode = "NOT_FOUND") {
    super(404, message, code);
  }
}

export class HTTP409Error extends HTTPError {
  constructor(
    message = "Conflict",
    code?: ApiErrorCode,
    extras?: ApiErrorExtras,
  ) {
    super(409, message, code, extras);
  }
}

export class HTTP410Error extends HTTPError {
  constructor(message = "Gone", code?: ApiErrorCode) {
    super(410, message, code);
  }
}

export class HTTP413Error extends HTTPError {
  constructor(message = "Payload Too Large", code?: ApiErrorCode) {
    super(413, message, code);
  }
}

export class HTTP415Error extends HTTPError {
  constructor(message = "Unsupported Media Type") {
    super(415, message);
  }
}

export class HTTP429Error extends HTTPError {
  constructor(message = "Too many requests, try again later", retryAfter = 60) {
    super(429, message, "RATE_LIMITED");
    this.retryAfter = retryAfter;
  }
}

export class HTTP503Error extends HTTPError {
  constructor(message = "Service Unavailable", code?: ApiErrorCode) {
    super(503, message, code);
  }
}
