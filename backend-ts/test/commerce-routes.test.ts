/**
 * Commerce-route pure-function parity tests.
 *
 * Mirrors the in-file Rust `#[cfg(test)]` cases for `services::plans`,
 * `services::orders` and `routes::referral` (the parts that need no Mongo):
 * pricing resolution, provider normalisation, the created-order JSON shape, the
 * product-aware plan grids (with the camelCase `timeLabel` key per §2b), and
 * the Secondary-only referral gate.
 */

import { test, expect } from 'bun:test';

import { resolvePricing, normalizeProvider, createdOrderJson, type CreatedOrder } from '../src/services/orders.js';
import { plansFor } from '../src/services/plans.js';
import { referralsEnabled } from '../src/routes/referral.js';

test('resolve_pricing resolves kind and plan', () => {
  expect(resolvePricing('starter_pack', 'x')).toEqual([10.0, 500.0]);
  expect(resolvePricing('activation', 'creator')).toEqual([75.0, 500.0]);
  expect(resolvePricing('activation', 'starter')).toEqual([20.0, 300.0]);
  expect(resolvePricing('credits', 'elite')).toEqual([550.0, 50_000.0]);
  expect(resolvePricing('credits', 'test')).toEqual([0.5, 50.0]);
  expect(resolvePricing('upgrade', 'pro')).toEqual([120.0, 2_000.0]);
  expect(resolvePricing('renew', 'starter')).toEqual([20.0, 300.0]);
  expect(resolvePricing('unknown', 'starter')).toBeNull();
  expect(resolvePricing('activation', 'does-not-exist')).toBeNull();
});

test('normalize_provider maps aliases and lowercases', () => {
  expect(normalizeProvider('paystack')).toBe('paystack');
  expect(normalizeProvider('PayStack')).toBe('paystack');
  expect(normalizeProvider('crypto')).toBe('nowpayments');
  expect(normalizeProvider('usdt')).toBe('nowpayments');
  expect(normalizeProvider('nowpayments')).toBe('nowpayments');
  expect(normalizeProvider('flutterwave')).toBe('flutterwave');
  expect(normalizeProvider('fw')).toBe('flutterwave');
  expect(normalizeProvider('Stripe')).toBe('stripe');
});

test('created_order_json emits the literal wire keys', () => {
  const created: CreatedOrder = {
    order_id: 'o-1',
    kind: 'activation',
    plan: 'creator',
    credits: 500,
    amount_usd: 75,
    amount_subunit: 7_500,
    currency: 'NGN',
    provider: 'paystack',
    status: 'pending',
    product: 'secondary',
    dev_mode: false,
    authorization_url: 'https://pay/abc',
    reference: 'ref-1',
    pay_address: null,
    pay_amount: null,
    pay_currency: null,
    network: null,
    crypto_status: null,
  };
  const json = createdOrderJson(created);
  expect(json['ok']).toBe(true);
  expect(json['order_id']).toBe('o-1');
  expect(json['dev_mode']).toBe(false);
  expect(json['reference']).toBe('ref-1');
  // snake_case wire keys; no camelCase on this body.
  expect(json['amount_usd']).toBe(75);
  expect(json['authorization_url']).toBe('https://pay/abc');
  expect(Object.prototype.hasOwnProperty.call(json, 'amountUsd')).toBe(false);
});

test('plans_for is product aware and keeps the camelCase timeLabel key', () => {
  const secondary = plansFor('secondary');
  const elite = secondary.find((p) => p['id'] === 'elite');
  expect(elite).toBeDefined();
  expect(elite?.['timeLabel']).toBe('~139 min');
  expect(elite?.['popular']).toBe(false);
  expect(elite?.['dollars']).toBe(550.0);
  expect(Array.isArray(elite?.['features'])).toBe(true);

  const liveMorph = plansFor('livemorph');
  const basic = liveMorph.find((p) => p['id'] === 'basic');
  expect(basic?.['name']).toBe('Spark');
  expect(basic?.['dollars']).toBe(5.0); // price_usd mapped to `dollars`
  // LiveMorph token-pack projection carries NO timeLabel/features keys.
  expect(Object.prototype.hasOwnProperty.call(basic ?? {}, 'timeLabel')).toBe(false);
  expect(Object.prototype.hasOwnProperty.call(basic ?? {}, 'features')).toBe(false);
});

test('referrals_enabled is Secondary-only', () => {
  expect(referralsEnabled('secondary')).toBe(true);
  expect(referralsEnabled('livemorph')).toBe(false);
});
