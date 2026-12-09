/**
 * Port of `backend/tests/config_validation.rs` (6 tests).
 *
 * These are the pure-configuration and pure-economics contracts: the driver's
 * offline Mongo URI validation, the shipped-default economics, and the production
 * gate that refuses an underfunded catalog before any database is contacted.
 *
 * The `prod_cfg()` fixture is the Rust `base_cfg()` + explicit production fields.
 * `OTP_PEPPER` is deliberately absent (a bare env var, not a Config field), and
 * the one test that needs it sets it exactly as the Rust fixture does.
 */

import { describe, expect, test } from 'bun:test';

import {
  defaultConfig,
  validate,
  type Config,
} from '../src/lib/config.js';
import {
  fundingAnalysis,
  underfundedPacks,
} from '../src/lib/economics.js';
import {
  ACTIVATION_PLANS,
  CREDIT_PLANS,
  TOKEN_PACKAGE_CATALOG,
  tokenPackageByKey,
} from '../src/lib/plans.js';
import { validateMongoConnectionString } from '../src/lib/mongo-uri.js';
import { tokenPackageCatalog } from '../src/models/payment.js';

/** The Rust `base_cfg()` fixture: three env values, everything else default. */
function baseCfg(): Config {
  return defaultConfig({
    mongodbUri: 'mongodb://127.0.0.1:27017',
    jwtSecret: 'config-validation-secret-not-for-production-0123456789',
    decartApiKey: 'not-used',
    rustEnv: 'test',
  });
}

/** The Rust `prod_cfg()` fixture: a valid production config. */
function prodCfg(): Config {
  const cfg = baseCfg();
  cfg.rustEnv = 'production';
  cfg.allowCreditsAdjust = false;
  cfg.allowManualPayments = false;
  cfg.logOtpCodes = false;
  cfg.decartSignalingUrl = 'wss://api3.decart.ai/v1/stream';
  cfg.publicBaseUrl = 'https://api.example.com';
  cfg.adminSecret = 'unit-test-admin-secret-0123456789';
  cfg.corsOrigins = null;
  cfg.smtpHost = null;
  cfg.smtpUsername = null;
  cfg.smtpPassword = null;
  cfg.iceServersJson = null;
  cfg.mongodbUri = 'mongodb+srv://user:pass@cluster.mongodb.net/?retryWrites=true';
  return cfg;
}

/** `std::env::set_var("OTP_PEPPER", …)` — the Rust fixture's exact call. */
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

describe('config_validation (backend/tests/config_validation.rs)', () => {
  test('mongodb_uri_is_validated_by_the_driver_offline', () => {
    const cfg = prodCfg();
    withUnitTestPepper(() => {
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
  });

  test('the three malformed URIs fail with the driver text', () => {
    // The driver's own parser, offline — no network, no server.
    // `validateMongoConnectionString` returns void, so the call is wrapped in a
    // block-bodied arrow rather than an arrow that returns the void.
    const rejects = (uri: string, pattern: RegExp): void => {
      expect(() => {
        validateMongoConnectionString(uri);
      }).toThrow(pattern);
    };
    rejects('mongodb://', /hostname cannot be empty/);
    rejects('mongodb://db.internal:27017/?tls=notabool&tls=true', /must be a boolean/);
    rejects('mongodb://user:bad%zz@db.internal:27017/livemorph', /unescaped %/);
    expect(() => {
      validateMongoConnectionString('mongodb://db.internal:27017/livemorph?tls=true');
    }).not.toThrow();
  });

  test('shipped_default_economics_cover_every_catalog_entry', () => {
    const cfg = baseCfg();
    expect(cfg.creditsPerSecond).toBe(6.0);
    expect(TOKEN_PACKAGE_CATALOG).toHaveLength(4);
    // The same catalog, reached through the serde model — one source of values.
    expect(tokenPackageCatalog()).toHaveLength(4);
    expect(ACTIVATION_PLANS).toHaveLength(3);
    expect(CREDIT_PLANS).toHaveLength(5);
    expect(underfundedPacks(cfg)).toEqual([]);
  });

  test('the limiting token pack retains headroom', () => {
    const cfg = baseCfg();
    const stage = tokenPackageByKey('pro');
    expect(stage).not.toBeNull();
    if (stage === null) return;
    const ngnRevenue = stage.price_ngn_kobo / (cfg.usdNgnRate * 100.0);
    const [funded, sold] = fundingAnalysis(cfg, ngnRevenue, stage.credits);
    expect(funded).toBeGreaterThan(sold);
    expect(Math.abs(sold - 1_333.333_333_333)).toBeLessThan(1e-6);
  });

  test('production_rejects_underfunded_economics_before_any_db_work', () => {
    const cfg = prodCfg();
    cfg.creditsPerSecond = 2.0;
    withUnitTestPepper(() => {
      const error = validate(cfg);
      expect(error).not.toBeNull();
      if (error === null) return;
      expect(error).toContain('unsustainable catalog economics');
      expect(error).toContain('token-pack:pro');
      expect(error).toContain('credit-plan:elite');
      expect(error).toContain('CREDITS_PER_SECOND');
      expect(error).toContain('DECART_USD_PER_SECOND');
      expect(error).toContain('backend/docs/ECONOMICS.md');
    });
  });

  test('documented_production_example_is_valid', () => {
    const cfg = prodCfg();
    expect(cfg.creditsPerSecond).toBe(6.0);
    expect(cfg.decartUsdPerSecond).toBe(0.02);
    expect(cfg.platformMarginRatio).toBe(0.35);
    expect(cfg.usdNgnRate).toBe(1600.0);
    withUnitTestPepper(() => {
      expect(validate(cfg)).toBeNull();
    });
  });

  test('fixed_ngn_revenue_is_part_of_the_production_guard', () => {
    const cfg = prodCfg();
    // 5.7 is sustainable against Stage's USD list revenue but not its smaller
    // fixed-kobo revenue. Checking only price_usd would miss this shortfall.
    cfg.creditsPerSecond = 5.7;
    const underfunded = underfundedPacks(cfg);
    expect(underfunded).toHaveLength(1);
    expect(underfunded[0]?.name).toBe('token-pack:pro');
    withUnitTestPepper(() => {
      const error = validate(cfg);
      expect(error).not.toBeNull();
      expect(error).toContain('token-pack:pro');
    });
  });

  test('unsafe_development_values_remain_diagnostic_not_a_production_bypass', () => {
    const cfg = baseCfg();
    cfg.creditsPerSecond = 2.0;
    expect(underfundedPacks(cfg)).not.toHaveLength(0);
    expect(validate(cfg)).toBeNull();
    cfg.rustEnv = 'production';
    withUnitTestPepper(() => {
      expect(validate(cfg)).not.toBeNull();
    });
  });
});
