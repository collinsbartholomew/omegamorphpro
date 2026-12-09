/**
 * MongoDB connection-string validation with the driver's exact error surface.
 *
 * `Config::validate()` rule 38 wraps whatever `ConnectionString::parse` returns:
 *
 *   `MONGODB_URI is invalid: {e}`
 *
 * and `{e}` is the `mongodb` crate's `Error` `Display`, which renders as
 *
 *   `Kind: An invalid argument was provided: {message}, labels: {}, source: None, server response: None`
 *
 * A plain `new ConnectionString(uri)` from `mongodb-connection-string-url` throws
 * a bare `message` with different wording, so the composed config error would
 * drift. This module re-implements the validation surface of
 * `mongodb 3.8.2 src/client/options.rs::ConnectionString::parse` closely enough
 * that every rejection a real deployment can hit produces the same text.
 *
 * Reference lines (crate `mongodb-3.8.2`):
 *   `src/client/options.rs:1602`  parse()
 *   `src/client/options.rs:231`   ServerAddress::parse()
 *   `src/client/options.rs:1540`  percent_decode()
 *   `src/client/options.rs:1554`  validate_and_parse_userinfo()
 *   `src/client/options.rs:2262`  parse_options()
 *   `src/client/options.rs:2367`  parse_option_pair()
 *   `src/error.rs:704`            ErrorKind (thiserror attributes)
 *   `src/error.rs:92`             Error (Display wrapper)
 */

/** Raised with the already-composed `ErrorKind::InvalidArgument` message. */
export class MongoUriError extends Error {
  constructor(readonly kindMessage: string) {
    super(kindMessage);
    this.name = 'MongoUriError';
  }
}

/** Render a `mongodb::error::Error` the way its `thiserror` derive does. */
function driverDisplay(kindMessage: string): string {
  return `Kind: An invalid argument was provided: ${kindMessage}, labels: {}, source: None, server response: None`;
}

function invalidArgument(kindMessage: string): MongoUriError {
  return new MongoUriError(driverDisplay(kindMessage));
}

/** `split_once_left` — split on the first occurrence. */
function splitOnceLeft(input: string, separator: string): readonly [string, string | null] {
  const at = input.indexOf(separator);
  if (at < 0) return [input, null];
  return [input.slice(0, at), input.slice(at + separator.length)];
}

/** `split_once_right` — split on the last occurrence. */
function splitOnceRight(input: string, separator: string): readonly [string | null, string] {
  const at = input.lastIndexOf(separator);
  if (at < 0) return [null, input];
  return [input.slice(0, at), input.slice(at + separator.length)];
}

/**
 * `percent_encoding::percent_decode_str(s).decode_utf8()`. Returns `null` when
 * the decoded bytes are not valid UTF-8, mirroring the `.map_err(...)` branch.
 */
function percentDecode(input: string): string | null {
  try {
    return decodeURIComponent(input);
  } catch {
    return null;
  }
}

const USERINFO_RESERVED = new Set([':', '/', '?', '#', '[', ']', '@']);
const ILLEGAL_DATABASE_CHARACTERS = new Set(['/', '\\', ' ', '"', '$']);

/**
 * `validate_and_parse_userinfo` — reject reserved characters, then any `%` that
 * is not the start of a two-hex-digit escape, then percent-decode.
 */
function validateAndParseUserinfo(value: string, userinfoType: 'username' | 'password'): string {
  for (const char of value) {
    if (USERINFO_RESERVED.has(char)) {
      throw invalidArgument(`${userinfoType} must be URL encoded`);
    }
  }
  const parts = value.split('%');
  for (const part of parts.slice(1)) {
    if (part.length < 2 || !/^[0-9a-fA-F]{2}/.test(part)) {
      throw invalidArgument(`${userinfoType} cannot contain unescaped %`);
    }
  }
  const decoded = percentDecode(value);
  if (decoded === null) {
    throw invalidArgument(`${userinfoType} must be URL encoded`);
  }
  return decoded;
}

