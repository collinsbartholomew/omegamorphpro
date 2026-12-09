/**
 * Google OAuth 2.0 (Authorization Code) for desktop + web callback.
 *
 * Port of `backend/src/services/google_oauth.rs` (150 lines). Secrets stay
 * server-side; the client only opens the auth URL and receives JWTs via the
 * deep-link one-time ticket flow owned by `routes/auth.ts`.
 *
 * Fidelity notes:
 *   - The provider URLs are fixed literals (no configurable endpoints).
 *   - `authorization_url` uses the query-parameter order from the Rust source,
 *     and (verified against the live Rust oracle on 127.0.0.1:3874) the emitted
 *     query string is byte-identical to `URLSearchParams` output, including
 *     `scope=openid+email+profile` (space encodes as `+`).
 *   - `is_configured` gates `/start`; this module is reachable regardless, so the
 *     misconfiguration guards below are defence-in-depth and are ported verbatim.
 */

import { randomBytes } from 'node:crypto';

import type { Config } from '../lib/config.js';
import { badRequest, internal } from '../lib/errors.js';

/** Rust `GoogleTokenResponse` (serde `Deserialize`), returned by `exchange_code`. */
export interface GoogleTokenResponse {
  access_token: string;
  expires_in?: number;
  id_token?: string;
  token_type?: string;
  scope?: string;
  refresh_token?: string;
}

/** Rust `GoogleUserInfo` (serde `Deserialize`), returned by `fetch_userinfo`. */
export interface GoogleUserInfo {
  id: string;
  email: string;
  verified_email?: boolean;
  name?: string;
  picture?: string;
}

/** `is_configured` — client id present+non-empty AND secret present+non-empty. */
export function isConfigured(cfg: Config): boolean {
  return isNonEmpty(cfg.googleClientId) && isNonEmpty(cfg.googleClientSecret);
}

/** `redirect_uri` — the configured override, else `{public_base_url}/api/v1/auth/oauth/google/callback`. */
export function redirectUri(cfg: Config): string {
  if (cfg.googleRedirectUri !== null) {
    return cfg.googleRedirectUri;
  }
  // Rust `String::trim_end_matches('/')` removes *all* trailing slashes.
  const base = cfg.publicBaseUrl.replace(/\/+$/, '');
  return `${base}/api/v1/auth/oauth/google/callback`;
}

/**
 * `authorization_url` — build the Google consent URL.
 *
 * The two guards are unreachable from the `/start` route (it checks `is_configured`
 * first) but are reproduced verbatim as defence-in-depth.
 */
export function authorizationUrl(cfg: Config, state: string): string {
  if (!isConfigured(cfg)) {
    throw badRequest('Google OAuth is not configured (GOOGLE_CLIENT_ID / GOOGLE_CLIENT_SECRET)');
  }
  const clientId = cfg.googleClientId;
  if (clientId === null || clientId === '') {
    throw badRequest('GOOGLE_CLIENT_ID missing');
  }
  const redirect = redirectUri(cfg);
  const url = new URL('https://accounts.google.com/o/oauth2/v2/auth');
  // Insertion order is the Rust `query_pairs_mut` order and is preserved.
  url.searchParams.set('client_id', clientId);
  url.searchParams.set('redirect_uri', redirect);
  url.searchParams.set('response_type', 'code');
  url.searchParams.set('scope', 'openid email profile');
  url.searchParams.set('access_type', 'offline');
  url.searchParams.set('prompt', 'select_account');
  url.searchParams.set('state', state);
  return url.toString();
}

/** `new_state` — a 32-char lowercase hex secret (`Uuid::new_v4().simple()`). */
export function newState(): string {
  return randomBytes(16).toString('hex');
}

