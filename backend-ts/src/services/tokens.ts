/**
 * Token provisioning after payment settlement.
 *
 * Port of `backend/src/services/tokens.rs` (27 lines) — thin delegators to the
 * settlement/entitlement engine. That engine lives in `src/services/refund.ts`
 * and is re-exported from `src/services/billing.ts`, which preserves the Rust
 * `services::billing` module layout as the lookup path.
 */

import type { Db } from '../lib/db.js';
import type { Config } from '../lib/config.js';
import type { ProductId } from '../lib/product.js';
import type { PaymentOrder } from '../models/payment.js';
import { settleAndProvision, settleAndProvisionIn, type SettledUser } from '../services/billing.js';

/** Preferred entry after order.status == "paid". */
export async function provisionOrder(db: Db, cfg: Config, order: PaymentOrder): Promise<SettledUser> {
  return settleAndProvision(db, cfg, order);
}

/** Entry with the authoritative storage product (the collection the order was
 *  actually loaded from). Preferred whenever find_order_any_db resolved it. */
export async function provisionOrderIn(
  db: Db,
  cfg: Config,
  order: PaymentOrder,
  storage: ProductId,
): Promise<SettledUser> {
  return settleAndProvisionIn(db, cfg, order, storage);
}