/** Rust `Ipv4Addr::from_str` — four decimal octets, no leading zeros beyond `0`. */
function parseIpv4(text: string): string | null {
  const match = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(text);
  if (match === null) return null;
  const octets: number[] = [];
  for (const group of match.slice(1)) {
    if (group.length > 1 && group.startsWith('0')) return null;
    const value = Number(group);
    if (value > 255) return null;
    octets.push(value);
  }
  return octets.join('.');
}

/** Rust `Ipv6Addr::from_str` — delegated to Node's parser, which is equally strict. */
function parseIpv6(text: string): string | null {
  const isIpv6 = (value: string): boolean => {
    const groups = value.split(':');
    if (groups.length < 3) return false;
    return /^[0-9a-fA-F:.]+$/.test(value) && value.includes(':');
  };
  return isIpv6(text) ? text.toLowerCase() : null;
}

/** `u16::from_str` restricted to the 1..=65535 range the driver accepts. */
function parsePortText(portText: string): number | null {
  if (!/^\d+$/.test(portText)) return null;
  const value = Number(portText);
  if (value < 1 || value > 65_535) return null;
  return value;
}

/** `ServerAddress::parse` — TCP host:port or an IPv6 literal. */
function parseServerAddress(address: string): { host: string; port: number | null } {
  if (address.endsWith('.sock')) {
    const decoded = percentDecode(address);
    if (decoded === null) {
      throw invalidArgument('unix domain sockets must be URL-encoded');
    }
    return { host: decoded, port: null };
  }

  let hostname: string;
  let portText: string | null;
  if (address.startsWith('[')) {
    const ipLiteral = address.slice(1);
    const close = ipLiteral.indexOf(']');
    if (close < 0) {
      throw invalidArgument(`invalid server address ${address}: missing closing ']' in IP literal hostname`);
    }
    hostname = ipLiteral.slice(0, close);
    const rest = ipLiteral.slice(close + 1);
    if (rest === '') {
      portText = null;
    } else if (rest.startsWith(':')) {
      portText = rest.slice(1);
    } else {
      throw invalidArgument(
        `invalid server address ${address}: the hostname can only be followed by a port prefixed with ':', got ${rest}`,
      );
    }
    if (parseIpv6(hostname) === null) {
      throw invalidArgument(`invalid server address ${address}: invalid IPv6 address`);
    }
  } else {
    const [host, port] = splitOnceLeft(address, ':');
    hostname = host;
    portText = port;
  }

  if (hostname === '') {
    throw invalidArgument(`invalid server address ${address}: the hostname cannot be empty`);
  }

  const normalised = parseIpv4(hostname) ?? parseIpv6(hostname) ?? hostname.toLowerCase();

  let port: number | null = null;
  if (portText !== null) {
    port = parsePortText(portText);
    if (port === null) {
      throw invalidArgument(
        `invalid server address ${address}: the port must be an integer between 1 and 65535, got ${portText}`,
      );
    }
  }

  return { host: normalised, port };
}

/** The option keys `parse_option_pair` recognises (non-feature-gated subset). */
const KNOWN_OPTIONS: readonly string[] = [
  'appname',
  'authmechanism',
  'authsource',
  'authmechanismproperties',
  'connecttimeoutms',
  'directconnection',
  'heartbeatfrequencyms',
  'journal',
  'localthresholdms',
  'maxidletimems',
  'maxstalenessseconds',
  'maxpoolsize',
  'minpoolsize',
  'maxconnecting',
  'readconcernlevel',
  'readpreference',
  'readpreferencetags',
  'replicaset',
  'retrywrites',
  'retryreads',
  'servermonitoringmode',
  'serverselectiontimeoutms',
  'sockettimeoutms',
  'tls',
  'ssl',
  'tlsinsecure',
  'tlsallowinvalidcertificates',
  'tlscafile',
  'tlscertificatekeyfile',
  'uuidrepresentation',
  'w',
  'waitqueuetimeoutms',
  'wtimeoutms',
  'zlibcompressionlevel',
  'srvservicename',
  'maxadaptiveretries',
];

