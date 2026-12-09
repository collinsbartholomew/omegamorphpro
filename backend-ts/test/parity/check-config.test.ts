/**
 * Port of `backend/scripts/check-config.sh`.
 *
 * The Rust script takes a profile (`release`|`debug`), builds that binary, then
 * `exec`s it with `--check-config`. There is nothing to build here (the TS tree is
 * compiled by `bun run build`), so this port runs the equivalent entry point —
 * `node dist/index.js --check-config` against the same environment — and asserts
 * the oracle and the TS service agree on success, refusal text, and exit status.
 */

import { describe, expect, test } from 'bun:test';
import { existsSync, mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { spawnSync } from 'node:child_process';

import { defaultConfig, validate, type Config } from '../../src/lib/config.js';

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

/** The documented valid production inputs (`backend/docs/ECONOMICS.md`). */
const VALID_PROD: Record<string, string> = {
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

interface Outcome {
  readonly status: number;
  readonly stdout: string;
  readonly stderr: string;
}

function spawn(bin: string, args: readonly string[], env: Record<string, string>, cwd: string): Outcome {
  // HERMETIC. `bun test` loads `.env` into `process.env` automatically, so a
  // spread would leak the dev PAYSTACK_CALLBACK_URL (an `http://` URL) into a
  // production fixture and fail a rule the test is not exercising. Only PATH and
  // HOME are inherited, then the caller's own environment is applied.
  const result = spawnSync(bin, [...args], {
    cwd,
    env: { PATH: process.env['PATH'] ?? '', HOME: process.env['HOME'] ?? '', ...env },
    encoding: 'utf8',
  });
  return {
    status: typeof result.status === 'number' ? result.status : -1,
    stdout: typeof result.stdout === 'string' ? result.stdout : '',
    stderr: typeof result.stderr === 'string' ? result.stderr : '',
  };
}

/** The TS entry point, the way `check-config.sh` execs the Rust binary. */
function checkTs(env: Record<string, string>): Outcome {
  // A neutral cwd: `backend-ts/.env` exists for local dev, and dotenv would
  // supply JWT_SECRET/DECART_API_KEY and silently make the "missing" cases pass.
  return spawn(process.execPath, [resolve(REPO, 'src/index.ts'), '--check-config'], env, neutralDir());
}

/**
 * The Rust oracle, from a directory with no `.env` anywhere up the tree.
 *
 * dotenv walks CWD's ancestors, and `backend/.env` supplies JWT_SECRET, so
 * running the oracle from `BACKEND` means a deliberately-missing variable is
 * silently refilled and the refusal path can never be compared. A fresh temp
 * directory removes that confound for every case, valid or invalid.
 */
function checkOracle(env: Record<string, string>): Outcome {
  const neutral = mkdtempSync(join(tmpdir(), 'lm-oracle-'));
  return spawn(ORACLE, ['--check-config'], env, neutral);
}

/**
 * `OTP_PEPPER` is a bare environment variable, not a `Config` field, so a
 * production `validate()` call needs it in `process.env` at RUN time. Registering
 * a `describe` is not enough: collection and execution are separate phases, which
 * is exactly the bug the first version of this file had.
 */
function withPepper(body: () => void): void {
  const saved = process.env['OTP_PEPPER'];
  process.env['OTP_PEPPER'] = 'sixteen-chars-pepper!';
  try {
    body();
  } finally {
    if (saved === undefined) Reflect.deleteProperty(process.env, 'OTP_PEPPER');
    else process.env['OTP_PEPPER'] = saved;
  }
}

/** A production fixture, so a single rule can be isolated from the rest. */
function prod(overrides: Partial<Config> = {}): Config {
  return defaultConfig({
    rustEnv: 'production',
    publicBaseUrl: 'https://api.example.com',
    adminSecret: 'admin-secret-value',
    mongodbUri: 'mongodb+srv://user:pass@cluster.mongodb.net/livemorph?retryWrites=true',
    creditsPerSecond: 6.0,
    ...overrides,
  });
}

describe('check-config.sh: the TS service prints the oracle line', () => {
  test('a valid production config is accepted by both', () => {
    const ts = checkTs(VALID_PROD);
    expect(ts.status).toBe(0);
    expect(ts.stdout).toContain(
      'configuration valid: environment=production, secondary_product=secondary',
    );

    if (hasOracle) {
      const oracle = checkOracle(VALID_PROD);
      expect(oracle.status).toBe(0);
      expect(oracle.stdout).toContain(
        'configuration valid: environment=production, secondary_product=secondary',
      );
    }
  });

  test('RUST_ENV=test yields environment=test', () => {
    const ts = checkTs({ ...VALID_PROD, RUST_ENV: 'test' });
    expect(ts.status).toBe(0);
    expect(ts.stdout).toContain(
      'configuration valid: environment=test, secondary_product=secondary',
    );
  });

  test('a missing required field is the same message in both', () => {
    const withoutJwt: Record<string, string> = { ...VALID_PROD };
    Reflect.deleteProperty(withoutJwt, 'JWT_SECRET');
    const ts = checkTs(withoutJwt);
    expect(ts.status).toBe(1);
    // A MISSING field is a `Config::load()` error, not a `validate()` error: Rust
    // prints `config error: …` and the dotenv hint, then `Error: …`.
    expect(ts.stderr).toContain('config error: missing value for field jwt_secret');
    expect(ts.stderr).toContain('Copy .env.example → .env and fill required values.');
    expect(ts.stderr).toContain('Error: missing value for field jwt_secret');
    if (hasOracle) {
      const oracle = checkOracle(withoutJwt);
      expect(oracle.status).toBe(1);
      expect(oracle.stderr).toContain('config error: missing value for field jwt_secret');
      expect(oracle.stderr).toContain('Copy .env.example → .env and fill required values.');
    }
  });

  test('a non-TLS production Mongo URI is refused identically', () => {
    const bad = { ...VALID_PROD, MONGODB_URI: 'mongodb://db.internal:27017/livemorph' };
    const ts = checkTs(bad);
    expect(ts.status).toBe(1);
    expect(ts.stderr).toContain('MONGODB_URI must enable TLS in production');
    if (hasOracle) {
      const oracle = checkOracle(bad);
      expect(oracle.status).toBe(1);
      expect(oracle.stderr).toContain('MONGODB_URI must enable TLS in production');
    }
  });

  test('the port never needs a running Mongo to validate config', () => {
    // `--check-config` returns before the DB step, so a config check is safe on a
    // machine with no mongod. The same is true here.
    const bare = {
      JWT_SECRET: 'x'.repeat(32),
      MONGODB_URI: 'mongodb://127.0.0.1:27017/nope',
      DECART_API_KEY: 'k',
    };
    const ts = checkTs(bare);
    expect([0, 1]).toContain(ts.status);
    expect(ts.stdout + ts.stderr).not.toContain('ECONNREFUSED');
  });
});

describe('check-config.sh: the validate() rules it exercises', () => {
  test('the shipped default economics pass in production', () => {
    withPepper(() => {
      expect(validate(prod())).toBeNull();
    });
  });

  test('MAX_CONCURRENT_SESSIONS below one is refused', () => {
    withPepper(() => {
      expect(validate(prod({ maxConcurrentSessions: 0 }))).toBe(
        'MAX_CONCURRENT_SESSIONS must be >= 1, got 0',
      );
    });
  });

  test('an empty HOST is refused', () => {
    expect(validate(defaultConfig({ rustEnv: 'test', host: '' }))).not.toBeNull();
  });

  test('a port of zero is refused', () => {
    expect(validate(defaultConfig({ rustEnv: 'test', port: 0 }))).not.toBeNull();
  });

  test('a duplicate database name is refused', () => {
    expect(
      validate(defaultConfig({ rustEnv: 'test', mongodbDbSecondary: 'livemorph' })),
    ).not.toBeNull();
  });

  test('a secondary wire id of "livemorph" is refused', () => {
    expect(
      validate(defaultConfig({ rustEnv: 'test', secondaryProductId: 'livemorph' })),
    ).not.toBeNull();
  });
});