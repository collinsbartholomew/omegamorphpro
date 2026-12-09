/**
 * Settlement and wallet economics — the `billing.rs` lookup path.
 *
 * `backend/src/services/billing.rs` (2375 lines) is where the Rust settle
 * worker lives, so implementers look for `services/billing.ts` when they need
 * settlement, the platform wallet, or the operation key. This module preserves
 * that lookup path.
 *
 * The implementations themselves are in `services/refund.ts`, because that file
 * already owns the wallet, the settlement snapshot and every exactly-once marker
 * the settle machine drives; a second module holding the same code would either
 * duplicate the idempotency rules or create an import cycle between
 * `routes/payments.ts` and `services/billing.ts`. Re-exporting keeps one
 * reviewable implementation and the Rust module name stable.
 *
 * This is a re-export module only: it contains no logic and no collections of
 * its own. If you are here to change behaviour, change `services/refund.ts`.
 */

/**
 * Settlement.
 *
 * `settleAndProvision` resolves the product store from the order's own
 * `product` field; `settleAndProvisionIn` takes the authoritative store the
 * order was loaded from and is the one every handler should call, because a
 * legacy order's missing `product` field must not re-route settlement.
 */
export { settleAndProvision, settleAndProvisionIn } from './refund.js';

/**
 * License reconciliation and deterministic activation-secret recovery
 * (`routes/keys.rs:607` / `:714` call sites).
 */
export {
  synchronizeUserToLicense,
  recoverActivationSecretForKey,
  recoverActivationSecretForOrder,
  activationPlaintextForOrder,
} from './refund.js';

/** The audit-only crash reconciler for missing `purchase` ledger rows. */
export { reconcileOrphanedProvisions } from './refund.js';

/**
 * The platform wallet — a SINGLE shared ledger in the primary database
 * (`_id = "platform"`), because there is exactly one Decart API key.
 */
export {
  getOrCreateWallet,
  orderOperationKey,
  reverseWalletForRefund,
  reverseWalletForRefundIn,
} from './refund.js';

/** Wallet economics and the snapshot guard, re-exported with their Rust names. */
export {
  requireSafeSettlementAmounts,
  settlementAmountsOrLegacy,
  settlementSnapshotFromDocument,
  legacyWalletMarkerOwnedByOrder,
  ordersCollection,
  usersForOrderLocation,
  storeOf,
  findRefundReceipt,
  isDuplicateKeyError,
  settledUserFromDocument,
  type SettledUser,
} from './refund.js';

export type { PaymentOrder, PlatformWallet, PaymentSettlementSnapshot } from '../models/payment.js';
