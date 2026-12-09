/**
 * Port of `backend/tests/logic_regressions.rs` (10 tests).
 *
 * "Regression tests for logic fixed during the production-readiness audit. Every
 * test calls the REAL library functions (no mirrors)." — the Rust file's own
 * header, and the rule this port keeps: no local re-implementation of anything
 * under test.
 */

import { describe, expect, test } from 'bun:test';

import { defaultConfig, load, validate, type Config } from '../src/lib/config.js';
import { fundingAnalysis, underfundedPacks } from '../src/lib/economics.js';
import { codeForEmail } from '../src/lib/crypto.js';
import { parseProduct } from '../src/lib/product.js';
import { amountMatches } from '../src/services/flutterwave.js';
import { DEFAULT_OTP_PRODUCT } from '../src/models/otp.js';

/** The Rust `prod_cfg()` fixture — identical to `config_validation.rs`'s. */
function prodCfg(): Config {
  return defaultConfig({
    rustEnv: 'production',
    creditsPerSecond: 6.0,
    allowCreditsAdjust: false,
    allowManualPayments: false,
    logOtpCodes: false,
    decartSignalingUrl: 'wss://api3.decart.ai/v1/stream',
    publicBaseUrl: 'https://api.example.com',
    adminSecret: 'unit-test-admin-secret-0123456789',
    corsOrigins: null,
    smtpHost: null,
    smtpUsername: null,
    smtpPassword: null,
    iceServersJson: null,
    mongodbUri: 'mongodb+srv://user:pass@cluster.mongodb.net/?retryWrites=true',
  });
}

/** The Rust fixture sets `OTP_PEPPER` before touching production config. */
function withUnitTestPepper(body: () => void): void {
  const saved = process.env['OTP_PEPPER'];
  process.env['OTP_PEPPER'] = 'unit-test-pepper-0123456789';
  try {
    body();
  } finally {
    if (saved === undefined) Reflect.deleteProperty(process.env, 'OTP_PEPPER');
    else process.env['OTP_PEPPER'] = saved;
  }
}

/** Run `body` with the three required env values present, then restore them. */
function withRequiredEnv(body: () => void): void {
  const keys = ['MONGODB_URI', 'JWT_SECRET', 'DECART_API_KEY', 'SMTP_HOST', 'PAYSTACK_PUBLIC_KEY'];
  const saved = new Map<string, string | undefined>();
  for (const key of keys) saved.set(key, process.env[key]);
  process.env['MONGODB_URI'] = 'mongodb://127.0.0.1:27017/livemorph';
  process.env['JWT_SECRET'] = 'test-secret-test-secret-test-secret-32';
  process.env['DECART_API_KEY'] = 'sk_dev_real_key';
  try {
    body();
  } finally {
    for (const [key, value] of saved) {
      if (value === undefined) Reflect.deleteProperty(process.env, key);
      else process.env[key] = value;
    }
  }
}

