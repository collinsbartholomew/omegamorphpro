/**
 * Network-layer request helpers: client IP resolution for rate-limit keying and
 * WebSocket upgrade origin validation.
 *
 * Port of `backend/src/auth/ratelimit.rs::{client_ip, ws_origin_ok}`.
 *
 * Both functions are deliberately hostile to client-supplied headers. Behind an
 * unconfigured deployment `X-Forwarded-For` is ignored entirely, and the
 * `Host` header is never trusted as an origin fallback.
 */

import { parseAbsoluteUrl, type ParsedUrl } from './url.js';

/** A configured trusted proxy IP, normalised (IPv4-mapped IPv6 folded down). */
type ProxyIp = string;

export interface HeaderReader {
  get(name: string): string | null | undefined;
}

/**
 * A plain record of headers, the natural way to build a fixture.
 *
 * `Headers` (web), actix's `HeaderMap` and a test's own literal all expose a
 * `get`, but a record is far easier to write inline; `headerReader()` adapts one
 * so the request-facing helpers accept either without a cast at the call site.
 */
export type HeaderRecord = Record<string, string | string[] | number | undefined>;

export function headerReader(record: HeaderRecord): HeaderReader {
  return {
    get(name: string): string | null {
      const key = Object.keys(record).find((candidate) => candidate.toLowerCase() === name.toLowerCase());
      if (key === undefined) return null;
      const value: unknown = record[key];
      if (value === undefined || value === null) return null;
      if (Array.isArray(value)) {
        const first: unknown = value[0];
        return typeof first === 'string' ? first : null;
      }
      return typeof value === 'number' ? String(value) : (value as string);
    },
  };
}

/** Minimal request shape both HTTP and WS handlers can satisfy. */
export interface ForwardedRequest {
  headers: HeaderReader;
  /** Direct peer address as text, e.g. `203.0.113.9` or `::ffff:10.0.0.1`. */
  peerAddress: string | null;
}

let trustedProxies: ProxyIp[] | null = null;

/**
 * `TRUSTED_PROXY_IPS`, parsed once per process:
 *   - comma separated, trimmed, unparseable entries dropped
 *   - wildcard/unspecified addresses (`0.0.0.0`, `::`) are refused outright:
 *     they would match every peer and let any client forge X-Forwarded-For
 *   - IPv4-mapped IPv6 is folded to plain IPv4 so it compares equal to a
 *     configured IPv4 proxy entry
 */
function trustedProxyIps(): ProxyIp[] {
  if (trustedProxies === null) {
    const raw = process.env['TRUSTED_PROXY_IPS'] ?? '';
    trustedProxies = raw
      .split(',')
      .map((entry) => entry.trim())
      .map((entry) => normalizeIp(entry))
      .filter((entry): entry is string => entry !== null)
      .filter((entry) => !isUnspecifiedIp(entry));
  }
  return trustedProxies;
}

/** Test-only reset of the cached proxy list. */
export function resetNetForTests(): void {
  trustedProxies = null;
}

/** `::ffff:a.b.c.d` — the only IPv4-mapped form a peer address ever takes. */
const MAPPED_IPV4 = /^::ffff:(\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3})$/;

/** Fold `::ffff:10.0.0.1` to `10.0.0.1`; return `null` when unparseable. */
function normalizeIp(value: string): string | null {
  const lower = value.toLowerCase();
  const mapped = MAPPED_IPV4.exec(lower);
  if (mapped !== null) return mapped[1] ?? lower;
  if (isIpv4(lower)) return lower;
  if (isIpv6(lower)) return lower;
  return null;
}

/** Node's own parsers define the accepted syntax; these shapes are enough here. */
function isIpv4(value: string): boolean {
  const parts = value.split('.');
  if (parts.length !== 4) return false;
  return parts.every((part) => {
    if (!/^\d{1,3}$/.test(part)) return false;
    if (part.length > 1 && part.startsWith('0')) return false;
    const numeric = Number(part);
    return numeric >= 0 && numeric <= 255;
  });
}

