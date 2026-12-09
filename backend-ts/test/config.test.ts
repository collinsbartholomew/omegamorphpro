/**
 * `config.ts` unit tests.
 *
 * Mirrors `backend/src/config.rs` `mod tests` one-for-one and adds the rule-table
 * and resolver coverage that the Rust in-file tests only partially exercise.
 * Every expected message here was produced by running the Rust binary with
 * `--check-config` against the same inputs.
 */

import { describe, expect, test } from 'bun:test';

import {
  CONFIG_DEFAULTS,
  ENV_KEY_BY_FIELD,
  PACKAGE_VERSION,
  bindAddr,
  configRevision,
  isProductionConfig,
  resolveModel,
  resetConfigRevisionForTests,
  validate,
  type Config,
} from '../src/lib/config.js';

/** The Rust `cfg_with(allowlist, default_model)` fixture. */
function cfgWith(allowlist: string | null, defaultModel: string): Config {
  return {
    host: '127.0.0.1',
    port: 3001,
    publicBaseUrl: 'http://127.0.0.1:3001',
    mongodbUri: 'mongodb://127.0.0.1:27017',
    mongodbDb: 'livemorph',
    secondaryProductId: 'secondary',
    mongodbDbSecondary: 'secondary',
    jwtSecret: 'x'.repeat(64),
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
    referralCredits: null,
    minCreditsToStart: 5.0,
    hdCreditMultiplier: 1.5,
    decartApiKey: 'your-key',
    decartSignalingUrl: 'wss://api3.decart.ai/v1/stream',
    decartDefaultModel: defaultModel,
    decartAllowedModels: allowlist,
    streamDefaultPort: 4789,
    seedStarterCatalog: true,
    paystackSecretKey: null,
    paystackPublicKey: null,
    paystackCallbackUrl: null,
    paystackCurrency: 'NGN',
    nowpaymentsApiKey: null,
    nowpaymentsIpnCallbackUrl: null,
    nowpaymentsIpnSecret: null,
    nowpaymentsDefaultPayCurrency: 'usdttrc20',
    googleClientId: null,
    googleClientSecret: null,
    googleRedirectUri: null,
    rustEnv: 'development',
    corsOrigins: null,
    allowManualPayments: false,
    allowCreditsAdjust: false,
    logOtpCodes: false,
    maxBodyBytes: 8_388_608,
    paystackWebhookSecret: null,
    adminSecret: null,
    usdNgnRate: 1600.0,
    flutterwaveSecretKey: null,
    flutterwavePublicKey: null,
    smtpHost: null,
    smtpPort: 587,
    smtpUsername: null,
    smtpPassword: null,
    smtpFrom: 'noreply@x',
    smtpStarttls: true,
    iceServersJson: null,
    maxConcurrentSessions: 1,
  };
}

/** A minimally valid production configuration: `validate()` returns `null`. */
function prodCfg(): Config {
  process.env['OTP_PEPPER'] = 'unit-test-pepper-0123456789';
  const cfg = cfgWith(null, 'lucy-2.5');
  cfg.rustEnv = 'production';
  cfg.publicBaseUrl = 'https://api.example.com';
  cfg.adminSecret = 'unit-test-admin-secret-0123456789';
  cfg.mongodbUri = 'mongodb+srv://user:pass@cluster.mongodb.net/?retryWrites=true';
  return cfg;
}

describe('resolveModel', () => {
  test('resolve_model_default_when_none_requested', () => {
    const cfg = cfgWith('lucy-2.1,lucy-2.5', 'lucy-2.1');
    expect(resolveModel(cfg, null)).toEqual({ ok: true, value: 'lucy-2.1' });
  });

  test('resolve_model_rejects_unknown', () => {
    const cfg = cfgWith('lucy-2.1,lucy-2.5', 'lucy-2.1');
    expect(resolveModel(cfg, 'evil-model')).toEqual({
      ok: false,
      error: "model 'evil-model' is not allowed",
    });
  });

  test('resolve_model_falls_back_to_default_set', () => {
    const cfg = cfgWith(null, 'lucy-2.5');
    expect(resolveModel(cfg, 'lucy-2.1')).toEqual({ ok: true, value: 'lucy-2.1' });
    expect(resolveModel(cfg, 'unknown')).toEqual({
      ok: false,
      error: "model 'unknown' is not allowed",
    });
  });

  test('lucy-latest resolves to lucy-2.6, including as a configured default', () => {
    const cfg = cfgWith(null, 'lucy-latest');
    expect(resolveModel(cfg, null)).toEqual({ ok: true, value: 'lucy-2.6' });
    expect(resolveModel(cfg, 'lucy-latest')).toEqual({ ok: true, value: 'lucy-2.6' });
  });

  test('an empty request falls back to the default', () => {
    const cfg = cfgWith('lucy-2.1', 'lucy-2.1');
    expect(resolveModel(cfg, '   ')).toEqual({ ok: true, value: 'lucy-2.1' });
  });

  test('an empty allowlist falls back to the hardcoded default set', () => {
    const cfg = cfgWith('   ', 'lucy-2.5');
    expect(resolveModel(cfg, 'lucy-restyle-2')).toEqual({ ok: true, value: 'lucy-restyle-2' });
  });

  test('an empty model is rejected before the allowlist is consulted', () => {
    const cfg = cfgWith(null, '   ');
    expect(resolveModel(cfg, null)).toEqual({ ok: false, error: 'model must not be empty' });
  });
});

