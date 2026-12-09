/**
 * Flutterwave provider regressions.
 *
 * Ports `backend/tests/flutterwave_provider.rs` (4 offline tests) and pins the
 * HTTP contract the Rust service issues (`services/flutterwave.rs:20-33`,
 * `:92-137`, `:187-219`).
 *
 * The HTTP tests intercept `fetch`, so the real URL, method, headers and body are
 * asserted rather than a mock of our own module — a ported `fetch` call can
 * silently drift its endpoint or its units, and only the wire shape catches it.
 *
 * The trap this file exists for: Flutterwave charges in **MAJOR units**
 * (`amount = amount_subunit / 100`) while Paystack charges **subunits**. Getting
 * that backwards is a 100x over/under-charge that no status check would catch.
 */

import { describe, expect, test } from 'bun:test';

import { jwtTestConfig } from './helpers/config.js';
import { AppError } from '../src/lib/errors.js';
import type { Config } from '../src/lib/config.js';
import {
  amountMatches,
  initializePayment,
  selectSuccessfulTransaction,
  verifyTransaction,
  type FlutterwaveVerifyData,
} from '../src/services/flutterwave.js';
/** `FlutterwaveVerifyData` rows, mirroring the Rust `transaction(...)` fixture. */
function transaction(
  id: number,
  txRef: string,
  status: string,
): FlutterwaveVerifyData {
  return { id, tx_ref: txRef, amount: 20.0, currency: 'USD', status };
}

// ── `failed_and_pending_attempts_never_hide_a_success` ───────────────────────

describe('fn select_successful_transaction', () => {
  test('failed and pending attempts never hide a success', () => {
    const orderings = [
      ['failed', 'pending', 'successful'],
      ['failed', 'successful', 'pending'],
      ['pending', 'failed', 'successful'],
      ['pending', 'successful', 'failed'],
      ['successful', 'failed', 'pending'],
      ['successful', 'pending', 'failed'],
    ];

    for (const statuses of orderings) {
      // Rust: `statuses.iter().position(|s| *s == "successful").unwrap() as i64 + 1`
      const index = statuses.indexOf('successful');
      const expectedId = index + 1;
      // A successful row for a DIFFERENT reference must never be selectable.
      const items = [transaction(99, 'another-reference', 'successful')];
      for (const [offset, status] of statuses.entries()) {
        items.push(transaction(offset + 1, 'order-reference', status));
      }

      const selected = selectSuccessfulTransaction(items, 'order-reference');
      expect(selected.id, `ordering: ${statuses.join(',')}`).toBe(expectedId);
      expect(selected.tx_ref).toBe('order-reference');
    }
  });

  test('successful status matching is case insensitive', () => {
    const items = [
      transaction(1, 'order-reference', 'pending'),
      transaction(2, 'order-reference', 'SUCCESSFUL'),
    ];
    expect(selectSuccessfulTransaction(items, 'order-reference').id).toBe(2);
  });

  test('duplicate successes are rejected regardless of order', () => {
    const duplicateSets = [
      [
        transaction(1, 'order-reference', 'successful'),
        transaction(2, 'order-reference', 'successful'),
      ],
      [
        transaction(2, 'order-reference', 'successful'),
        transaction(1, 'order-reference', 'failed'),
        transaction(1, 'order-reference', 'successful'),
      ],
      [
        transaction(1, 'order-reference', 'successful'),
        transaction(1, 'order-reference', 'successful'),
      ],
    ];

    for (const items of duplicateSets) {
      // `AppError::BadRequest("ambiguous successful transactions")`.
      expect(() => selectSuccessfulTransaction(items, 'order-reference')).toThrow(
        'bad request: ambiguous successful transactions',
      );
    }
  });

  test('matching reference without success is not verified', () => {
    expect(() =>
      selectSuccessfulTransaction(
        [
          transaction(1, 'order-reference', 'failed'),
          transaction(2, 'order-reference', 'pending'),
          transaction(3, 'another-reference', 'successful'),
        ],
        'order-reference',
      ),
    ).toThrow('bad request: payment was not successful');

    expect(() =>
      selectSuccessfulTransaction(
        [transaction(1, 'another-reference', 'successful')],
        'order-reference',
      ),
    ).toThrow('bad request: transaction not found');
  });
});