/** `exchange_code` — trade an authorization code for Google tokens. */
export async function exchangeCode(cfg: Config, code: string): Promise<GoogleTokenResponse> {
  if (!isConfigured(cfg)) {
    throw badRequest('Google OAuth is not configured');
  }
  const clientId = cfg.googleClientId;
  if (clientId === null || clientId === '') {
    throw badRequest('GOOGLE_CLIENT_ID missing');
  }
  const clientSecret = cfg.googleClientSecret;
  if (clientSecret === null || clientSecret === '') {
    throw badRequest('GOOGLE_CLIENT_SECRET missing');
  }
  const redirect = redirectUri(cfg);
  const form = new URLSearchParams();
  form.set('code', code);
  form.set('client_id', clientId);
  form.set('client_secret', clientSecret);
  form.set('redirect_uri', redirect);
  form.set('grant_type', 'authorization_code');

  let text: string;
  let ok: boolean;
  try {
    const response = await fetch('https://oauth2.googleapis.com/token', {
      method: 'POST',
      headers: { 'content-type': 'application/x-www-form-urlencoded' },
      body: form.toString(),
    });
    ok = response.ok;
    text = await response.text();
  } catch (caught) {
    // Transport error maps to Internal (renders "internal error" on the wire).
    throw internal(`google token: ${errorText(caught)}`);
  }
  if (!ok) {
    throw badRequest('Google authentication failed');
  }
  return parseTokenResponse(text);
}

/** `fetch_userinfo` — resolve the Google profile from the access token. */
export async function fetchUserinfo(accessToken: string): Promise<GoogleUserInfo> {
  let text: string;
  let ok: boolean;
  try {
    const response = await fetch('https://www.googleapis.com/oauth2/v2/userinfo', {
      headers: { authorization: `Bearer ${accessToken}` },
    });
    ok = response.ok;
    text = await response.text();
  } catch (caught) {
    throw internal(`google userinfo: ${errorText(caught)}`);
  }
  if (!ok) {
    throw badRequest('failed to fetch Google user profile');
  }
  return parseUserInfo(text);
}

function parseTokenResponse(text: string): GoogleTokenResponse {
  const obj = decodeJsonObject(text, 'google token parse');
  const accessToken = obj['access_token'];
  if (typeof accessToken !== 'string') {
    throw internal('google token parse: access_token missing or not a string');
  }
  const result: GoogleTokenResponse = { access_token: accessToken };
  const expiresIn = obj['expires_in'];
  if (typeof expiresIn === 'number') result.expires_in = expiresIn;
  const idToken = obj['id_token'];
  if (typeof idToken === 'string') result.id_token = idToken;
  const tokenType = obj['token_type'];
  if (typeof tokenType === 'string') result.token_type = tokenType;
  const scope = obj['scope'];
  if (typeof scope === 'string') result.scope = scope;
  const refreshToken = obj['refresh_token'];
  if (typeof refreshToken === 'string') result.refresh_token = refreshToken;
  return result;
}

function parseUserInfo(text: string): GoogleUserInfo {
  const obj = decodeJsonObject(text, 'google userinfo parse');
  const id = obj['id'];
  const email = obj['email'];
  if (typeof id !== 'string' || typeof email !== 'string') {
    throw internal('google userinfo parse: id/email missing or not a string');
  }
  const result: GoogleUserInfo = { id, email };
  const verified = obj['verified_email'];
  if (typeof verified === 'boolean') result.verified_email = verified;
  const name = obj['name'];
  if (typeof name === 'string') result.name = name;
  const picture = obj['picture'];
  if (typeof picture === 'string') result.picture = picture;
  return result;
}

/** A JSON object as a string-keyed map of unknown, or `null` for a non-object. */
type Json = Record<string, unknown>;

function decodeJsonObject(text: string, context: string): Json {
  let raw: unknown;
  try {
    raw = JSON.parse(text) as unknown;
  } catch (caught) {
    throw internal(`${context}: ${errorText(caught)}`);
  }
  if (typeof raw !== 'object' || raw === null || Array.isArray(raw)) {
    throw internal(`${context}: expected a JSON object`);
  }
  return raw as Json;
}

function isNonEmpty(value: string | null): boolean {
  return value !== null && value !== '';
}

function errorText(caught: unknown): string {
  return caught instanceof Error ? caught.message : String(caught);
}
