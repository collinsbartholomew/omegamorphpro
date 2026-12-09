/**
 * Payment-surface unit tests.
 *
 * Ports the pure half of the Rust `#[cfg(test)] mod` blocks on this surface —
 * `services/paystack.rs:187-223` (the three HMAC tests) and
 * `services/flutterwave.rs` / `services/nowpayments.rs` selection and coverage
 * rules — plus the invariants from `docs/specs/payments.md` §14 that need no
 * live provider and no live Mongo.
 *
 * Deliberately NOT covered here, because they need either a running Mongo or a
 * provider sandbox; each names the Rust anchor a follow-up must port:
 *
 *   - the `_id`/`status` CAS matrix (§14 #1, #5, #6, #12)
 *   - wallet/user exactly-once across retries and concurrent workers (#3, #4)
 *   - the webhook ack matrix and its four envelopes (§3.5, §14)
 *   - the debit/receipt/finalize refund sequence (#22-#26)
 *   - the settlement claim/reclaim/finalize protocol (§12.2)
 *
 * Those obligations live in `test/helpers/` plus a Mongo-backed suite; the
 * pure state-machine helpers they drive are the ones asserted below.
 */

import { describe, expect, test } from 'bun:test';
import { createHmac } from 'node:crypto';

import { testConfig } from './helpers/config.js';
import type { Config } from '../src/lib/config.js';
import type { PaymentOrder } from '../src/models/payment.js';
import { completeAmounts } from '../src/models/payment.js';
import {
  amountMatches,
  selectSuccessfulTransaction,
  type FlutterwaveVerifyData,
} from '../src/services/flutterwave.js';
import {
  amountCovers,
  canonicalPaymentId,
  isInFlight,
  isPaid,
  isTerminalFailure,
  parseJsonRaw,
  rawFieldNumberText,
  rawFieldString,
  verifyIpnSignature,
} from '../src/services/nowpayments.js';
import { verifyWebhookSignature } from '../src/services/paystack.js';
import {
  classifyProviderRefundStatus,
  findRefundReceipt,
  orderOperationKey,
  refundDebitPipeline,
  refundStageFromResponse,
  requireSafeSettlementAmounts,
  settlementAmountsOrLegacy,
} from '../src/services/refund.js';

/** A config with every field at its Rust default; mutated per test. */
function cfg(overrides: Partial<Config> = {}): Config {
  return testConfig(overrides);
}

/** The minimum order row a pure test needs. */
function order(overrides: Partial<PaymentOrder> = {}): PaymentOrder {
  return {
    _id: '550e8400-e29b-41d4-a716-446655440000',
    user_id: '6f1d4f2e-1c2b-4e5a-9c3d-7b8a9f0e1d2c',
    product: 'livemorph',
    package_key: 'basic',
    credits: 500.0,
    amount_usd: 5.0,
    amount_subunit: 750_000,
    currency: 'NGN',
    provider: 'paystack',
    status: 'pending',
    provider_ref: 'lm_3f2a9c11',
    provider_access_code: null,
    authorization_url: null,
    pay_address: null,
    pay_amount: null,
    pay_currency: null,
    network: null,
    crypto_status: null,
    kind: null,
    plan: null,
    source_plan: null,
    access_key_hash: null,
    access_key_plain: null,
    device_id: null,
    created_at: new Date('2026-01-01T00:00:00Z'),
    paid_at: null,
    claimed_at: null,
    provisioned_at: null,
    credit_applied: null,
    dev_mode: null,
    ...overrides,
  };
}

// ── `order_operation_key` (spec §3.1, §14 #2) ───────────────────────────────

describe('fn order_operation_key', () => {
  const id = '550e8400-e29b-41d4-a716-446655440000';

  test('is {CARGO_PKG_NAME}:{storage}:{order_id}', () => {
    // CARGO_PKG_NAME is the literal crate name, hyphenated.
    expect(orderOperationKey('livemorph', id)).toBe(`livemorph-backend:livemorph:${id}`);
    expect(orderOperationKey('secondary', id)).toBe(`livemorph-backend:secondary:${id}`);
  });

  test('differs per store so colliding order UUIDs cannot suppress each other', () => {
    expect(orderOperationKey('livemorph', id)).not.toBe(orderOperationKey('secondary', id));
  });
});

