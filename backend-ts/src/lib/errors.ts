/**
 * Unified API error type -> HTTP responses.
 *
 * Port of `backend/src/error.rs`. The wire contract is byte-for-byte:
 *
 *   { "error": "<code>", "message": "<text>" }
 *
 * with `Cache-Control: no-store` on every error, `Retry-After` and
 * `X-RateLimit-Reset` on 429, and `Internal` details replaced by the literal
 * `"internal error"` (the detail is logged server-side only).
 */

export type ErrorCode =
  | 'unauthorized'
  | 'payment_required'
  | 'forbidden'
  | 'not_found'
  | 'bad_request'
  | 'conflict'
  | 'rate_limited'
  | 'insufficient_credits'
  | 'internal';

const STATUS_BY_CODE: Readonly<Record<ErrorCode, number>> = {
  unauthorized: 401,
  payment_required: 402,
  forbidden: 403,
  not_found: 404,
  bad_request: 400,
  conflict: 409,
  rate_limited: 429,
  insufficient_credits: 402,
  internal: 500,
};

/**
 * Variant prefix used by the Rust `thiserror` `#[error("...")]` attributes.
 * `AppError::BadRequest("x")` renders as `"bad request: x"` on the wire, so
 * every handler message must carry this prefix.
 */
const PREFIX_BY_CODE: Readonly<Record<ErrorCode, string>> = {
  unauthorized: 'unauthorized',
  payment_required: 'payment required',
  forbidden: 'forbidden',
  not_found: 'not found',
  bad_request: 'bad request',
  conflict: 'conflict',
  rate_limited: 'rate limited',
  insufficient_credits: 'insufficient credits',
  internal: 'internal',
};

export interface ErrorBody {
  error: ErrorCode;
  message: string;
}

/**
 * The one application error type. Every handler returns/throwing this maps to
 * exactly one status + envelope. `detail` is the un-prefixed message; the
 * prefix is added on the wire so call sites read the same as the Rust source.
 */
export class AppError extends Error {
  readonly code: ErrorCode;
  readonly detail: string;
  readonly retryAfterSecs: number | undefined;

  constructor(code: ErrorCode, detail: string, retryAfterSecs?: number) {
    super(`${PREFIX_BY_CODE[code]}: ${detail}`);
    this.name = 'AppError';
    this.code = code;
    this.detail = detail;
    this.retryAfterSecs = retryAfterSecs;
  }

  get status(): number {
    return STATUS_BY_CODE[this.code];
  }

  /**
   * The exact `message` string the Rust error renders. `Internal` never leaks
   * its detail: it is logged and replaced with the literal `internal error`.
   */
  wireMessage(logger?: InternalErrorLogger): string {
    if (this.code === 'internal') {
      logger?.(this.detail);
      return 'internal error';
    }
    if (this.code === 'insufficient_credits') {
      return 'insufficient credits';
    }
    return `${PREFIX_BY_CODE[this.code]}: ${this.detail}`;
  }

  toBody(logger?: InternalErrorLogger): ErrorBody {
    return { error: this.code, message: this.wireMessage(logger) };
  }

  /** Response headers this error contributes, before global headers are applied. */
  headers(): Record<string, string> {
    const headers: Record<string, string> = { 'Cache-Control': 'no-store' };
    if (this.code === 'rate_limited') {
      const secs = String(this.retryAfterSecs ?? 60);
      headers['Retry-After'] = secs;
      headers['X-RateLimit-Reset'] = secs;
    }
    return headers;
  }
}

export type InternalErrorLogger = (detail: string) => void;

export const unauthorized = (detail: string): AppError => new AppError('unauthorized', detail);
export const paymentRequired = (detail: string): AppError => new AppError('payment_required', detail);
export const forbidden = (detail: string): AppError => new AppError('forbidden', detail);
export const notFound = (detail: string): AppError => new AppError('not_found', detail);
export const badRequest = (detail: string): AppError => new AppError('bad_request', detail);
export const conflict = (detail: string): AppError => new AppError('conflict', detail);
export const rateLimited = (detail: string, retryAfterSecs?: number): AppError =>
  new AppError('rate_limited', detail, retryAfterSecs);
export const insufficientCredits = (): AppError => new AppError('insufficient_credits', '');
export const internal = (detail: string): AppError => new AppError('internal', detail);

/** `AppError::InsufficientCredits` renders with no detail suffix. */
export const INSUFFICIENT_CREDITS_MESSAGE = 'insufficient credits';

export function isAppError(value: unknown): value is AppError {
  return value instanceof AppError;
}

/** Map a Mongo driver error to the generic internal variant, like `From<mongodb::error::Error>`. */
export function fromMongoError(err: unknown, log: InternalErrorLogger): AppError {
  log(err instanceof Error ? err.message : String(err));
  return internal('database error');
}

/** Map a JWT error to `Unauthorized("invalid token")` without echoing the reason. */
export function fromJwtError(): AppError {
  return unauthorized('invalid token');
}
