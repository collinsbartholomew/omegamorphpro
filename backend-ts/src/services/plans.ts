/**
 * Plan service: the product-aware JSON plan payloads consumed by the settings
 * routes.
 *
 * Port of the `plans_for` half of `backend/src/services/plans.rs` (185 lines).
 * The frozen constants themselves live in `src/lib/plans.ts` and are re-exported
 * here so a route imports one module for both data and shaping.
 *
 * §2b (PARITY-SPEC): the Secondary route emits the literal camelCase key
 * `timeLabel` from the Rust `json!` macro — the wire key is NOT `time_label`.
 */

import { CREDIT_PLANS, TOKEN_PACKAGE_CATALOG } from '../lib/plans.js';
import type { ProductId } from '../lib/product.js';

export {
  ACTIVATION_PLANS,
  CREDIT_PLANS,
  STARTER_PACK,
  TOKEN_PACKAGE_CATALOG,
  activationPlan,
  creditPlan,
  resolvePlan,
  tokenPackageByKey,
  upgradePricing,
  activationFeatures,
} from '../lib/plans.js';
export type { Plan, TokenPackage } from '../lib/plans.js';

/**
 * `plans_for(product)` — Secondary gets the credit-top-up grid (with the extra
 * `timeLabel`/`features` keys the reference gate renders); LiveMorph gets the
 * token-pack projection. Both emit the literal `id/name/dollars/credits/popular`
 * shape from the Rust `json!` macro.
 */
export function plansFor(product: ProductId): readonly Record<string, unknown>[] {
  if (product === 'secondary') {
    return CREDIT_PLANS.map((plan) => ({
      id: plan.id,
      name: plan.name,
      dollars: plan.dollars,
      credits: plan.credits,
      popular: plan.popular,
      timeLabel: secondaryCreditTimeLabel(plan.id),
      features: secondaryCreditFeatures(plan.id),
    }));
  }
  return TOKEN_PACKAGE_CATALOG.map((pack) => ({
    id: pack.key,
    name: pack.name,
    dollars: pack.price_usd,
    credits: pack.credits,
    popular: pack.popular,
  }));
}

/** `plans.rs` Secondary `time_label` closure (approximate durations at 6 cr/s). */
function secondaryCreditTimeLabel(id: string): string {
  switch (id) {
    case 'test':
      return '~8 sec';
    case 'starter':
      return '~3 min';
    case 'pro':
      return '~14 min';
    case 'premium':
      return '~28 min';
    case 'elite':
      return '~139 min';
    default:
      return '';
  }
}

/** `plans.rs` Secondary `features` closure. */
function secondaryCreditFeatures(id: string): string[] {
  const base = ['Full AI engine access', 'OBS / Theatre mode'];
  if (id === 'starter') {
    return ['Full AI engine access', 'All presets included', 'OBS / Theatre mode'];
  }
  if (id === 'test') {
    return base;
  }
  return ['Full AI engine access', 'All presets included', 'OBS / Theatre mode', 'Priority Support'];
}
