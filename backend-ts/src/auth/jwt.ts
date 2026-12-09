/**
 * JWT issuance and validation.
 *
 * Port of `backend/src/auth/jwt.rs`.
 *
 * ## Security invariants reproduced here
 *   - HS256 is pinned on decode; a token's own `alg` header is never trusted
 *     (`alg: none` and `RS256` tokens must both fail).
 *   - `validate_aud` is **false**. The Rust comment explains why: jsonwebtoken
 *     rejects any token carrying `aud` when the validator sets no audience, so
 *     the product binding is checked manually in the middleware. The product
 *     comparison itself is strict and lives in `middleware.ts`.
 *   - `leeway` is 0 — no clock slack is granted.
 *   - `typ` is checked after signature validation, with the Rust message text.
 */

import { sign, verify, type SignOptions, type VerifyOptions } from 'jsonwebtoken';

import type { Config } from '../lib/config.js';
import { fromJwtError, unauthorized } from '../lib/errors.js';
import { newId } from '../lib/crypto.js';
import { warn } from '../lib/logger.js';

/** Rust `Claims`. Field order defines the JSON claim order in the token. */
export interface Claims {
  /** user id */
  sub: string;
  email: string;
  /** access | refresh */
  typ: string;
  iss: string;
  exp: number;
  iat: number;
  jti: string;
  /**
   * Product the token was issued for ("livemorph" | "secondary"). Absent on
   * legacy tokens (accepted, but new tokens always carry it).
   */
  aud?: string;
  /**
   * User token_version — bumped on logout_all / password reset / delete so
   * older access tokens stop validating.
   */
  ver: number;
}

export interface TokenPair {
  access_token: string;
  refresh_token: string;
  expires_in: number;
}

/**
 * `issue_pair_for` — a token pair bound to a product (`aud`) and the user's
 * `token_version`.
 */
export function issuePairFor(
  cfg: Config,
  userId: string,
  email: string,
  product: string,
  ver: number,
): TokenPair {
  const access = issue(cfg, userId, email, 'access', cfg.jwtAccessTtlSecs, product, ver);
  const refresh = issue(cfg, userId, email, 'refresh', cfg.jwtRefreshTtlSecs, product, ver);
  return {
    access_token: access,
    refresh_token: refresh,
    expires_in: cfg.jwtAccessTtlSecs,
  };
}

function issue(
  cfg: Config,
  userId: string,
  email: string,
  typ: string,
  ttl: number,
  product: string,
  ver: number,
): string {
  const now = Math.floor(Date.now() / 1000);
  const claims: Claims = {
    sub: userId,
    email,
    typ,
    iss: cfg.jwtIssuer,
    exp: now + ttl,
    iat: now,
    jti: newId(),
    aud: product,
    ver,
  };
  const options: SignOptions = {
    algorithm: 'HS256',
    noTimestamp: true,
    mutatePayload: false,
  };
  try {
    return sign(claims, cfg.jwtSecret, options);
  } catch {
    // `jsonwebtoken::encode` maps to `AppError::Unauthorized` via the same
    // `From` impl as decode, so a signing failure surfaces as a 401.
    throw fromJwtError();
  }
}

/** Shared verification options for both decoders. */
function verifyOptions(cfg: Config): VerifyOptions {
  return {
    algorithms: ['HS256'],
    issuer: cfg.jwtIssuer,
    // Rust sets `validate_aud = false` and compares `aud` itself; the same is
    // done here by omitting `audience` entirely and checking the claim in the
    // caller.
    clockTolerance: 0,
    ignoreExpiration: false,
    ignoreNotBefore: false,
    complete: false,
  };
}

/** `decode_access` — validates, then requires `typ == "access"`. */
export function decodeAccess(cfg: Config, token: string): Claims {
  return decodeTyped(cfg, token, 'access');
}

/** `decode_refresh` — validates, then requires `typ == "refresh"`. */
export function decodeRefresh(cfg: Config, token: string): Claims {
  return decodeTyped(cfg, token, 'refresh');
}

function decodeTyped(cfg: Config, token: string, expectedTyp: string): Claims {
  const options = verifyOptions(cfg);
  let decoded: unknown;
  try {
    decoded = verify(token, cfg.jwtSecret, options);
  } catch {
    // `From<jsonwebtoken::errors::Error>` never echoes the reason: signature
    // and expiry details stay server-side.
    throw fromJwtError();
  }
  if (typeof decoded !== 'object' || decoded === null) {
    throw fromJwtError();
  }
  const claims = decoded as Claims;
  if (claims.typ !== expectedTyp) {
    warn(`rejected token with the wrong typ: ${claims.typ}`);
    throw unauthorized(`expected ${expectedTyp} token`);
  }
  return claims;
}