// ── Paystack webhook HMAC (paystack.rs:187-223, spec §14 #7-#9) ──────────────

describe('fn verify_webhook_signature', () => {
  const sign = (secret: string, body: Uint8Array): string =>
    createHmac('sha512', secret).update(Buffer.from(body)).digest('hex');

  const body = new TextEncoder().encode(
    '{"event":"charge.success","data":{"reference":"lm_abc"}}',
  );

  test('accepts a valid signature', () => {
    expect(verifyWebhookSignature('sk_test_secret', body, sign('sk_test_secret', body))).toBe(true);
  });

  test('rejects a tampered body', () => {
    const signature = sign('sk_test_secret', body);
    const tampered = new TextEncoder().encode(
      '{"event":"charge.success","data":{"reference":"lm_xyz"}}',
    );
    expect(verifyWebhookSignature('sk_test_secret', tampered, signature)).toBe(false);
  });

  test('rejects a wrong secret', () => {
    expect(verifyWebhookSignature('sk_wrong', body, sign('sk_correct', body))).toBe(false);
  });

  test('rejects a length-mismatched signature without comparing', () => {
    expect(verifyWebhookSignature('sk_test_secret', body, 'deadbeef')).toBe(false);
  });

  test('signs the RAW bytes: reformatting the body breaks the MAC', () => {
    // PARITY-SPEC §16.9 — the Paystack MAC input is the body exactly as
    // received. Any re-spacing (which is what a parse-then-stringify round trip
    // does to a pretty-printed payload) is a mismatch even with the right key.
    const pretty = new TextEncoder().encode(
      '{ "event": "charge.success", "data": { "reference": "lm_abc" } }',
    );
    const signature = sign('sk_test_secret', pretty);
    expect(verifyWebhookSignature('sk_test_secret', pretty, signature)).toBe(true);
    const compact = new TextEncoder().encode(JSON.stringify(JSON.parse(Buffer.from(pretty).toString('utf8'))));
    expect(verifyWebhookSignature('sk_test_secret', compact, signature)).toBe(false);
  });
});

// ── NOWPayments helpers ──────────────────────────────────────────────────────

describe('fn canonical_payment_id', () => {
  test('accepts an all-digit string and strips leading zeros', () => {
    expect(canonicalPaymentId('0000123')).toBe('123');
    expect(canonicalPaymentId('0')).toBe('0');
    expect(canonicalPaymentId('000')).toBe('0');
    expect(canonicalPaymentId('5073849')).toBe('5073849');
  });

  test('accepts a JSON number as its plain decimal form', () => {
    expect(canonicalPaymentId(5073849)).toBe('5073849');
  });

  test('rejects empty, non-digit, negative and fractional input', () => {
    expect(canonicalPaymentId('')).toBeNull();
    expect(canonicalPaymentId('12a45')).toBeNull();
    expect(canonicalPaymentId('-1')).toBeNull();
    expect(canonicalPaymentId(1.5)).toBeNull();
    expect(canonicalPaymentId(null)).toBeNull();
  });
});

describe('fn is_paid / is_terminal_failure / is_in_flight', () => {
  test('only `finished` is paid — `confirmed` is not settlement', () => {
    expect(isPaid('finished')).toBe(true);
    expect(isPaid('FINISHED')).toBe(true);
    for (const status of ['confirmed', 'confirming', 'waiting', 'sending', 'partially_paid']) {
      expect(isPaid(status)).toBe(false);
    }
  });

  test('terminal failures are failed / expired / refunded', () => {
    for (const status of ['failed', 'expired', 'refunded', 'FAILED']) {
      expect(isTerminalFailure(status)).toBe(true);
    }
    for (const status of ['finished', 'confirmed', 'sending', 'partially_paid']) {
      expect(isTerminalFailure(status)).toBe(false);
    }
  });

  test('in-flight is the five non-terminal, non-finished values', () => {
    for (const status of ['waiting', 'confirming', 'confirmed', 'sending', 'partially_paid']) {
      expect(isInFlight(status)).toBe(true);
    }
    for (const status of ['finished', 'failed', 'expired', 'refunded', 'nonsense']) {
      expect(isInFlight(status)).toBe(false);
    }
  });
});

