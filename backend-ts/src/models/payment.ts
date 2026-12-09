/**
 * Payment orders, the token-pack catalog and the settlement snapshot.
 *
 * Port of `backend/src/models/payment.rs` plus `PlatformWallet` from
 * `backend/src/services/billing.rs:28`.
 */

import type { MongoDate } from './user.js';

export interface TokenPackage {
  key: string;
  name: string;
  /** Platform credits granted to the user after successful payment. */
  credits: number;
  /** Price in major units (e.g. 20.0 = $20). */
  price_usd: number;
  /** Price in kobo for Paystack NGN (optional display). */
  price_ngn_kobo: number;
  popular: boolean;
}

export interface PaymentOrder {
  /** `#[serde(rename = "_id")] pub id` */
  _id: string;
  user_id: string;
  product: string;
  package_key: string;
  credits: number;
  amount_usd: number;
  /** Amount charged in the payment provider's subunit (e.g. kobo, cents). */
  amount_subunit: number;
  /** NGN | USD */
  currency: string;
  /** paystack | manual | crypto | nowpayments */
  provider: string;
  /** pending | paid | failed | expired | provisioned */
  status: string;
  /** Paystack reference or NOWPayments payment_id. */
  provider_ref: string | null;
  provider_access_code: string | null;
  authorization_url: string | null;
  /** Crypto invoice fields (USDT / NOWPayments). */
  pay_address: string | null;
  pay_amount: number | null;
  pay_currency: string | null;
  network: string | null;
  crypto_status: string | null;
  /** activation | starter_pack | upgrade | renew | credits */
  kind: string | null;
  plan: string | null;
  /**
   * Plan the user held when an upgrade order was created. Settlement must
   * revalidate this before honoring the discounted price.
   */
  source_plan: string | null;
  /** HMAC hash of the activation key (hash-at-rest; never the plaintext). */
  access_key_hash: string | null;
  /**
   * Transient plaintext, set only in-memory right after minting so the
   * verify/status response can surface it exactly once. `#[serde(skip)]`:
   * never persisted.
   */
  access_key_plain: string | null;
  /** Device fingerprint sent by the client for abuse detection / multi-device. */
  device_id: string | null;
  created_at: MongoDate;
  paid_at: MongoDate | null;
  /**
   * When a settle worker claimed the order for provisioning. Crash-recovery
   * staleness is measured from this, never from `paid_at`.
   */
  claimed_at: MongoDate | null;
  provisioned_at: MongoDate | null;
  /**
   * Exactly-once credit mutex: set atomically by the settle worker that owns
   * the user/wallet `$inc`, so a crash + reclaim can never double-credit.
   */
  credit_applied: boolean | null;
  /**
   * True when the provider init failed outside production and the order was
   * left as a dev-only pending row with a fake reference. Never true in
   * production.
   */
  dev_mode: boolean | null;
}

/**
 * Wallet economics persisted on the order when settlement is claimed.
 *
 * Deliberately a separate, optional decode view rather than new required fields
 * on `PaymentOrder`: older order rows predate settlement snapshots. Refunds use
 * a complete snapshot when present and must make their legacy recomputation
 * fallback explicit.
 */
export interface PaymentSettlementSnapshot {
  revenue_usd: number | null;
  decart_budget_usd: number | null;
}

/**
 * `PaymentSettlementSnapshot::complete_amounts` — the original funded amounts,
 * returned only when the snapshot is complete and safe for wallet arithmetic.
 */
export function completeAmounts(snapshot: PaymentSettlementSnapshot): [number, number] | null {
  const revenue = snapshot.revenue_usd;
  const budget = snapshot.decart_budget_usd;
  if (
    revenue === null ||
    budget === null ||
    !Number.isFinite(revenue) ||
    !Number.isFinite(budget) ||
    revenue < 0 ||
    budget < 0
  ) {
    return null;
  }
  return [revenue, budget];
}

/** `TokenPackage::catalog()` — the order of these entries is part of the API. */
export function tokenPackageCatalog(): readonly TokenPackage[] {
  return [
    {
      key: 'basic',
      name: 'Spark',
      credits: 500.0,
      price_usd: 5.0,
      price_ngn_kobo: 750_000,
      popular: false,
    },
    {
      key: 'starter',
      name: 'Creator',
      credits: 1_200.0,
      price_usd: 10.0,
      price_ngn_kobo: 1_500_000,
      popular: false,
    },
    {
      key: 'mid',
      name: 'Studio',
      credits: 3_000.0,
      price_usd: 20.0,
      price_ngn_kobo: 3_000_000,
      popular: true,
    },
    {
      key: 'pro',
      name: 'Stage',
      credits: 8_000.0,
      price_usd: 45.0,
      price_ngn_kobo: 6_750_000,
      popular: false,
    },
  ];
}

/** `TokenPackage::by_key` — first match in catalog order. */
export function tokenPackageByKey(key: string): TokenPackage | null {
  return tokenPackageCatalog().find((pack) => pack.key === key) ?? null;
}

/**
 * The platform wallet — a single shared ledger in the primary database.
 *
 * There is exactly one Decart API key (one shared upstream account), so the
 * Decart budget it tracks is a single global resource. Product revenue is still
 * recorded per-product on the order rows.
 */
export interface PlatformWallet {
  /** `#[serde(rename = "_id")]` — always the fixed string `"platform"`. */
  _id: string;
  /** USD reserved for Decart usage (prepaid from user payments). */
  decart_budget_usd: number;
  /** Lifetime user payments settled (USD-equivalent). */
  revenue_usd: number;
  updated_at: MongoDate;
}

export const WALLET_ID = 'platform';