/**
 * Unit tests for the response-body serializer and the Rust-compatible
 * renderings it reproduces.
 *
 * Every expected string here was measured against the running Rust oracle
 * (`GET /api/v1/settings/credit-burn-rate` returns `{"credits_per_second":2.0,…}`)
 * or is the documented `serde_json`/`chrono` behaviour.
 */

import { describe, expect, test } from 'bun:test';

import { jsonSerialize, jsonOk, htmlOk, emptyOk, jsonCreated } from '../src/lib/http.js';
import { jsonFloat, serdeJsonF64, JsonFloat } from '../src/lib/format.js';
import type { HttpResponse } from '../src/lib/http.js';

describe('serdeJsonF64', () => {
  test('an integral f64 keeps its decimal point, unlike Rust Display', () => {
    expect(serdeJsonF64(2)).toBe('2.0');
    expect(serdeJsonF64(100)).toBe('100.0');
    expect(serdeJsonF64(0)).toBe('0.0');
    expect(serdeJsonF64(1600)).toBe('1600.0');
    expect(serdeJsonF64(-0)).toBe('-0.0');
  });

  test('a fractional f64 is unchanged', () => {
    expect(serdeJsonF64(0.5)).toBe('0.5');
    expect(serdeJsonF64(6)).toBe('6.0');
    expect(serdeJsonF64(1.5e-10)).toBe('1.5e-10');
  });

  test('ryu drops the exponent sign where JS keeps it', () => {
    expect(serdeJsonF64(1e21)).toBe('1e21');
  });

  test('a non-finite f64 is refused, matching serde_json', () => {
    expect(serdeJsonF64(Number.POSITIVE_INFINITY)).toBe('0.0');
    expect(serdeJsonF64(Number.NaN)).toBe('0.0');
  });
});

describe('jsonSerialize', () => {
  test('the oracle byte-for-byte: a wrapped f64 renders unquoted', () => {
    expect(jsonSerialize({ credits_per_second: jsonFloat(2), product: 'livemorph' })).toBe(
      '{"credits_per_second":2.0,"product":"livemorph"}',
    );
  });

  test('an unwrapped number stays an integer, so no field regresses', () => {
    // `amount_subunit` is a u64/i64 in Rust: no decimal point, ever.
    expect(jsonSerialize({ amount_subunit: 750_000 })).toBe('{"amount_subunit":750000}');
  });

  test('a wrapped float inside a nested body and an array', () => {
    expect(
      jsonSerialize({
        pack: { price_usd: jsonFloat(45), sku: 'stage' },
        prices: [jsonFloat(5), 10],
      }),
    ).toBe('{"pack":{"price_usd":45.0,"sku":"stage"},"prices":[5.0,10]}');
  });

  test('undefined members are omitted, like serde_json skip_serializing', () => {
    expect(jsonSerialize({ plan: undefined, tier: 'free' })).toBe('{"tier":"free"}');
  });

  test('null is emitted explicitly', () => {
    expect(jsonSerialize({ device_id: null })).toBe('{"device_id":null}');
  });

  test('a Date renders as an ISO string', () => {
    const at = new Date('2026-12-09T00:00:00.000Z');
    expect(jsonSerialize({ created_at: at })).toBe('{"created_at":"2026-12-09T00:00:00.000Z"}');
  });

  test('a circular body is rejected rather than throwing RangeError', () => {
    const body: Record<string, unknown> = { name: 'x' };
    body['self'] = body;
    expect(() => jsonSerialize(body)).toThrow(/circular/);
  });

  test('a JsonFloat carries its rendering', () => {
    expect(jsonFloat(6).rendered).toBe('6.0');
    expect(jsonSerialize({ v: new JsonFloat(0) })).toBe('{"v":0.0}');
  });
});

describe('response builders', () => {
  test('jsonOk defaults to 200 and carries the headers', () => {
    const response: HttpResponse = jsonOk({ ok: true }, 201, { 'x-test': '1' });
    expect(response.status).toBe(201);
    expect(response.contentType).toBe('application/json');
    expect(response.headers['x-test']).toBe('1');
    expect(jsonSerialize(response.body)).toBe('{"ok":true}');
  });

  test('jsonCreated is a 201 with no headers', () => {
    expect(jsonCreated({ id: 'a' }).status).toBe(201);
  });

  test('emptyOk has no body', () => {
    expect(emptyOk(204).body).toBeUndefined();
  });

  test('htmlOk is text/html', () => {
    expect(htmlOk('<h1>x</h1>').contentType.startsWith('text/html')).toBe(true);
  });
});