describe('fn amount_covers', () => {
  test('rule 1: actually_paid + 1e-9 >= quoted', () => {
    expect(amountCovers(5.0, 'usdttrc20', 5.0, null, null)).toBe(true);
    expect(amountCovers(5.0, 'usdttrc20', 4.999999999, null, null)).toBe(true);
    expect(amountCovers(5.0, 'usdttrc20', 4.99, null, null)).toBe(false);
  });

  test('rule 2: same-currency outcome_amount replaces actually_paid', () => {
    expect(amountCovers(5.0, 'usdttrc20', null, 5.0, 'usdttrc20')).toBe(true);
    expect(amountCovers(5.0, 'usdttrc20', null, 5.0, 'USDTTRC20')).toBe(true);
    // Outcome coin is NOT the pay currency — must fail closed.
    expect(amountCovers(5.0, 'usdttrc20', null, 500.0, 'btc')).toBe(false);
  });

  test('rule 3: fails closed when neither source of truth exists', () => {
    expect(amountCovers(5.0, 'usdttrc20', null, null, null)).toBe(false);
    expect(amountCovers(5.0, 'usdttrc20', null, 5.0, null)).toBe(false);
    expect(amountCovers(null, null, 5.0, null, null)).toBe(false);
  });
});

describe('fn verify_ipn_signature', () => {
  const secret = 'ipn-secret';

  const mac = (payload: string): string => createHmac('sha512', secret).update(payload, 'utf8').digest('hex');

  test('accepts a signature over the key-sorted re-serialisation', () => {
    // Rust's `sort_json` produces {"a":1,"b":[1,2],"c":{"d":"x","e":true}}.
    const body = new TextEncoder().encode(
      '{"c":{"e":true,"d":"x"},"b":[2,1],"a":1}',
    );
    const sorted = '{"a":1,"b":[2,1],"c":{"d":"x","e":true}}';
    expect(verifyIpnSignature(secret, body, mac(sorted))).toBe(true);
  });

  test('rejects a signature computed over the raw (unsorted) bytes', () => {
    const body = new TextEncoder().encode('{"b":1,"a":2}');
    expect(verifyIpnSignature(secret, body, mac('{"b":1,"a":2}'))).toBe(false);
  });

  test('rejects an unparseable body rather than guessing a MAC', () => {
    expect(verifyIpnSignature(secret, new TextEncoder().encode('not json'), 'ff')).toBe(false);
  });

  test('preserves the number literal: 1.0 is not 1', () => {
    // PARITY-SPEC §16.9 item 3 — serde_json re-serialises an integral f64 with
    // a trailing `.0`, so the MAC over "1" must not validate a body of "1.0".
    const body = new TextEncoder().encode('{"amount":1.0}');
    expect(verifyIpnSignature(secret, body, mac('{"amount":1}'))).toBe(false);
    expect(verifyIpnSignature(secret, body, mac('{"amount":1.0}'))).toBe(true);
  });

  test('a top-level number field reads back as its source literal', () => {
    const parsed = parseJsonRaw(new TextEncoder().encode('{"payment_id":123,"payment_status":"finished"}'));
    expect(parsed).not.toBeNull();
    if (parsed === null) return;
    expect(rawFieldNumberText(parsed, 'payment_id')).toBe('123');
    expect(rawFieldString(parsed, 'payment_status')).toBe('finished');
  });
});

// ── Flutterwave helpers (flutterwave.rs:142-235, spec §14 #17-#19) ───────────

