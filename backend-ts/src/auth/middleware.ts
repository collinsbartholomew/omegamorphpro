/**
 * Optional-auth middleware and bearer parsing.
 *
 * Port of `backend/src/auth/middleware.rs`.
 *
 * ## What the middleware does and does not do
 * It is **optional** auth: it decodes a bearer token when one is present, and
 * silently does nothing otherwise. Individual handlers call `requireUser()` to
 * enforce. A token that decodes but fails any of the checks below is dropped
 * (the request proceeds as anonymous), never rejected — the Rust middleware has
 * the same behaviour and it is what makes "no credentials" and "bad credentials"
 * indistinguishable to an unauthenticated client.
 *
 * ## The product binding
 * The token's `aud` must exactly equal the request's product. A token with **no**
 * `aud` is rejected too: an aud-less token would let a client claim any product.
 * The request's product comes from headers + query only, exactly as
 * `ProductId::from_headers_query` computes it for the WS paths.
 */

import type { Db } from '../lib/db.js';
import { users, usersSecondary } from '../lib/db.js';
import { idFilter, readBool, readNumber, type Document } from '../lib/document.js';
import { decodeAccess } from './jwt.js';
import type { Config } from '../lib/config.js';
import { productAsStr, productFromHeadersQuery, type ProductId } from '../lib/product.js';
import { unauthorized } from '../lib/errors.js';
import { warn } from '../lib/logger.js';

/** Short-TTL cache for the per-request revocation check. */
const USER_ACTIVE_TTL_MS = 10_000;
const USER_ACTIVE_CAP = 16_384;

interface CacheEntry {
  active: boolean;
  at: number;
}

/**
 * Keyed by `(product, user_id, token_version)` so a `token_version` bump
 * (revoke-all) always misses. Bounded revocation latency is `<= TTL`; the DB
 * user lookup is only hit on cache expiry.
 */
const userActiveCache = new Map<string, CacheEntry>();

function cacheKey(product: string, sub: string, ver: number): string {
  return `${product}\u0000${sub}\u0000${String(ver)}`;
}

/** A DEFNITIVE answer only: a miss is never cached. */
function cachedUserActive(product: string, sub: string, ver: number): boolean | null {
  const entry = userActiveCache.get(cacheKey(product, sub, ver));
  if (entry === undefined) return null;
  if (Date.now() - entry.at >= USER_ACTIVE_TTL_MS) {
    userActiveCache.delete(cacheKey(product, sub, ver));
    return null;
  }
  return entry.active;
}

function putUserActive(product: string, sub: string, ver: number, active: boolean): void {
  if (userActiveCache.size >= USER_ACTIVE_CAP) {
    // Evict the single least-recently-inserted entry, like Rust's `min_by_key`.
    let oldestKey: string | null = null;
    let oldestAt = Number.POSITIVE_INFINITY;
    for (const [key, entry] of userActiveCache) {
      if (entry.at < oldestAt) {
        oldestAt = entry.at;
        oldestKey = key;
      }
    }
    if (oldestKey !== null) userActiveCache.delete(oldestKey);
  }
  userActiveCache.set(cacheKey(product, sub, ver), { active, at: Date.now() });
}

/**
 * Drop cached revocation state for a user — call when `is_active` flips to
 * false (account deletion) so deactivation is honored immediately rather than
 * after the cache TTL. `token_version` bumps need no call: they change the
 * cache key, so they always miss.
 */
export function invalidateUserActive(product: ProductId, sub: string): void {
  const prefix = `${product}\u0000${sub}\u0000`;
  for (const key of [...userActiveCache.keys()]) {
    if (key.startsWith(prefix)) userActiveCache.delete(key);
  }
}

/** Test-only reset of the whole cache. */
export function resetUserActiveCacheForTests(): void {
  userActiveCache.clear();
}

/** Extracted identity attached to the request after JWT validation. */
export interface AuthUser {
  user_id: string;
  email: string;
}

/**
 * `parse_bearer_token`.
 *
 * Runs on the raw header bytes so a multi-byte prefix can never panic: JS
 * string indexing is code-point based, so `slice` on a non-ASCII value yields a
 * short prefix that simply fails the case-insensitive comparison.
 */
export function parseBearerToken(header: string): string | null {
  const trimmed = header.trim();
  const prefix = trimmed.slice(0, 7);
  if (prefix.toLowerCase() !== 'bearer ') return null;
  const token = trimmed.slice(7).trim();
  return token === '' ? null : token;
}

/** Outcome of one optional-auth pass. */
export interface AuthOutcome {
  user: AuthUser | null;
}

/**
 * Resolve the identity for one request.
 *
 * `headers` must be a case-insensitive `get(name)`, `query` the raw query string
 * **without** the leading `?` (exactly what actix hands to `req.query_string()`).
 */
export async function authenticateRequest(
  cfg: Config,
  db: Db,
  headers: HeaderReader,
  query: string,
): Promise<AuthOutcome> {
  const outcome: AuthOutcome = { user: null };
  const raw = headers.get('Authorization') ?? headers.get('authorization');
  if (raw === null || raw === undefined) return outcome;
  const token = parseBearerToken(raw);
  if (token === null) return outcome;

  let claims;
  try {
    claims = decodeAccess(cfg, token);
  } catch {
    // Invalid tokens are dropped, exactly like the Rust `if let Ok(...)`: the
    // request proceeds as anonymous and handlers 401 on their own.
    return outcome;
  }

  // Product binding: the token's `aud` picks the store AND must match the
  // request's product. Aud-less tokens are rejected here too.
  const requestProduct = productFromHeadersQuery(headers, query);
  if (claims.aud !== productAsStr(requestProduct)) {
    warn(`cross-product/aud-less token rejected for user ${claims.sub}`);
    return outcome;
  }

  // Revocation + account state: load the user from the TOKEN's product store.
  const store = requestProduct === 'secondary' ? usersSecondary(db) : users(db);
  const keyProduct = productAsStr(requestProduct);
  let active = cachedUserActive(keyProduct, claims.sub, claims.ver);
  if (active === null) {
    let document: Document | null;
    try {
      document = await store.findOne(idFilter({ _id: claims.sub }));
    } catch {
      // A DB error must not authenticate the request, but it must not reject it
      // either: the handler enforces auth itself, so treat it as unknown.
      return outcome;
    }
    if (document === null) {
      warn(`token for unknown user rejected: ${claims.sub}`);
      return outcome;
    }
    active = readBool(document, 'is_active', false) && readNumber(document, 'token_version') === claims.ver;
    // Only a DEFINITIVE answer is cached. A DB miss means "unknown user" and is
    // deliberately not stored: the user may register within the TTL and would
    // otherwise be spuriously 401'd until it expired.
    putUserActive(keyProduct, claims.sub, claims.ver, active);
  }
  if (!active) {
    warn(`stale/deactivated token rejected for user ${claims.sub}`);
    return outcome;
  }

  outcome.user = { user_id: claims.sub, email: claims.email };
  return outcome;
}

/**
 * Handler-side enforcement: pull `AuthUser` or fail with the exact Rust message
 * (`AppError::Unauthorized("not authenticated")`).
 */
export function requireUser(outcome: AuthOutcome): AuthUser {
  if (outcome.user === null) {
    throw unauthorized('not authenticated');
  }
  return outcome.user;
}

/** Structural header reader shared with `product.ts`. */
interface HeaderReader {
  get(name: string): string | null | undefined;
}