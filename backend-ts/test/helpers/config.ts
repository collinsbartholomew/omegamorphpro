/**
 * Shared test fixture for `Config`.
 *
 * The Rust tests call `Config::from_env().expect("test env loads")` and then
 * mutate the fields they care about. There is no equivalent process-wide
 * environment in a test, so every test uses `defaultConfig()` from
 * `src/lib/config.ts`, which returns all 58 fields at their Rust defaults.
 */

import { defaultConfig, type Config } from '../../src/lib/config.js';

/** `Config::from_env()` in the Rust test environment, then a mutation. */
export function testConfig(overrides: Partial<Config> = {}): Config {
  return defaultConfig(overrides);
}

/**
 * The Rust `test_cfg()` fixture used by the JWT tests: a 32-char secret, and
 * `rustEnv` left at the non-production default so `is_production_config()` is
 * false.
 */
export function jwtTestConfig(overrides: Partial<Config> = {}): Config {
  const cfg = defaultConfig(overrides);
  cfg.jwtSecret = overrides.jwtSecret ?? 'test-secret-test-secret-test-secret-32';
  return cfg;
}