describe('fn select_successful_transaction', () => {
  const row = (
    txRef: string | null,
    status: string | null,
    amount: number | null = 20.0,
  ): FlutterwaveVerifyData => ({ id: 1, tx_ref: txRef, amount, currency: 'NGN', status });

  test('returns the single successful entry for the requested reference', () => {
    const items = [row('other', 'successful'), row('ref', 'failed'), row('ref', 'successful')];
    expect(selectSuccessfulTransaction(items, 'ref').status).toBe('successful');
  });

  test('rejects two successful entries as ambiguous', () => {
    const items = [row('ref', 'successful'), row('ref', 'successful')];
    expect(() => selectSuccessfulTransaction(items, 'ref')).toThrow('bad request: ambiguous successful transactions');
  });

  test('a seen-but-unsuccessful reference is "payment was not successful"', () => {
    const items = [row('ref', 'failed'), row('ref', 'pending')];
    expect(() => selectSuccessfulTransaction(items, 'ref')).toThrow('bad request: payment was not successful');
  });

  test('an unseen reference is "transaction not found"', () => {
    const items = [row('other', 'successful')];
    expect(() => selectSuccessfulTransaction(items, 'ref')).toThrow('bad request: transaction not found');
  });

  test('status matching is case-insensitive', () => {
    const items = [row('ref', 'SUCCESSFUL')];
    expect(selectSuccessfulTransaction(items, 'ref').status).toBe('SUCCESSFUL');
  });
});

describe('fn amount_matches', () => {
  test('floors: 9.995 against a 10.00 order is 999, not 1000', () => {
    expect(amountMatches(1000, 9.995)).toBe(false);
    expect(amountMatches(999, 9.995)).toBe(true);
  });

  test('an exact or over amount matches', () => {
    expect(amountMatches(1000, 10.0)).toBe(true);
    expect(amountMatches(1000, 10.004)).toBe(true);
  });

  test('a missing or non-finite amount never matches', () => {
    expect(amountMatches(1000, null)).toBe(false);
    expect(amountMatches(1000, Number.POSITIVE_INFINITY)).toBe(false);
    expect(amountMatches(1000, Number.NaN)).toBe(false);
  });

  test('underpayment never provisions', () => {
    expect(amountMatches(1000, 9.99)).toBe(false);
  });
});

// ── Provider refund classification (payments.rs:1350-1412) ──────────────────

describe('fn classify_provider_refund_status', () => {
  test('only explicit terminal success is confirmed', () => {
    for (const status of ['confirmed', 'completed', 'processed', 'refunded', 'success', 'successful', 'SUCCESS']) {
      expect(classifyProviderRefundStatus(status)).toBe('confirmed');
    }
  });

  test('explicit terminal failures are failed', () => {
    for (const status of ['failed', 'failure', 'cancelled', 'canceled', 'rejected', '  FAILED  ']) {
      expect(classifyProviderRefundStatus(status)).toBe('failed');
    }
  });

  test('accepted, queued and unknown stay pending', () => {
    for (const status of ['', 'pending', 'accepted_unconfirmed', 'unknown', null]) {
      expect(classifyProviderRefundStatus(status)).toBe('pending');
    }
  });
});

describe('fn refund_stage_from_response', () => {
  test('a 5xx is UNCERTAIN, never rejected', () => {
    const result = refundStageFromResponse(500, false, null);
    expect(result.kind).toBe('uncertain');
    if (result.kind !== 'uncertain') return;
    expect(result.error.message).toBe(
      'conflict: payment provider returned a server error after refund submission; reconcile before retrying',
    );
  });

  test('a non-2xx or provider_ok=false is rejected', () => {
    const result = refundStageFromResponse(400, false, null);
    expect(result.kind).toBe('rejected');
    const rejected = refundStageFromResponse(200, false, 'refunded');
    expect(rejected.kind).toBe('rejected');
  });

  test('a confirmed status is reported lowercased', () => {
    const result = refundStageFromResponse(200, true, 'SUCCESS');
    expect(result).toEqual({ kind: 'confirmed', providerStatus: 'success' });
  });

  test('an empty status is accepted_unconfirmed', () => {
    const result = refundStageFromResponse(200, true, '');
    expect(result).toEqual({ kind: 'pending', providerStatus: 'accepted_unconfirmed' });
  });

  test('a failed status is a rejection', () => {
    const result = refundStageFromResponse(200, true, 'failed');
    expect(result.kind).toBe('rejected');
  });
});

