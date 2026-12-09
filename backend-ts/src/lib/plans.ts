/**
 * Plan catalogues.
 *
 * Port of `backend/src/services/plans.rs` (185 lines) and the
 * `TokenPackage::catalog()` half of `backend/src/models/payment.rs`.
 *
 * These constants are load-bearing beyond display: `validate_production_economics`
 * walks every entry at boot and refuses to start when a pack sells more compute
 * than its payment funds. A single changed price silently changes the boot gate,
 * so the values below are transcribed, never "tidied".
 */

/** A plan row from the activation / credit grids. */
export interface Plan {
  readonly id: string;
  readonly name: string;
  readonly dollars: number;
  readonly credits: number;
  readonly popular: boolean;
}

/**
 * `TokenPackage` is declared in `src/models/payment.ts` (the serde-derived model),
 * which owns the field names, and re-exported here so the plan catalogue and the
 * document layer can never drift apart. The wire names are snake_case: see
 * PARITY-SPEC §2a.
 */
export type { TokenPackage } from '../models/payment.js';

import type { TokenPackage } from '../models/payment.js';

/**
 * Annual-license activation plans (the Secondary product's gate grid).
 * Source: `plans.rs:24-28`.
 */
export const ACTIVATION_PLANS: readonly Plan[] = [
  { id: 'starter', name: 'Starter', dollars: 20.0, credits: 300.0, popular: false },
  { id: 'creator', name: 'Creator', dollars: 75.0, credits: 500.0, popular: true },
  { id: 'pro', name: 'Pro', dollars: 120.0, credits: 2_000.0, popular: false },
];

/** Credit top-up plans. Source: `plans.rs:31-37`. */
export const CREDIT_PLANS: readonly Plan[] = [
  { id: 'test', name: 'Test', dollars: 0.5, credits: 50.0, popular: false },
  { id: 'starter', name: 'Starter', dollars: 20.0, credits: 1_000.0, popular: false },
  { id: 'pro', name: 'Pro', dollars: 60.0, credits: 5_000.0, popular: true },
  { id: 'premium', name: 'Premium', dollars: 150.0, credits: 10_000.0, popular: false },
  { id: 'elite', name: 'Elite', dollars: 550.0, credits: 50_000.0, popular: false },
];

/**
 * Starter Pack ("try first") pricing: `(usd, credits)`.
 * Source: `plans.rs:41`.
 */
export const STARTER_PACK: readonly [number, number] = [10.0, 500.0];

/**
 * Token packs for the primary product. Source: `models/payment.rs:116-151`.
 * `popular: true` is on `mid` only.
 */
export const TOKEN_PACKAGE_CATALOG: readonly TokenPackage[] = [
  { key: 'basic', name: 'Spark', credits: 500.0, price_usd: 5.0, price_ngn_kobo: 750_000, popular: false },
  { key: 'starter', name: 'Creator', credits: 1_200.0, price_usd: 10.0, price_ngn_kobo: 1_500_000, popular: false },
  { key: 'mid', name: 'Studio', credits: 3_000.0, price_usd: 20.0, price_ngn_kobo: 3_000_000, popular: true },
  { key: 'pro', name: 'Stage', credits: 8_000.0, price_usd: 45.0, price_ngn_kobo: 6_750_000, popular: false },
];

/** `TokenPackage::by_key`. */
export function tokenPackageByKey(key: string): TokenPackage | null {
  return TOKEN_PACKAGE_CATALOG.find((pack) => pack.key === key) ?? null;
}

/** `activation_plan(id)`. */
export function activationPlan(id: string): Plan | null {
  return ACTIVATION_PLANS.find((plan) => plan.id === id) ?? null;
}

/** `credit_plan(id)`. */
export function creditPlan(id: string): Plan | null {
  return CREDIT_PLANS.find((plan) => plan.id === id) ?? null;
}

/** `resolve_plan(id)` — activation ids first, then credit-plan ids. */
export function resolvePlan(id: string): Plan | null {
  return activationPlan(id) ?? creditPlan(id);
}

/** `activation_features(id)` — the gate grid feature list. */
export function activationFeatures(id: string): readonly string[] {
  switch (id) {
    case 'starter':
      return ['Face Swap', 'Recording / Snapshots', 'Video Tutorials'];
    case 'creator':
      return [
        'Everything in Starter',
        'Voice Changer',
        'Creator Program',
        '15% Referral Commission',
        'Background Change',
      ];
    case 'pro':
      return ['Everything in Creator', '1-on-1 Setup Call', 'Priority Support'];
    default:
      return [];
  }
}

/**
 * `upgrade_pricing(from, to)` — the discounted `(dollars, credits)` for a
 * plan upgrade, `null` when the transition is not offered.
 */
export function upgradePricing(fromPlan: string, toPlan: string): readonly [number, number] | null {
  const from = fromPlan.toLowerCase();
  const to = toPlan.toLowerCase();
  if (from === 'starter' && to === 'creator') return [50.0, 500.0];
  if (from === 'starter' && to === 'pro') return [100.0, 2_000.0];
  if (from === 'creator' && to === 'pro') return [40.0, 2_000.0];
  return null;
}
