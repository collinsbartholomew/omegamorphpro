/**
 * Startup cascade — port of `backend/src/main.rs` `main()`.
 *
 * The order below is transcribed from the Rust code, not from a prose summary of
 * it. Two facts the Rust source proves and that this file reproduces exactly:
 *
 *   - `product::init_secondary_id` runs BEFORE `Config::validate`
 *     (`main.rs:31` < `main.rs:35`), so a bad `SECONDARY_PRODUCT_ID` is reported
 *     by `validate()` with the slot already bound.
 *   - `--check-config` prints its success line and RETURNS (`main.rs:240-241`)
 *     BEFORE `Db::connect` (`main.rs:261`), so a config check never needs a live
 *     Mongo and leaves no database side effects.
 *
 * Exit codes follow Rust: `anyhow::bail!` (an `Err` return from `main`) exits 1,
 * a `panic!` exits 101. The parity tests assert both.
 */

import {
  bindAddr,
  dotenvLoadedPath,
  isProductionConfig,
  load,
  validate,
} from './lib/config.js';
import { initSecondaryId, secondaryId } from './lib/product.js';
import { economicsWarningReport, validateProductionEconomics } from './lib/economics.js';
import { info, warn } from './lib/logger.js';

/** `main.rs:172-173` — the shipped `.test.env` JWT secret, refused in ANY environment. */
const SHIPPED_TEST_JWT_SECRET =
  'gl8a/9Sf4LCg5aYL54ZZuyvv0IzPKvsGySi0aO7TjXzt2KFwaHe5RDgyi2RnQrHz';

/** `main.rs:178-181` — the shipped test secrets; ADMIN is production-only (`main.rs:185`). */
const SHIPPED_TEST_SECRETS: readonly string[] = [
  'gl8a/9Sf4LCg5aYL54ZZuyvv0IzPKvsGySi0aO7TjXzt2KFwaHe5RDgyi2RnQrHz', // JWT_SECRET
  'DzdIHOMlGgcnTUGaUbsR+Ln0dO54fnOnhnStGdl6fyE=', // ADMIN_SECRET (.test.env)
];

/** `anyhow::bail!` → `main` returns `Err` → `Error: {message}` on stderr, exit 1. */
function fatalBail(message: string): never {
  process.stderr.write(`Error: ${message}\n`);
  process.exit(1);
}

/**
 * Rust `panic!`.
 *
 * Rust renders `thread 'main' panicked at src/main.rs:LINE:COL:\n<message>` and
 * exits 101. The LINE/COL is chosen by the compiler, not authored, so it is not
 * reproducible here; the message and the exit code — the two things a caller can
 * actually observe and the tests assert — are byte-identical.
 */
function fatalPanic(message: string): never {
  process.stderr.write(`thread 'main' panicked at src/main.rs:\n${message}\n`);
  process.exit(101);
}

/** `looks_like_placeholder` (`main.rs:190-199`). */
function looksLikePlaceholder(value: string): boolean {
  const low = value.trim().toLowerCase();
  return (
    low === '' ||
    low.includes('change-me') ||
    low.includes('changeme') ||
    low.includes('your-') ||
    low.includes('placeholder') ||
    low.includes('replace_with') ||
    low.includes('replace-with') ||
    low.includes('replace with')
  );
}

/** `Some(ref s) => !s.is_empty()`, after `load()` normalises an empty value to null. */
function asConfigured(value: string | null): boolean {
  return value !== null;
}

/**
 * Startup safety checks (`main.rs:58-164`): production hard failures, then
 * warnings that must not stop a dev boot.
 */