// ── Wallet economics ────────────────────────────────────────────────────────

describe('fn settlement_amounts_or_legacy', () => {
  const base = order();

  test('a complete snapshot is authoritative', () => {
    const resolved = settlementAmountsOrLegacy(
      cfg(),
      base,
      { revenue_usd: 4.6875, decart_budget_usd: 3.046875 },
    );
    expect(resolved).toEqual({ revenue: 4.6875, budget: 3.046875, usedLegacyFallback: false });
  });

  test('an incomplete snapshot falls back to current FX/margin and says so', () => {
    const resolved = settlementAmountsOrLegacy(
      cfg({ usdNgnRate: 1600.0, platformMarginRatio: 0.35 }),
      base,
      { revenue_usd: null, decart_budget_usd: 3.0 },
    );
    // 750_000 kobo / (1600 * 100) = 4.6875 USD; budget = 4.6875 * 0.65.
    expect(resolved.revenue).toBe(4.6875);
    expect(resolved.budget).toBeCloseTo(3.046875, 12);
    expect(resolved.usedLegacyFallback).toBe(true);
  });

  test('an NGN order with a zero FX rate falls back to amount_usd', () => {
    const resolved = settlementAmountsOrLegacy(
      cfg({ usdNgnRate: 0.0 }),
      base,
      { revenue_usd: null, decart_budget_usd: null },
    );
    expect(resolved.revenue).toBe(5.0);
  });

  test('completeAmounts rejects an unsafe snapshot', () => {
    expect(completeAmounts({ revenue_usd: -1.0, decart_budget_usd: 0.0 })).toBeNull();
    expect(completeAmounts({ revenue_usd: 1.0, decart_budget_usd: -1.0 })).toBeNull();
    expect(completeAmounts({ revenue_usd: Number.NaN, decart_budget_usd: 0.0 })).toBeNull();
  });
});

describe('fn require_safe_settlement_amounts', () => {
  /** Run the guard and capture its wire message, or `null` when it accepts. */
  function guardMessage(revenue: number, budget: number): string | null {
    try {
      requireSafeSettlementAmounts(revenue, budget);
      return null;
    } catch (cause) {
      return cause instanceof Error ? cause.message : String(cause);
    }
  }

  test('accepts finite revenue >= budget >= 0', () => {
    expect(guardMessage(4.6875, 3.046875)).toBeNull();
    expect(guardMessage(0.0, 0.0)).toBeNull();
    // budget may exceed revenue by at most the 1e-7 epsilon.
    expect(guardMessage(1.0, 1.0000001)).toBeNull();
  });

  test('rejects non-finite, negative, or budget-above-revenue', () => {
    const message = 'unsafe settlement economics rejected (finite revenue >= budget >= 0 required)';
    for (const [revenue, budget] of [
      [Number.NaN, 0.0],
      [-1.0, 0.0],
      [1.0, -0.5],
      [1.0, 1.001],
    ] as const) {
      expect(guardMessage(revenue, budget)).toBe(`internal: ${message}`);
    }
  });
});

// ── The refund debit pipeline (payments.rs:1571-1606, spec §14 #22) ──────────