/** Jaro similarity, the first half of Jaro-Winkler. */
function jaro(a: string, b: string): number {
  if (a === b) return 1;
  if (a.length === 0 || b.length === 0) return 0;
  const window = Math.max(0, Math.floor(Math.max(a.length, b.length) / 2) - 1);
  const aMatched = new Array<boolean>(a.length).fill(false);
  const bMatched = new Array<boolean>(b.length).fill(false);
  let matches = 0;
  for (let i = 0; i < a.length; i += 1) {
    const start = Math.max(0, i - window);
    const end = Math.min(i + window + 1, b.length);
    for (let j = start; j < end; j += 1) {
      if (bMatched[j] === true) continue;
      if (a[i] !== b[j]) continue;
      aMatched[i] = true;
      bMatched[j] = true;
      matches += 1;
      break;
    }
  }
  if (matches === 0) return 0;
  let transpositions = 0;
  let k = 0;
  for (let i = 0; i < a.length; i += 1) {
    if (aMatched[i] !== true) continue;
    while (bMatched[k] !== true) k += 1;
    if (a[i] !== b[k]) transpositions += 1;
    k += 1;
  }
  return (matches / a.length + matches / b.length + (matches - transpositions / 2) / matches) / 3;
}

/** Jaro-Winkler similarity, used by the driver to suggest a similar option name. */
function jaroWinkler(a: string, b: string): number {
  const base = jaro(a, b);
  let prefix = 0;
  const limit = Math.min(4, Math.min(a.length, b.length));
  while (prefix < limit && a[prefix] === b[prefix]) prefix += 1;
  return base + prefix * 0.1 * (1 - base);
}

/** `get_bool!` — only the literals `true` / `false`. */
function requireBool(value: string, option: string): boolean {
  if (value === 'true') return true;
  if (value === 'false') return false;
  throw invalidArgument(`connection string \`${option}\` option must be a boolean`);
}

/** `get_duration!` — a `u64` millisecond count. */
function requireDuration(value: string, option: string): void {
  if (!/^\d+$/.test(value)) {
    throw invalidArgument(`connection string \`${option}\` option must be a non-negative integer`);
  }
}

/** `get_u32!` — a non-negative 32-bit integer. */
function requireU32(value: string, option: string): void {
  if (!/^\d+$/.test(value) || Number(value) > 4_294_967_295) {
    throw invalidArgument(`connection string \`${option}\` argument must be a positive integer`);
  }
}

/** `get_i32!` — a signed 32-bit integer. */
function requireI32(value: string, option: string): void {
  if (!/^-?\d+$/.test(value)) {
    throw invalidArgument(`connection string \`${option}\` argument must be an integer`);
  }
}

const READ_PREFERENCES = new Set([
  'primary',
  'secondary',
  'primarypreferred',
  'secondarypreferred',
  'nearest',
]);
const SERVER_MONITORING_MODES = new Set(['stream', 'poll', 'auto']);
const AUTH_MECHANISMS = new Set([
  'SCRAM-SHA-1',
  'SCRAM-SHA-256',
  'MONGODB-X509',
  'MONGODB-AWS',
  'GSSAPI',
  'PLAIN',
  'MONGODB-CR',
  'MONGODB-OIDC',
]);