function runSafetyChecks(cfg: ReturnType<typeof load>, production: boolean): void {
  if (cfg.jwtSecret.length < 32) {
    if (production) fatalBail('JWT_SECRET must be at least 32 characters in production');
    warn('JWT_SECRET is shorter than 32 characters — use a stronger secret in production');
  }
  if (cfg.decartApiKey.startsWith('your-') || cfg.decartApiKey === '') {
    if (production) fatalBail('DECART_API_KEY must be set in production');
    warn('DECART_API_KEY is not set to a real key — realtime sessions will fail upstream');
  }
  // `main.rs:75-83` — `Config::validate()` already rejects these in production
  // before this point; ported verbatim for fidelity.
  if (production && cfg.allowManualPayments) {
    fatalBail('ALLOW_MANUAL_PAYMENTS must be false in production');
  }
  if (production && cfg.allowCreditsAdjust) {
    fatalBail('ALLOW_CREDITS_ADJUST must be false in production');
  }
  if (production && cfg.logOtpCodes) {
    fatalBail('LOG_OTP_CODES must be false in production');
  }
  if (production) {
    const pubUrl = cfg.publicBaseUrl;
    if (pubUrl === '' || pubUrl.includes('127.0.0.1') || pubUrl.includes('localhost')) {
      warn(
        'PUBLIC_BASE_URL looks local — OAuth redirects and payment callbacks will fail for real users',
      );
    }
  }
  if (production && !asConfigured(cfg.paystackSecretKey)) {
    warn('PAYSTACK_SECRET_KEY unset — paid checkout will fail');
  }
  if (!asConfigured(cfg.nowpaymentsApiKey)) {
    info('NOWPAYMENTS_API_KEY unset — USDT/crypto checkout disabled');
  }
  const googleId = asConfigured(cfg.googleClientId);
  const googleSecret = asConfigured(cfg.googleClientSecret);
  if (googleId !== googleSecret) {
    warn('Google OAuth partially configured — set both GOOGLE_CLIENT_ID and GOOGLE_CLIENT_SECRET');
  } else if (googleId) {
    info('Google OAuth enabled');
  }
  if (production && !asConfigured(cfg.smtpHost)) {
    warn('SMTP_HOST unset — OTP email delivery will fail in production');
  }
  if (
    production &&
    !asConfigured(cfg.paystackSecretKey) &&
    !asConfigured(cfg.paystackWebhookSecret)
  ) {
    warn('Paystack secrets unset in production — card checkout and webhooks will fail');
  }
  if (production && asConfigured(cfg.nowpaymentsApiKey) && !asConfigured(cfg.nowpaymentsIpnSecret)) {
    fatalBail('NOWPAYMENTS_IPN_SECRET required when NOWPAYMENTS_API_KEY is set in production');
  }
  if (production && (cfg.adminSecret === null || cfg.adminSecret.length < 16)) {
    warn('ADMIN_SECRET unset or short — Secondary admin APIs stay locked');
  }
}

/** Placeholder refusals, production only (`main.rs:201-233`). */
function refusePlaceholders(cfg: ReturnType<typeof load>): void {
  if (looksLikePlaceholder(cfg.jwtSecret)) {
    fatalPanic(
      'refusing to boot with a placeholder JWT_SECRET in production — set a real JWT_SECRET',
    );
  }
  if (looksLikePlaceholder(cfg.decartApiKey)) {
    fatalPanic(
      'refusing to boot with a placeholder DECART_API_KEY in production — set a real key',
    );
  }
  const named: readonly (readonly [string, string | null])[] = [
    ['PAYSTACK_SECRET_KEY', cfg.paystackSecretKey],
    ['PAYSTACK_PUBLIC_KEY', cfg.paystackPublicKey],
    ['PAYSTACK_WEBHOOK_SECRET', cfg.paystackWebhookSecret],
    ['NOWPAYMENTS_API_KEY', cfg.nowpaymentsApiKey],
    ['NOWPAYMENTS_IPN_SECRET', cfg.nowpaymentsIpnSecret],
    ['GOOGLE_CLIENT_ID', cfg.googleClientId],
    ['GOOGLE_CLIENT_SECRET', cfg.googleClientSecret],
    ['ADMIN_SECRET', cfg.adminSecret],
  ];
  for (const [name, value] of named) {
    if (value !== null && value !== '' && looksLikePlaceholder(value)) {
      fatalPanic(`refusing to boot with a placeholder ${name} in production — set a real value`);
    }
  }
  const pepper = process.env['OTP_PEPPER'];
  if (pepper !== undefined && looksLikePlaceholder(pepper)) {
    fatalPanic(
      'refusing to boot with a placeholder OTP_PEPPER in production — set a real random pepper',
    );
  }
  if (cfg.publicBaseUrl.includes('yourdomain.com')) {
    fatalPanic(
      'refusing to boot with the template PUBLIC_BASE_URL in production — set the real public API origin',
    );
  }
}