// ── The major-unit trap ──────────────────────────────────────────────────────

describe('fn amount_matches', () => {
  test('floors: 9.995 against a 10.00 order is 999, not 1000', () => {
    // Flutterwave returns MAJOR units. 9.995 major = 999.5 kobo → floor 999.
    expect(amountMatches(1000, 9.995)).toBe(false);
    expect(amountMatches(999, 9.995)).toBe(true);
  });

  test('an exact major-unit amount matches its subunit order', () => {
    // 20.00 major against a 2 000-subunit order.
    expect(amountMatches(2000, 20.0)).toBe(true);
    expect(amountMatches(750_000, 7500.0)).toBe(true);
  });

  test('a missing or non-finite amount never matches', () => {
    expect(amountMatches(1000, null)).toBe(false);
    expect(amountMatches(1000, Number.POSITIVE_INFINITY)).toBe(false);
    expect(amountMatches(1000, Number.NaN)).toBe(false);
    // Underpayment never provisions, whatever the rounding.
    expect(amountMatches(1000, 9.99)).toBe(false);
  });
});

// ── The HTTP contract ────────────────────────────────────────────────────────

interface CapturedRequest {
  readonly url: string;
  readonly method: string;
  readonly headers: Record<string, string>;
  readonly body: string;
}

/** Whether the stubbed `fetch` was reached at all. */
interface CaptureOutcome {
  /** The captured request, or `null` when the provider call never issued one. */
  readonly request: CapturedRequest | null;
  /** The value the call rejected with, or `null` when it resolved. */
  readonly failure: unknown;
}

/**
 * Replace `fetch` for one call, capturing the exact wire request and replying
 * with a canned provider payload.
 */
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

/** `captureProviderCall` when a request is required to have been issued. */
async function captureRequest(
  reply: { readonly status: number; readonly body: unknown },
  call: () => Promise<unknown>,
): Promise<CapturedRequest> {
  const outcome = await captureProviderCall(reply, call);
  if (outcome.request === null) throw new Error('the provider call never issued a request');
  return outcome.request;
}

function configured(overrides: Partial<Config> = {}): Config {
  return jwtTestConfig(overrides);
}

const INIT = {
  email: 'buyer@example.com',
  amount_subunit: 2_000,
  currency: 'NGN',
  tx_ref: 'order-1',
  order_id: 'order-1',
  package_key: 'basic',
  platform: 'livemorph',
  redirect_url: 'https://host/api/v1/payments/callback/paystack',
};

describe('initialize_payment HTTP contract', () => {
  test('POSTs {API_BASE}/payments with bearer auth and MAJOR units', async () => {
    const captured = await captureRequest(
      {
        status: 200,
        body: { status: 'success', message: '', data: { link: 'https://pay/x', tx_ref: 'order-1' } },
      },
      () =>
        initializePayment(
          configured({ flutterwaveSecretKey: 'flw_secret_test' }),
          INIT,
        ),
    );

    expect(capture_domain(captured.url)).toBe('api.flutterwave.com');
    expect(captured.url).toBe('https://api.flutterwave.com/v3/payments');
    expect(captured.method).toBe('POST');
    expect(captured.headers['authorization'] ?? captured.headers['Authorization']).toBe(
      'Bearer flw_secret_test',
    );
    expect(captured.headers['content-type'] ?? captured.headers['Content-Type']).toBe(
      'application/json',
    );

    // The subunit/major-unit asymmetry is the whole point of this assertion.
    const body = JSON.parse(captured.body) as Record<string, unknown>;
    expect(body['amount']).toBe(20.0);
    expect(body['currency']).toBe('NGN');
    expect(body['tx_ref']).toBe('order-1');
    expect(body['redirect_url']).toBe(INIT.redirect_url);
    expect(body['customer']).toEqual({ email: 'buyer@example.com' });
    expect(body['meta']).toEqual({ order_id: 'order-1', package_key: 'basic', platform: 'livemorph' });
    expect(body['payment_options']).toBe('card');
    // No stray nulls: every optional in InitBody is skip_serializing_if.
    expect(Object.keys(body).sort()).toEqual([
      'amount',
      'currency',
      'customer',
      'meta',
      'payment_options',
      'redirect_url',
      'tx_ref',
    ]);
  });

  test('a non-2xx or non-success status is refused with the shared decline text', async () => {
    const cfg = configured({ flutterwaveSecretKey: 'flw_secret_test' });
    for (const reply of [
      { status: 400, body: { status: 'error', message: 'declined' } },
      { status: 200, body: { status: 'error', message: 'declined' } },
      { status: 422, body: { status: 'success', message: 'declined' } },
    ]) {
      const outcome = await captureProviderCall(reply, () => initializePayment(cfg, INIT));
      expect(messageOf(outcome.failure)).toBe(
        'bad request: payment provider declined the request',
      );
    }
  });

  test('a missing secret fails before any HTTP call', async () => {
    const outcome = await captureProviderCall(
      { status: 200, body: {} },
      () => initializePayment(configured({ flutterwaveSecretKey: null }), INIT),
    );
    // No request may leave the process without a configured secret.
    expect(outcome.request).toBeNull();
  });
});