describe('deployment URL validation', () => {
  test('deployment_urls_are_validated', () => {
    let cfg = cfgWith(null, 'lucy-2.5');
    cfg.publicBaseUrl = 'not-a-url';
    expect(validate(cfg)).toContain('PUBLIC_BASE_URL');

    cfg = cfgWith(null, 'lucy-2.5');
    cfg.mongodbUri = 'http://127.0.0.1:27017';
    expect(validate(cfg)).toContain('MONGODB_URI');

    cfg = cfgWith(null, 'lucy-2.5');
    cfg.decartSignalingUrl = 'https://api3.decart.ai/v1/stream';
    expect(validate(cfg)).toContain('DECART_SIGNALING_URL');
  });

  test('oauth_requires_a_complete_configuration', () => {
    const cfg = cfgWith(null, 'lucy-2.5');
    cfg.googleClientId = 'client-id';
    expect(validate(cfg)).toContain('GOOGLE_CLIENT_ID');

    cfg.googleClientSecret = 'client-secret';
    cfg.googleRedirectUri = 'http://127.0.0.1:3001/api/v1/auth/oauth/google/callback';
    expect(validate(cfg)).toBeNull();
  });
});

describe('validate rule table', () => {
  test('a development config with shipped defaults passes', () => {
    expect(validate(cfgWith(null, 'lucy-2.1'))).toBeNull();
  });

  test('numeric floors use Rust f64 display formatting', () => {
    const cfg = cfgWith(null, 'lucy-2.1');
    cfg.creditsPerSecond = 0;
    expect(validate(cfg)).toBe('CREDITS_PER_SECOND must be a finite number > 0, got 0');

    cfg.creditsPerSecond = 6.0;
    cfg.decartUsdPerSecond = Number.NaN;
    expect(validate(cfg)).toBe('DECART_USD_PER_SECOND must be a finite number > 0, got NaN');

    cfg.decartUsdPerSecond = 0.02;
    cfg.usdNgnRate = Number.POSITIVE_INFINITY;
    expect(validate(cfg)).toBe('USD_NGN_RATE must be a finite number > 0, got inf');
  });

  test('paystack currency is whitelisted case-insensitively but echoed raw', () => {
    const cfg = cfgWith(null, 'lucy-2.1');
    cfg.paystackCurrency = 'ngn';
    expect(validate(cfg)).toBeNull();
    cfg.paystackCurrency = 'eur ';
    expect(validate(cfg)).toBe("PAYSTACK_CURRENCY must be NGN or USD, got 'eur '");
  });

  test('HD multiplier must never bill below standard', () => {
    const cfg = cfgWith(null, 'lucy-2.1');
    cfg.hdCreditMultiplier = 0.5;
    expect(validate(cfg)).toBe('HD_CREDIT_MULTIPLIER must be >= 1.0');
  });

  test('margin ratio is bounded to [0, 0.9]', () => {
    const cfg = cfgWith(null, 'lucy-2.1');
    cfg.platformMarginRatio = 0.95;
    expect(validate(cfg)).toBe('PLATFORM_MARGIN_RATIO must be in [0, 0.9], got 0.95');
  });

  test('otp length, body size and concurrency bounds', () => {
    let cfg = cfgWith(null, 'lucy-2.1');
    cfg.otpLength = 5;
    expect(validate(cfg)).toBe('OTP_LENGTH must be 6..=12, got 5');

    cfg = cfgWith(null, 'lucy-2.1');
    cfg.maxConcurrentSessions = 0;
    expect(validate(cfg)).toBe('MAX_CONCURRENT_SESSIONS must be >= 1, got 0');

    cfg = cfgWith(null, 'lucy-2.1');
    cfg.maxBodyBytes = 0;
    expect(validate(cfg)).toBe('MAX_BODY_BYTES must be > 0');

    cfg = cfgWith(null, 'lucy-2.1');
    cfg.maxBodyBytes = 64 * 1024 * 1024 + 1;
    expect(validate(cfg)).toBe('MAX_BODY_BYTES must be <= 64 MiB, got 67108865');
  });

  test('ttl bounds', () => {
    let cfg = cfgWith(null, 'lucy-2.1');
    cfg.otpTtlSecs = 0;
    expect(validate(cfg)).toBe('OTP_TTL_SECS and AUTH_LOCKOUT_SECS must be > 0');

    cfg = cfgWith(null, 'lucy-2.1');
    cfg.otpTtlSecs = 3601;
    expect(validate(cfg)).toBe('OTP_TTL_SECS must be <= 3600 (1h), got 3601');

    cfg = cfgWith(null, 'lucy-2.1');
    cfg.authLockoutSecs = 86_401;
    expect(validate(cfg)).toBe('AUTH_LOCKOUT_SECS must be <= 86400 (1d), got 86401');

    cfg = cfgWith(null, 'lucy-2.1');
    cfg.jwtAccessTtlSecs = 0;
    expect(validate(cfg)).toBe('JWT_ACCESS_TTL_SECS must be in 1..=31536000 (1y), got 0');

    cfg = cfgWith(null, 'lucy-2.1');
    cfg.jwtAccessTtlSecs = 90_000;
    cfg.jwtRefreshTtlSecs = 200_000;
    expect(validate(cfg)).toBe('JWT_ACCESS_TTL_SECS must be <= 86400 (1d), got 90000');

    cfg = cfgWith(null, 'lucy-2.1');
    cfg.jwtAccessTtlSecs = 900;
    cfg.jwtRefreshTtlSecs = 900;
    expect(validate(cfg)).toBe('JWT_REFRESH_TTL_SECS must be > JWT_ACCESS_TTL_SECS');
  });

  test('product slot identifiers cannot collide or shadow aliases', () => {
    let cfg = cfgWith(null, 'lucy-2.1');
    cfg.mongodbDbSecondary = 'livemorph';
    expect(validate(cfg)).toBe(
      "MONGODB_DB and MONGODB_DB_SECONDARY must differ — they would merge both products' data",
    );

    cfg = cfgWith(null, 'lucy-2.1');
    cfg.secondaryProductId = '  ';
    expect(validate(cfg)).toBe('SECONDARY_PRODUCT_ID must not be empty');

    cfg = cfgWith(null, 'lucy-2.1');
    cfg.secondaryProductId = 'LiveMorph';
    expect(validate(cfg)).toBe('SECONDARY_PRODUCT_ID must differ from the primary product id');

    cfg = cfgWith(null, 'lucy-2.1');
    cfg.secondaryProductId = 'morph';
    expect(validate(cfg)).toBe('SECONDARY_PRODUCT_ID must not be a livemorph alias (lm/morph/live-morph)');
  });

  test('database names reject namespace-unsafe characters', () => {
    let cfg = cfgWith(null, 'lucy-2.1');
    cfg.mongodbDb = 'bad/name';
    expect(validate(cfg)).toBe("MONGODB_DB contains invalid character '/'");

    cfg = cfgWith(null, 'lucy-2.1');
    cfg.mongodbDb = 'a'.repeat(64);
    expect(validate(cfg)).toBe('MONGODB_DB too long (max 63 bytes), got 64 bytes');

    cfg = cfgWith(null, 'lucy-2.1');
    cfg.secondaryProductId = ' ';
    expect(validate(cfg)).toBe('SECONDARY_PRODUCT_ID must not be empty');
  });

  test('the default model is validated through the real resolver', () => {
    const cfg = cfgWith(null, 'not-a-model');
    expect(validate(cfg)).toBe(
      "DECART_DEFAULT_MODEL 'not-a-model' is invalid for the configured model allowlist — " +
        "every session would 400: model 'not-a-model' is not allowed",
    );
  });

  test('public base url is origin-only', () => {
    const cfg = cfgWith(null, 'lucy-2.1');
    cfg.publicBaseUrl = 'http://127.0.0.1:3001/api';
    expect(validate(cfg)).toBe(
      'PUBLIC_BASE_URL must be origin-only (no path) so REST and WebSocket routes cannot diverge',
    );
  });

  test('mongodb uri driver errors are surfaced verbatim', () => {
    const cfg = cfgWith(null, 'lucy-2.1');
    cfg.mongodbUri = 'mongodb://user:bad%zz@db.internal:27017/livemorph';
    expect(validate(cfg)).toBe(
      'MONGODB_URI is invalid: Kind: An invalid argument was provided: password cannot contain ' +
        'unescaped %, labels: {}, source: None, server response: None',
    );
  });

  test('cors origins must be explicit absolute urls', () => {
    let cfg = cfgWith(null, 'lucy-2.1');
    cfg.corsOrigins = '*';
    expect(validate(cfg)).toBe("CORS_ORIGINS must not contain a wildcard '*'; list explicit origins");

    cfg = cfgWith(null, 'lucy-2.1');
    cfg.corsOrigins = 'http://ok.example, example.com';
    expect(validate(cfg)).toBe("CORS_ORIGINS entry 'example.com' must be an absolute http(s):// URI with a host");
  });

  test('secrets have floors and must not collide', () => {
    let cfg = cfgWith(null, 'lucy-2.1');
    cfg.jwtSecret = 'short';
    expect(validate(cfg)).toBe('JWT_SECRET must be >= 32 chars, got 5');

    cfg = cfgWith(null, 'lucy-2.1');
    cfg.adminSecret = cfg.jwtSecret;
    expect(validate(cfg)).toBe('JWT_SECRET must differ from ADMIN_SECRET');
  });

  test('smtp starttls is enforced on the submission port', () => {
    const cfg = cfgWith(null, 'lucy-2.1');
    cfg.smtpHost = 'smtp.example.com';
    cfg.smtpStarttls = false;
    expect(validate(cfg)).toBe('SMTP_STARTTLS must be true on port 587 (set SMTP_STARTTLS=true)');
  });

  test('ice servers json is validated with serde_json error text', () => {
    let cfg = cfgWith(null, 'lucy-2.1');
    cfg.iceServersJson = '{"a":1}';
    expect(validate(cfg)).toBe('ICE_SERVERS_JSON must be a JSON array or an object with an iceServers array');

    cfg = cfgWith(null, 'lucy-2.1');
    cfg.iceServersJson = '[1,2,]';
    expect(validate(cfg)).toBe('ICE_SERVERS_JSON is not valid JSON: trailing comma at line 1 column 6');

    cfg = cfgWith(null, 'lucy-2.1');
    cfg.iceServersJson = '[{"urls":"stun:turn.example"}]';
    expect(validate(cfg)).toBeNull();

    cfg = cfgWith(null, 'lucy-2.1');
    cfg.iceServersJson = '{"iceServers":[]}';
    expect(validate(cfg)).toBeNull();
  });
});

