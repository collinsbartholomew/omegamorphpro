/**
 * NOWPayments provider regressions.
 *
 * Ports `backend/tests/nowpayments_provider.rs` (4 offline tests) and pins the
 * HTTP contract `services/nowpayments.rs` issues.
 *
 * The canonicalisation tests are the reason this file exists: NOWPayments
 * documents `payment_id` as an integer but returns it as a string in some
 * responses, so one canonical decimal form has to come out of either
 * representation — and it has to survive `u64::MAX` without a precision loss,
 * which is why the decode runs over the literal-preserving reader rather than
 * `JSON.parse`.
 */

import { describe, expect, test } from 'bun:test';

import { jwtTestConfig } from './helpers/config.js';
import { AppError } from '../src/lib/errors.js';
import type { Config } from '../src/lib/config.js';
import {
  amountCovers,
  canonicalPaymentId,
  createInvoice,
  decodeCryptoInvoice,
  getPaymentStatus,
  isInFlight,
  isPaid,
  isTerminalFailure,
  verifyIpnSignature,
} from '../src/services/nowpayments.js';
import { createHmac } from 'node:crypto';

/**
 * The Rust `parse_invoice(json!(...))` fixture, over raw JSON text.
 *
 * `JSON.stringify` is deliberately NOT used for the body itself: a `u64::MAX`
 * payment_id would be rounded to a double before the decoder ever saw it, which
 * is exactly the precision loss the production decode avoids by reading the
 * source literal. Callers pass bytes; the `invoice(...)` wrapper only exists for
 * the small, exactly-representable fixtures.
 */
function decodeText(text: string): ReturnType<typeof decodeCryptoInvoice> {
  return decodeCryptoInvoice(new TextEncoder().encode(text));
}

/** `parse_invoice(json!(...))` for values a double represents exactly. */
function invoice(body: Record<string, unknown>): ReturnType<typeof decodeCryptoInvoice> {
  return decodeText(JSON.stringify(body));
}

// ── `create_response_accepts_numeric_and_string_payment_ids` ────────────────

describe('fn decode_crypto_invoice', () => {
  test('create response accepts numeric and string payment ids', () => {
    const numeric = invoice({
      payment_id: 6_244_155_407,
      payment_status: 'waiting',
      pay_address: 'TTestAddress',
      pay_amount: 20.0,
      pay_currency: 'usdttrc20',
      order_id: 'order-create',
    });
    const string = invoice({
      payment_id: '6244155407',
      payment_status: 'waiting',
      pay_address: 'TTestAddress',
      pay_amount: 20.0,
      pay_currency: 'usdttrc20',
      order_id: 'order-create',
    });

    expect(numeric?.payment_id).toBe('6244155407');
    expect(string?.payment_id).toBe(numeric?.payment_id);
    // Rust's `serde_json::to_value(invoice)["payment_id"] == "6244155407"`:
    // the canonical form survives a serialisation round trip.
    const roundTripped = JSON.parse(JSON.stringify(numeric)) as Record<string, unknown>;
    expect(roundTripped['payment_id']).toBe('6244155407');
  });

  test('status response uses the same canonical decimal payment id', () => {
    const numeric = invoice({
      payment_id: 6_244_155_407,
      payment_status: 'finished',
      actually_paid: 20.0,
      pay_amount: 20.0,
      pay_currency: 'usdttrc20',
      order_id: 'order-status',
    });
    // Leading zeros are stripped from the string form.
    const zeroPadded = invoice({
      payment_id: '0006244155407',
      payment_status: 'finished',
      actually_paid: 20.0,
      pay_amount: 20.0,
      pay_currency: 'usdttrc20',
      order_id: 'order-status',
    });

    expect(numeric?.payment_id).toBe('6244155407');
    expect(zeroPadded?.payment_id).toBe(numeric?.payment_id);
    expect(numeric?.payment_status).toBe('finished');
  });

  test('integer payment ids do not lose precision', () => {
    // `u64::MAX` is past 2^53, so a double round trip would corrupt it. This is
    // the assertion that would fail if the decode went through JSON.parse.
    // Raw JSON text, so the literal survives to the canonicaliser intact.
    const max = decodeText('{"payment_id":18446744073709551615,"payment_status":"waiting"}');
    expect(max?.payment_id).toBe('18446744073709551615');

    const largerThanJsonInteger = decodeText(
      '{"payment_id":"000184467440737095516160","payment_status":"waiting"}',
    );
    expect(largerThanJsonInteger?.payment_id).toBe('184467440737095516160');

    // And all zeros collapses to a single zero.
    expect(invoice({ payment_id: '000', payment_status: 'waiting' })?.payment_id).toBe('0');
    expect(invoice({ payment_id: 0, payment_status: 'waiting' })?.payment_id).toBe('0');
  });

  test('fractional, negative and non-decimal payment ids are rejected', () => {
    // serde_json routes a float literal to an unimplemented `visit_f64`, so the
    // WHOLE decode fails rather than just the id field.
    for (const paymentId of [1.5, -1, '12x', '', null]) {
      const result = invoice({ payment_id: paymentId, payment_status: 'waiting' });
      expect(result, `accepted invalid payment_id: ${JSON.stringify(paymentId)}`).toBeNull();
    }
  });
});