describe('fn refund_debit_pipeline', () => {
  const pipeline = refundDebitPipeline(order({ credits: 500.0 }), 'livemorph-backend:livemorph:o1');

  test('is a single $set stage, never a partial $inc', () => {
    expect(pipeline).toHaveLength(1);
    const stage = pipeline[0];
    expect(stage).toBeDefined();
    expect(Object.keys(stage ?? {})).toEqual(['$set']);
  });

  test('debits bonus first and clamps both sides at zero', () => {
    const receipt = receiptOf(pipeline, 'livemorph-backend:livemorph:o1');
    // take = $max(0, $min(credits, $add($max(credit,0), $max(bonus,0))))
    const take = receipt['revoked_credits'] as { $max: unknown[] };
    expect(take.$max[0]).toBe(0.0);
    const min = take.$max[1] as { $min: unknown[] };
    // Clamped to the order's credits — there are no partial refunds.
    expect(min.$min[0]).toBe(500.0);
    const add = min.$min[1] as { $add: unknown[] };
    expect(add.$add).toHaveLength(2);
    // Every $ifNull keeps its default so a legacy row cannot turn the whole
    // guard null and silently deny the debit (PARITY-SPEC §16.3).
    for (const branch of add.$add) {
      const inner = (branch as { $max: unknown[] }).$max[0] as { $ifNull: unknown[] };
      expect(inner.$ifNull[1]).toBe(0.0);
    }
    // take_bonus = $min(bonus_before, take); take_credit = take - take_bonus
    const bonusDebited = receipt['bonus_debited'] as { $min: unknown[] };
    const bonusBefore = bonusDebited.$min[0] as { $max: unknown[] };
    expect(bonusBefore.$max[0]).toEqual({ $ifNull: ['$bonus_balance', 0.0] });
    expect(bonusDebited.$min[1]).toBe(take);
    const creditDebited = receipt['credit_debited'] as { $subtract: unknown[] };
    expect(creditDebited.$subtract[0]).toBe(take);
    expect(creditDebited.$subtract[1]).toBe(bonusDebited);
  });

/** Pull the single receipt out of a built pipeline. */
function receiptOf(
  pipeline: readonly Record<string, unknown>[],
  operation: string,
): Record<string, unknown> {
  const set = pipeline[0]?.['$set'] as Record<string, unknown> | undefined;
  const receipts = set?.['refund_receipts'] as { $concatArrays: unknown[] } | undefined;
  const appended = (receipts?.$concatArrays[1] as unknown[] | undefined)?.[0] as
    | Record<string, unknown>
    | undefined;
  if (appended?.['order_id'] !== operation) {
    throw new Error(`no receipt for ${operation}`);
  }
  return appended;
}

  test('appends the marker and the receipt, never evicting either', () => {
    const set = pipeline[0]?.['$set'] as Record<string, unknown>;
    const markers = set['refunded_payment_orders'] as { $concatArrays: unknown[] };
    expect(markers.$concatArrays[0]).toEqual({ $ifNull: ['$refunded_payment_orders', []] });
    expect(markers.$concatArrays[1]).toEqual(['livemorph-backend:livemorph:o1']);
    const receipts = set['refund_receipts'] as { $concatArrays: unknown[] };
    const receipt = (receipts.$concatArrays[1] as unknown[])[0] as Record<string, unknown>;
    // The receipt's `order_id` is the OPERATION key, not the bare order id.
    expect(receipt['order_id']).toBe('livemorph-backend:livemorph:o1');
  });

  test('the receipt carries the exact bonus-first inverse split', () => {
    const receipt = receiptOf(pipeline, 'livemorph-backend:livemorph:o1');
    expect(Object.keys(receipt)).toEqual([
      'order_id',
      'revoked_credits',
      'bonus_debited',
      'credit_debited',
      'credit_balance',
      'bonus_balance',
      'total',
      'created_at',
    ]);
    expect(receipt['total']).toEqual({ $add: [receipt['credit_balance'], receipt['bonus_balance']] });
  });
});

// ── Refund receipts (payments.rs:1560-1569) ──────────────────────────────────

describe('fn find_refund_receipt', () => {
  test('returns the FIRST receipt whose order_id matches', () => {
    const user = {
      refund_receipts: [
        { order_id: 'op-a', revoked_credits: 1.0 },
        { order_id: 'op-b', revoked_credits: 2.0 },
        { order_id: 'op-a', revoked_credits: 99.0 },
      ],
    };
    expect(findRefundReceipt(user, 'op-a')?.['revoked_credits']).toBe(1.0);
  });

  test('returns null when the marker is absent or the array is not an array', () => {
    expect(findRefundReceipt({}, 'op-a')).toBeNull();
    expect(findRefundReceipt({ refund_receipts: 'nope' }, 'op-a')).toBeNull();
    expect(findRefundReceipt({ refund_receipts: [{ order_id: 'other' }] }, 'op-a')).toBeNull();
  });
});
