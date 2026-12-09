/**
 * Absolute-URL parsing with the exact failure vocabulary of the Rust `url` crate.
 *
 * `Config::validate()` interpolates the parse error into its message, so the
 * wording is part of the wire contract:
 *
 *   `PUBLIC_BASE_URL must be an absolute http(s) URL: {e}`
 *   `DECART_SIGNALING_URL must be an absolute ws(s) URL: {e}`
 *
 * Every string below was verified against the Rust binary (`--check-config`) as
 * an oracle. The `url` crate's `ParseError` `Display` values this module emits:
 *
 *   relative URL without a base   (no `scheme:` prefix)
 *   empty host                    (`http://`, `wss://`)
 *   invalid port number           (non-numeric or out of 1..=65535)
 *   invalid IPv6 address          (unterminated `[`)
 *   invalid international domain name (forbidden host code points)
 *
 * For special schemes (`http`, `https`, `ws`, `wss`, `ftp`, `file`) the `url`
 * crate treats `\` as `/` and normalises the host to lowercase, both reproduced
 * here. Non-special schemes parse with no host, which is why `data:` style URLs
 * reach the caller's scheme check instead of failing to parse.
 */

/** The subset of a parsed URL the config validators and OAuth need. */
export interface ParsedUrl {
  /** Lowercase scheme without the trailing colon, e.g. `https`. */
  scheme: string;
  /** Host without brackets for IPv6, `null` when the URL has no host. */
  host: string | null;
  /** Explicit port, `null` when absent. `0` is a valid port here. */
  port: number | null;
  /** Path, `/` for an origin-only URL. */
  path: string;
  /** Username, `''` when absent. */
  username: string;
  /** Password, `null` when the `user:pass@` form has no colon. */
  password: string | null;
  /** Query string without `?`, `null` when absent. */
  query: string | null;
  /** Fragment without `#`, `null` when absent. */
  fragment: string | null;
}

export type UrlParseResult = { ok: true; value: ParsedUrl } | { ok: false; error: string };

/** Schemes the `url` crate parses with the "special" authority rules. */
const SPECIAL_SCHEMES: ReadonlySet<string> = new Set(['http', 'https', 'ws', 'wss', 'ftp', 'file']);

/** Forbidden host code points for special schemes (WHATWG host parsing). */
const FORBIDDEN_HOST = new Set(['%', '<', '>', '|', '^', ' ', '#', '/', ':', '?', '@', '[', ']', '\t', '\n', '\r']);

const SCHEME_RE = /^[A-Za-z][A-Za-z0-9+.-]*:/;

/** Rust `url::ParseError::RelativeUrlWithoutBase`. */
export const RELATIVE_URL_WITHOUT_BASE = 'relative URL without a base';

function fail(error: string): UrlParseResult {
  return { ok: false, error };
}

/** Split `[userinfo@]host[:port]`, keeping the port text verbatim. */
function splitAuthority(authority: string): { userinfo: string | null; host: string; portText: string | null } {
  let rest = authority;
  let userinfo: string | null = null;
  const at = rest.lastIndexOf('@');
  if (at >= 0) {
    userinfo = rest.slice(0, at);
    rest = rest.slice(at + 1);
  }
  if (rest.startsWith('[')) {
    const close = rest.indexOf(']');
    if (close < 0) return { userinfo, host: rest, portText: null };
    const host = rest.slice(0, close + 1);
    const after = rest.slice(close + 1);
    return { userinfo, host, portText: after.startsWith(':') ? after.slice(1) : null };
  }
  const colon = rest.lastIndexOf(':');
  if (colon >= 0) {
    return { userinfo, host: rest.slice(0, colon), portText: rest.slice(colon + 1) };
  }
  return { userinfo, host: rest, portText: null };
}

/** Split the post-scheme remainder into authority, path, query and fragment. */
function splitAfterScheme(afterScheme: string, special: boolean): {
  authority: string;
  path: string;
  query: string | null;
  fragment: string | null;
} {
  const hashAt = afterScheme.indexOf('#');
  const beforeHash = hashAt < 0 ? afterScheme : afterScheme.slice(0, hashAt);
  const fragment = hashAt < 0 ? null : afterScheme.slice(hashAt + 1);
  const queryAt = beforeHash.indexOf('?');
  const beforeQuery = queryAt < 0 ? beforeHash : beforeHash.slice(0, queryAt);
  const query = queryAt < 0 ? null : beforeHash.slice(queryAt + 1);

  let rest = beforeQuery;
  if (special) {
    // The `url` crate treats `\` as a path separator for special schemes.
    rest = rest.replace(/\\/g, '/');
  }
  if (!rest.startsWith('//')) {
    return { authority: '', path: rest === '' ? '/' : rest, query, fragment };
  }
  const afterSlashes = rest.slice(2);
  const slashAt = afterSlashes.indexOf('/');
  if (slashAt < 0) {
    return { authority: afterSlashes, path: '/', query, fragment };
  }
  return {
    authority: afterSlashes.slice(0, slashAt),
    path: afterSlashes.slice(slashAt),
    query,
    fragment,
  };
}

/**
 * Parse an absolute URL. Mirrors `url::Url::parse` for the inputs a deployment
 * configuration can contain; anything it accepts but `url` rejects (or the
 * reverse) would be an unusual configuration error either way.
 */
export function parseAbsoluteUrl(input: string): UrlParseResult {
  if (!SCHEME_RE.test(input)) {
    return fail(RELATIVE_URL_WITHOUT_BASE);
  }
  const colon = input.indexOf(':');
  const scheme = input.slice(0, colon).toLowerCase();
  const afterScheme = input.slice(colon + 1);
  const special = SPECIAL_SCHEMES.has(scheme);

  if (!special) {
    const { path, query, fragment } = splitAfterScheme(afterScheme, false);
    return {
      ok: true,
      value: { scheme, host: null, port: null, path, username: '', password: null, query, fragment },
    };
  }

  const { authority, path, query, fragment } = splitAfterScheme(afterScheme, true);
  const { userinfo, host, portText } = splitAuthority(authority);

  if (host === '') {
    return fail('empty host');
  }
  if (host.startsWith('[') && !host.endsWith(']')) {
    return fail('invalid IPv6 address');
  }
  if (!host.startsWith('[')) {
    for (const char of host) {
      if (FORBIDDEN_HOST.has(char)) {
        return fail('invalid international domain name');
      }
    }
  }

  let port: number | null = null;
  if (portText !== null && portText !== '') {
    if (!/^\d+$/.test(portText)) {
      return fail('invalid port number');
    }
    const value = Number(portText);
    if (!Number.isSafeInteger(value) || value > 65_535) {
      return fail('invalid port number');
    }
    port = value;
  }

  let username = '';
  let password: string | null = null;
  if (userinfo !== null) {
    const userColon = userinfo.indexOf(':');
    if (userColon < 0) {
      username = userinfo;
    } else {
      username = userinfo.slice(0, userColon);
      password = userinfo.slice(userColon + 1);
    }
  }

  const bareHost = host.startsWith('[') ? host.slice(1, -1) : host.toLowerCase();

  return {
    ok: true,
    value: {
      scheme,
      host: bareHost,
      port,
      path: path === '' ? '/' : path,
      username,
      password,
      query,
      fragment,
    },
  };
}

/** `Url::parse(...).ok()` convenience for call sites that only need a yes/no. */
export function tryParseAbsoluteUrl(input: string): ParsedUrl | null {
  const parsed = parseAbsoluteUrl(input);
  return parsed.ok ? parsed.value : null;
}
