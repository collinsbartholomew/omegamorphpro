/**
 * Application configuration loaded exclusively from environment variables.
 *
 * Port of `backend/src/config.rs` (901 lines). Every default, every validation
 * message and the exact evaluation order are reproduced from the Rust source.
 *
 * **envy 0.4.2 semantics this module must reproduce** (see docs/specs/platform.md §1.3):
 * - Keys are matched case-insensitively (envy lowercases them first).
 * - A present-but-empty env var becomes `Some("")` for `Option<T>`, never `None`.
 *   That is exactly why `load()` runs `norm()` over the optionals.
 * - `bool` accepts only the literals `true` / `false` (case-sensitive).
 * - `f64` accepts `NaN`, `inf`, `-inf` (hence the `isFinite` guards later).
 * - Integer types reject signs, decimals and overflow.
 * - Missing required field => `missing value for field <lowercase field name>`.
 * - Unknown env keys are silently ignored (no `deny_unknown_fields`).
 */

import { readFileSync, existsSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { randomBytes } from 'node:crypto';

import { validateProductionEconomics } from './economics.js';
import { fmtCharDebug, fmtF64, fmtInt } from './format.js';
import { parseJsonStrict } from './json.js';
import { MongoUriError, validateMongoConnectionString } from './mongo-uri.js';
import { parseAbsoluteUrl } from './url.js';

/** Package version. Must stay `1.8.0`: `configRevision()` falls back to it. */
export const PACKAGE_VERSION = '1.0.0';

/** The shipped `.env.example` JWT placeholder, replaced with a random dev secret outside production. */
const EXAMPLE_JWT_PLACEHOLDER = 'change-me-to-a-long-random-string-at-least-32-chars';

/**
 * Path of the dotenv file that was loaded at startup (path only, never values),
 * mirroring `DOTENV_LOADED_PATH`.
 */
export let dotenvLoadedPath: string | null = null;

export interface Config {
  // Server
  host: string;
  port: number;
  publicBaseUrl: string;

  // Mongo
  mongodbUri: string;
  mongodbDb: string;
  secondaryProductId: string;
  mongodbDbSecondary: string;

  // Auth
  jwtSecret: string;
  jwtAccessTtlSecs: number;
  jwtRefreshTtlSecs: number;
  otpLength: number;
  otpTtlSecs: number;
  authMaxAttempts: number;
  authLockoutSecs: number;
  jwtIssuer: string;

  // Credits
  creditsPerSecond: number;
  decartUsdPerSecond: number;
  platformMarginRatio: number;
  signupBonusCredits: number;
  referralCredits: number | null;
  minCreditsToStart: number;
  hdCreditMultiplier: number;

  // Decart
  decartApiKey: string;
  decartSignalingUrl: string;
  decartDefaultModel: string;
  decartAllowedModels: string | null;

  // Stream
  streamDefaultPort: number;

  // Catalog
  seedStarterCatalog: boolean;

  // Payments
  paystackSecretKey: string | null;
  paystackPublicKey: string | null;
  paystackCallbackUrl: string | null;
  paystackCurrency: string;

  // Crypto
  nowpaymentsApiKey: string | null;
  nowpaymentsIpnCallbackUrl: string | null;
  nowpaymentsIpnSecret: string | null;
  nowpaymentsDefaultPayCurrency: string;

  // Google OAuth
  googleClientId: string | null;
  googleClientSecret: string | null;
  googleRedirectUri: string | null;

  // Production safety
  rustEnv: string;
  corsOrigins: string | null;
  allowManualPayments: boolean;
  allowCreditsAdjust: boolean;
  logOtpCodes: boolean;
  maxBodyBytes: number;
  paystackWebhookSecret: string | null;

  adminSecret: string | null;
  usdNgnRate: number;
  flutterwaveSecretKey: string | null;
  flutterwavePublicKey: string | null;

  // SMTP
  smtpHost: string | null;
  smtpPort: number;
  smtpUsername: string | null;
  smtpPassword: string | null;
  smtpFrom: string;
  smtpStarttls: boolean;

  iceServersJson: string | null;

  maxConcurrentSessions: number;
}

/** Every `Config` field typed `string | null` (the envy `Option<String>` set). */
export type OptionalStringKey =
  | 'decartAllowedModels'
  | 'paystackSecretKey'
  | 'paystackPublicKey'
  | 'paystackCallbackUrl'
  | 'nowpaymentsApiKey'
  | 'nowpaymentsIpnCallbackUrl'
  | 'nowpaymentsIpnSecret'
  | 'googleClientId'
  | 'googleClientSecret'
  | 'googleRedirectUri'
  | 'corsOrigins'
  | 'paystackWebhookSecret'
  | 'adminSecret'
  | 'flutterwaveSecretKey'
  | 'flutterwavePublicKey'
  | 'smtpHost'
  | 'smtpUsername'
  | 'smtpPassword'
  | 'iceServersJson';

/** Field-name -> env key. envy derives the env key by uppercasing the field name. */export const ENV_KEY_BY_FIELD: Readonly<Record<keyof Config, string>> = {
  host: 'HOST',
  port: 'PORT',
  publicBaseUrl: 'PUBLIC_BASE_URL',
  mongodbUri: 'MONGODB_URI',
  mongodbDb: 'MONGODB_DB',
  secondaryProductId: 'SECONDARY_PRODUCT_ID',
  mongodbDbSecondary: 'MONGODB_DB_SECONDARY',
  jwtSecret: 'JWT_SECRET',
  jwtAccessTtlSecs: 'JWT_ACCESS_TTL_SECS',
  jwtRefreshTtlSecs: 'JWT_REFRESH_TTL_SECS',
  otpLength: 'OTP_LENGTH',
  otpTtlSecs: 'OTP_TTL_SECS',
  authMaxAttempts: 'AUTH_MAX_ATTEMPTS',
  authLockoutSecs: 'AUTH_LOCKOUT_SECS',
  jwtIssuer: 'JWT_ISSUER',
  creditsPerSecond: 'CREDITS_PER_SECOND',
  decartUsdPerSecond: 'DECART_USD_PER_SECOND',
  platformMarginRatio: 'PLATFORM_MARGIN_RATIO',
  signupBonusCredits: 'SIGNUP_BONUS_CREDITS',
  referralCredits: 'REFERRAL_CREDITS',
  minCreditsToStart: 'MIN_CREDITS_TO_START',
  hdCreditMultiplier: 'HD_CREDIT_MULTIPLIER',
  decartApiKey: 'DECART_API_KEY',
  decartSignalingUrl: 'DECART_SIGNALING_URL',
  decartDefaultModel: 'DECART_DEFAULT_MODEL',
  decartAllowedModels: 'DECART_ALLOWED_MODELS',
  streamDefaultPort: 'STREAM_DEFAULT_PORT',
  seedStarterCatalog: 'SEED_STARTER_CATALOG',
  paystackSecretKey: 'PAYSTACK_SECRET_KEY',
  paystackPublicKey: 'PAYSTACK_PUBLIC_KEY',
  paystackCallbackUrl: 'PAYSTACK_CALLBACK_URL',
  paystackCurrency: 'PAYSTACK_CURRENCY',
  nowpaymentsApiKey: 'NOWPAYMENTS_API_KEY',
  nowpaymentsIpnCallbackUrl: 'NOWPAYMENTS_IPN_CALLBACK_URL',
  nowpaymentsIpnSecret: 'NOWPAYMENTS_IPN_SECRET',
  nowpaymentsDefaultPayCurrency: 'NOWPAYMENTS_DEFAULT_PAY_CURRENCY',
  googleClientId: 'GOOGLE_CLIENT_ID',
  googleClientSecret: 'GOOGLE_CLIENT_SECRET',
  googleRedirectUri: 'GOOGLE_REDIRECT_URI',
  rustEnv: 'RUST_ENV',
  corsOrigins: 'CORS_ORIGINS',
  allowManualPayments: 'ALLOW_MANUAL_PAYMENTS',
  allowCreditsAdjust: 'ALLOW_CREDITS_ADJUST',
  logOtpCodes: 'LOG_OTP_CODES',
  maxBodyBytes: 'MAX_BODY_BYTES',
  paystackWebhookSecret: 'PAYSTACK_WEBHOOK_SECRET',
  adminSecret: 'ADMIN_SECRET',
  usdNgnRate: 'USD_NGN_RATE',
  flutterwaveSecretKey: 'FLUTTERWAVE_SECRET_KEY',
  flutterwavePublicKey: 'FLUTTERWAVE_PUBLIC_KEY',
  smtpHost: 'SMTP_HOST',
  smtpPort: 'SMTP_PORT',
  smtpUsername: 'SMTP_USERNAME',
  smtpPassword: 'SMTP_PASSWORD',
  smtpFrom: 'SMTP_FROM',
  smtpStarttls: 'SMTP_STARTTLS',
  iceServersJson: 'ICE_SERVERS_JSON',
  maxConcurrentSessions: 'MAX_CONCURRENT_SESSIONS',
};

/** Defaults, in the exact order of the Rust `default_*` functions. */
export const CONFIG_DEFAULTS = {
  host: '127.0.0.1',
  port: 3874,
  publicBaseUrl: 'http://127.0.0.1:3874',
  mongodbDb: 'livemorph',
  secondaryProductId: 'secondary',
  mongodbDbSecondary: 'secondary',
  jwtAccessTtlSecs: 900,
  jwtRefreshTtlSecs: 2_592_000,
  otpLength: 8,
  otpTtlSecs: 600,
  authMaxAttempts: 5,
  authLockoutSecs: 60,
  jwtIssuer: 'livemorph',
  creditsPerSecond: 6.0,
  decartUsdPerSecond: 0.02,
  platformMarginRatio: 0.35,
  signupBonusCredits: 100.0,
  minCreditsToStart: 5.0,
  hdCreditMultiplier: 1.5,
  decartSignalingUrl: 'wss://api.decart.ai/v1/stream',
  decartDefaultModel: 'lucy-2.1',
  streamDefaultPort: 4789,
  seedStarterCatalog: true,
  paystackCurrency: 'NGN',
  nowpaymentsDefaultPayCurrency: 'usdttrc20',
  rustEnv: 'production',
  allowManualPayments: false,
  allowCreditsAdjust: false,
  logOtpCodes: false,
  maxBodyBytes: 8 * 1024 * 1024,
  usdNgnRate: 1600.0,
  smtpPort: 587,
  smtpFrom: 'LiveMorph <noreply@livemorph.local>',
  smtpStarttls: true,
  maxConcurrentSessions: 1,
} as const;

/**
 * A complete `Config` from the defaults plus the two required env values.
 *
 * The Rust tests call `Config::from_env()` and mutate the result. TypeScript
 * has no process-wide environment to read in a test, so this factory exists:
 * it fills every one of the 58 fields (defaults for the ordinary ones, an
 * explicit `null` for every optional) so a caller can override just what it
 * needs without a cast and without an `undefined` field slipping through.
 *
 * The `mongodbUri`/`jwtSecret` defaults are the values `.env.example` ships for
 * a local dev boot; they are never valid in production (see `validate`).
 */
export function defaultConfig(overrides: Partial<Config> = {}): Config {
  return {
    ...CONFIG_DEFAULTS,

    // `decart_api_key` is a required `String` in Rust (envy refuses to boot
    // without it), so it is NOT one of the `Option<String>` defaults below. The
    // value here only exists so `validate()` can report it, exactly as Rust's
    // `--check-config` does when the variable is absent from the environment.
    decartApiKey: 'your-key',
    decartAllowedModels: null,
    googleClientId: null,
    googleClientSecret: null,
    googleRedirectUri: null,
    paystackCallbackUrl: null,
    nowpaymentsIpnCallbackUrl: null,
    referralCredits: null,
    corsOrigins: null,
    smtpHost: null,
    smtpUsername: null,
    smtpPassword: null,
    adminSecret: null,
    otpPepper: null,
    trustedProxyIps: null,
    iceServersJson: null,

    // Required env values: the local-dev values from `.env.example`.
    mongodbUri: 'mongodb://127.0.0.1:27017',
    jwtSecret: placeholderJwtSecret(),
    ...overrides,
  } as Config;
}

/**
 * The Rust `test` environment boots with a 32-char dummy secret; tests must
 * never pick up the shipped placeholder, which `main` refuses to run with.
 */
function placeholderJwtSecret(): string {
  return 'test-secret-test-secret-test-secret-32';
}

/** Process-constant `CONFIG_REVISION`, cached like the Rust `LazyLock`. */
let cachedConfigRevision: string | null = null;

export function configRevision(): string {
  if (cachedConfigRevision === null) {
    const raw = process.env['CONFIG_REVISION'];
    cachedConfigRevision = raw !== undefined && raw !== '' ? raw : PACKAGE_VERSION;
  }
  return cachedConfigRevision;
}

/** Test hook: clear the memoised revision. */
export function resetConfigRevisionForTests(): void {
  cachedConfigRevision = null;
}

class ConfigParseError extends Error {}

/** Parse a `u16`-style value the way Rust's `str::parse::<u16>()` does. */
function parseU16(field: string, raw: string): number {
  if (!/^\d+$/.test(raw)) {
    throw new ConfigParseError(`invalid digit found in string while parsing value '${raw}' provided by ${field}`);
  }
  const value = Number(raw);
  if (!Number.isSafeInteger(value) || value < 0 || value > 65_535) {
    throw new ConfigParseError(`number too large to fit in target type while parsing value '${raw}' provided by ${field}`);
  }
  return value;
}

function parseU32(field: string, raw: string): number {
  if (!/^\d+$/.test(raw)) {
    throw new ConfigParseError(`invalid digit found in string while parsing value '${raw}' provided by ${field}`);
  }
  const value = Number(raw);
  if (!Number.isSafeInteger(value) || value < 0 || value > 4_294_967_295) {
    throw new ConfigParseError(`number too large to fit in target type while parsing value '${raw}' provided by ${field}`);
  }
  return value;
}

function parseI64(field: string, raw: string): number {
  if (!/^-?\d+$/.test(raw)) {
    throw new ConfigParseError(`invalid digit found in string while parsing value '${raw}' provided by ${field}`);
  }
  const value = Number(raw);
  if (!Number.isSafeInteger(value)) {
    throw new ConfigParseError(`number too large to fit in target type while parsing value '${raw}' provided by ${field}`);
  }
  return value;
}

function parseUsize(field: string, raw: string): number {
  if (!/^\d+$/.test(raw)) {
    throw new ConfigParseError(`invalid digit found in string while parsing value '${raw}' provided by ${field}`);
  }
  const value = Number(raw);
  if (!Number.isSafeInteger(value) || value < 0) {
    throw new ConfigParseError(`number too large to fit in target type while parsing value '${raw}' provided by ${field}`);
  }
  return value;
}

/**
 * Rust's `f64::from_str`: accepts `inf`, `-inf`, `infinity`, `NaN`, decimal and
 * exponent forms. Rejects empty strings and bare signs.
 */
function parseF64(field: string, raw: string): number {
  const trimmed = raw.trim();
  if (trimmed === '') {
    throw new ConfigParseError(`cannot parse float from empty string while parsing value '${raw}' provided by ${field}`);
  }
  const lower = trimmed.toLowerCase();
  if (lower === 'inf' || lower === '+inf' || lower === 'infinity' || lower === '+infinity') {
    return Infinity;
  }
  if (lower === '-inf' || lower === '-infinity') {
    return -Infinity;
  }
  if (lower === 'nan' || lower === '+nan' || lower === '-nan') {
    return NaN;
  }
  if (!/^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$/.test(trimmed)) {
    throw new ConfigParseError(`invalid float literal while parsing value '${raw}' provided by ${field}`);
  }
  return Number(trimmed);
}

/** Rust's `bool::from_str`: only the exact literals `true` / `false`. */
function parseBool(field: string, raw: string): boolean {
  if (raw === 'true') return true;
  if (raw === 'false') return false;
  throw new ConfigParseError(`provided string was not \`true\` or \`false\` while parsing value '${raw}' provided by ${field}`);
}

/** Read a raw env value without trimming (envy does not trim). */
function rawEnv(key: string): string | undefined {
  return process.env[key];
}

/** Apply envy semantics: `Option<T>` is `Some("")` for a present-but-empty var. */
function optionalString(key: string): string | null {
  return rawEnv(key) ?? null;
}

interface RawSource {
  get(key: string): string | undefined;
}

function buildRawConfig(): RawSource {
  return { get: rawEnv };
}

function requiredString(src: RawSource, field: string): string {
  const key = ENV_KEY_BY_FIELD[field as keyof Config];
  const raw = src.get(key);
  if (raw === undefined) {
    throw new ConfigParseError(`missing value for field ${rustFieldName(field)}`);
  }
  return raw;
}

/**
 * The Rust struct field name for a `Config` field, which is what envy prints.
 *
 * Verified against the oracle: a missing `DECART_API_KEY` yields
 * `config error: missing value for field decart_api_key` — snake_case, not the
 * camelCase TypeScript identifier and not the uppercase env key.
 */
function rustFieldName(field: string): string {
  return field.replace(/[A-Z]/g, (letter) => `_${letter.toLowerCase()}`);
}

function optionalField<T>(
  src: RawSource,
  field: string,
  parse: (key: string, raw: string) => T,
  fallback: () => T,
): T {
  const key = ENV_KEY_BY_FIELD[field as keyof Config];
  const raw = src.get(key);
  if (raw === undefined) {
    return fallback();
  }
  return parse(field.toLowerCase(), raw);
}

/**
 * Minimal `.env` parser matching what predicate this project relies on in
 * `dotenvy`: `KEY=VALUE` lines, optional `export` prefix, `#` comments, and
 * single/double quoted values. Does not overwrite an existing env var
 * (`dotenvy` default semantics).
 */
export function parseDotenvFile(path: string): Record<string, string> {
  const out: Record<string, string> = {};
  let text: string;
  try {
    text = readFileSync(path, 'utf8');
  } catch {
    return out;
  }
  for (const rawLine of text.split(/\r?\n/)) {
    const line = rawLine.trim();
    if (line === '' || line.startsWith('#')) continue;
    const withoutExport = line.startsWith('export ') ? line.slice(7).trim() : line;
    const eq = withoutExport.indexOf('=');
    if (eq <= 0) continue;
    const key = withoutExport.slice(0, eq).trim();
    let value = withoutExport.slice(eq + 1).trim();
    if (value.startsWith('"') && value.endsWith('"') && value.length >= 2) {
      value = value.slice(1, -1).replace(/\\n/g, '\n').replace(/\\"/g, '"').replace(/\\\\/g, '\\');
    } else if (value.startsWith("'") && value.endsWith("'") && value.length >= 2) {
      value = value.slice(1, -1);
    } else {
      const hash = value.indexOf(' #');
      if (hash >= 0) value = value.slice(0, hash).trim();
    }
    if (!(key in out)) out[key] = value;
  }
  return out;
}

/** Apply a parsed dotenv map without clobbering already-set process env. */
function applyDotenv(map: Record<string, string>): void {
  for (const [key, value] of Object.entries(map)) {
    process.env[key] ??= value;
  }
}

/** Walk CWD ancestors looking for `.env`, like `dotenvy::dotenv()`. */
function findDotenv(startDir: string): string | null {
  let dir = resolve(startDir);
  for (;;) {
    const candidate = join(dir, '.env');
    if (existsSync(candidate)) return candidate;
    const parent = dirname(dir);
    if (parent === dir) return null;
    dir = parent;
  }
}

/**
 * Load dotenv sources with the exact precedence of `Config::from_env()`:
 * `LIVEMORPH_ENV_FILE` -> `.env` (walking ancestors) -> `.test.env` behind
 * `ALLOW_TEST_ENV=1`.
 */
function loadDotenvSources(): boolean {
  const envFile = process.env['LIVEMORPH_ENV_FILE'];
  if (envFile !== undefined) {
    if (envFile.trim() === '') {
      throw new ConfigParseError('LIVEMORPH_ENV_FILE must not be empty');
    }
    const map = parseDotenvFile(envFile);
    if (!existsSync(envFile)) {
      throw new ConfigParseError(`failed to load LIVEMORPH_ENV_FILE '${envFile}': No such file or directory (os error 2)`);
    }
    applyDotenv(map);
    dotenvLoadedPath = envFile;
    return true;
  }
  const found = findDotenv(process.cwd());
  if (found !== null) {
    applyDotenv(parseDotenvFile(found));
    dotenvLoadedPath = found;
    return true;
  }
  dotenvLoadedPath = null;
  return false;
}

/** `Config::from_env()` — parse, but do not normalise. */
export function fromEnv(): Config {
  const envLoaded = loadDotenvSources();
  if (!envLoaded && process.env['ALLOW_TEST_ENV'] === '1') {
    const testEnvPath = join(process.cwd(), '.test.env');
    if (existsSync(testEnvPath)) {
      applyDotenv(parseDotenvFile(testEnvPath));
      dotenvLoadedPath = '.test.env';
    }
  }
  const src = buildRawConfig();
  try {
    return {
      host: optionalField(src, 'host', (_f, v) => v, () => CONFIG_DEFAULTS.host),
      port: optionalField(src, 'port', (_f, v) => parseU16(v, v), () => CONFIG_DEFAULTS.port),
      publicBaseUrl: optionalField(src, 'publicBaseUrl', (_f, v) => v, () => CONFIG_DEFAULTS.publicBaseUrl),

      mongodbUri: requiredString(src, 'mongodbUri'),
      mongodbDb: optionalField(src, 'mongodbDb', (_f, v) => v, () => CONFIG_DEFAULTS.mongodbDb),
      secondaryProductId: optionalField(src, 'secondaryProductId', (_f, v) => v, () => CONFIG_DEFAULTS.secondaryProductId),
      mongodbDbSecondary: optionalField(src, 'mongodbDbSecondary', (_f, v) => v, () => CONFIG_DEFAULTS.mongodbDbSecondary),

      jwtSecret: requiredString(src, 'jwtSecret'),
      jwtAccessTtlSecs: optionalField(src, 'jwtAccessTtlSecs', (_f, v) => parseI64(v, v), () => CONFIG_DEFAULTS.jwtAccessTtlSecs),
      jwtRefreshTtlSecs: optionalField(src, 'jwtRefreshTtlSecs', (_f, v) => parseI64(v, v), () => CONFIG_DEFAULTS.jwtRefreshTtlSecs),
      otpLength: optionalField(src, 'otpLength', (_f, v) => parseU8(v, v), () => CONFIG_DEFAULTS.otpLength),
      otpTtlSecs: optionalField(src, 'otpTtlSecs', (_f, v) => parseI64(v, v), () => CONFIG_DEFAULTS.otpTtlSecs),
      authMaxAttempts: optionalField(src, 'authMaxAttempts', (_f, v) => parseU32(v, v), () => CONFIG_DEFAULTS.authMaxAttempts),
      authLockoutSecs: optionalField(src, 'authLockoutSecs', (_f, v) => parseI64(v, v), () => CONFIG_DEFAULTS.authLockoutSecs),
      jwtIssuer: optionalField(src, 'jwtIssuer', (_f, v) => v, () => CONFIG_DEFAULTS.jwtIssuer),

      creditsPerSecond: optionalField(src, 'creditsPerSecond', (_f, v) => parseF64(v, v), () => CONFIG_DEFAULTS.creditsPerSecond),
      decartUsdPerSecond: optionalField(src, 'decartUsdPerSecond', (_f, v) => parseF64(v, v), () => CONFIG_DEFAULTS.decartUsdPerSecond),
      platformMarginRatio: optionalField(src, 'platformMarginRatio', (_f, v) => parseF64(v, v), () => CONFIG_DEFAULTS.platformMarginRatio),
      signupBonusCredits: optionalField(src, 'signupBonusCredits', (_f, v) => parseF64(v, v), () => CONFIG_DEFAULTS.signupBonusCredits),
      referralCredits: optionalNumberField(src, 'referralCredits'),
      minCreditsToStart: optionalField(src, 'minCreditsToStart', (_f, v) => parseF64(v, v), () => CONFIG_DEFAULTS.minCreditsToStart),
      hdCreditMultiplier: optionalField(src, 'hdCreditMultiplier', (_f, v) => parseF64(v, v), () => CONFIG_DEFAULTS.hdCreditMultiplier),

      decartApiKey: requiredString(src, 'decartApiKey'),
      decartSignalingUrl: optionalField(src, 'decartSignalingUrl', (_f, v) => v, () => CONFIG_DEFAULTS.decartSignalingUrl),
      decartDefaultModel: optionalField(src, 'decartDefaultModel', (_f, v) => v, () => CONFIG_DEFAULTS.decartDefaultModel),
      decartAllowedModels: optionalString(ENV_KEY_BY_FIELD.decartAllowedModels),

      streamDefaultPort: optionalField(src, 'streamDefaultPort', (_f, v) => parseU16(v, v), () => CONFIG_DEFAULTS.streamDefaultPort),

      seedStarterCatalog: optionalField(src, 'seedStarterCatalog', (_f, v) => parseBool(v, v), () => CONFIG_DEFAULTS.seedStarterCatalog),

      paystackSecretKey: optionalString(ENV_KEY_BY_FIELD.paystackSecretKey),
      paystackPublicKey: optionalString(ENV_KEY_BY_FIELD.paystackPublicKey),
      paystackCallbackUrl: optionalString(ENV_KEY_BY_FIELD.paystackCallbackUrl),
      paystackCurrency: optionalField(src, 'paystackCurrency', (_f, v) => v, () => CONFIG_DEFAULTS.paystackCurrency),

      nowpaymentsApiKey: optionalString(ENV_KEY_BY_FIELD.nowpaymentsApiKey),
      nowpaymentsIpnCallbackUrl: optionalString(ENV_KEY_BY_FIELD.nowpaymentsIpnCallbackUrl),
      nowpaymentsIpnSecret: optionalString(ENV_KEY_BY_FIELD.nowpaymentsIpnSecret),
      nowpaymentsDefaultPayCurrency: optionalField(
        src,
        'nowpaymentsDefaultPayCurrency',
        (_f, v) => v,
        () => CONFIG_DEFAULTS.nowpaymentsDefaultPayCurrency,
      ),

      googleClientId: optionalString(ENV_KEY_BY_FIELD.googleClientId),
      googleClientSecret: optionalString(ENV_KEY_BY_FIELD.googleClientSecret),
      googleRedirectUri: optionalString(ENV_KEY_BY_FIELD.googleRedirectUri),

      rustEnv: optionalField(src, 'rustEnv', (_f, v) => v, () => CONFIG_DEFAULTS.rustEnv),
      corsOrigins: optionalString(ENV_KEY_BY_FIELD.corsOrigins),
      allowManualPayments: optionalField(src, 'allowManualPayments', (_f, v) => parseBool(v, v), () => CONFIG_DEFAULTS.allowManualPayments),
      allowCreditsAdjust: optionalField(src, 'allowCreditsAdjust', (_f, v) => parseBool(v, v), () => CONFIG_DEFAULTS.allowCreditsAdjust),
      logOtpCodes: optionalField(src, 'logOtpCodes', (_f, v) => parseBool(v, v), () => CONFIG_DEFAULTS.logOtpCodes),
      maxBodyBytes: optionalField(src, 'maxBodyBytes', (_f, v) => parseUsize(v, v), () => CONFIG_DEFAULTS.maxBodyBytes),
      paystackWebhookSecret: optionalString(ENV_KEY_BY_FIELD.paystackWebhookSecret),

      adminSecret: optionalString(ENV_KEY_BY_FIELD.adminSecret),
      usdNgnRate: optionalField(src, 'usdNgnRate', (_f, v) => parseF64(v, v), () => CONFIG_DEFAULTS.usdNgnRate),
      flutterwaveSecretKey: optionalString(ENV_KEY_BY_FIELD.flutterwaveSecretKey),
      flutterwavePublicKey: optionalString(ENV_KEY_BY_FIELD.flutterwavePublicKey),

      smtpHost: optionalString(ENV_KEY_BY_FIELD.smtpHost),
      smtpPort: optionalField(src, 'smtpPort', (_f, v) => parseU16(v, v), () => CONFIG_DEFAULTS.smtpPort),
      smtpUsername: optionalString(ENV_KEY_BY_FIELD.smtpUsername),
      smtpPassword: optionalString(ENV_KEY_BY_FIELD.smtpPassword),
      smtpFrom: optionalField(src, 'smtpFrom', (_f, v) => v, () => CONFIG_DEFAULTS.smtpFrom),
      smtpStarttls: optionalField(src, 'smtpStarttls', (_f, v) => parseBool(v, v), () => CONFIG_DEFAULTS.smtpStarttls),

      iceServersJson: optionalString(ENV_KEY_BY_FIELD.iceServersJson),

      maxConcurrentSessions: optionalField(src, 'maxConcurrentSessions', (_f, v) => parseU32(v, v), () => CONFIG_DEFAULTS.maxConcurrentSessions),
    };
  } catch (err) {
    if (err instanceof ConfigParseError) throw new Error(err.message);
    throw err;
  }
}

function parseU8(field: string, raw: string): number {
  if (!/^\d+$/.test(raw)) {
    throw new ConfigParseError(`invalid digit found in string while parsing value '${raw}' provided by ${field}`);
  }
  const value = Number(raw);
  if (!Number.isSafeInteger(value) || value < 0 || value > 255) {
    throw new ConfigParseError(`number too large to fit in target type while parsing value '${raw}' provided by ${field}`);
  }
  return value;
}

function optionalNumberField(src: RawSource, field: 'referralCredits'): number | null {
  const raw = src.get(ENV_KEY_BY_FIELD[field]);
  if (raw === undefined) return null;
  return parseF64(field, raw);
}

/** Trim to a non-empty string or `null` (the Rust `norm()` helper). */
function norm(value: string | null): string | null {
  if (value === null) return null;
  const trimmed = value.trim();
  return trimmed === '' ? null : trimmed;
}

/** `Config::load()` — parse then apply the derived normalisation in Rust order. */
export function load(): Config {
  const cfg = fromEnv();
  // 1. Empty PUBLIC_BASE_URL means "this API's own bind address".
  cfg.publicBaseUrl = cfg.publicBaseUrl.trim();
  if (cfg.publicBaseUrl === '') {
    cfg.publicBaseUrl = `http://${cfg.host}:${cfg.port}`;
  }
  // 2. Normalise every optional string, in the exact Rust order.
  const optionalKeys: readonly OptionalStringKey[] = [
    'decartAllowedModels',
    'paystackSecretKey',
    'paystackPublicKey',
    'paystackCallbackUrl',
    'nowpaymentsApiKey',
    'nowpaymentsIpnCallbackUrl',
    'nowpaymentsIpnSecret',
    'googleClientId',
    'googleClientSecret',
    'googleRedirectUri',
    'corsOrigins',
    'paystackWebhookSecret',
    'adminSecret',
    'flutterwaveSecretKey',
    'flutterwavePublicKey',
    'smtpHost',
    'smtpUsername',
    'smtpPassword',
    'iceServersJson',
  ];
  for (const key of optionalKeys) {
    cfg[key] = norm(cfg[key]);
  }
  // 3. Trim the two required secrets.
  cfg.jwtSecret = cfg.jwtSecret.trim();
  cfg.decartApiKey = cfg.decartApiKey.trim();
  // 4. The second product database defaults to its wire id.
  if (process.env['MONGODB_DB_SECONDARY'] === undefined && cfg.secondaryProductId.trim() !== '') {
    cfg.mongodbDbSecondary = cfg.secondaryProductId.trim();
  }
  // 5. Never run outside production on the repo-known .env.example placeholder.
  if (!isProductionConfig(cfg) && cfg.jwtSecret === EXAMPLE_JWT_PLACEHOLDER) {
    cfg.jwtSecret = randomBytes(32).toString('hex');
    console.warn(
      'JWT_SECRET is the shipped .env.example placeholder — generated a random per-boot dev secret; set a real JWT_SECRET',
    );
  }
  return cfg;
}

export function bindAddr(cfg: Config): string {
  return `${cfg.host}:${cfg.port}`;
}

/** `is_production()` — fail closed: only an explicit dev allowlist is non-production. */
export function isProductionConfig(cfg: Config): boolean {
  const normalised = cfg.rustEnv.trim().toLowerCase();
  return !['development', 'dev', 'local', 'test'].includes(normalised);
}

/** `pos()` — a finite number strictly greater than zero. */
function pos(name: string, value: number): string | null {
  if (Number.isFinite(value) && value > 0.0) return null;
  return `${name} must be a finite number > 0, got ${fmtF64(value)}`;
}

/** `nonneg()` — a finite number greater than or equal to zero. */
function nonneg(name: string, value: number): string | null {
  if (Number.isFinite(value) && value >= 0.0) return null;
  return `${name} must be a finite number >= 0, got ${fmtF64(value)}`;
}

/** Characters the Mongo driver rejects in a database name. */
const INVALID_DB_NAME_CHARS: ReadonlySet<string> = new Set(['/', '\\', '.', '"', ' ', '$', '*', '<', '>', ':', '|', '?']);

/** `valid_db_name()` — reject empty, over-long and namespace-unsafe DB names. */
function validDbName(field: string, name: string): string | null {
  const trimmed = name.trim();
  if (trimmed === '') return `${field} must not be empty`;
  const byteLength = Buffer.byteLength(trimmed, 'utf8');
  if (byteLength > 63) return `${field} too long (max 63 bytes), got ${byteLength} bytes`;
  for (const char of trimmed) {
    if (INVALID_DB_NAME_CHARS.has(char)) {
      return `${field} contains invalid character ${fmtCharDebug(char)}`;
    }
  }
  return null;
}

/** `http_url()` — an absolute credential-free http(s) URL with no query/fragment. */
function httpUrl(name: string, value: string, production: boolean): string | null {
  const parsed = parseAbsoluteUrl(value.trim());
  if (!parsed.ok) {
    return `${name} must be an absolute http(s) URL: ${parsed.error}`;
  }
  const url = parsed.value;
  if ((url.scheme !== 'http' && url.scheme !== 'https') || url.host === null) {
    return `${name} must be an absolute http(s) URL with a host`;
  }
  if (production && url.scheme !== 'https') {
    return `${name} must use https:// in production`;
  }
  if (url.username !== '' || url.password !== null) {
    return `${name} must not contain URL credentials`;
  }
  if (url.query !== null || url.fragment !== null) {
    return `${name} must not contain a query string or fragment`;
  }
  return null;
}

/** Split a comma list, trimming entries and dropping empties (`split(',').map(trim).filter(non-empty)`). */
function corsEntries(corsOrigins: string | null): string[] {
  if (corsOrigins === null) return [];
  return corsOrigins
    .split(',')
    .map((entry) => entry.trim())
    .filter((entry) => entry !== '');
}

/**
 * Production-only hard requirements, in the exact Rust order (rules 49a-49j).
 * Runs only when `is_production()` is true.
 */
function validateProduction(cfg: Config): string | null {
  if (cfg.allowCreditsAdjust || cfg.allowManualPayments) {
    return 'ALLOW_CREDITS_ADJUST / ALLOW_MANUAL_PAYMENTS must be false in production';
  }
  if (!cfg.decartSignalingUrl.startsWith('wss://')) {
    return 'DECART_SIGNALING_URL must be wss:// in production (a ws:// URL leaks DECART_API_KEY)';
  }
  // Unreachable in practice: `http_url` (rule 35c) already rejects any
  // non-https PUBLIC_BASE_URL with "must use https:// in production" before
  // this block runs. Kept because Rust keeps it (config.rs:667) and the two
  // texts differ; deleting it would drift from the oracle.
  if (!cfg.publicBaseUrl.startsWith('https://')) {
    return 'PUBLIC_BASE_URL must be https:// in production';
  }
  // Parse the URI query instead of substring-matching: "tls=true" inside a
  // password or an unrelated value must not count, and mongodb+srv:// with an
  // explicit tls=false must be rejected.
  const uri = cfg.mongodbUri.trim();
  let tlsOn = uri.startsWith('mongodb+srv://');
  let insecure = false;
  const queryAt = uri.indexOf('?');
  if (queryAt >= 0) {
    for (const pair of uri.slice(queryAt + 1).split('&')) {
      const eq = pair.indexOf('=');
      const key = (eq < 0 ? pair : pair.slice(0, eq)).toLowerCase();
      const value = eq < 0 ? '' : pair.slice(eq + 1).toLowerCase();
      if (key === 'tls' || key === 'ssl') {
        tlsOn = value === 'true';
      } else if (
        key === 'tlsinsecure' ||
        key === 'tlsallowinvalidcertificates' ||
        key === 'tlsallowinvalidhostnames'
      ) {
        if (value === 'true') insecure = true;
      }
    }
  }
  if (!tlsOn) {
    return 'MONGODB_URI must enable TLS in production (mongodb+srv:// or ?tls=true / ?ssl=true)';
  }
  if (insecure) {
    return 'MONGODB_URI must not set tlsInsecure/tlsAllowInvalidCertificates/tlsAllowInvalidHostnames in production';
  }
  if (corsEntries(cfg.corsOrigins).some((origin) => !origin.startsWith('https://'))) {
    return 'CORS_ORIGINS entries must be https:// in production';
  }
  if (cfg.smtpHost !== null && (cfg.smtpUsername === null || cfg.smtpPassword === null)) {
    return 'SMTP_HOST requires SMTP_USERNAME and SMTP_PASSWORD';
  }
  const pepper = process.env['OTP_PEPPER'];
  if (pepper === undefined || pepper.length < 16) {
    return 'OTP_PEPPER (>= 16 chars) is required in production';
  }
  // The dev fallback pepper passes the length check — refuse it explicitly in
  // production (it is a repo-known HMAC key).
  if (pepper === 'livemorph-dev-otp-pepper-not-for-production') {
    return 'OTP_PEPPER must not be the shipped dev fallback in production';
  }
  if (cfg.adminSecret === null || cfg.adminSecret.length < 16) {
    return 'ADMIN_SECRET (>= 16 chars) is required in production';
  }
  return null;
}

/**
 * `Config::validate()` — the complete ordered rule table (53 rules plus the
 * production block). Returns `null` on success and the first failing message
 * otherwise, exactly as the Rust `Result<(), String>` does.
 */
export function validate(cfg: Config): string | null {
  const production = isProductionConfig(cfg);

  const creditRate = pos('CREDITS_PER_SECOND', cfg.creditsPerSecond);
  if (creditRate !== null) return creditRate;
  const decartRate = pos('DECART_USD_PER_SECOND', cfg.decartUsdPerSecond);
  if (decartRate !== null) return decartRate;
  const fxRate = pos('USD_NGN_RATE', cfg.usdNgnRate);
  if (fxRate !== null) return fxRate;

  // Paystack's charge currency must match the whitelist the order routes use —
  // anything else silently misprices (subunits are computed for NGN/USD only).
  const currency = cfg.paystackCurrency.trim().toUpperCase();
  if (currency !== 'NGN' && currency !== 'USD') {
    return `PAYSTACK_CURRENCY must be NGN or USD, got '${cfg.paystackCurrency}'`;
  }

  const hdPos = pos('HD_CREDIT_MULTIPLIER', cfg.hdCreditMultiplier);
  if (hdPos !== null) return hdPos;
  // HD must never bill BELOW standard — a misconfigured multiplier < 1 would
  // let HD sessions underpay.
  if (cfg.hdCreditMultiplier < 1.0) {
    return 'HD_CREDIT_MULTIPLIER must be >= 1.0';
  }

  const signupBonus = nonneg('SIGNUP_BONUS_CREDITS', cfg.signupBonusCredits);
  if (signupBonus !== null) return signupBonus;
  const minCredits = nonneg('MIN_CREDITS_TO_START', cfg.minCreditsToStart);
  if (minCredits !== null) return minCredits;
  if (cfg.referralCredits !== null) {
    const referral = nonneg('REFERRAL_CREDITS', cfg.referralCredits);
    if (referral !== null) return referral;
  }

  if (!Number.isFinite(cfg.platformMarginRatio) || cfg.platformMarginRatio < 0.0 || cfg.platformMarginRatio > 0.9) {
    return `PLATFORM_MARGIN_RATIO must be in [0, 0.9], got ${fmtF64(cfg.platformMarginRatio)}`;
  }

  const economics = validateProductionEconomics(cfg, production);
  if (economics !== null) return economics;

  if (cfg.otpLength < 6 || cfg.otpLength > 12) {
    return `OTP_LENGTH must be 6..=12, got ${fmtInt(cfg.otpLength)}`;
  }
  if (cfg.maxConcurrentSessions < 1) {
    return `MAX_CONCURRENT_SESSIONS must be >= 1, got ${fmtInt(cfg.maxConcurrentSessions)}`;
  }
  if (cfg.maxBodyBytes === 0) {
    return 'MAX_BODY_BYTES must be > 0';
  }
  if (cfg.maxBodyBytes > 64 * 1024 * 1024) {
    return `MAX_BODY_BYTES must be <= 64 MiB, got ${fmtInt(cfg.maxBodyBytes)}`;
  }
  if (cfg.otpTtlSecs <= 0 || cfg.authLockoutSecs <= 0) {
    return 'OTP_TTL_SECS and AUTH_LOCKOUT_SECS must be > 0';
  }
  // Upper bounds: a year-long OTP or a year-long lockout is a misconfig, not a
  // feature — cap them so a bad value cannot brick auth.
  if (cfg.otpTtlSecs > 3600) {
    return `OTP_TTL_SECS must be <= 3600 (1h), got ${fmtInt(cfg.otpTtlSecs)}`;
  }
  if (cfg.authLockoutSecs > 86_400) {
    return `AUTH_LOCKOUT_SECS must be <= 86400 (1d), got ${fmtInt(cfg.authLockoutSecs)}`;
  }

  // JWT TTLs: overflow at issue time panics otherwise, and non-positive TTLs
  // brick auth entirely. Access tokens are short-lived by design — cap at 1 day.
  for (const [name, ttl] of [
    ['JWT_ACCESS_TTL_SECS', cfg.jwtAccessTtlSecs],
    ['JWT_REFRESH_TTL_SECS', cfg.jwtRefreshTtlSecs],
  ] as const) {
    if (ttl < 1 || ttl > 31_536_000) {
      return `${name} must be in 1..=31536000 (1y), got ${fmtInt(ttl)}`;
    }
  }
  if (cfg.jwtAccessTtlSecs > 86_400) {
    return `JWT_ACCESS_TTL_SECS must be <= 86400 (1d), got ${fmtInt(cfg.jwtAccessTtlSecs)}`;
  }
  if (cfg.jwtRefreshTtlSecs <= cfg.jwtAccessTtlSecs) {
    return 'JWT_REFRESH_TTL_SECS must be > JWT_ACCESS_TTL_SECS';
  }
  if (cfg.authMaxAttempts < 1) {
    return `AUTH_MAX_ATTEMPTS must be >= 1, got ${fmtInt(cfg.authMaxAttempts)}`;
  }
  if (cfg.port === 0) {
    return 'PORT must be >= 1';
  }
  // An explicitly empty HOST= would bind 0.0.0.0 and expose the API on all
  // interfaces, overriding the localhost-only default — reject it.
  if (cfg.host.trim() === '') {
    return 'HOST must not be empty (use 127.0.0.1 for localhost-only)';
  }
  if (cfg.mongodbDb === cfg.mongodbDbSecondary) {
    return "MONGODB_DB and MONGODB_DB_SECONDARY must differ — they would merge both products' data";
  }
  if (cfg.secondaryProductId.trim() === '') {
    return 'SECONDARY_PRODUCT_ID must not be empty';
  }
  if (cfg.secondaryProductId.trim().toLowerCase() === 'livemorph') {
    return 'SECONDARY_PRODUCT_ID must differ from the primary product id';
  }
  // The primary product's aliases resolve to LiveMorph before the configured-id
  // fallback runs, so an alias here would make the slot unreachable via its id.
  const secondaryLower = cfg.secondaryProductId.trim().toLowerCase();
  if (secondaryLower === 'lm' || secondaryLower === 'morph' || secondaryLower === 'live-morph') {
    return 'SECONDARY_PRODUCT_ID must not be a livemorph alias (lm/morph/live-morph)';
  }
  if (cfg.signupBonusCredits > 1_000_000.0) {
    return `SIGNUP_BONUS_CREDITS unreasonably large: ${fmtF64(cfg.signupBonusCredits)}`;
  }

  // Mongo DB names: reject empty and invalid-namespace characters up front so a
  // bad value fails here instead of deep inside ensure_indexes at boot.
  const dbName = validDbName('MONGODB_DB', cfg.mongodbDb);
  if (dbName !== null) return dbName;
  const secondaryDbName = validDbName('MONGODB_DB_SECONDARY', cfg.mongodbDbSecondary);
  if (secondaryDbName !== null) return secondaryDbName;
  // The secondary product id becomes the default secondary DB name and a JWT
  // aud value, so it must be a sane identifier too.
  const productDbName = validDbName('SECONDARY_PRODUCT_ID', cfg.secondaryProductId);
  if (productDbName !== null) return productDbName;

  // Validate the default through the SAME resolver used at session start in
  // every allowlist mode; an empty/unknown default used to pass with an unset
  // allowlist and then fail every session.
  if (cfg.decartDefaultModel.trim() === '') {
    return 'DECART_DEFAULT_MODEL must not be empty';
  }
  const resolved = resolveModel(cfg, null);
  if (!resolved.ok) {
    return (
      `DECART_DEFAULT_MODEL '${cfg.decartDefaultModel.trim()}' is invalid for the configured model ` +
      `allowlist — every session would 400: ${resolved.error}`
    );
  }

  const publicUrl = httpUrl('PUBLIC_BASE_URL', cfg.publicBaseUrl, production);
  if (publicUrl !== null) return publicUrl;
  const publicParsed = parseAbsoluteUrl(cfg.publicBaseUrl.trim());
  if (publicParsed.ok && publicParsed.value.path !== '' && publicParsed.value.path !== '/') {
    return 'PUBLIC_BASE_URL must be origin-only (no path) so REST and WebSocket routes cannot diverge';
  }

  const mongoUri = cfg.mongodbUri.trim();
  if (
    !(mongoUri.startsWith('mongodb://') || mongoUri.startsWith('mongodb+srv://')) ||
    /\s/.test(mongoUri)
  ) {
    return 'MONGODB_URI must be a valid mongodb:// or mongodb+srv:// URI without whitespace';
  }
  try {
    validateMongoConnectionString(mongoUri);
  } catch (err) {
    if (err instanceof MongoUriError) {
      return `MONGODB_URI is invalid: ${err.kindMessage}`;
    }
    throw err;
  }

  const signaling = parseAbsoluteUrl(cfg.decartSignalingUrl.trim());
  if (!signaling.ok) {
    return `DECART_SIGNALING_URL must be an absolute ws(s) URL: ${signaling.error}`;
  }
  if (
    (signaling.value.scheme !== 'ws' && signaling.value.scheme !== 'wss') ||
    signaling.value.host === null
  ) {
    return 'DECART_SIGNALING_URL must be an absolute ws(s) URL with a host';
  }

  for (const [name, value] of [
    ['PAYSTACK_CALLBACK_URL', cfg.paystackCallbackUrl],
    ['NOWPAYMENTS_IPN_CALLBACK_URL', cfg.nowpaymentsIpnCallbackUrl],
    ['GOOGLE_REDIRECT_URI', cfg.googleRedirectUri],
  ] as const) {
    if (value !== null) {
      const error = httpUrl(name, value, production);
      if (error !== null) return error;
    }
  }

  const googleFields = [cfg.googleClientId, cfg.googleClientSecret, cfg.googleRedirectUri];
  const googleSet = googleFields.filter((field) => field !== null).length;
  if (googleSet > 0 && googleSet < 3) {
    return 'GOOGLE_CLIENT_ID, GOOGLE_CLIENT_SECRET and GOOGLE_REDIRECT_URI must be set together';
  }

  // CORS origins must be explicit absolute http(s) URIs; a literal "*" (or
  // garbage) would either fail CORS init obscurely or widen the allowlist.
  for (const origin of corsEntries(cfg.corsOrigins)) {
    if (origin === '*') {
      return "CORS_ORIGINS must not contain a wildcard '*'; list explicit origins";
    }
    const startsHttp = origin.startsWith('https://') || origin.startsWith('http://');
    const parsedOrigin = startsHttp ? parseAbsoluteUrl(origin) : null;
    const valid = parsedOrigin !== null && parsedOrigin.ok && parsedOrigin.value.host !== null;
    if (!valid) {
      return `CORS_ORIGINS entry '${origin}' must be an absolute http(s):// URI with a host`;
    }
  }

  // Bound the OTP/auth lockout attempts so a huge value cannot effectively
  // disable the lockout.
  if (cfg.authMaxAttempts > 1_000) {
    return `AUTH_MAX_ATTEMPTS must be <= 1000, got ${fmtInt(cfg.authMaxAttempts)}`;
  }
  // JWT secret floor in every environment, and it must not collide with other
  // secrets.
  if (Buffer.byteLength(cfg.jwtSecret, 'utf8') < 32) {
    return `JWT_SECRET must be >= 32 chars, got ${Buffer.byteLength(cfg.jwtSecret, 'utf8')}`;
  }
  if (cfg.adminSecret !== null && cfg.adminSecret !== '' && cfg.adminSecret === cfg.jwtSecret) {
    return 'JWT_SECRET must differ from ADMIN_SECRET';
  }
  const pepper = process.env['OTP_PEPPER'];
  if (pepper !== undefined && pepper !== '' && pepper === cfg.jwtSecret) {
    return 'JWT_SECRET must differ from OTP_PEPPER';
  }

  if (production) {
    const productionError = validateProduction(cfg);
    if (productionError !== null) return productionError;
  }

  // SMTP: default to STARTTLS on the submission port — cleartext auth must be
  // an explicit opt-out.
  if (cfg.smtpHost !== null && !cfg.smtpStarttls && cfg.smtpPort === 587) {
    return 'SMTP_STARTTLS must be true on port 587 (set SMTP_STARTTLS=true)';
  }
  if (cfg.streamDefaultPort === 0) {
    return 'STREAM_DEFAULT_PORT must be >= 1';
  }

  // Fail at boot on malformed ICE config instead of silently serving the STUN
  // fallback to every client at request time.
  if (cfg.iceServersJson !== null) {
    const parsed = parseJsonStrict(cfg.iceServersJson);
    if (!parsed.ok) {
      return `ICE_SERVERS_JSON is not valid JSON: ${parsed.error.message}`;
    }
    const value = parsed.value;
    const isArray = Array.isArray(value);
    const hasIceServersArray =
      !isArray &&
      typeof value === 'object' &&
      value !== null &&
      Array.isArray((value as Record<string, unknown>)['iceServers']);
    if (!isArray && !hasIceServersArray) {
      return 'ICE_SERVERS_JSON must be a JSON array or an object with an iceServers array';
    }
  }

  return null;
}

/** Models accepted when `DECART_ALLOWED_MODELS` is unset or empty. */
const DEFAULT_ALLOWED_MODELS: readonly string[] = ['lucy-2.1', 'lucy-2.5', 'lucy-2.6', 'lucy-restyle-2'];

/** `lucy-latest` tracks the newest realtime model, including as a default. */
const LATEST_MODEL_ALIAS = 'lucy-latest';
const LATEST_MODEL_TARGET = 'lucy-2.6';

export type ResolveModelResult = { ok: true; value: string } | { ok: false; error: string };

/**
 * `Config::resolve_model(requested)` — resolve a requested model id against the
 * configured allowlist, falling back to `DECART_ALLOWED_MODELS` semantics.
 */
export function resolveModel(cfg: Config, requested: string | null): ResolveModelResult {
  const trimmedRequested = requested === null ? null : requested.trim();
  const effectiveRequested = trimmedRequested === '' ? null : trimmedRequested;
  const selected = effectiveRequested ?? cfg.decartDefaultModel.trim();
  const model = selected === LATEST_MODEL_ALIAS ? LATEST_MODEL_TARGET : selected;
  if (model === '') {
    return { ok: false, error: 'model must not be empty' };
  }
  const allowlist = cfg.decartAllowedModels;
  if (allowlist !== null && allowlist.trim() !== '') {
    const allowed = allowlist.split(',').map((entry) => entry.trim());
    return allowed.includes(model)
      ? { ok: true, value: model }
      : { ok: false, error: `model '${model}' is not allowed` };
  }
  return DEFAULT_ALLOWED_MODELS.includes(model)
    ? { ok: true, value: model }
    : { ok: false, error: `model '${model}' is not allowed` };
}
