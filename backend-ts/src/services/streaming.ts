/**
 * Streaming availability — shared by both products.
 *
 * Port of `backend/src/services/streaming.rs` (45 lines).
 *
 * Availability reflects operator-controlled flags and provider readiness rather
 * than a hardcoded `true`. The dashboard banner in both Qt clients is driven by
 * GET /api/v1/settings/streaming-availability (owned by `impl-commerce`); the
 * operator kill switch below is the same one the REST and realtime handshakes
 * read, so "unavailable" cannot be bypassed by opening a WS directly.
 */

import type { Config } from '../lib/config.js';

/**
 * Operator kill switch (`services/streaming.rs:9-13`).
 *
 * `STREAMING_UNAVAILABLE` is read on **every** call, exactly like the Rust
 * `std::env::var` read: a deployment can flip the flag under a running process
 * without a restart. Only `"1"` (exact) or a case-insensitive `"true"` enable
 * it; every other value leaves streaming enabled.
 */
export function streamingDisabledByOperator(): boolean {
  const raw = process.env['STREAMING_UNAVAILABLE'];
  if (raw === undefined) return false;
  return raw === '1' || raw.toLowerCase() === 'true';
}

/**
 * `streaming_available` — returns `(available, reason)` as a tuple.
 *
 * In production the Decart engine key is required; without it sessions cannot
 * run, so that is surfaced as unavailable instead of failing silently. The
 * check uses the validated config value, not a second raw env read
 * (`services/streaming.rs:26`), and a `your-` placeholder key counts as
 * unconfigured — that is what `.env.example` ships.
 */
export function streamingAvailable(cfg: Config): readonly [boolean, string | null] {
  if (streamingDisabledByOperator()) {
    return [false, 'Streaming is unavailable at the moment. Please try again later.'];
  }
  if (cfg.decartApiKey.trim() === '' || cfg.decartApiKey.startsWith('your-')) {
    return [false, 'AI engine is not configured yet. Please try again later.'];
  }
  return [true, null];
}