// ── The status-mapping table (nowpayments.rs:196-217) ────────────────────────

describe('fn is_paid / is_terminal_failure / is_in_flight', () => {
  test('only finished is paid; confirmed is not settlement', () => {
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

  test('in flight is the five non-terminal, non-finished values', () => {
    for (const status of ['waiting', 'confirming', 'confirmed', 'sending', 'partially_paid']) {
      expect(isInFlight(status)).toBe(true);
    }
    for (const status of ['finished', 'failed', 'expired', 'refunded', 'nonsense']) {
      expect(isInFlight(status)).toBe(false);
    }
  });
});

// ── `amount_covers` (nowpayments.rs:224-242) ─────────────────────────────────

describe('fn amount_covers', () => {
  test('actually_paid wins and tolerates a 1e-9 shortfall', () => {
    expect(amountCovers(20.0, 'usdttrc20', 20.0, null, null)).toBe(true);
    expect(amountCovers(20.0, 'usdttrc20', 19.999999999, null, null)).toBe(true);
    expect(amountCovers(20.0, 'usdttrc20', 19.99, null, null)).toBe(false);
  });

  test('an outcome in a different coin is never a substitute for the quote', () => {
    expect(amountCovers(20.0, 'usdttrc20', null, 0.5, 'btc')).toBe(false);
    expect(amountCovers(20.0, 'usdttrc20', null, 20.0, 'usdttrc20')).toBe(true);
  });

  test('fails closed with no usable evidence', () => {
    expect(amountCovers(20.0, 'usdttrc20', null, null, null)).toBe(false);
    expect(amountCovers(null, null, 20.0, null, null)).toBe(false);
  });
});

// ── The HTTP contract ────────────────────────────────────────────────────────

interface CapturedRequest {
  readonly url: string;
  readonly method: string;
  readonly headers: Record<string, string>;
  readonly body: string;
}

interface CaptureOutcome {
  /** The captured request, or `null` when the provider call never issued one. */
  readonly request: CapturedRequest | null;
  /** The value the call rejected with, or `null` when it resolved. */
  readonly failure: unknown;
}

const CREATE_REPLY = {
  payment_id: 6_244_155_407,
  payment_status: 'waiting',
  pay_address: 'TTestAddress',
  pay_amount: 20.0,
  pay_currency: 'usdttrc20',
};

const STATUS_REPLY = {
  payment_id: 6_244_155_407,
  payment_status: 'finished',
  actually_paid: 20.0,
  pay_amount: 20.0,
  pay_currency: 'usdttrc20',
};

/** Replace `fetch` for one provider call, capturing the exact wire request. */
async function captureProviderCall(
  reply: { readonly status: number; readonly body: unknown },
  call: () => Promise<unknown>,
): Promise<CaptureOutcome> {
  const original = globalThis.fetch;
  let captured: CapturedRequest | null = null;
  const stub = ((input: unknown, init: unknown): Promise<Response> => {
    const request = init as {
      method?: string;
      headers?: Record<string, string>;
      body?: string;
    };
    captured = {
      url: String(input),
      method: request.method ?? 'GET',
      headers: request.headers ?? {},
      body: request.body ?? '',
    };
    return Promise.resolve(
      new Response(JSON.stringify(reply.body), {
        status: reply.status,
        headers: { 'content-type': 'application/json' },
      }),
    );
  }) as unknown as typeof fetch;
  let failure: unknown = null;
  globalThis.fetch = stub;
  try {
    await call();
  } catch (cause) {
    // The rejection value is handed back so the caller asserts on the exact
    // message. Awaiting `expect(...).rejects` inside the callback would make the
    // awaited value `void`, which neither `await-thenable` nor
    // `no-confusing-void-expression` accepts.
    failure = cause;
  } finally {
    globalThis.fetch = original;
  }
  return { request: captured, failure };
}

/** The exact wire text of a thrown `AppError`, or a plain `String(...)`. */
function messageOf(error: unknown): string {
  if (error instanceof AppError) return error.message;
  return error instanceof Error ? error.message : String(error);
}

async function captureRequest(
  reply: { readonly status: number; readonly body: unknown },
  call: () => Promise<unknown>,
): Promise<CapturedRequest> {
  const outcome = await captureProviderCall(reply, call);
  if (outcome.request === null) throw new Error('the provider call never issued a request');
  return outcome.request;
}

/** A header by any casing, because the transport may normalise it. */
function headerOf(request: CapturedRequest, name: string): string | undefined {
  const lower = name.toLowerCase();
  for (const [key, value] of Object.entries(request.headers)) {
    if (key.toLowerCase() === lower) return value;
  }
  return undefined;
}

function configured(overrides: Partial<Config> = {}): Config {
  return jwtTestConfig(overrides);
}

const KEYED: Config = configured({
  nowpaymentsApiKey: 'np_key_test',
  nowpaymentsIpnCallbackUrl: 'https://host/ipn',
});

describe('create_invoice HTTP contract', () => {
  test('POSTs {API_BASE}/payment with x-api-key and the documented body', async () => {
    const captured = await captureRequest({ status: 200, body: CREATE_REPLY }, () =>
      createInvoice(KEYED, 20.0, 'order-create', 'LiveMorph Studio pack', 'usdttrc20'),
    );

    expect(captured.url).toBe('https://api.nowpayments.io/v1/payment');
    expect(captured.method).toBe('POST');
    // `x-api-key`, NOT a bearer token — the opposite convention from Paystack.
    expect(headerOf(captured, 'x-api-key')).toBe('np_key_test');
    expect(headerOf(captured, 'content-type')).toBe('application/json');
    expect(headerOf(captured, 'accept')).toBe('application/json');

    const body = JSON.parse(captured.body) as Record<string, unknown>;
    expect(body).toEqual({
      price_amount: 20.0,
      price_currency: 'usd',
      pay_currency: 'usdttrc20',
      order_id: 'order-create',
      order_description: 'LiveMorph Studio pack',
      ipn_callback_url: 'https://host/ipn',
    });
    // `success_url`/`cancel_url` are skip_serializing_if: absent, not null.
    expect('success_url' in body).toBe(false);
    expect('cancel_url' in body).toBe(false);
  });

  test('the ipn callback falls back to the Paystack callback url', async () => {
    const captured = await captureRequest({ status: 200, body: CREATE_REPLY }, () =>
      createInvoice(
        configured({ nowpaymentsApiKey: 'np_key_test', paystackCallbackUrl: 'https://host/ps' }),
        20.0,
        'order-create',
        'LiveMorph Studio pack',
        'usdttrc20',
      ),
    );
    const body = JSON.parse(captured.body) as Record<string, unknown>;
    expect(body['ipn_callback_url']).toBe('https://host/ps');
  });

  test('a missing API key fails before any HTTP call', async () => {
    const outcome = await captureProviderCall({ status: 200, body: CREATE_REPLY }, () =>
      createInvoice(configured({ nowpaymentsApiKey: null }), 20.0, 'o', 'd', 'usdttrc20'),
    );
    expect(outcome.request).toBeNull();
  });
});

describe('get_payment_status HTTP contract', () => {
  test('GETs {API_BASE}/payment/{payment_id} with x-api-key', async () => {
    const captured = await captureRequest({ status: 200, body: STATUS_REPLY }, () =>
      getPaymentStatus(KEYED, '6244155407'),
    );
    expect(captured.url).toBe('https://api.nowpayments.io/v1/payment/6244155407');
    expect(captured.method).toBe('GET');
    expect(headerOf(captured, 'x-api-key')).toBe('np_key_test');
    expect(captured.body).toBe('');
  });

  test('a payment_id with path/query characters never reaches the URL', async () => {
    const outcome = await captureProviderCall({ status: 200, body: STATUS_REPLY }, () =>
      getPaymentStatus(KEYED, '624/../../admin'),
    );
    expect(outcome.request).toBeNull();
  });

  test('a non-2xx status check is the shared failure text', async () => {
    const outcome = await captureProviderCall(
      { status: 404, body: { message: 'not found' } },
      () => getPaymentStatus(KEYED, '6244155407'),
    );
    expect(messageOf(outcome.failure)).toBe('bad request: payment status check failed');
  });
});

// ── IPN signature (nowpayments.rs:245-291) ───────────────────────────────────

describe('fn verify_ipn_signature', () => {
  const secret = 'np_ipn_secret';
  const mac = (payload: string): string => createHmac('sha512', secret).update(payload, 'utf8').digest('hex');

  test('accepts a signature over the key-sorted re-serialisation', () => {
    const body = new TextEncoder().encode('{"b":1,"a":{"d":2,"c":3}}');
    expect(verifyIpnSignature(secret, body, mac('{"a":{"c":3,"d":2},"b":1}'))).toBe(true);
  });

  test('rejects a signature computed over the raw, unsorted bytes', () => {
    const body = new TextEncoder().encode('{"b":1,"a":2}');
    expect(verifyIpnSignature(secret, body, mac('{"b":1,"a":2}'))).toBe(false);
  });

  test('preserves array order and number literals', () => {
    const body = new TextEncoder().encode('{"list":[3,1,2],"amount":20.0}');
    expect(verifyIpnSignature(secret, body, mac('{"amount":20.0,"list":[3,1,2]}'))).toBe(true);
    expect(verifyIpnSignature(secret, body, mac('{"amount":20,"list":[3,1,2]}'))).toBe(false);
  });

  test('rejects an unparseable body rather than guessing a MAC', () => {
    expect(verifyIpnSignature(secret, new TextEncoder().encode('<<<'), 'ff')).toBe(false);
  });
});

/** Keep the canonicaliser's public contract pinned beside the decode tests. */
describe('fn canonical_payment_id', () => {
  test('strips leading zeros, rejects negatives, fractions and non-digits', () => {
    expect(canonicalPaymentId('0000123')).toBe('123');
    expect(canonicalPaymentId('0')).toBe('0');
    expect(canonicalPaymentId(6244155407)).toBe('6244155407');
    expect(canonicalPaymentId('-1')).toBeNull();
    expect(canonicalPaymentId('12x')).toBeNull();
    expect(canonicalPaymentId('')).toBeNull();
    expect(canonicalPaymentId(null)).toBeNull();
  });
});