function isIpv6(value: string): boolean {
  if (!value.includes(':')) return false;
  return value.includes('::') || value.split(':').length === 8;
}

function isUnspecifiedIp(value: string): boolean {
  return value === '0.0.0.0' || value === '::' || value === '::0';
}

/**
 * Resolve the client IP for rate-limit keying.
 *
 * Behind a reverse proxy the direct peer is the PROXY's address — every client
 * would share one (ip, action) bucket, causing mass lockout. X-Forwarded-For is
 * honoured only when the direct peer is a configured trusted proxy.
 */
export function clientIp(request: ForwardedRequest): string {
  const trusted = trustedProxyIps();
  const peer = normalizeIp(request.peerAddress ?? '') ?? '0.0.0.0';
  if (trusted.length > 0 && trusted.includes(peer)) {
    const raw = singleHeader(request.headers, 'x-forwarded-for');
    if (raw !== null) {
      const hops = raw
        .split(',')
        .map((hop) => hop.trim())
        .filter((hop) => hop !== '')
        .reverse();
      for (const hop of hops) {
        const normalized = normalizeIp(hop);
        if (normalized === null) continue; // garbage entry — skip
        if (!trusted.includes(normalized)) return normalized; // real client
        // trusted proxy hop — keep walking
      }
    }
    // X-Real-IP is client-controllable unless the proxy provably strips it, so
    // the direct peer is the fallback whenever the XFF walk finds nothing.
  }
  return peer;
}

/**
 * Defense-in-depth for WebSocket upgrades. Auth is Bearer-header (no cookies),
 * so cross-site WebSocket hijacking is not exploitable, but reject any upgrade
 * that carries an Origin header pointing at a different host than the request
 * (and not in the configured CORS allowlist). Non-browser clients (the desktop
 * app) send no Origin header and are allowed through.
 */
export function wsOriginOk(origin: string | null, publicBaseUrl: string, corsOrigins: string | null): boolean {
  if (origin === null) return true;
  const parsed = parseAbsoluteUrl(origin);
  if (!parsed.ok) return false;
  const parsedOrigin = parsed.value;
  if (parsedOrigin.host === null) return false;

  // Same-origin as the configured public base URL: scheme AND host AND port
  // must match (an http:// page on the same host at any port must not pass).
  const base = parseAbsoluteUrl(publicBaseUrl);
  if (base.ok && sameOrigin(parsedOrigin, base.value)) return true;

  // Do NOT trust the client-supplied Host header as an origin fallback: a
  // raw-socket client can set Origin and Host to the same attacker domain and
  // pass. Only the configured public base URL (scheme+host+port) and explicit
  // CORS origins are accepted.
  if (corsOrigins !== null) {
    for (const entry of corsOrigins.split(',').map((value) => value.trim())) {
      if (entry !== '' && entry.toLowerCase() === origin.toLowerCase()) return true;
    }
  }
  return false;
}

/** ws→http / wss→https normalisation, then host and default-port comparison. */
function sameOrigin(left: ParsedUrl, right: ParsedUrl): boolean {
  const leftScheme = left.scheme === 'ws' ? 'http' : left.scheme === 'wss' ? 'https' : left.scheme;
  const rightScheme =
    right.scheme === 'ws' ? 'http' : right.scheme === 'wss' ? 'https' : right.scheme;
  if (leftScheme !== rightScheme) return false;
  if ((left.host ?? '').toLowerCase() !== (right.host ?? '').toLowerCase()) return false;
  return defaultPort(left) === defaultPort(right);
}

/** `port_or_known_default()` for the schemes this service ever sees. */
function defaultPort(url: ParsedUrl): number {
  if (url.port !== null) return url.port;
  switch (url.scheme) {
    case 'http':
    case 'ws':
      return 80;
    case 'https':
    case 'wss':
      return 443;
    case 'ftp':
      return 21;
    default:
      return 0;
  }
}

/** Read one header, ignoring actix's duplicate-value joining. */
function singleHeader(headers: HeaderReader, name: string): string | null {
  return headers.get(name) ?? null;
}