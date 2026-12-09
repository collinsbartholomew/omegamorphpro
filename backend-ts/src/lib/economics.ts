/**
 * Wallet economics and the production sustainability gate.
 *
 * Port of the pure (database-free) half of `backend/src/services/billing.rs`:
 * `order_revenue_usd`, `decart_budget_from_payment`, `funding_analysis`,
 * `underfunded_packs`, `validate_production_economics`.
 *
 * `Config::validate()` calls the gate as rule 11, so this module must stay free
 * of any database, network or filesystem dependency and must not import
 * `config.ts` (which imports this one). A structural interface is used instead;
 * `Config` satisfies it implicitly.
 *
 * The gate's whole point: a catalog entry that sells more seconds of upstream
 * compute than its own payment funds is a structural loss that must fail the
 * boot in production. Naira pricing is checked at its real kobo value, not at
 * the USD list price, because the NGN charge is fixed independently of FX.
 */

import { fmtF64, fmtF64Fixed } from './format.js';
import { ACTIVATION_PLANS, CREDIT_PLANS, STARTER_PACK, TOKEN_PACKAGE_CATALOG } from './plans.js';

/** The economics fields of `Config` this module needs. */
export interface EconomicsConfig {
  readonly creditsPerSecond: number;
  readonly decartUsdPerSecond: number;
  readonly platformMarginRatio: number;
  readonly usdNgnRate: number;
}

/** The order fields `orderRevenueUsd` reads. */
export interface OrderRevenueFields {
  readonly currency: string;
  readonly amountSubunit: number;
  readonly amountUsd: number;
}

/** An underfunded catalog entry: its name plus the funded/sold second counts. */
export interface UnderfundedPack {
  readonly name: string;
  readonly fundedSeconds: number;
  readonly soldSeconds: number;
}

/**
 * USD actually collected for an order, derived from the charged subunit and
 * currency and never from the USD list price (which drifts from the naira
 * actually charged via FX).
 */
export function orderRevenueUsd(cfg: EconomicsConfig, order: OrderRevenueFields): number {
  if (order.currency.toLowerCase() === 'usd') {
    return order.amountSubunit / 100.0;
  }
  if (order.currency.toLowerCase() === 'ngn') {
    // `amount_subunit` is kobo (1/100 NGN); convert via the configured rate.
    return cfg.usdNgnRate > 0.0 ? order.amountSubunit / (cfg.usdNgnRate * 100.0) : order.amountUsd;
  }
  return order.amountUsd;
}

/** USD of Decart budget a payment funds after platform margin. */
export function decartBudgetFromPayment(cfg: EconomicsConfig, revenueUsd: number): number {
  const margin = Math.min(Math.max(cfg.platformMarginRatio, 0.0), 0.9);
  return Math.max(revenueUsd * (1.0 - margin), 0.0);
}

/**
 * `(funded_seconds, sold_seconds)` for a pack: how much upstream compute the
 * payment funds versus how much compute the sold credits entitle.
 */
export function fundingAnalysis(cfg: EconomicsConfig, revenueUsd: number, credits: number): readonly [number, number] {
  const funded = cfg.decartUsdPerSecond > 0.0 ? decartBudgetFromPayment(cfg, revenueUsd) / cfg.decartUsdPerSecond : 0.0;
  const sold = cfg.creditsPerSecond > 0.0 ? credits / cfg.creditsPerSecond : 0.0;
  return [funded, sold];
}

/**
 * Every catalog entry whose sold compute exceeds its funded compute. Ordering is
 * fixed: token packs, activation plans, credit plans, starter pack.
 */
export function underfundedPacks(cfg: EconomicsConfig): UnderfundedPack[] {
  const out: UnderfundedPack[] = [];
  const check = (name: string, usd: number, credits: number): void => {
    const [funded, sold] = fundingAnalysis(cfg, usd, credits);
    if (sold > funded + 1e-9) {
      out.push({ name, fundedSeconds: funded, soldSeconds: sold });
    }
  };
  for (const pack of TOKEN_PACKAGE_CATALOG) {
    // Token packs carry both a USD list price and a fixed NGN charge. Check the
    // smaller actual revenue so selecting either supported currency cannot sell
    // seconds the payment does not fund.
    const ngnRevenue = cfg.usdNgnRate > 0.0 ? pack.price_ngn_kobo / (cfg.usdNgnRate * 100.0) : 0.0;
    check(`token-pack:${pack.key}`, Math.min(pack.price_usd, ngnRevenue), pack.credits);
  }
  for (const plan of ACTIVATION_PLANS) {
    check(`activation:${plan.id}`, plan.dollars, plan.credits);
  }
  for (const plan of CREDIT_PLANS) {
    check(`credit-plan:${plan.id}`, plan.dollars, plan.credits);
  }
  const [starterUsd, starterCredits] = STARTER_PACK;
  check('starter-pack', starterUsd, starterCredits);
  return out;
}

/**
 * Production must never boot with a catalog that promises more upstream compute
 * than its revenue funds. Development keeps only the startup warning, so this
 * returns `null` outside production.
 */
export function validateProductionEconomics(cfg: EconomicsConfig, isProduction: boolean): string | null {
  if (!isProduction) return null;
  const underfunded = underfundedPacks(cfg);
  if (underfunded.length === 0) return null;
  const details = underfunded
    .map((entry) => `${entry.name}: funds ${fmtF64Fixed(entry.fundedSeconds, 2)}s but sells ${fmtF64Fixed(entry.soldSeconds, 2)}s`)
    .join('; ');
  return (
    `unsustainable catalog economics: ${details}. Require credits / CREDITS_PER_SECOND <= revenue_usd * ` +
    `(1 - PLATFORM_MARGIN_RATIO) / DECART_USD_PER_SECOND for every pack (token packs use the lower of their ` +
    `USD and NGN revenue). Adjust CREDITS_PER_SECOND, DECART_USD_PER_SECOND, PLATFORM_MARGIN_RATIO, ` +
    `USD_NGN_RATE, or catalog pricing; see backend/docs/ECONOMICS.md for a valid example`
  );
}

/**
 * Development-only startup report: one warning line per underfunded entry plus
 * the same remediation hint `main.rs` prints. Returns the lines to log rather
 * than logging, so `index.ts` keeps a single logging path.
 */
export function economicsWarningReport(cfg: EconomicsConfig): string[] {
  const underfunded = underfundedPacks(cfg);
  if (underfunded.length === 0) return [];
  const lines = underfunded.map(
    (entry) =>
      `UNSUSTAINABLE PACK ${entry.name}: funds ${fmtF64Fixed(entry.fundedSeconds, 2)}s ` +
      `but sells ${fmtF64Fixed(entry.soldSeconds, 2)}s at ` +
      `${fmtF64(cfg.creditsPerSecond)} credits/s`,
  );
  lines.push(
    'Production refuses to boot with these values; adjust CREDITS_PER_SECOND, DECART_USD_PER_SECOND, ' +
      'PLATFORM_MARGIN_RATIO, USD_NGN_RATE or catalog pricing',
  );
  return lines;
}
