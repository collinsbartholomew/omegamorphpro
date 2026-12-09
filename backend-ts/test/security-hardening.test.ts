/**
 * Port of `backend/tests/security_hardening.rs`.
 *
 * Webhook HMAC cases call the REAL service functions from `src/services/*` — never
 * local mirrors. `normalizeProvider` is transcribed locally because
 * `src/services/orders.ts` has not landed yet; the import line to switch to is
 * marked so the swap is mechanical.
 */

import { describe, expect, test } from 'bun:test';
import { createHmac } from 'node:crypto';

import { validateEmail } from '../src/lib/crypto.js';
import { defaultConfig, validate } from '../src/lib/config.js';
import { tokenPackageByKey, TOKEN_PACKAGE_CATALOG } from '../src/lib/plans.js';
import { verifyWebhookSignature } from '../src/services/paystack.js';
import {
  isInFlight,
  isPaid,
  isTerminalFailure,
  verifyIpnSignature,
} from '../src/services/nowpayments.js';

/** `compute_hmac_signature` (`security_hardening.rs:19-23`) — a signer, not a verifier. */
function hmacSha512Hex(secret: string, body: Uint8Array): string {
  return createHmac('sha512', secret).update(body).digest('hex');
}

function bytes(text: string): Uint8Array {
  return new TextEncoder().encode(text);
}

/** `normalize_provider` (`services/orders.rs:73-79`). TODO: import from services/orders.js. */
function normalizeProvider(p: string): string {
  const lowered = p.toLowerCase();
  if (lowered === 'crypto' || lowered === 'usdt' || lowered === 'nowpayments') {
    return 'nowpayments';
  }
  if (lowered === 'flutterwave' || lowered === 'fw') return 'flutterwave';
  return lowered;
}