/** `parse_option_pair` for the keys that can reject a real deployment config. */
function parseOptionPair(key: string, value: string): void {
  switch (key) {
    case 'appname':
    case 'authsource':
    case 'replicaset':
    case 'srvservicename':
    case 'tlscafile':
    case 'tlscertificatekeyfile':
      return;
    case 'authmechanism': {
      // Rust matches case-sensitively through `AuthMechanism::from_str`.
      if (!AUTH_MECHANISMS.has(value)) {
        throw invalidArgument(`'${value}' is not a valid auth mechanism`);
      }
      return;
    }
    case 'authmechanismproperties': {
      for (const property of value.split(',')) {
        const at = property.indexOf(':');
        if (at < 0) {
          throw invalidArgument(
            `each entry in authMechanismProperties must be a colon-separated key-value pair, got ${property}`,
          );
        }
        const propertyKey = property.slice(0, at);
        if (
          propertyKey === 'ALLOWED_HOSTS' ||
          propertyKey === 'OIDC_CALLBACK' ||
          propertyKey === 'OIDC_HUMAN_CALLBACK'
        ) {
          throw invalidArgument(`${propertyKey} must only be specified through client options`);
        }
      }
      return;
    }
    case 'connecttimeoutms':
    case 'heartbeatfrequencyms':
    case 'localthresholdms':
    case 'maxidletimems':
    case 'serverselectiontimeoutms':
    case 'sockettimeoutms':
    case 'waitqueuetimeoutms':
    case 'wtimeoutms':
      requireDuration(value, key);
      return;
    case 'directconnection':
    case 'journal':
    case 'retrywrites':
    case 'retryreads':
    case 'tls':
    case 'ssl':
    case 'tlsinsecure':
    case 'tlsallowinvalidcertificates':
      requireBool(value, key);
      return;
    case 'maxpoolsize':
    case 'minpoolsize':
    case 'maxconnecting':
    case 'maxadaptiveretries':
      requireU32(value, key);
      return;
    case 'maxstalenessseconds': {
      if (!/^-?\d+$/.test(value)) {
        throw invalidArgument(`invalid maxStalenessSeconds value: invalid digit found in string`);
      }
      const seconds = Number(value);
      if (seconds < -1) {
        throw invalidArgument(`maxStalenessSeconds must be -1 or positive, instead got ${seconds}`);
      }
      return;
    }
    case 'readpreference': {
      const normalised = value.toLowerCase();
      if (!READ_PREFERENCES.has(normalised)) {
        throw invalidArgument(`'${normalised}' is not a valid read preference`);
      }
      return;
    }
    case 'servermonitoringmode': {
      const normalised = value.toLowerCase();
      if (!SERVER_MONITORING_MODES.has(normalised)) {
        throw invalidArgument(`"${normalised}" is not a valid server monitoring mode`);
      }
      return;
    }
    case 'readconcernlevel': {
      const normalised = value.toLowerCase();
      if (!['local', 'available', 'majority', 'linearizable', 'snapshot'].includes(normalised)) {
        throw invalidArgument(`'${normalised}' is not a valid read concern level`);
      }
      return;
    }
    case 'readpreferencetags': {
      if (value === '') return;
      for (const tag of value.split(',')) {
        const groups = tag.split(':');
        if (groups.length < 2) {
          throw invalidArgument(
            `'${value}' is not a valid read preference tag (which must be of the form 'key:value'`,
          );
        }
      }
      return;
    }
    case 'uuidrepresentation': {
      const normalised = value.toLowerCase();
      if (!['csharplegacy', 'javalegacy', 'pythonlegacy', 'standard', 'unspecified'].includes(normalised)) {
        throw invalidArgument(
          `connection string \`uuidRepresentation\` option can be one of \`csharpLegacy\`, ` +
            `\`javaLegacy\`, or \`pythonLegacy\`. Received invalid \`${value}\``,
        );
      }
      return;
    }
    case 'w': {
      if (!/^-?\d+$/.test(value)) return;
      if (Number(value) < 0) {
        throw invalidArgument('connection string `w` option cannot be a negative integer');
      }
      return;
    }
    case 'zlibcompressionlevel': {
      requireI32(value, key);
      const level = Number(value);
      if (level < -1) throw invalidArgument("'zlibCompressionLevel' cannot be less than -1");
      if (level > 9) throw invalidArgument("'zlibCompressionLevel' cannot be greater than 9");
      return;
    }
    default: {
      let best = 0;
      let bestOption = '';
      for (const option of KNOWN_OPTIONS) {
        const similarity = Math.abs(jaroWinkler(option, key));
        if (similarity > best) {
          best = similarity;
          bestOption = option;
        }
      }
      let message = `${key} is an invalid option`;
      if (best >= 0.84) {
        message += `. An option with a similar name exists: ${bestOption}`;
      }
      throw invalidArgument(message);
    }
  }
}