describe('verify_transaction HTTP contract', () => {
  const VERIFY_REPLY = {
    status: 'success',
    message: '',
    data: [
      {
        id: 557_112,
        tx_ref: 'order-1',
        amount: 20.0,
        currency: 'NGN',
        status: 'successful',
      },
    ],
  };

  test('GETs verify_by_reference with the tx_ref in the query', async () => {
    const captured = await captureRequest(
      { status: 200, body: VERIFY_REPLY },
      () => verifyTransaction(configured({ flutterwaveSecretKey: 'flw_secret_test' }), 'order-1'),
    );

    expect(captured.url).toBe(
      'https://api.flutterwave.com/v3/transactions/verify_by_reference?tx_ref=order-1',
    );
    expect(captured.method).toBe('GET');
    expect(captured.headers['authorization'] ?? captured.headers['Authorization']).toBe(
      'Bearer flw_secret_test',
    );
    expect(captured.body).toBe('');
  });

  test('returns the numeric transaction id the refund path needs', async () => {
    // `request_provider_refund` re-verifies to obtain `FlutterwaveVerifyData.id`
    // and refuses without it, so the field must survive the decode.
    await captureProviderCall({ status: 200, body: VERIFY_REPLY }, async () => {
      const data = await verifyTransaction(
        configured({ flutterwaveSecretKey: 'flw_secret_test' }),
        'order-1',
      );
      expect(data.id).toBe(557_112);
      expect(data.tx_ref).toBe('order-1');
      expect(data.amount).toBe(20.0);
    });
  });

  test('a non-success envelope is refused with the shared verification text', async () => {
    const cfg = configured({ flutterwaveSecretKey: 'flw_secret_test' });
    const outcome = await captureProviderCall(
      { status: 200, body: { status: 'error', message: 'boom' } },
      () => verifyTransaction(cfg, 'order-1'),
    );
    expect(messageOf(outcome.failure)).toBe('bad request: payment verification failed');
  });

  test('a non-2xx verify is the http-error text, not the verification text', async () => {
    const cfg = configured({ flutterwaveSecretKey: 'flw_secret_test' });
    const outcome = await captureProviderCall(
      { status: 500, body: { status: 'success' } },
      () => verifyTransaction(cfg, 'order-1'),
    );
    expect(messageOf(outcome.failure)).toBe('bad request: flutterwave verify http error');
  });

  test('a tx_ref outside [A-Za-z0-9_-] is refused before the URL is built', async () => {
    const outcome = await captureProviderCall(
      { status: 200, body: VERIFY_REPLY },
      () => verifyTransaction(configured({ flutterwaveSecretKey: 'flw_secret_test' }), 'order 1/x'),
    );
    // The URL is never assembled, so nothing is even attempted.
    expect(outcome.request).toBeNull();
  });
});

/** The host of a URL, for the endpoint assertion. */
function capture_domain(url: string): string {
  const match = /^[a-z]+:\/\/([^/]+)/.exec(url);
  return match === null ? '' : match[1]!;
}