describe('production gates', () => {
  test('documented_production_example_is_valid', () => {
    const cfg = prodCfg();
    expect(cfg.creditsPerSecond).toBe(6.0);
    expect(cfg.decartUsdPerSecond).toBe(0.02);
    expect(cfg.platformMarginRatio).toBe(0.35);
    expect(cfg.usdNgnRate).toBe(1600.0);
    expect(validate(cfg)).toBeNull();
  });

  test('production_rejects_underfunded_economics_before_any_db_work', () => {
    const cfg = prodCfg();
    cfg.creditsPerSecond = 2.0;
    const error = validate(cfg);
    expect(error).toContain('unsustainable catalog economics');
    expect(error).toContain('token-pack:pro');
    expect(error).toContain('credit-plan:elite');
    expect(error).toContain('CREDITS_PER_SECOND');
    expect(error).toContain('DECART_USD_PER_SECOND');
    expect(error).toContain('backend/docs/ECONOMICS.md');
  });

  test('unsafe_development_values_remain_diagnostic_not_a_production_bypass', () => {
    const cfg = cfgWith(null, 'lucy-2.1');
    cfg.creditsPerSecond = 2.0;
    expect(validate(cfg)).toBeNull();
    cfg.rustEnv = 'production';
    expect(validate(cfg)).toContain('unsustainable catalog economics');
  });

  test('the naira shortfall alone fails the production gate', () => {
    const cfg = prodCfg();
    cfg.creditsPerSecond = 5.7;
    expect(validate(cfg)).toContain('token-pack:pro');
  });

  test('production forbids dev toggles, ws:// signaling and http origins', () => {
    let cfg = prodCfg();
    cfg.allowManualPayments = true;
    expect(validate(cfg)).toBe('ALLOW_CREDITS_ADJUST / ALLOW_MANUAL_PAYMENTS must be false in production');

    cfg = prodCfg();
    cfg.decartSignalingUrl = 'ws://api3.decart.ai/v1/stream';
    expect(validate(cfg)).toBe('DECART_SIGNALING_URL must be wss:// in production (a ws:// URL leaks DECART_API_KEY)');

    cfg = prodCfg();
    cfg.publicBaseUrl = 'http://api.example.com';
    expect(validate(cfg)).toBe('PUBLIC_BASE_URL must use https:// in production');

    cfg = prodCfg();
    cfg.corsOrigins = 'https://ok.example, http://bad.example';
    expect(validate(cfg)).toBe('CORS_ORIGINS entries must be https:// in production');
  });

  test('production requires TLS and rejects insecure TLS flags', () => {
    let cfg = prodCfg();
    cfg.mongodbUri = 'mongodb://db.internal:27017/livemorph';
    expect(validate(cfg)).toBe(
      'MONGODB_URI must enable TLS in production (mongodb+srv:// or ?tls=true / ?ssl=true)',
    );

    cfg = prodCfg();
    cfg.mongodbUri = 'mongodb+srv://user:pass@cluster.mongodb.net/?tlsInsecure=true';
    expect(validate(cfg)).toBe(
      'MONGODB_URI must not set tlsInsecure/tlsAllowInvalidCertificates/tlsAllowInvalidHostnames in production',
    );
  });

  test('mongodb_uri_is_validated_by_the_driver_offline', () => {
    const cfg = prodCfg();
    expect(validate(cfg)).toBeNull();
    for (const uri of [
      'mongodb://',
      'mongodb://db.internal:27017/?tls=notabool&tls=true',
      'mongodb://user:bad%zz@db.internal:27017/livemorph',
    ]) {
      cfg.mongodbUri = uri;
      expect(validate(cfg)).not.toBeNull();
    }
    cfg.mongodbUri = 'mongodb://db.internal:27017/livemorph?tls=true';
    expect(validate(cfg)).toBeNull();
  });

  test('production requires otp pepper and admin secret', () => {
    let cfg = prodCfg();
    delete process.env['OTP_PEPPER'];
    expect(validate(cfg)).toBe('OTP_PEPPER (>= 16 chars) is required in production');

    process.env['OTP_PEPPER'] = 'livemorph-dev-otp-pepper-not-for-production';
    expect(validate(cfg)).toBe('OTP_PEPPER must not be the shipped dev fallback in production');

    process.env['OTP_PEPPER'] = 'unit-test-pepper-0123456789';
    cfg = prodCfg();
    cfg.adminSecret = null;
    expect(validate(cfg)).toBe('ADMIN_SECRET (>= 16 chars) is required in production');
  });
});