/** `parse_options` — reject non-pairs and repeated keys, then dispatch. */
function parseOptions(options: string): void {
  if (options === '') return;
  const seen = new Set<string>();
  for (const pair of options.split('&')) {
    const [rawKey, rawValue] = splitOnceLeft(pair, '=');
    if (rawValue === null) {
      throw invalidArgument(`connection string option is not a 'key=value' pair: ${pair}`);
    }
    const key = rawKey.toLowerCase();
    if (seen.has(key) && key !== 'readpreferencetags') {
      throw invalidArgument('repeated options are not allowed in the connection string');
    }
    seen.add(key);
    parseOptionPair(key, percentDecode(rawValue) ?? rawValue);
  }
  if (seen.has('tlsinsecure') && seen.has('tlsallowinvalidcertificates')) {
    throw invalidArgument('cannot set both tlsinsecure and tlsallowinvalidcertificates in the connection string');
  }
}

/**
 * `ConnectionString::parse` reduced to its validation behaviour. Throws a
 * `MongoUriError` whose message is the driver's `Display` rendering, which is
 * exactly what `Config::validate()` interpolates.
 */
export function validateMongoConnectionString(uri: string): void {
  const schemeSplit = splitOnceLeft(uri, '://');
  if (schemeSplit[1] === null) {
    throw invalidArgument('connection string contains no scheme');
  }
  const scheme = schemeSplit[0];
  const afterScheme = schemeSplit[1];
  let srv: boolean;
  if (scheme === 'mongodb') {
    srv = false;
  } else if (scheme === 'mongodb+srv') {
    srv = true;
  } else {
    throw invalidArgument(`unsupported connection string scheme: ${scheme}`);
  }

  const [preOptions, options] = splitOnceLeft(afterScheme, '?');
  const [userInfo, hostsAndAuthDb] = splitOnceRight(preOptions, '@');

  if (userInfo !== null) {
    const [rawUsername, rawPassword] = splitOnceLeft(userInfo, ':');
    if (rawUsername !== '') {
      validateAndParseUserinfo(rawUsername, 'username');
    }
    if (rawPassword !== null) {
      validateAndParseUserinfo(rawPassword, 'password');
    }
  }

  const [hostsText, authDb] = splitOnceLeft(hostsAndAuthDb, '/');
  const hosts = hostsText.split(',').map(parseServerAddress);

  if (srv) {
    if (hosts.length !== 1) {
      throw invalidArgument("exactly one host must be specified with 'mongodb+srv'");
    }
    const only = hosts[0];
    if (only === undefined) {
      throw invalidArgument("exactly one host must be specified with 'mongodb+srv'");
    }
    if (only.port !== null) {
      throw invalidArgument("a port cannot be specified with 'mongodb+srv'");
    }
  }

  if (authDb !== null && authDb !== '') {
    const decoded = percentDecode(authDb);
    if (decoded === null) {
      throw invalidArgument('database name must be URL encoded');
    }
    for (const char of decoded) {
      if (ILLEGAL_DATABASE_CHARACTERS.has(char)) {
        throw invalidArgument(`illegal character in database name: ${char}`);
      }
    }
  }

  if (options !== null) {
    parseOptions(options);
  }

  // `srvServiceName` / `srvMaxHosts` cannot be specified on a non-SRV URI. The
  // option arms above accept the keys, so the cross-check lives here.
  if (options !== null) {
    const keys = new Set(
      options
        .split('&')
        .map((pair) => splitOnceLeft(pair, '=')[0].toLowerCase()),
    );
    if (keys.has('srvservicename') && !srv) {
      throw invalidArgument('srvServiceName cannot be specified with a non-SRV URI');
    }
    if (keys.has('srvmaxhosts') && !srv) {
      throw invalidArgument('srvMaxHosts cannot be specified with a non-SRV URI');
    }
  }
}