describe('security_hardening (backend/tests/security_hardening.rs)', () => {
  test('paystack_webhook_signature_accepts_valid', () => {
    const secret = 'sk_test_secret';
    const body = bytes('{"event":"charge.success","data":{"reference":"lm_abc"}}');
    const sig = hmacSha512Hex(secret, body);
    expect(verifyWebhookSignature(secret, body, sig)).toBe(true);
  });

  test('paystack_webhook_signature_rejects_tampered', () => {
    const secret = 'sk_test_secret';
    const body = bytes('{"event":"charge.success"}');
    const sig = hmacSha512Hex(secret, body);
    const tampered = bytes('{"event":"charge.success","data":{"amount":1}}');
    expect(verifyWebhookSignature(secret, tampered, sig)).toBe(false);
  });

  test('paystack_webhook_signature_rejects_wrong_secret', () => {
    const body = bytes('{"event":"charge.success"}');
    const sig = hmacSha512Hex('sk_correct', body);
    expect(verifyWebhookSignature('sk_wrong', body, sig)).toBe(false);
  });

  test('nowpayments_ipn_signature_roundtrip', () => {
    const secret = 'ipn_secret';
    const body = bytes('{"a":1,"b":2}');
    const sig = hmacSha512Hex(secret, body);
    expect(verifyIpnSignature(secret, body, sig)).toBe(true);
    expect(verifyIpnSignature('wrong', body, sig)).toBe(false);
    expect(verifyIpnSignature(secret, bytes('not json'), sig)).toBe(false);
  });

  test('token_package_catalog_nonempty_and_positive', () => {
    const packs = TOKEN_PACKAGE_CATALOG;
    expect(packs.length).toBeGreaterThan(0);
    for (const pack of packs) {
      expect(pack.credits).toBeGreaterThan(0);
      expect(pack.price_usd).toBeGreaterThan(0);
      expect(pack.credits / pack.price_usd).toBeGreaterThanOrEqual(50);
      expect(tokenPackageByKey(pack.key)?.key).toBe(pack.key);
    }
  });

  test('jwt_secret_length_policy', () => {
    const short = 'tooshort';
    const ok = 'a'.repeat(32);
    expect(Buffer.byteLength(short, 'utf8')).toBeLessThan(32);
    expect(Buffer.byteLength(ok, 'utf8')).toBeGreaterThanOrEqual(32);
  });

  test('credit_spend_math', () => {
    let bonus = 30.0;
    let credit = 100.0;
    const amount = 50.0;
    const takeBonus = Math.min(amount, bonus);
    const takeCredit = amount - takeBonus;
    bonus -= takeBonus;
    credit -= takeCredit;
    expect(Math.abs(bonus)).toBeLessThan(1e-9);
    expect(Math.abs(credit - 80.0)).toBeLessThan(1e-9);
  });

  test('production_flags_must_block_dangerous_defaults', () => {
    // The real gate: validate() refuses each dangerous flag in production.
    for (const override of [
      { allowManualPayments: true },
      { allowCreditsAdjust: true },
      { logOtpCodes: true },
    ]) {
      const cfg = defaultConfig({ rustEnv: 'production', ...override });
      expect(validate(cfg)).not.toBeNull();
    }
  });

  test('email_validation_rejects_invalid', () => {
    expect(validateEmail('notanemail')).not.toBeNull();
    expect(validateEmail('user@')).not.toBeNull();
    expect(validateEmail('@domain.com')).not.toBeNull();
    const tooLong = `${'a'.repeat(250)}@b.com`;
    expect(tooLong.length).toBeGreaterThan(254);
    expect(validateEmail(tooLong)).not.toBeNull();
    expect(validateEmail('user@example.com')).toBeNull();
    expect(validateEmail('a@b.co')).toBeNull();
    expect(validateEmail('test+tag@domain.org')).toBeNull();
  });

  test('concurrent_session_default_is_one', () => {
    const max = 1;
    expect(max).toBe(1);
    expect(defaultConfig().maxConcurrentSessions).toBe(1);
  });

  test('credit_gate_requires_positive_balance', () => {
    const minStart = 5.0;
    const empty = 0.0;
    expect(empty).toBeLessThan(minStart);
    expect(defaultConfig().minCreditsToStart).toBe(minStart);
  });

  test('nowpayments_status_classification', () => {
    expect(isPaid('finished')).toBe(true);
    expect(isPaid('CONFIRMED')).toBe(false);
    expect(isInFlight('CONFIRMED')).toBe(true);
    expect(isTerminalFailure('expired')).toBe(true);
    expect(isInFlight('waiting')).toBe(true);
    expect(isPaid('waiting')).toBe(false);
    expect(isTerminalFailure('confirming')).toBe(false);
    expect(isInFlight('partially_paid')).toBe(true);
    expect(isPaid('failed')).toBe(false);
    expect(isTerminalFailure('refunded')).toBe(true);
    expect(isPaid('unknown')).toBe(false);
    expect(isTerminalFailure('unknown')).toBe(false);
    expect(isInFlight('unknown')).toBe(false);
  });

  test('provider_normalize_aliases', () => {
    for (const alias of ['crypto', 'usdt', 'nowpayments', 'CRYPTO', 'Usdt']) {
      expect(normalizeProvider(alias)).toBe('nowpayments');
    }
    expect(normalizeProvider('flutterwave')).toBe('flutterwave');
    expect(normalizeProvider('FW')).toBe('flutterwave');
    expect(normalizeProvider('paystack')).toBe('paystack');
  });

  test('oauth_ticket_format_is_hex_uuid', () => {
    const ticket = 'a'.repeat(32);
    expect(ticket).toHaveLength(32);
    expect(/^[0-9a-f]{32}$/.test(ticket)).toBe(true);
  });

  test('webhook_paths_are_public_contract', () => {
    const paths = [
      '/api/v1/payments/webhook/paystack',
      '/api/v1/payments/webhook/nowpayments',
      '/api/v1/auth/oauth/google/callback',
      '/api/v1/auth/oauth/google/exchange',
      '/api/v1/health',
    ];
    for (const path of paths) {
      expect(path.startsWith('/api/v1/')).toBe(true);
      expect(path.includes(' ')).toBe(false);
    }
  });

  test('credits_per_second_positive_policy', () => {
    const cps = 2.0;
    expect(cps).toBeGreaterThan(0);
    const burn10s = cps * 10.0;
    expect(Math.abs(burn10s - 20.0)).toBeLessThan(Number.EPSILON);
  });
});