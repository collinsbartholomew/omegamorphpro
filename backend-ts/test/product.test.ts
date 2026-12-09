/**
 * Unit tests for the product identity layer, porting the Rust in-file tests and
 * the behaviour documented in `backend/src/product.rs`.
 */

import { describe, expect, test } from 'bun:test';

import {
  DEFAULT_SECONDARY_ID,
  initSecondaryId,
  parseProduct,
  productAsStr,
  productFromHeadersQuery,
  resetProductForTests,
  secondaryId,
} from '../src/lib/product.js';

function headers(entries: Record<string, string>): { get(name: string): string | null } {
  const lowered = new Map<string, string>();
  for (const [key, value] of Object.entries(entries)) {
    lowered.set(key.toLowerCase(), value);
  }
  return { get: (name) => lowered.get(name.toLowerCase()) ?? null };
}

describe('const DEFAULT_SECONDARY_ID', () => {
  test('the unclaimed slot answers to secondary', () => {
    resetProductForTests();
    expect(DEFAULT_SECONDARY_ID).toBe('secondary');
    expect(secondaryId()).toBe('secondary');
    expect(productAsStr('secondary')).toBe('secondary');
  });
});

describe('fn init_secondary_id', () => {
  test('a configured wire id wins', () => {
    resetProductForTests();
    expect(parseProduct('myclient')).toBeNull();
    initSecondaryId('myclient');
    expect(secondaryId()).toBe('myclient');
    expect(productAsStr('secondary')).toBe('myclient');
    expect(parseProduct('MyClient')).toBe('secondary');
    expect(parseProduct('myclient')).toBe('secondary');
  });

  test('empty ids are refused and cannot clobber a later real one', () => {
    resetProductForTests();
    initSecondaryId('   ');
    expect(secondaryId()).toBe('secondary');
    initSecondaryId('other');
    expect(secondaryId()).toBe('other');
    // first writer wins, exactly like OnceLock::set
    initSecondaryId('ignored');
    expect(secondaryId()).toBe('other');
  });
});

describe('fn as_str', () => {
  test('livemorph is a fixed literal, the secondary slot is configurable', () => {
    resetProductForTests();
    initSecondaryId('slotclient');
    expect(productAsStr('livemorph')).toBe('livemorph');
    expect(productAsStr('secondary')).toBe('slotclient');
  });
});

describe('fn parse', () => {
  test('every documented alias resolves', () => {
    resetProductForTests();
    for (const alias of ['livemorph', 'LM', 'morph', 'live-morph', ' LiveMorph ']) {
      expect(parseProduct(alias)).toBe('livemorph');
    }
    for (const alias of ['secondary', 'sec', 'second', 'product2', 'p2', 'SECONDARY']) {
      expect(parseProduct(alias)).toBe('secondary');
    }
    expect(parseProduct('unknown')).toBeNull();
    expect(parseProduct('')).toBeNull();
    expect(parseProduct('   ')).toBeNull();
  });
});

describe('fn from_headers_query', () => {
  test('header order and fallthrough', () => {
    resetProductForTests();
    expect(productFromHeadersQuery(headers({ 'X-Frontend-Id': 'secondary' }), '')).toBe('secondary');
    expect(productFromHeadersQuery(headers({ 'x-frontend-id': 'p2' }), '')).toBe('secondary');
    expect(productFromHeadersQuery(headers({ 'X-Client-Product': 'lm' }), '')).toBe('livemorph');
    expect(productFromHeadersQuery(headers({ 'x-client-product': 'livemorph' }), '')).toBe('livemorph');
  });

  test('an unknown header falls through to the query', () => {
    resetProductForTests();
    expect(productFromHeadersQuery(headers({ 'X-Frontend-Id': 'nope' }), 'product=secondary')).toBe(
      'secondary',
    );
  });

  test('the query accepts product and frontend_id', () => {
    resetProductForTests();
    expect(productFromHeadersQuery(headers({}), 'frontend_id=livemorph')).toBe('livemorph');
    expect(productFromHeadersQuery(headers({}), 'product=sec')).toBe('secondary');
    expect(productFromHeadersQuery(headers({}), 'a=1&product=p2&b=2')).toBe('secondary');
    expect(productFromHeadersQuery(headers({}), 'product=')).toBe('livemorph');
    expect(productFromHeadersQuery(headers({}), 'other=x')).toBe('livemorph');
  });

  test('nothing present is livemorph', () => {
    resetProductForTests();
    expect(productFromHeadersQuery(headers({}), '')).toBe('livemorph');
  });
});