describe('config helpers', () => {
  test('isProductionConfig fails closed for any unknown value', () => {
    const cfg = cfgWith(null, 'lucy-2.1');
    for (const env of ['development', ' dev ', 'LOCAL', 'test']) {
      cfg.rustEnv = env;
      expect(isProductionConfig(cfg)).toBe(false);
    }
    for (const env of ['production', 'staging', 'prod', '', 'Dev2']) {
      cfg.rustEnv = env;
      expect(isProductionConfig(cfg)).toBe(true);
    }
  });

  test('bindAddr joins host and port', () => {
    expect(bindAddr(cfgWith(null, 'lucy-2.1'))).toBe('127.0.0.1:3001');
  });

  test('configRevision falls back to the package version', () => {
    resetConfigRevisionForTests();
    delete process.env['CONFIG_REVISION'];
    expect(configRevision()).toBe(PACKAGE_VERSION);
    expect(PACKAGE_VERSION).toBe('1.0.0');

    process.env['CONFIG_REVISION'] = 'rev-42';
    resetConfigRevisionForTests();
    expect(configRevision()).toBe('rev-42');
    delete process.env['CONFIG_REVISION'];
    resetConfigRevisionForTests();
  });

  test('every config field maps to an env key', () => {
    const cfg = cfgWith(null, 'lucy-2.1');
    for (const field of Object.keys(cfg)) {
      expect(ENV_KEY_BY_FIELD[field as keyof Config]).toBeDefined();
    }
  });

  test('shipped defaults match the Rust default functions', () => {
    expect(CONFIG_DEFAULTS.decartDefaultModel).toBe('lucy-2.1');
    expect(CONFIG_DEFAULTS.rustEnv).toBe('production');
    expect(CONFIG_DEFAULTS.port).toBe(3874);
    expect(CONFIG_DEFAULTS.otpLength).toBe(8);
    expect(CONFIG_DEFAULTS.maxConcurrentSessions).toBe(1);
  });
});