/** `Config::load()` with the exact `main.rs:23-27` error surface. */
function loadConfig(): ReturnType<typeof load> {
  try {
    return load();
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    process.stderr.write(`config error: ${message}\n`);
    process.stderr.write('Copy .env.example \u2192 .env and fill required values.\n');
    fatalBail(message);
  }
}

async function main(): Promise<void> {
  // ── 1. dotenv + Config::load (main.rs:23-27) ──────────────────────────
  const cfg = loadConfig();

  // ── 2. product::init_secondary_id (main.rs:29-31) ─────────────────────
  initSecondaryId(cfg.secondaryProductId);

  // ── 3. cfg.validate() hard fail (main.rs:33-37) ───────────────────────
  const validateError = validate(cfg);
  if (validateError !== null) {
    fatalBail(`invalid config: ${validateError}`);
  }

  // ── 4. rustls crypto provider install (main.rs:39-44) ─────────────────
  // Node's TLS stack has exactly one provider and installs itself; the Rust
  // `aws_lc_rs::default_provider()` call has no analogue to port.

  // ── 5. tracing subscriber init + dotenv log (main.rs:46-56) ───────────
  if (dotenvLoadedPath !== null) {
    info(`config: loaded dotenv file path=${dotenvLoadedPath}`);
  } else {
    info('config: no dotenv file loaded (process environment only)');
  }

  const production = isProductionConfig(cfg);

  // ── 6. startup safety checks (main.rs:58-164) ──────────────────────────
  runSafetyChecks(cfg, production);

  // ── 7. refuse the shipped .test.env secrets (main.rs:166-187) ─────────
  // These run BEFORE Db::connect so a refused boot leaves no DB side effects
  // (no ping, no index creation, no catalog seed).
  if (cfg.jwtSecret === SHIPPED_TEST_JWT_SECRET) {
    fatalPanic('refusing to boot with the shipped .test.env JWT_SECRET — set a real JWT_SECRET');
  }
  if (production && cfg.adminSecret !== null && SHIPPED_TEST_SECRETS.includes(cfg.adminSecret)) {
    fatalPanic(
      'refusing to boot with the shipped .test.env ADMIN_SECRET in production — set a real ADMIN_SECRET',
    );
  }

  // ── 8. placeholder refusals (main.rs:201-233, production only) ─────────
  if (production) {
    refusePlaceholders(cfg);
  }

  // ── 9. --check-config (main.rs:234-241) ────────────────────────────────
  if (process.argv.slice(2).includes('--check-config')) {
    process.stdout.write(
      `configuration valid: environment=${cfg.rustEnv}, secondary_product=${secondaryId()}\n`,
    );
    process.exit(0);
  }

  // ── 10. economics re-gate (main.rs:243-259) — normal boot only ─────────
  const economicsError = validateProductionEconomics(cfg, production);
  if (economicsError !== null) {
    fatalBail(economicsError);
  }
  if (!production) {
    for (const line of economicsWarningReport(cfg)) {
      warn(line);
    }
  }

  // ── 11. connect + reaper + listen + graceful shutdown (server.ts) ──────
  // `main.rs:476-482`'s startup banner, moved ahead of connect so a connection
  // failure is already attributed to this process.
  info(
    `Platform backend starting (LiveMorph + secondary product slot) bind=${bindAddr(cfg)} ` +
      `env=${cfg.rustEnv} production=${String(production)} secondary_product=${secondaryId()}`,
  );
  const { runServer } = await import('./server.js');
  await runServer(cfg);
}

void main().catch((err: unknown) => {
  const message = err instanceof Error ? err.message : String(err);
  process.stderr.write(`Error: ${message}\n`);
  process.exit(1);
});