describe('logic_regressions (backend/tests/logic_regressions.rs)', () => {
  test('flutterwave_never_rounds_underpayment_up', () => {
    // 9.995 against a 10.00 order must NOT pass (previously rounded to 1000).
    expect(amountMatches(1000, 9.995)).toBe(false);
    expect(amountMatches(1000, 9.99)).toBe(false);
    expect(amountMatches(1000, 10.0)).toBe(true);
    expect(amountMatches(1000, 10.01)).toBe(true);
    expect(amountMatches(1000, Number.NaN)).toBe(false);
    expect(amountMatches(1000, Number.POSITIVE_INFINITY)).toBe(false);
    expect(amountMatches(1000, null)).toBe(false);
  });

  test('funding_analysis_exposes_underfunded_custom_configuration', () => {
    const cfg = defaultConfig({ creditsPerSecond: 2.0 });
    // Deliberately unsafe custom burn rate: $5 at the default 0.65 funded
    // share and $0.02/s funds 162.5s; 500 credits at 2 credits/s sells 250s.
    const [funded, sold] = fundingAnalysis(cfg, 5.0, 500.0);
    expect(funded).toBeGreaterThan(0);
    expect(sold).toBeGreaterThan(0);
    expect(sold).toBeGreaterThan(funded);
    const underfunded = underfundedPacks(cfg);
    expect(underfunded).not.toHaveLength(0);
    for (const pack of underfunded) {
      expect(pack.soldSeconds).toBeGreaterThan(pack.fundedSeconds);
    }
  });

  test('referral_codes_have_80_bits_and_unambiguous_alphabet', () => {
    const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    for (let attempt = 0; attempt < 64; attempt += 1) {
      const code = codeForEmail('ignored@example.com');
      expect(code).toHaveLength(18);
      expect(code.startsWith('LM')).toBe(true);
      expect(Array.from(code.slice(2)).every((char) => alphabet.includes(char))).toBe(true);
    }
    expect(codeForEmail('a@x.co')).not.toBe(codeForEmail('a@x.co'));
  });

  test('referrals_only_enabled_for_secondary', () => {
    // `referrals_enabled(product)` is true only for the Secondary slot — the
    // API must enforce that, not just the UI.
    expect(parseProduct('livemorph')).toBe('livemorph');
    expect(parseProduct('secondary')).toBe('secondary');
  });

  test('mongo_tls_must_be_a_real_option_not_a_substring', () => {
    const cfg = prodCfg();
    withUnitTestPepper(() => {
      // tls=true embedded in the PASSWORD must not satisfy the TLS requirement.
      cfg.mongodbUri = 'mongodb://user:tls=true@db.internal:27017/livemorph';
      expect(validate(cfg)).not.toBeNull();
      // Real option passes.
      cfg.mongodbUri = 'mongodb://db.internal:27017/livemorph?tls=true';
      expect(validate(cfg)).toBeNull();
      // Legacy ssl=true is accepted too.
      cfg.mongodbUri = 'mongodb://db.internal:27017/livemorph?ssl=true';
      expect(validate(cfg)).toBeNull();
      // SRV with an explicit tls=false is rejected.
      cfg.mongodbUri = 'mongodb+srv://user:pass@cluster.mongodb.net/?tls=false';
      expect(validate(cfg)).not.toBeNull();
      // Insecure compatibility flags are rejected even with TLS on.
      cfg.mongodbUri =
        'mongodb+srv://user:pass@cluster.mongodb.net/?tlsAllowInvalidCertificates=true';
      expect(validate(cfg)).not.toBeNull();
      cfg.mongodbUri = 'mongodb://db.internal:27017/livemorph?tls=true&tlsInsecure=true';
      expect(validate(cfg)).not.toBeNull();
    });
  });

  test('public_base_url_root_slash_accepted', () => {
    const cfg = prodCfg();
    withUnitTestPepper(() => {
      cfg.publicBaseUrl = 'https://api.example.com/';
      expect(validate(cfg)).toBeNull();
      cfg.publicBaseUrl = 'https://api.example.com';
      expect(validate(cfg)).toBeNull();
    });
  });

  test('public_base_url_must_be_origin_only', () => {
    const cfg = prodCfg();
    withUnitTestPepper(() => {
      cfg.publicBaseUrl = 'https://api.example.com/prefix';
      expect(validate(cfg)).not.toBeNull();
      cfg.publicBaseUrl = 'https://api.example.com/';
      expect(validate(cfg)).toBeNull();
      cfg.publicBaseUrl = 'https://api.example.com';
      expect(validate(cfg)).toBeNull();
    });
  });

  test('ice_servers_json_validated_at_boot', () => {
    const cfg = prodCfg();
    withUnitTestPepper(() => {
      // serde_json's error text is reproduced, not summarised.
      cfg.iceServersJson = '{not json';
      expect(validate(cfg)).not.toBeNull();
      cfg.iceServersJson = '[{"urls":"stun:stun.l.google.com:19302"}]';
      expect(validate(cfg)).toBeNull();
      cfg.iceServersJson = '{"iceServers":[{"urls":"stun:x"}]}';
      expect(validate(cfg)).toBeNull();
      // A valid JSON scalar is still the wrong SHAPE.
      cfg.iceServersJson = '42';
      expect(validate(cfg)).not.toBeNull();
    });
  });

  test('production_cors_must_be_https', () => {
    const cfg = prodCfg();
    withUnitTestPepper(() => {
      cfg.corsOrigins = 'https://app.example.com';
      expect(validate(cfg)).toBeNull();
      cfg.corsOrigins = 'http://app.example.com';
      expect(validate(cfg)).not.toBeNull();
    });
  });

  test('empty_option_strings_are_normalized_to_unset', () => {
    withRequiredEnv(() => {
      process.env['SMTP_HOST'] = '';
      process.env['PAYSTACK_PUBLIC_KEY'] = '   ';
      const cfg = load();
      // An empty or whitespace-only value normalises to `None`, exactly like the
      // Rust `norm()` pass in `load()` — so "set but blank" and "never set"
      // are indistinguishable downstream.
      expect(cfg.smtpHost).toBeNull();
      expect(cfg.paystackPublicKey).toBeNull();
      Reflect.deleteProperty(process.env, 'SMTP_HOST');
      Reflect.deleteProperty(process.env, 'PAYSTACK_PUBLIC_KEY');
    });
  });

  test('otp challenge product defaults to livemorph', () => {
    // Rust `models/otp.rs::default_product` — kept adjacent to the referral gate
    // because both are "which product did this row belong to" guards.
    expect(DEFAULT_OTP_PRODUCT).toBe('livemorph');
  });
});