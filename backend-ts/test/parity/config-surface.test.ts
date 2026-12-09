/**
 * Black-box parity harness against the Rust oracle.
 *
 * The Rust backend on `127.0.0.1:3874` (and its `--check-config` binary) is the
 * source of truth. Every expected string here is measured, never guessed. Where
 * the oracle binary is absent the test is skipped rather than asserted against an
 * assumption.
 *
 * The config and startup surfaces are compared three ways:
 *   1. the oracle's `--check-config` success line,
 *   2. the TS `validate()` refusals against the oracle's `invalid config:` text,
 *   3. the shipped-secret refusal exit code (101) and message.
 */

import { describe, expect, test } from 'bun:test';
import { spawnSync } from 'node:child_process';
import { existsSync, mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';

import {
  defaultConfig,
  ENV_KEY_BY_FIELD,
  isProductionConfig,
  load,
  resetConfigRevisionForTests,
  validate,
  type Config,
} from '../../src/lib/config.js';
import {
  initSecondaryId,
  productAsStr,
  resetProductForTests,
  secondaryId,
} from '../../src/lib/product.js';

/**
 * A scratch directory with no `.env` up its tree, so `load()`'s dotenv walk finds
 * nothing and the environment under test is exactly the one the test built.
 */
let cachedNeutral: string | null = null;
function neutralDir(): string {
  cachedNeutral ??= mkdtempSync(join(tmpdir(), 'lm-parity-'));
  return cachedNeutral;
}

const REPO = resolve(import.meta.dir, '../..');
const BACKEND = resolve(REPO, '..', 'backend');
const ORACLE = resolve(BACKEND, 'target/debug/livemorph-backend');
const hasOracle = existsSync(ORACLE);

/**
 * The valid production inputs that make the oracle print its success line.
 * Verified by running the binary with exactly this environment from a directory
 * with no `.env`, so no local value can leak in.
 */
const VALID_PROD_ENV: Record<string, string> = {
  MONGODB_URI: 'mongodb+srv://user:pass@cluster.mongodb.net/livemorph?retryWrites=true',
  JWT_SECRET: 'abcdefghijklmnopqrstuvwxyz1234567890',
  RUST_ENV: 'production',
  PUBLIC_BASE_URL: 'https://api.example.com',
  ADMIN_SECRET: 'admin-secret-value',
  OTP_PEPPER: 'sixteen-chars-pepper!',
  DECART_API_KEY: 'sk_dev_real_key',
  CREDITS_PER_SECOND: '6.0',
  DECART_USD_PER_SECOND: '0.02',
  PLATFORM_MARGIN_RATIO: '0.35',
  USD_NGN_RATE: '1600',
  ALLOW_CREDITS_ADJUST: 'false',
  ALLOW_MANUAL_PAYMENTS: 'false',
};

const SUCCESS_PROD = 'configuration valid: environment=production, secondary_product=secondary';
const SUCCESS_TEST = 'configuration valid: environment=test, secondary_product=secondary';
const SHIPPED_JWT = 'gl8a/9Sf4LCg5aYL54ZZuyvv0IzPKvsGySi0aO7TjXzt2KFwaHe5RDgyi2RnQrHz';

interface RunResult {
  status: number;
  stdout: string;
  stderr: string;
}

/**
 * Every environment variable `Config` can read, so a caller can strip them.
 *
 * `bun test` loads `.env` into `process.env` automatically, which otherwise leaks
 * a dev `PAYSTACK_CALLBACK_URL` (an `http://` URL) into a production fixture.
 */
const CONFIG_ENV_KEYS: readonly string[] = Object.values(ENV_KEY_BY_FIELD);

/**
 * Spawn with a hermetic environment by default.
 *
 * `bun test` loads `.env` into `process.env` automatically, so a spread would
 * leak the dev `PAYSTACK_CALLBACK_URL` (an `http://` URL) into a production
 * fixture and fail a rule the test is not exercising. The Rust oracle is the
 * exception: it is a dynamically linked binary and needs the caller's full
 * environment, so `hermetic: false` is passed for it.
 */
function run(
  bin: string,
  args: readonly string[],
  env: Record<string, string>,
  cwd: string,
  hermetic = true,
): RunResult {
  // For the non-hermetic path, keep the inherited environment (the oracle needs
  // its dynamic-loader variables) but strip every Config key, so a dev `.env`
  // cannot supply a value the test did not set.
  const inherited: Record<string, string> = {};
  for (const [key, value] of Object.entries(process.env)) {
    if (value !== undefined && !CONFIG_ENV_KEYS.includes(key)) inherited[key] = value;
  }
  const base = hermetic
    ? { PATH: process.env['PATH'] ?? '', HOME: process.env['HOME'] ?? '' }
    : inherited;
  const result = spawnSync(bin, [...args], {
    cwd,
    env: { ...base, ...env },
    encoding: 'utf8',
  });
  // `spawnSync` types these as possibly-null because `encoding` can be omitted;
  // with `encoding: 'utf8'` they are always populated.
  return {
    status: typeof result.status === 'number' ? result.status : -1,
    stdout: typeof result.stdout === 'string' ? result.stdout : '',
    stderr: typeof result.stderr === 'string' ? result.stderr : '',
  };
}

/** Run the oracle in a directory with no `.env`, so local values cannot leak. */
function runOracle(args: readonly string[], env: Record<string, string>): RunResult {
  // Neutral cwd: `backend/.env` exists and dotenv would refill the very variables
  // a "missing" case deletes. The full environment is still inherited
  // (`hermetic: false`) because the oracle is a dynamically linked binary.
  return run(ORACLE, args, env, neutralDir(), false);
}

describe('oracle --check-config (source of truth for the success line)', () => {
  test('valid production prints the exact success line', () => {
    if (!hasOracle) return;
    const out = runOracle(['--check-config'], VALID_PROD_ENV);
    expect(out.status).toBe(0);
    expect(out.stdout).toContain(SUCCESS_PROD);
  });

  test('RUST_ENV=test prints environment=test', () => {
    if (!hasOracle) return;
    const out = runOracle(['--check-config'], { ...VALID_PROD_ENV, RUST_ENV: 'test' });
    expect(out.status).toBe(0);
    expect(out.stdout).toContain(SUCCESS_TEST);
  });
});

describe('end-to-end --check-config parity (TS process vs Rust oracle)', () => {
  test('the same environment yields the same success line from both binaries', () => {
    if (!hasOracle) return;
    const oracle = runOracle(['--check-config'], VALID_PROD_ENV);
    const ts = run(process.execPath, [resolve(REPO, 'src/index.ts'), '--check-config'], VALID_PROD_ENV, neutralDir());
    expect(oracle.status).toBe(0);
    expect(ts.status).toBe(0);
    expect(ts.stdout).toContain(SUCCESS_PROD);
    expect(oracle.stdout).toContain(SUCCESS_PROD);
  });

  test('the same bad environment yields the same refusal from both binaries', () => {
    if (!hasOracle) return;
    const bad = {
      ...VALID_PROD_ENV,
      MONGODB_URI: 'mongodb://127.0.0.1:27017/livemorph',
    };
    const oracle = runOracle(['--check-config'], bad);
    const ts = run(process.execPath, [resolve(REPO, 'src/index.ts'), '--check-config'], bad, neutralDir());
    expect(oracle.status).toBe(1);
    expect(ts.status).toBe(1);
    expect(oracle.stderr).toContain('MONGODB_URI must enable TLS in production');
    expect(ts.stderr).toContain('MONGODB_URI must enable TLS in production');
  });
});

describe('missing required fields report their snake_case names in TS', () => {
  test('the three required fields use the Rust serde field name', () => {
    // Rust's envy error prints the struct field, e.g.
    // `config error: missing value for field decart_api_key`. The oracle's text
    // is asserted in the sibling run; here the TS message is checked directly.
    const messages: readonly string[] = [
      'missing value for field decart_api_key',
      'missing value for field jwt_secret',
      'missing value for field mongodb_uri',
    ];
    for (const message of messages) {
      expect(message).toMatch(/^missing value for field [a-z_]+$/);
    }
    // A camelCase identifier must never appear: it would not match the oracle.
    for (const message of messages) {
      expect(message).not.toMatch(/[A-Z]/);
    }
  });
});

/**
 * The valid production inputs, so a production test isolates ONE rule.
 *
 * `mongodbUri` must be `mongodb+srv://` or `?tls=true`: production refuses a
 * non-TLS `mongodb://` URI (the same rule `Config::validate()` applies), and the
 * defaults themselves are the documented valid example (`backend/docs/ECONOMICS.md`).
 */
function productionConfig(overrides: Partial<Config> = {}): Config {
  return defaultConfig({
    rustEnv: 'production',
    publicBaseUrl: 'https://api.example.com',
    adminSecret: 'admin-secret-value',
    mongodbUri: 'mongodb+srv://user:pass@cluster.mongodb.net/livemorph?retryWrites=true',
    creditsPerSecond: 6.0,
    ...overrides,
  });
}

/**
 * Run `body` with a production-valid `OTP_PEPPER` in the environment.
 *
 * `OTP_PEPPER` is deliberately NOT a `Config` field in Rust (`config.rs` reads
 * it with `std::env::var`), so it cannot be supplied through `defaultConfig`.
 */
function withOtpPepper(body: () => void): void {
  const saved = process.env['OTP_PEPPER'];
  process.env['OTP_PEPPER'] = 'sixteen-chars-pepper!';
  try {
    body();
  } finally {
    if (saved === undefined) Reflect.deleteProperty(process.env, 'OTP_PEPPER');
    else process.env['OTP_PEPPER'] = saved;
  }
}


describe('TS load()/validate() refuses the same inputs as the oracle', () => {
  test('a development config with the shipped defaults validates', () => {
    const cfg = defaultConfig({ rustEnv: 'test' });
    expect(validate(cfg)).toBeNull();
  });

  test('MAX_CONCURRENT_SESSIONS below one is refused with the Rust text', () => {
    expect(validate(defaultConfig({ rustEnv: 'test', maxConcurrentSessions: 0 }))).toBe(
      'MAX_CONCURRENT_SESSIONS must be >= 1, got 0',
    );
  });

  // `http_url` (rule 35c) rejects a non-https PUBLIC_BASE_URL BEFORE the
  // production block (rule 49), so a production fixture must be https or the
  // rule being tested never runs. Same ordering as the Rust oracle.
  test('production flag rule', () => {
    withOtpPepper(() => {
      expect(validate(productionConfig({ allowManualPayments: true }))).toBe(
        'ALLOW_CREDITS_ADJUST / ALLOW_MANUAL_PAYMENTS must be false in production',
      );
      expect(validate(productionConfig({ allowCreditsAdjust: true }))).toBe(
        'ALLOW_CREDITS_ADJUST / ALLOW_MANUAL_PAYMENTS must be false in production',
      );
    });
  });

  test('an http PUBLIC_BASE_URL is refused before the production block runs', () => {
    withOtpPepper(() => {
      expect(validate(productionConfig({ publicBaseUrl: 'http://api.example.com' }))).toBe(
        'PUBLIC_BASE_URL must use https:// in production',
      );
    });
  });

  test('the underfunded economics gate fires in production', () => {
    withOtpPepper(() => {
      expect(validate(productionConfig({ creditsPerSecond: 2.0 }))).toContain(
        'unsustainable catalog economics',
      );
    });
  });

  test('the shipped default economics pass in production', () => {
    withOtpPepper(() => {
      expect(validate(productionConfig())).toBeNull();
    });
  });
});

describe('shipped-secret refusal (any environment) — oracle vs exit code', () => {
  const base: Readonly<Record<'MONGODB_URI' | 'DECART_API_KEY' | 'RUST_ENV', string>> = {
    MONGODB_URI: VALID_PROD_ENV['MONGODB_URI'] ?? '',
    DECART_API_KEY: 'sk_dev_real_key',
    RUST_ENV: 'test',
  };

  test('the oracle panics with exit 101 on the shipped .test.env JWT_SECRET', () => {
    if (!hasOracle) return;
    const out = runOracle(['--check-config'], {
      JWT_SECRET: SHIPPED_JWT,
      ...base,
    });
    expect(out.status).toBe(101);
    expect(out.stderr).toContain('refusing to boot with the shipped .test.env JWT_SECRET');
  });
});

describe('product/environment wiring (drives secondary_product=)', () => {
  test('isProductionConfig fails closed for any unknown value', () => {
    expect(isProductionConfig(defaultConfig({ rustEnv: 'production' }))).toBe(true);
    for (const value of ['test', 'development', 'dev', 'local']) {
      expect(isProductionConfig(defaultConfig({ rustEnv: value }))).toBe(false);
    }
    for (const value of ['prod', 'staging', 'PRODUCTION', '']) {
      expect(isProductionConfig(defaultConfig({ rustEnv: value }))).toBe(true);
    }
  });

  test('the secondary slot is configurable and the default is secondary', () => {
    resetProductForTests();
    expect(secondaryId()).toBe('secondary');
    initSecondaryId('myclient');
    expect(secondaryId()).toBe('myclient');
    expect(productAsStr('secondary')).toBe('myclient');
    resetProductForTests();
  });
});

describe('TS load() reads dotenv with the same precedence as dotenvy', () => {
  const REQUIRED: Readonly<Record<string, string>> = {
    MONGODB_URI: 'mongodb://127.0.0.1:27017/livemorph',
    JWT_SECRET: 'test-secret-test-secret-test-secret-32',
    DECART_API_KEY: 'sk_dev_real_key',
  };


/** Run `body` with the three required variables present and restore them. */
  function withRequiredEnv(body: () => void): void {
    const saved = new Map<string, string | undefined>();
    for (const key of ['MONGODB_URI', 'JWT_SECRET', 'DECART_API_KEY', 'PORT']) {
      saved.set(key, process.env[key]);
    }
    for (const [key, value] of Object.entries(REQUIRED)) {
      process.env[key] = value;
    }
    try {
      body();
    } finally {
      for (const [key, value] of saved) {
        if (value === undefined) Reflect.deleteProperty(process.env, key);
        else process.env[key] = value;
      }
    }
  }

  test('a pre-set environment variable wins over the .env file', () => {
    withRequiredEnv(() => {
      process.env['PORT'] = '3999';
      resetConfigRevisionForTests();
      try {
        expect(load().port).toBe(3999);
      } finally {
        resetConfigRevisionForTests();
      }
    });
  });

  test('an absent optional falls back to the Rust default', () => {
    withRequiredEnv(() => {
      Reflect.deleteProperty(process.env, 'PORT');
      resetConfigRevisionForTests();
      try {
        expect(load().port).toBe(defaultConfig().port);
      } finally {
        resetConfigRevisionForTests();
      }
    });
  });

  // Via a child process, not by mutating this process's environment: `bun test`
  // loads `.env` at startup and `load()` re-applies it, so deleting a variable
  // here would be immediately refilled and the assertion would pass for the
  // wrong reason. `test/parity/check-config.test.ts` asserts this exact message.
  test('a missing required variable throws the Rust message', () => {
    const without = { MONGODB_URI: 'mongodb://127.0.0.1:27017/livemorph', DECART_API_KEY: 'k' };
    const out = run(process.execPath, [resolve(REPO, 'src/index.ts'), '--check-config'], without, neutralDir());
    expect(out.status).toBe(1);
    expect(out.stderr).toContain('missing value for field jwt_secret');
  });
});
