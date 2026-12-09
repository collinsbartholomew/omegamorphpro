/**
 * Refunds and wallet economics.
 *
 * Port of the refund half of `backend/src/routes/payments.rs` (1340-2138) plus
 * the wallet/settlement helpers in `backend/src/services/billing.rs` that the
 * refund machine drives.
 *
 * Why these live together and not in a `services/billing.ts`: `billing.rs` is
 * not one of this port's payment-surface files, but its wallet, operation-key
 * and legacy-marker helpers have exactly one other consumer — `settleAndProvision`
 * in `routes/payments.ts`. Keeping them beside the machine that owns their
 * idempotency rules avoids a circular import between the two files and keeps
 * every "exactly once" marker in one reviewable place.
 *
 * There are no partial refunds anywhere in this file: `take` is clamped to
 * `order.credits` but never parameterised by the caller (`payments.rs:1333-1338`).
 */

import { createHmac } from 'node:crypto';

import {
  accessKeysSecondary,
  ledger,
  ledgerSecondary,
  paymentOrders,
  paymentOrdersSecondary,
  platformWallet,
  users,
  usersSecondary,
  type Db,
} from '../lib/db.js';
import {
  hasField,
  idFilter,
  readBool,
  readDate,
  readNumber,
  readString,
  type Document,
  type DocumentRow,
} from '../lib/document.js';
import type { Config } from '../lib/config.js';
import { badRequest, conflict, internal, notFound, type AppError } from '../lib/errors.js';
import { newId, otpPepper } from '../lib/crypto.js';
import { error, info, warn } from '../lib/logger.js';
import {
  completeAmounts,
  WALLET_ID,
  type PaymentOrder,
  type PaymentSettlementSnapshot,
  type PlatformWallet,
} from '../models/payment.js';
import { productAsStr, type ProductId } from '../lib/product.js';
import { verifyTransaction as flutterwaveVerifyTransaction } from './flutterwave.js';
import { decartBudgetFromPayment as decartBudgetFromRevenue, orderRevenueUsd } from '../lib/economics.js';

/** `services/http_client.rs`: one pool, 30 s timeout, never follow redirects. */
const REQUEST_TIMEOUT_MS = 30_000;

/** `CARGO_PKG_NAME` — the literal crate name from `backend/Cargo.toml`. */
const CRATE_NAME = 'livemorph-backend';

/**
 * `order_operation_key` — `billing.rs:132-134`.
 *
 * `format!("{}:{storage}:{order_id}", env!("CARGO_PKG_NAME"))`.
 *
 * The product segment is load-bearing: order UUIDs *can* collide across the two
 * independent databases (imported/legacy rows), and without it one product's
 * marker would suppress the other's funding or refund.
 */
export function orderOperationKey(storage: ProductId, orderId: string): string {
  return `${CRATE_NAME}:${productAsStr(storage)}:${orderId}`;
}

/**
 * The order collection for a store.
 *
 * Rust re-derives this at every call site (`db.db.collection("payment_orders")`
 * vs `db.payment_orders_secondary()`); the frozen `db.ts` accessors are the
 * same split, so the two databases stay authoritative per call.
 */
export function ordersCollection(handle: Db, isSecondary: boolean) {
  return isSecondary ? paymentOrdersSecondary(handle) : paymentOrders(handle);
}

/** The database handle for a store — kept for the secondary-only paths. */
export function storeOf(handle: Db, isSecondary: boolean) {
  return isSecondary ? handle.dbSecondary : handle.db;
}

/** The user collection for a store (`users_for_order_location`, payments.rs:780-790). */
export function usersForOrderLocation(handle: Db, isSecondary: boolean) {
  return isSecondary ? usersSecondary(handle) : users(handle);
}

// ── Provider refund classification ───────────────────────────────────────────

/**
 * `ProviderRefundStage` + `classify_provider_refund_status`.
 *
 * Only explicit terminal success is a confirmed refund. Accepted/queued and
 * unknown statuses stay Pending — they must never be presented as money
 * returned merely because the provider accepted an API request.
 */
export type ProviderRefundStage = 'confirmed' | 'failed' | 'pending';

export function classifyProviderRefundStatus(status: string | null): ProviderRefundStage {
  const lowered = (status ?? '').trim().toLowerCase();
  if (
    lowered === 'confirmed' ||
    lowered === 'completed' ||
    lowered === 'processed' ||
    lowered === 'refunded' ||
    lowered === 'success' ||
    lowered === 'successful'
  ) {
    return 'confirmed';
  }
  if (lowered === 'failed' || lowered === 'failure' || lowered === 'cancelled' || lowered === 'canceled' || lowered === 'rejected') {
    return 'failed';
  }
  return 'pending';
}

/**
 * `ProviderRefundOutcome`.
 *
 * `Confirmed(status)` carries the provider's own status string so the order row
 * records what the provider actually said, not our interpretation of it.
 */
export type ProviderRefundOutcome =
  | { readonly kind: 'confirmed'; readonly providerStatus: string }
  | { readonly kind: 'pending'; readonly providerStatus: string };

/**
 * `ProviderRefundError` — `Rejected` is a definitive refusal with no uncertain
 * remote mutation, `Uncertain` means the outcome is unknowable (timeout after
 * submission) and the order must go to review rather than be retried.
 */
export type ProviderRefundError =
  | { readonly kind: 'rejected'; readonly error: AppError }
  | { readonly kind: 'uncertain'; readonly error: AppError };

const rejected = (message: string): ProviderRefundError => ({
  kind: 'rejected',
  error: badRequest(message),
});

const uncertain = (message: string): ProviderRefundError => ({
  kind: 'uncertain',
  error: conflict(message),
});

/**
 * `refund_stage_from_response` — the shared HTTP-outcome classifier.
 *
 * A 5xx is UNCERTAIN, not rejected: the request may have been accepted and
 * applied server-side, so resubmitting could refund twice.
 */
export function refundStageFromResponse(
  httpStatus: number,
  providerOk: boolean,
  dataStatus: string | null,
): ProviderRefundOutcome | ProviderRefundError {
  if (httpStatus >= 500) {
    return uncertain(
      'payment provider returned a server error after refund submission; reconcile before retrying',
    );
  }
  if (httpStatus < 200 || httpStatus >= 300 || !providerOk) {
    return rejected('payment provider rejected the refund');
  }
  switch (classifyProviderRefundStatus(dataStatus)) {
    case 'confirmed':
      return { kind: 'confirmed', providerStatus: (dataStatus ?? 'confirmed').toLowerCase() };
    case 'pending':
      return {
        kind: 'pending',
        providerStatus:
          dataStatus === null || dataStatus.length === 0
            ? 'accepted_unconfirmed'
            : dataStatus.toLowerCase(),
      };
    case 'failed':
      return rejected('payment provider reported that the refund failed');
  }
}

/** `urlencoding::encode` — Rust encodes everything except unreserved chars. */
function percentEncode(value: string): string {
  let out = '';
  for (const char of value) {
    if (/[A-Za-z0-9-_.~]/.test(char)) {
      out += char;
    } else {
      for (const byte of Buffer.from(char, 'utf8')) {
        out += `%${byte.toString(16).toUpperCase().padStart(2, '0')}`;
      }
    }
  }
  return out;
}

interface ProviderReply {
  readonly httpStatus: number;
  readonly text: string;
}

class TransportFailure extends Error {}

function causeMessage(cause: unknown): string {
  if (cause instanceof Error) {
    let text = cause.message;
    let source: unknown = cause.cause;
    while (source instanceof Error) {
      text = `${text}: ${source.message}`;
      source = source.cause;
    }
    return text;
  }
  return String(cause);
}

function parseJsonObject(text: string): Readonly<Record<string, unknown>> | null {
  let parsed: unknown;
  try {
    parsed = JSON.parse(text) as unknown;
  } catch {
    return null;
  }
  if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) return null;
  return parsed as Readonly<Record<string, unknown>>;
}

async function postJson(url: string, bearer: string, body: unknown): Promise<ProviderReply> {
  let response: Response;
  try {
    response = await fetch(url, {
      method: 'POST',
      redirect: 'manual',
      signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
      headers: {
        Authorization: `Bearer ${bearer}`,
        'Content-Type': 'application/json',
        Accept: 'application/json',
      },
      body: JSON.stringify(body),
    });
  } catch (cause) {
    throw new TransportFailure(causeMessage(cause));
  }
  return { httpStatus: response.status, text: await response.text() };
}

async function getJson(url: string, bearer: string): Promise<ProviderReply> {
  let response: Response;
  try {
    response = await fetch(url, {
      method: 'GET',
      redirect: 'manual',
      signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
      headers: { Authorization: `Bearer ${bearer}`, Accept: 'application/json' },
    });
  } catch (cause) {
    throw new TransportFailure(causeMessage(cause));
  }
  return { httpStatus: response.status, text: await response.text() };
}

function readPointerString(body: Readonly<Record<string, unknown>>, path: readonly string[]): string | null {
  let cursor: unknown = body;
  for (const segment of path) {
    if (typeof cursor !== 'object' || cursor === null || Array.isArray(cursor)) return null;
    cursor = (cursor as Record<string, unknown>)[segment];
  }
  return typeof cursor === 'string' ? cursor : null;
}

/**
 * `request_provider_refund` (`payments.rs:1414-1524`).
 *
 * The provider matrix: `manual` (dev only), `paystack`, `flutterwave`,
 * `nowpayments`/`crypto` (hard 409 — refunds need an off-chain dashboard
 * refund), anything else a 400.
 */
export async function requestProviderRefund(
  cfg: Config,
  order: PaymentOrder,
): Promise<ProviderRefundOutcome | ProviderRefundError> {
  const reference = order.provider_ref ?? '';
  switch (order.provider) {
    case 'manual': {
      if (isProduction(cfg) || !cfg.allowManualPayments) {
        return rejected('manual-payment refunds are local development operations only');
      }
      return { kind: 'confirmed', providerStatus: 'local_manual' };
    }
    case 'paystack': {
      const secret = nonEmpty(cfg.paystackSecretKey);
      if (secret === null) {
        return { kind: 'rejected', error: internal('PAYSTACK_SECRET_KEY not configured for refund') };
      }
      if (reference.length === 0) {
        return rejected('order has no provider reference');
      }
      let reply: ProviderReply;
      try {
        reply = await postJson('https://api.paystack.co/refund', secret, { transaction: reference });
      } catch {
        return uncertain(
          'Paystack refund outcome is unknown after a network failure; reconcile before retrying',
        );
      }
      const payload = parseJsonObject(reply.text);
      if (payload === null) {
        return uncertain('Paystack refund returned an unreadable outcome; reconcile before retrying');
      }
      const providerOk = payload['status'] === true;
      const dataStatus = readPointerString(payload, ['data', 'status']);
      return refundStageFromResponse(reply.httpStatus, providerOk, dataStatus);
    }
    case 'flutterwave': {
      const secret = nonEmpty(cfg.flutterwaveSecretKey);
      if (secret === null) {
        return {
          kind: 'rejected',
          error: internal('FLUTTERWAVE_SECRET_KEY not configured for refund'),
        };
      }
      // Flutterwave refunds require the NUMERIC transaction id, not the stored
      // tx_ref. Re-verify to obtain the authoritative id; this preflight has
      // not submitted a refund if it fails.
      let verified;
      try {
        verified = await flutterwaveVerifyTransaction(cfg, reference);
      } catch {
        return {
          kind: 'rejected',
          error: badRequest('could not resolve the Flutterwave transaction for refund'),
        };
      }
      const transactionId = verified.id;
      if (transactionId === null) {
        return rejected('Flutterwave transaction has no refundable id');
      }
      let reply: ProviderReply;
      try {
        reply = await postJson(
          `https://api.flutterwave.com/v3/transactions/${transactionId}/refund`,
          secret,
          {},
        );
      } catch {
        return uncertain(
          'Flutterwave refund outcome is unknown after a network failure; reconcile before retrying',
        );
      }
      const payload = parseJsonObject(reply.text);
      if (payload === null) {
        return uncertain('Flutterwave refund returned an unreadable outcome; reconcile before retrying');
      }
      // Flutterwave reports `status` as the STRING "success", not a bool.
      const providerOk = (readPointerString(payload, ['status']) ?? '').toLowerCase() === 'success';
      const dataStatus = readPointerString(payload, ['data', 'status']);
      return refundStageFromResponse(reply.httpStatus, providerOk, dataStatus);
    }
    case 'nowpayments':
    case 'crypto':
      return {
        kind: 'rejected',
        error: conflict(
          'NOWPayments refunds require an off-chain/provider-dashboard refund and reconciliation; no local revocation was performed',
        ),
      };
    default:
      return rejected(`refunds are not implemented for provider ${order.provider}`);
  }
}

/**
 * `poll_provider_refund` (`payments.rs:1526-1557`).
 *
 * Only Paystack and `manual` can be polled; a pending Flutterwave or
 * NOWPayments refund can never be auto-reconciled and returns the 409 telling
 * the operator to check the provider dashboard.
 *
 * Note the asymmetry with `request_provider_refund`: manual POLLING returns
 * Confirmed unconditionally, while manual SUBMISSION is production-blocked.
 */
export async function pollProviderRefund(
  cfg: Config,
  order: PaymentOrder,
): Promise<ProviderRefundOutcome | ProviderRefundError> {
  switch (order.provider) {
    case 'paystack': {
      const secret = nonEmpty(cfg.paystackSecretKey);
      if (secret === null) {
        return {
          kind: 'rejected',
          error: internal('PAYSTACK_SECRET_KEY not configured for refund status'),
        };
      }
      const reference = order.provider_ref ?? '';
      let reply: ProviderReply;
      try {
        reply = await getJson(`https://api.paystack.co/refund/${percentEncode(reference)}`, secret);
      } catch {
        return uncertain('Paystack refund status is temporarily unavailable; retry the status check');
      }
      const payload = parseJsonObject(reply.text);
      if (payload === null) {
        return uncertain('Paystack refund status was unreadable');
      }
      const providerOk = payload['status'] === true;
      const dataStatus = readPointerString(payload, ['data', 'status']);
      return refundStageFromResponse(reply.httpStatus, providerOk, dataStatus);
    }
    case 'manual':
      return { kind: 'confirmed', providerStatus: 'local_manual' };
    default:
      return {
        kind: 'rejected',
        error: conflict(
          'provider refund is pending and has no safe automatic status reconciliation; verify it in the provider dashboard',
        ),
      };
  }
}

function isProduction(cfg: Config): boolean {
  const env = cfg.rustEnv;
  return !(env === 'development' || env === 'dev' || env === 'local' || env === 'test');
}

function nonEmpty(value: string | null): string | null {
  return value !== null && value.length > 0 ? value : null;
}

// ── Wallet economics ─────────────────────────────────────────────────────────

/**
 * `get_or_create_wallet` (`billing.rs:49-78`).
 *
 * Creation is an atomic `$setOnInsert` upsert: two concurrent first-time settles
 * must not race into a duplicate-key 500 (which used to strand orders in
 * `provisioning`). A lost race re-reads the winner's row rather than returning
 * a duplicate.
 */
export async function getOrCreateWallet(handle: Db): Promise<PlatformWallet> {
  const wallet = platformWallet(handle);
  const existing = await wallet.findOne(idFilter({ _id: WALLET_ID }));
  if (existing !== null) return decodeWallet(existing);

  const now = new Date();
  const created: PlatformWallet = {
    _id: WALLET_ID,
    decart_budget_usd: 0.0,
    revenue_usd: 0.0,
    updated_at: now,
  };
  const result = await wallet.updateOne(
    idFilter({ _id: WALLET_ID }),
    { $setOnInsert: walletToSetOnInsertDocument(created) },
    { upsert: true },
  );
  if (result.upsertedId !== null) {
    return created;
  }
  const winner = await wallet.findOne(idFilter({ _id: WALLET_ID }));
  if (winner === null) throw internal('platform wallet missing after upsert');
  return decodeWallet(winner);
}

/**
 * The `bson::to_document(&w)` of a fresh wallet. `PlatformWallet` has no
 * `skip_serializing_if` fields, so every key is present — and `decart_budget_usd`
 * / `revenue_usd` must be written as BSON **Doubles** (PARITY-SPEC §16.2), which
 * the Node driver does for every finite JS number.
 */
function walletToSetOnInsertDocument(wallet: PlatformWallet): Document {
  return {
    _id: wallet._id,
    decart_budget_usd: wallet.decart_budget_usd,
    revenue_usd: wallet.revenue_usd,
    updated_at: wallet.updated_at,
  };
}

function decodeWallet(document: Document): PlatformWallet {
  return {
    _id: readString(document, '_id') ?? WALLET_ID,
    decart_budget_usd: readNumber(document, 'decart_budget_usd') ?? 0.0,
    revenue_usd: readNumber(document, 'revenue_usd') ?? 0.0,
    updated_at: readDateOrNow(document),
  };
}

function readDateOrNow(document: Document): Date {
  const value: unknown = document['updated_at'];
  return value instanceof Date ? value : new Date();
}

/**
 * `settlement_amounts_or_legacy` (`billing.rs:115-126`).
 *
 * The snapshot is authoritative. The fallback exists solely for orders settled
 * before snapshots were introduced; `used_legacy_fallback` lets callers (and the
 * logs) surface that they are mixing old and new FX/margin economics rather than
 * doing it silently.
 */
export function settlementAmountsOrLegacy(
  cfg: Config,
  order: PaymentOrder,
  snapshot: PaymentSettlementSnapshot,
): { readonly revenue: number; readonly budget: number; readonly usedLegacyFallback: boolean } {
  const complete = completeAmounts(snapshot);
  if (complete !== null) {
    const [revenue, budget] = complete;
    return { revenue, budget, usedLegacyFallback: false };
  }
  const revenue = orderRevenueUsd(cfg, {
    currency: order.currency,
    amountSubunit: order.amount_subunit,
    amountUsd: order.amount_usd,
  });
  const budget = decartBudgetFromRevenue(cfg, revenue);
  return { revenue, budget, usedLegacyFallback: true };
}

/** `decode_settlement_snapshot` — a wrong-typed/unreadable row reads as empty. */
export function settlementSnapshotFromDocument(document: Document): PaymentSettlementSnapshot {
  const revenue = readNumber(document, 'revenue_usd');
  const budget = readNumber(document, 'decart_budget_usd');
  // Rust's `from_document::<PaymentSettlementSnapshot>` requires both fields to
  // be f64-decodable; absent is therefore an incomplete snapshot, not a zero.
  return { revenue_usd: revenue, decart_budget_usd: budget };
}

/** `require_safe_settlement_amounts` (`billing.rs:152-164`). */
export function requireSafeSettlementAmounts(revenue: number, budget: number): void {
  if (
    !Number.isFinite(revenue) ||
    !Number.isFinite(budget) ||
    revenue < 0.0 ||
    budget < 0.0 ||
    budget > revenue + 1e-7
  ) {
    throw internal('unsafe settlement economics rejected (finite revenue >= budget >= 0 required)');
  }
}

/**
 * `legacy_wallet_marker_owned_by_order` (`billing.rs:170-186`).
 *
 * Bare wallet markers predate product-scoped operation IDs. They are safe to
 * honour only when the order id exists in exactly ONE product store; a collision
 * has no reliable ownership evidence and must fail closed rather than let one
 * product suppress the other's economics.
 */
export async function legacyWalletMarkerOwnedByOrder(
  handle: Db,
  orderId: string,
  storage: ProductId,
): Promise<boolean> {
  const other = storage === 'livemorph' ? handle.dbSecondary : handle.db;
  const collision = await other.collection('payment_orders').findOne(idFilter({ _id: orderId }));
  if (collision !== null) {
    throw conflict(
      `legacy wallet marker for order '${orderId}' is ambiguous across product stores; migrate it to a product-scoped operation id before settlement or reversal`,
    );
  }
  return true;
}

/**
 * `reverse_wallet_for_refund_in` (`billing.rs:204-319`) — nine ordered steps.
 *
 * Called from the refund handler (twice), the credit-free machine and the
 * sweeper's refund-recovery scan, so every step must be safe to re-run.
 */
export async function reverseWalletForRefundIn(
  handle: Db,
  cfg: Config,
  order: PaymentOrder,
  storage: ProductId,
): Promise<void> {
  const isSecondary = storage === 'secondary';
  const orders = ordersCollection(handle, isSecondary);

  // Step 1 — orders rejected before settlement have no wallet economics to
  // reverse. This check deliberately runs BEFORE the legacy-snapshot fallback: a
  // pre-snapshot `refund_required` row must not subtract unrelated funds.
  const rawOrder = await orders.findOne(idFilter({ _id: order._id }));
  if (rawOrder !== null) {
    // `get_bool(f).ok() == Some(false)` — the field is present and holds `false`.
    // A missing `refund_revoke_credits` is `None` and does NOT qualify.
    const creditFree =
      (hasField(rawOrder, 'refund_revoke_credits') && !readBool(rawOrder, 'refund_revoke_credits', false)) ||
      (order.status === 'refunded' &&
        hasField(rawOrder, 'credit_applied') &&
        !readBool(rawOrder, 'credit_applied', false));
    if (creditFree) {
      await orders.updateOne(
        idFilter({ _id: order._id, status: 'refunded' }),
        { $set: { wallet_reversed_at: new Date(), wallet_reversal_status: 'skipped_credit_free' } },
      );
      return;
    }
  }

  // Step 2 — load the settlement snapshot.
  if (rawOrder === null) throw notFound('order');
  const snapshot = settlementSnapshotFromDocument(rawOrder);

  // Step 3 — resolve (revenue, budget, used_legacy_fallback).
  const { revenue, budget, usedLegacyFallback } = settlementAmountsOrLegacy(cfg, order, snapshot);

  // Step 4 — safety gate.
  requireSafeSettlementAmounts(revenue, budget);
  if (usedLegacyFallback) {
    warn(
      `settlement economics snapshot missing or incomplete; using legacy FX/margin refund fallback order=${order._id}`,
    );
  }

  // Step 5 — ensure the wallet exists, compute the operation key.
  await getOrCreateWallet(handle);
  const operation = orderOperationKey(storage, order._id);

  // Step 6 — read the wallet once and evaluate markers.
  const wallet = platformWallet(handle);
  const walletDocument = await wallet.findOne(idFilter({ _id: WALLET_ID }));
  const hasMarker = (field: string, marker: string): boolean => {
    const value: unknown = walletDocument === null ? undefined : walletDocument[field];
    if (!Array.isArray(value)) return false;
    return value.some((item: unknown) => item === marker);
  };
  const bareMarkerPresent = hasMarker('refunded_orders', order._id) || hasMarker('funded_orders', order._id);
  const legacyMarkerOwned = bareMarkerPresent
    ? await legacyWalletMarkerOwnedByOrder(handle, order._id, storage)
    : false;
  const legacyRefunded = legacyMarkerOwned && hasMarker('refunded_orders', order._id);
  const legacyFunded = legacyMarkerOwned && hasMarker('funded_orders', order._id);

  // Step 7 — already reversed: stamp and return.
  if (hasMarker('refunded_orders', operation) || legacyRefunded) {
    await orders.updateOne(
      idFilter({ _id: order._id }),
      { $set: { wallet_reversed_at: new Date() } },
    );
    return;
  }

  // Step 8 — a complete snapshot proves the amounts, not that THIS wallet funded
  // the order. Subtracting without the funding marker could erase other
  // customers' economics after an imported/colliding order id.
  const wasFunded = hasMarker('funded_orders', operation) || legacyFunded;
  if (!wasFunded && !usedLegacyFallback) {
    error(`refund economics skipped: snapshotted order has no wallet funding marker order=${order._id}`);
    await orders.updateOne(
      idFilter({ _id: order._id }),
      { $set: { wallet_reversed_at: new Date(), wallet_reversal_status: 'skipped_unfunded' } },
    );
    return;
  }

  // Step 9 — reverse. Clamped at zero so a legacy row can never drive the
  // budget negative, and the marker is appended (never evicted: an evicted
  // marker lets a later retry reverse the same order twice).
  await wallet.updateOne(
    idFilter({ _id: WALLET_ID, refunded_orders: { $ne: operation } }),
    [
      {
        $set: {
          decart_budget_usd: {
            $max: [{ $subtract: [{ $ifNull: ['$decart_budget_usd', 0.0] }, budget] }, 0.0],
          },
          revenue_usd: {
            $max: [{ $subtract: [{ $ifNull: ['$revenue_usd', 0.0] }, revenue] }, 0.0],
          },
          refunded_orders: {
            $concatArrays: [{ $ifNull: ['$refunded_orders', []] }, [operation]],
          },
          updated_at: new Date(),
        },
      },
    ],
  );
  await orders.updateOne(
    idFilter({ _id: order._id }),
    { $set: { wallet_reversed_at: new Date(), wallet_reversal_status: 'reversed' } },
  );
}

/**
 * `reverse_wallet_for_refund` — the product-from-the-order-field entry point
 * (used by recovery workers that do not know which collection produced the row).
 */
export async function reverseWalletForRefund(
  handle: Db,
  cfg: Config,
  order: PaymentOrder,
): Promise<void> {
  const storage: ProductId = order.product === 'secondary' ? 'secondary' : 'livemorph';
  await reverseWalletForRefundIn(handle, cfg, order, storage);
}

// ── Refund receipts and the debit pipeline ───────────────────────────────────

/** `find_refund_receipt` — the FIRST receipt whose `order_id` matches. */
export function findRefundReceipt(
  user: Document,
  operation: string,
): Document | null {
  const receipts: unknown = user['refund_receipts'];
  if (!Array.isArray(receipts)) return null;
  for (const entry of receipts) {
    if (typeof entry !== 'object' || entry === null || Array.isArray(entry)) continue;
    const receipt = entry as Document;
    if (readString(receipt, 'order_id') === operation) return receipt;
  }
  return null;
}

/**
 * `refund_debit_pipeline` (`payments.rs:1571-1606`).
 *
 * Bonus-first split, both sides clamped at zero, computed as Mongo aggregation
 * expressions so the read-modify-write race the Rust avoids is not reintroduced
 * (PARITY-SPEC §16.3). Every `$ifNull` default is kept: a missing field would
 * otherwise make the whole expression null and silently deny the debit.
 */
export function refundDebitPipeline(order: PaymentOrder, operation: string): readonly Document[] {
  const total = {
    $add: [
      { $max: [{ $ifNull: ['$credit_balance', 0.0] }, 0.0] },
      { $max: [{ $ifNull: ['$bonus_balance', 0.0] }, 0.0] },
    ],
  };
  const take = { $max: [0.0, { $min: [order.credits, total] }] };
  const bonusBefore = { $max: [{ $ifNull: ['$bonus_balance', 0.0] }, 0.0] };
  const creditBefore = { $max: [{ $ifNull: ['$credit_balance', 0.0] }, 0.0] };
  const takeBonus = { $min: [bonusBefore, take] };
  const takeCredit = { $subtract: [take, takeBonus] };
  const newBonus = { $subtract: [bonusBefore, takeBonus] };
  const newCredit = { $subtract: [creditBefore, takeCredit] };
  const receipt: Document = {
    order_id: operation,
    revoked_credits: take,
    // Exact bonus-first inverse values survive any later recovery; a
    // credit-only $inc can no longer corrupt the original balance split.
    bonus_debited: takeBonus,
    credit_debited: takeCredit,
    credit_balance: newCredit,
    bonus_balance: newBonus,
    total: { $add: [newCredit, newBonus] },
    created_at: new Date(),
  };
  return [
    {
      $set: {
        bonus_balance: newBonus,
        credit_balance: newCredit,
        refunded_payment_orders: {
          $concatArrays: [{ $ifNull: ['$refunded_payment_orders', []] }, [operation]],
        },
        refund_receipts: {
          $concatArrays: [{ $ifNull: ['$refund_receipts', []] }, [receipt]],
        },
        updated_at: new Date(),
      },
    },
  ];
}

/**
 * `write_refund_audit` (`payments.rs:1608-1633`).
 *
 * The audit row's `_id` is `format!("refund:{}", order_operation_key(...))` — a
 * composite containing two colons plus the crate name. It is used as a ledger
 * `_id`, NOT as a `ref_id`, so it does not collide with the `(ref_id, kind)`
 * unique index; `ref_id` is the bare order id (PARITY-SPEC §16.12).
 */
export async function writeRefundAudit(
  handle: Db,
  storage: ProductId,
  order: PaymentOrder,
  receipt: Document,
  reason: string | null,
): Promise<void> {
  const ledgerColl = storage === 'secondary' ? ledgerSecondary(handle) : ledger(handle);
  const entry: DocumentRow = {
    _id: `refund:${orderOperationKey(storage, order._id)}`,
    user_id: order.user_id,
    delta: -(readNumber(receipt, 'revoked_credits') ?? 0.0),
    balance_after: readNumber(receipt, 'total') ?? 0.0,
    kind: 'refund',
    ref_id: order._id,
    note: reason,
    created_at: new Date(),
  };
  // `routes::credits::record_committed_audit` — a duplicate ledger row is
  // deliberately a SUCCESS (the balance mutation already committed); treating it
  // as an error makes a retry look failed and invites a second debit.
  try {
    await ledgerColl.insertOne(entry);
  } catch (cause) {
    if (!isDuplicateKeyError(cause)) {
      warn(`payment refund audit insert failed order=${order._id}`);
    }
  }
}

/** PARITY-SPEC §16.5: detect duplicates by code, never by message text. */
export function isDuplicateKeyError(cause: unknown): boolean {
  if (typeof cause !== 'object' || cause === null) return false;
  const code: unknown = (cause as { code?: unknown }).code;
  if (code === 11000) return true;
  const codeName: unknown = (cause as { codeName?: unknown }).codeName;
  return codeName === 'DuplicateKey';
}

// ── The credit-free refund machine ───────────────────────────────────────────

export type CreditFreeRefund =
  | { readonly kind: 'pending'; readonly providerStatus: string }
  | { readonly kind: 'refunded'; readonly already: boolean };

/**
 * `execute_credit_free_refund` (`payments.rs:1645-1815`).
 *
 * Refund an order rejected BEFORE wallet funding, user credit, or entitlement
 * application (duplicate starter pack / stale discounted upgrade). The endpoint
 * and the sweeper share this exact state machine so recovery cannot invent a
 * zero-day credit grant or bypass provider ambiguity handling.
 */
export async function executeCreditFreeRefund(
  handle: Db,
  cfg: Config,
  storage: ProductId,
  order: PaymentOrder,
): Promise<CreditFreeRefund> {
  const isSecondary = storage === 'secondary';
  const orders = ordersCollection(handle, isSecondary);

  // 1. Already refunded: reverse wallet economics and report the replay.
  if (order.status === 'refunded') {
    await reverseWalletForRefundIn(handle, cfg, order, storage);
    return { kind: 'refunded', already: true };
  }

  // 2. Only two source states are recoverable here.
  const initial = order.status === 'refund_required';
  const pending = order.status === 'refund_pending';
  if (!initial && !pending) {
    throw badRequest('only refund_required orders can use credit-free recovery');
  }

  // 3. A pending row must declare credit-freedom EXPLICITLY. A missing field
  //    defaults to `true` — fail closed.
  if (pending) {
    const raw = await orders.findOne(idFilter({ _id: order._id }));
    const revoke = raw === null ? true : readBool(raw, 'refund_revoke_credits', true);
    if (revoke) {
      throw conflict('refund requires the normal credit-revocation path');
    }
  }

  // 4. Claim the row.
  if (initial) {
    const claimed = await orders.updateOne(
      idFilter({ _id: order._id, status: 'refund_required' }),
      {
        $set: {
          status: 'refunding',
          refund_revoke_credits: false,
          refund_started_at: new Date(),
        },
      },
    );
    if (claimed.matchedCount === 0) {
      throw conflict('refund-required order state changed; retry');
    }
    order = { ...order, status: 'refunding' };
  }

  // 5. A previously confirmed provider refund never re-submits.
  let providerConfirmed = false;
  if (pending) {
    const raw = await orders.findOne(idFilter({ _id: order._id }));
    const stored = raw === null ? null : readString(raw, 'provider_refund_status');
    providerConfirmed = classifyProviderRefundStatus(stored) === 'confirmed';
  }

  // 6. Provider step.
  if (!providerConfirmed) {
    const submitting = order.status === 'refunding';
    if (submitting) {
      await orders.updateOne(
        idFilter({ _id: order._id, status: 'refunding' }),
        { $set: { provider_refund_started_at: new Date() } },
      );
    }
    const outcome = submitting
      ? await requestProviderRefund(cfg, order)
      : await pollProviderRefund(cfg, order);
    const resolved = resolveOutcome(outcome);
    if (resolved === null) {
      // A definitive rejection while submitting returns the order to
      // `refund_required` so the admin can correct and retry.
      const failure = outcome as ProviderRefundError;
      if (submitting && failure.kind === 'rejected') {
        await orders.updateOne(
          idFilter({ _id: order._id, status: 'refunding' }),
          {
            $set: {
              status: 'refund_required',
              provider_refund_status: 'rejected',
              refund_error: failure.error.message,
            },
          },
        );
      }
      // An uncertain submission lands in `refund_review` (never resubmitted);
      // an uncertain poll stays `refund_pending`.
      if (failure.kind === 'uncertain') {
        const state = submitting ? 'refund_review' : 'refund_pending';
        await orders.updateOne(
          idFilter({ _id: order._id }),
          {
            $set: {
              status: state,
              provider_refund_status: 'unknown',
              refund_error: failure.error.message,
            },
          },
        );
      }
      throw failure.error;
    }

    if (resolved.kind === 'pending') {
      await orders.updateOne(
        idFilter({ _id: order._id }),
        {
          $set: {
            status: 'refund_pending',
            provider_refund_status: resolved.providerStatus,
            refund_revoke_credits: false,
          },
        },
      );
      return { kind: 'pending', providerStatus: resolved.providerStatus };
    }

    const persisted = await orders.updateOne(
      idFilter({ _id: order._id, status: { $in: ['refunding', 'refund_pending'] } }),
      {
        $set: {
          status: 'refund_pending',
          provider_refund_status: resolved.providerStatus,
          provider_refunded_at: new Date(),
          refund_revoke_credits: false,
        },
      },
    );
    if (persisted.matchedCount === 0) {
      throw conflict('provider confirmed refund but local state changed; reconcile before retrying');
    }
    order = { ...order, status: 'refund_pending' };
    providerConfirmed = true;
  }

  // Rust keeps this guard (payments.rs:1788-1792) even though every path above
  // has already proven the flag: if the provider block were ever reordered so a
  // path could reach finalization unconfirmed, this is the line that stops a
  // credit-free refund from finalizing without provider confirmation.
  requireProviderConfirmation(providerConfirmed);

  // 7. Finalize: zero credits revoked, nothing granted.
  const finalized = await orders.updateOne(
    idFilter({ _id: order._id, status: 'refund_pending', refund_revoke_credits: false }),
    {
      $set: {
        status: 'refunded',
        refunded_at: new Date(),
        revoked_credits: 0.0,
        entitlement_revoked: false,
        credit_applied: false,
      },
    },
  );
  if (finalized.matchedCount === 0) {
    throw conflict('credit-free refund finalization lost its claim; retry without granting credits');
  }
  order = { ...order, status: 'refunded' };

  // 8. Reverse wallet economics; a failure is logged and NOT returned (the
  //    sweeper's `refunded && !wallet_reversed_at` scan retries it).
  try {
    await reverseWalletForRefundIn(handle, cfg, order, storage);
  } catch (cause) {
    error(`credit-free refund wallet reconciliation is pending order=${order._id} error=${String(cause)}`);
  }
  return { kind: 'refunded', already: false };
}

function requireProviderConfirmation(confirmed: boolean): void {
  if (!confirmed) {
    throw internal('credit-free refund reached finalization without provider confirmation');
  }
}

function resolveOutcome(
  outcome: ProviderRefundOutcome | ProviderRefundError,
): ProviderRefundOutcome | null {
  return outcome.kind === 'rejected' || outcome.kind === 'uncertain' ? null : outcome;
}

// ── Secondary entitlement seam ───────────────────────────────────────────────

/**
 * Seam for `billing::revoke_secondary_entitlement_for_refund`
 * (`billing.rs:2012-2106`), which lives in a module this surface does not own.
 *
 * The refund path calls it exactly where the Rust does and propagates its
 * failure: the provider confirmation and the exact debit receipt are already
 * durable, so a retry only resumes the entitlement/finalization steps.
 */
export type SecondaryEntitlementRevoker = (
  handle: Db,
  order: PaymentOrder,
) => Promise<void>;

let secondaryEntitlementRevoker: SecondaryEntitlementRevoker | null = null;

/** Test/bootstrap seam. Production registers the billing-side implementation. */
export function setSecondaryEntitlementRevoker(revoker: SecondaryEntitlementRevoker | null): void {
  secondaryEntitlementRevoker = revoker;
}

export async function revokeSecondaryEntitlementForRefund(
  handle: Db,
  order: PaymentOrder,
): Promise<void> {
  if (secondaryEntitlementRevoker === null) return;
  await secondaryEntitlementRevoker(handle, order);
}

// ── The settle worker ────────────────────────────────────────────────────────

/**
 * A minimal order decoder for the recovery paths that read an order row
 * without the route layer (`recover_activation_secret_with_document`).
 * `routes/payments.ts` owns the full, validated `paymentOrderFromDocument`.
 */
function decodeOrderDocument(document: Document): PaymentOrder | null {
  const id = readString(document, '_id');
  const userId = readString(document, 'user_id');
  const packageKey = readString(document, 'package_key');
  const currency = readString(document, 'currency');
  const provider = readString(document, 'provider');
  const status = readString(document, 'status');
  const credits = readNumber(document, 'credits');
  const amountUsd = readNumber(document, 'amount_usd');
  const amountSubunit = readNumber(document, 'amount_subunit');
  const createdAt = readDate(document, 'created_at');
  if (
    id === null ||
    userId === null ||
    packageKey === null ||
    currency === null ||
    provider === null ||
    status === null ||
    credits === null ||
    amountUsd === null ||
    amountSubunit === null ||
    createdAt === null
  ) {
    return null;
  }
  return {
    _id: id,
    user_id: userId,
    product: readString(document, 'product') ?? 'livemorph',
    package_key: packageKey,
    credits,
    amount_usd: amountUsd,
    amount_subunit: amountSubunit,
    currency,
    provider,
    status,
    provider_ref: readString(document, 'provider_ref'),
    provider_access_code: readString(document, 'provider_access_code'),
    authorization_url: readString(document, 'authorization_url'),
    pay_address: readString(document, 'pay_address'),
    pay_amount: readNumber(document, 'pay_amount'),
    pay_currency: readString(document, 'pay_currency'),
    network: readString(document, 'network'),
    crypto_status: readString(document, 'crypto_status'),
    kind: readString(document, 'kind'),
    plan: readString(document, 'plan'),
    source_plan: readString(document, 'source_plan'),
    access_key_hash: readString(document, 'access_key_hash'),
    access_key_plain: null,
    device_id: readString(document, 'device_id'),
    created_at: createdAt,
    paid_at: readDate(document, 'paid_at'),
    claimed_at: readDate(document, 'claimed_at'),
    provisioned_at: readDate(document, 'provisioned_at'),
    credit_applied: hasField(document, 'credit_applied')
      ? readBool(document, 'credit_applied', false)
      : null,
    dev_mode: hasField(document, 'dev_mode') ? readBool(document, 'dev_mode', false) : null,
  };
}

/** The user row a settle path hands back to its caller. */
export interface SettledUser {
  readonly _id: string;
  readonly email: string;
  readonly display_name: string;
  readonly credit_balance: number;
  readonly bonus_balance: number;
  readonly tier: string;
  readonly product: string;
  readonly plan: string | null;
}

/** `User` decoded from a raw row; absent optionals read as `null`. */
export function settledUserFromDocument(document: Document): SettledUser {
  return {
    _id: readString(document, '_id') ?? '',
    email: readString(document, 'email') ?? '',
    display_name: readString(document, 'display_name') ?? '',
    credit_balance: readNumber(document, 'credit_balance') ?? 0,
    bonus_balance: readNumber(document, 'bonus_balance') ?? 0,
    tier: readString(document, 'tier') ?? '',
    product: readString(document, 'product') ?? '',
    plan: readString(document, 'plan'),
  };
}

/**
 * `settle_and_provision` — the product-from-the-order-field entry point
 * (`billing.rs:400-407`). Prefer `settleAndProvisionIn`: a legacy order's
 * missing `product` field must not re-route settlement.
 */
export async function settleAndProvision(
  handle: Db,
  cfg: Config,
  order: PaymentOrder,
): Promise<SettledUser> {
  const storage: ProductId = order.product === 'secondary' ? 'secondary' : 'livemorph';
  return settleAndProvisionIn(handle, cfg, order, storage);
}

/** `CREDITS_PER_SECOND` gating for prepaid seconds; 0 when the rate is ≤ 0. */
function prepaidSecondsFor(cfg: Config, budget: number): number {
  return cfg.decartUsdPerSecond > 0.0 ? budget / cfg.decartUsdPerSecond : 0.0;
}

/** `entitlement_sort_key` (`billing.rs:862-870`) — `{millis:020}:{order_id}`. */
function entitlementSortKey(order: PaymentOrder): string {
  const at = order.paid_at ?? order.provisioned_at ?? order.created_at;
  return `${String(at.getTime()).padStart(20, '0')}:${order._id}`;
}

/** `plan_rank` (`billing.rs:853-860`). */
function planRank(plan: string): number {
  switch (plan.toLowerCase()) {
    case 'starter':
      return 1;
    case 'creator':
      return 2;
    case 'pro':
      return 3;
    default:
      return 0;
  }
}

/**
 * `upgrade_source_is_valid` (`billing.rs:2258-2285`).
 *
 * Legacy orders predate `source_plan` and remain governed by their stored
 * price. A plan mismatch is valid only when an ordered paid entitlement
 * advanced beyond the captured source, or at least as new as the current owner.
 */
function upgradeSourceIsValid(
  source: string | null,
  current: string,
  currentOrderSort: string | null,
  target: string,
  incomingOrderSort: string,
): boolean {
  if (source === null) return true;
  if (source.toLowerCase() === current.toLowerCase()) return true;
  if (currentOrderSort === null || currentOrderSort.length === 0) return false;
  return (
    planRank(current) > planRank(source) &&
    (planRank(target) > planRank(current) || currentOrderSort <= incomingOrderSort)
  );
}

/** `pack_tier_rank_expression` (`billing.rs:892-905`) as a Mongo `$switch`. */
function packTierRankExpression(field: string): Document {
  return {
    $switch: {
      branches: [
        { case: { $eq: [{ $toLower: { $ifNull: [field, ''] } }, 'basic'] }, then: 1 },
        { case: { $eq: [{ $toLower: { $ifNull: [field, ''] } }, 'starter'] }, then: 2 },
        { case: { $eq: [{ $toLower: { $ifNull: [field, ''] } }, 'creator'] }, then: 3 },
        { case: { $eq: [{ $toLower: { $ifNull: [field, ''] } }, 'mid'] }, then: 4 },
        { case: { $eq: [{ $toLower: { $ifNull: [field, ''] } }, 'pro'] }, then: 5 },
      ],
      default: 0,
    },
  };
}

/** The 120 s stale-claim window (`billing.rs:537-546`). */
const CLAIM_STALE_SECS = 120;

/** The Rust claim loop's bounded retry count (`billing.rs:562-563`). */
const MAX_CLAIM_ATTEMPTS = 3;

/** The inter-attempt backoff between claim attempts (`billing.rs:526`). */
const CLAIM_RETRY_MS = 200;

/**
 * `settle_and_provision_in` (`billing.rs:412-849`).
 *
 * `storage` is the AUTHORITATIVE product store the order was loaded from.
 *
 * The order of the steps is the safety property, so it is preserved exactly:
 * economics are bound to the order at CLAIM time, the starter marker and the
 * wallet funding run before any credit, and the user credit is keyed by
 * `provisioned_orders` rather than by any lock. `credit_applied` is written
 * after the credit lands and is an OBSERVABILITY flag for the audit reconciler,
 * not a mutex — the exactly-once anchor is `provisioned_orders`
 * (`billing.rs:764-770`, read at `:2199`).
 */
export async function settleAndProvisionIn(
  handle: Db,
  cfg: Config,
  order: PaymentOrder,
  storage: ProductId,
): Promise<SettledUser> {
  const isSecondary = storage === 'secondary';
  const orders = ordersCollection(handle, isSecondary);
  const ordersRaw = orders;
  const usersColl = usersForOrderLocation(handle, isSecondary);
  const ledgerColl = isSecondary ? ledgerSecondary(handle) : ledger(handle);

  // 0. A provisioned row can still be missing its post-finalize entitlement
  //    writes: self-heal EVERY entitlement kind, not just activation.
  if (order.status === 'provisioned') {
    const user = await loadUserOrNotFound(usersColl, order.user_id);
    if (isSecondary) {
      const applied = await applySecondaryEntitlements(handle, cfg, order, user);
      if (applied !== null) {
        order = { ...order, access_key_plain: applied.access_key, plan: applied.plan };
      }
    }
    if (order.kind === 'activation' && order.access_key_plain === null) {
      const recovered = await recoverActivationSecretForOrder(handle, cfg, order);
      if (recovered !== null) order = { ...order, access_key_plain: recovered };
    }
    await grantReferralReward(handle, cfg, storage, order.user_id);
    return user;
  }

  // Recovery workers reload the persisted `provisioning` state. Accept that
  // state here so the stale-claim path below can actually run; rejecting it
  // before the claim loop used to make crash recovery unreachable.
  if (order.status !== 'paid' && order.status !== 'provisioning') {
    throw badRequest(`order status is '${order.status}', expected paid`);
  }

  // Bind economics to the order at CLAIM time, before the starter marker,
  // wallet funding, or credit can be written. A stale retry reuses this
  // snapshot rather than repricing an already-claimed order with current FX or
  // margin settings.
  const existingOrder = await ordersRaw.findOne(idFilter({ _id: order._id }));
  if (existingOrder === null) throw notFound('order');
  const snapshot = settlementSnapshotFromDocument(existingOrder);
  const { revenue, budget } = settlementAmountsOrLegacy(cfg, order, snapshot);
  requireSafeSettlementAmounts(revenue, budget);
  const prepaidSeconds = prepaidSecondsFor(cfg, budget);

  // Claim order for provisioning (webhook + client verify race).
  // Stamp claimed_at: crash-recovery staleness is measured from THIS claim
  // moment, not from paid_at — otherwise a long-since-paid crypto order looks
  // "stale" instantly and two settlers can double-provision.
  // Placeholder only: every exit from the loop below either assigns the real
  // claim instant (the `break`) or throws, so this value is never observed.
  let claimedAt = new Date();
  for (let attempt = 1; ; attempt += 1) {
    const nowClaim = new Date();
    const claim = await orders.updateOne(
      idFilter({ _id: order._id, status: 'paid' }),
      {
        $set: {
          status: 'provisioning',
          claimed_at: nowClaim,
          revenue_usd: revenue,
          decart_budget_usd: budget,
          prepaid_decart_seconds: prepaidSeconds,
        },
      },
    );
    if (claim.matchedCount === 1) {
      claimedAt = nowClaim;
      break;
    }
    // Another worker already provisioned or is provisioning.
    await sleep(CLAIM_RETRY_MS);
    const latest = await ordersRaw.findOne(idFilter({ _id: order._id }));
    if (latest === null) throw notFound('order');
    const latestStatus = readString(latest, 'status') ?? '';
    if (latestStatus === 'provisioned') {
      return loadUserOrNotFound(usersColl, order.user_id);
    }
    // Crash recovery: a claim stuck "provisioning" older than 2 minutes
    // (measured from claimed_at, never from paid_at) → reclaim to paid and
    // retry the claim ourselves. Legacy pre-fix docs have no claimed_at — base
    // staleness on created_at (non-optional in the model) so they self-heal
    // instead of 409ing forever.
    if (latestStatus === 'provisioning') {
      const claimedAtField = readDate(latest, 'claimed_at');
      const createdAt = readDate(latest, 'created_at') ?? order.created_at;
      const reference = claimedAtField ?? createdAt;
      const stale = (Date.now() - reference.getTime()) / 1000 > CLAIM_STALE_SECS;
      if (stale) {
        const reclaim = await orders.updateOne(
          idFilter({ _id: order._id, status: 'provisioning', claimed_at: claimedAtField }),
          { $set: { status: 'paid' } },
        );
        if (reclaim.matchedCount === 1) {
          order = { ...order, status: 'paid' };
          continue; // we reset it to paid — retry the claim from the top
        }
      }
    }
    // Someone else holds the claim (or reset it to paid) — retry a bounded
    // number of times before giving up.
    if (attempt >= MAX_CLAIM_ATTEMPTS) {
      throw conflict('order provision in progress');
    }
  }

  let user = await loadUserOrNotFound(usersColl, order.user_id);

  // A discounted upgrade is validated against the source plan captured at
  // creation AND the ordered entitlement that has since won. Two already-paid
  // sibling upgrades can settle in either order: rank guards still choose the
  // final plan, while the loser is marked superseded instead of refunded just
  // because the other worker changed the current plan first.
  if (isSecondary && order.kind === 'upgrade') {
    const currentUser = await usersSecondary(handle).findOne(idFilter({ _id: order.user_id }));
    if (currentUser === null) throw notFound('user');
    const current = readString(currentUser, 'plan') ?? 'starter';
    const currentOrderSort = readString(currentUser, 'license_order_sort');
    const target = order.plan ?? order.package_key;
    const incomingSort = entitlementSortKey({
      ...order,
      paid_at: order.paid_at ?? new Date(),
    });
    if (!upgradeSourceIsValid(order.source_plan, current, currentOrderSort, target, incomingSort)) {
      const source = order.source_plan ?? 'unknown';
      await orders.updateOne(
        idFilter({ _id: order._id }),
        {
          $set: {
            status: 'refund_required',
            refund_revoke_credits: false,
            refund_reason: `upgrade source plan changed: expected ${source}, current ${current}`,
          },
        },
      );
      throw conflict(
        'your plan changed after this upgrade order was created — the order is flagged for refund',
      );
    }
  }

  // Starter pack single-claim is enforced AT SETTLEMENT, before any money or
  // credit moves: order-creation checks alone are raceable (many pending orders
  // created concurrently). Bind the marker to its order so a crash after this
  // write is resumable: the SAME order may continue, while a genuinely
  // different order is flagged for refund instead of credited.
  if (isSecondary && order.kind === 'starter_pack') {
    const claimed = await usersColl.updateOne(
      idFilter({
        _id: user._id,
        $or: [
          { starter_pack_order_id: order._id },
          { starter_pack: { $ne: true }, starter_pack_order_id: { $exists: false } },
        ],
      }),
      {
        $set: {
          starter_pack: true,
          starter_pack_order_id: order._id,
          updated_at: new Date(),
        },
      },
    );
    if (claimed.matchedCount === 0) {
      await orders.updateOne(
        idFilter({ _id: order._id }),
        {
          $set: {
            status: 'refund_required',
            refund_revoke_credits: false,
            refund_reason: 'starter pack already claimed on this account',
          },
        },
      );
      throw conflict('starter pack already claimed — this order is flagged for refund');
    }
  }

  // 1) Fund the platform wallet EXACTLY ONCE per order. The funded_orders
  //    marker on the wallet document makes the increment idempotent across
  //    crashes, stale-claim reclaims, and concurrent workers.
  await getOrCreateWallet(handle);
  const operation = orderOperationKey(storage, order._id);
  const wallet = platformWallet(handle);
  const legacyFunded = await legacyFundedByBareMarker(handle, order._id, storage);
  const fundingFilter = legacyFunded
    ? idFilter({ _id: WALLET_ID, funded_orders: { $nin: [operation, order._id] } })
    : idFilter({ _id: WALLET_ID, funded_orders: { $ne: operation } });
  // Never evict financial idempotency markers. If the document ever reaches
  // Mongo's size limit the write must fail loudly, not make an old paid order
  // fund/credit a second time.
  const fundingUpdate: Document = {
    $inc: { decart_budget_usd: budget, revenue_usd: revenue },
    $push: { funded_orders: operation },
    $set: { updated_at: new Date() },
  };
  await wallet.updateOne(fundingFilter, fundingUpdate);

  // 2) Credit the user EXACTLY ONCE per order via the provisioned_orders marker
  //    on the user document. A crashed attempt is resumed by any later worker;
  //    the credit can never be duplicated or reversed by a racing finalizer.
  const creditUpdate: Document = {
    $inc: { credit_balance: order.credits },
    $push: { provisioned_orders: operation },
    $set: { updated_at: new Date() },
  };
  const credited = await usersColl.findOneAndUpdate(
    idFilter({ _id: user._id, provisioned_orders: { $nin: [operation, order._id] } }),
    creditUpdate,
    { returnDocument: 'after' },
  );
  if (credited !== null) {
    user = settledUserFromDocument(credited);
    const entry: DocumentRow = {
      _id: newId(),
      user_id: user._id,
      delta: order.credits,
      balance_after: user.credit_balance + user.bonus_balance,
      kind: 'purchase',
      ref_id: order._id,
      note: `settled pack=${order.package_key} revenue_usd=${formatFixed4(revenue)} ` +
        `decart_budget_usd=${formatFixed4(budget)} prepaid_secs=${formatFixed1(prepaidSeconds)}`,
      created_at: new Date(),
    };
    try {
      await ledgerColl.insertOne(entry);
    } catch (cause) {
      // A duplicate (ref_id, kind) row is deliberately NOT an error: the balance
      // mutation already committed, so reporting a failure would make a retry
      // look like it needs a second debit.
      if (!isDuplicateKeyError(cause)) {
        warn(`purchase ledger insert failed order=${order._id}`);
      }
    }
  }

  // Pack purchases also carry the plan tier: desktop clients gate HD and the
  // settings tier UI on user.tier, so a paid pack must be reflected on the user
  // row. Only ever upgrade (never downgrade a higher tier); kind=None marks a
  // plain credit pack — activation/plan orders carry kind and set plan via
  // their own flow.
  if (order.kind === null) {
    const newRank = packTierRank(order.package_key);
    // The predicate and write are one atomic operation. Neither a stale
    // in-memory tier nor a delayed lower pack can overwrite a higher plan.
    await usersColl.updateOne(
      idFilter({
        _id: user._id,
        $expr: {
          $gt: [newRank, { $max: [packTierRankExpression('$tier'), packTierRankExpression('$plan')] }],
        },
      }),
      { $set: { tier: order.package_key, plan: order.package_key, updated_at: new Date() } },
    );
  }

  // Observability flag for the audit reconciler (NOT a mutex).
  await orders.updateOne(idFilter({ _id: order._id }), { $set: { credit_applied: true } });

  // 3) Mark order provisioned + store the economics snapshot, guarded by our
  //    claim. If a reclaiming worker finalized first, that is fine: every step
  //    above is exactly-once, so there is NOTHING to compensate — the old
  //    reversal path could zero out the only legitimate credit.
  const finalize = await orders.updateOne(
    idFilter({ _id: order._id, status: 'provisioning', claimed_at: claimedAt }),
    {
      $set: {
        status: 'provisioned',
        provisioned_at: new Date(),
        revenue_usd: revenue,
        decart_budget_usd: budget,
        prepaid_decart_seconds: prepaidSeconds,
      },
    },
  );
  order = { ...order, status: 'provisioned', provisioned_at: new Date() };
  if (finalize.matchedCount === 0) {
    warn(`provision claim lost to a reclaiming worker; credit is exactly-once, no reversal needed order=${order._id}`);
    return loadUserOrNotFound(usersColl, order.user_id);
  }

  info(
    `payment settled: budget funded → user credited user=${user._id} order=${order._id} ` +
      `credits=${order.credits} revenue_usd=${revenue} decart_budget_usd=${budget}`,
  );

  // Secondary entitlements (activation key mint, plan upgrades, renewals).
  // Failures never fail the settle: the provisioned early-return above re-runs
  // this exact function on every later poll.
  let settled = order;
  if (isSecondary) {
    const applied = await applySecondaryEntitlements(handle, cfg, order, user);
    if (applied !== null) {
      // The field is serde-skipped, so the minted plaintext is never persisted.
      settled = { ...order, access_key_plain: applied.access_key, plan: applied.plan };
    }
  }
  if (settled.kind === 'activation' && settled.access_key_plain === null) {
    const recovered = await recoverActivationSecretForOrder(handle, cfg, settled);
    if (recovered !== null) settled = { ...settled, access_key_plain: recovered };
  }
  order = settled;

  // Referral rewards are granted on the first SETTLED purchase only (anti-Sybil).
  await grantReferralReward(handle, cfg, storage, order.user_id);

  // Reload balances for the response.
  return loadUserOrNotFound(usersColl, order.user_id);
}

/** `pack_tier_rank` — the JS mirror of the `$switch` above. */
function packTierRank(packageKey: string): number {
  switch (packageKey.toLowerCase()) {
    case 'basic':
      return 1;
    case 'starter':
      return 2;
    case 'creator':
      return 3;
    case 'mid':
      return 4;
    case 'pro':
      return 5;
    default:
      return 0;
  }
}

/** `ledger_coll`-free user load: `AppError::NotFound("user")`. */
async function loadUserOrNotFound(collection: ReturnType<typeof usersForOrderLocation>, userId: string): Promise<SettledUser> {
  const found = await collection.findOne(idFilter({ _id: userId }));
  if (found === null) throw notFound('user');
  return settledUserFromDocument(found);
}

async function legacyFundedByBareMarker(
  handle: Db,
  orderId: string,
  storage: ProductId,
): Promise<boolean> {
  const wallet = platformWallet(handle);
  const document = await wallet.findOne(idFilter({ _id: WALLET_ID }));
  if (document === null) return false;
  const markers: unknown = document['funded_orders'];
  if (!Array.isArray(markers) || !markers.includes(orderId)) return false;
  return legacyWalletMarkerOwnedByOrder(handle, orderId, storage);
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

// ── Rust `{:.4}` / `{:.1}` formatting (PARITY-SPEC §16.11) ───────────────────

/**
 * Rust rounds half-to-EVEN at the decimal place; `Number.prototype.toFixed`
 * rounds half-away-from-zero and is subject to binary representation for values
 * like 0.125. The purchase ledger note is grepped by tests and dashboards, so
 * the formatter runs over the exact binary value rather than via `toFixed`.
 */
function formatFixed(value: number, precision: number): string {
  if (!Number.isFinite(value)) return 'NaN';
  const negative = value < 0;
  const scaled = Math.abs(value) * 10 ** precision;
  const floored = Math.floor(scaled);
  const remainder = scaled - floored;
  // Round half to even: exactly 0.5 goes to the even neighbour.
  let rounded: number;
  if (remainder > 0.5) rounded = floored + 1;
  else if (remainder < 0.5) rounded = floored;
  else rounded = floored % 2 === 0 ? floored : floored + 1;
  const digits = String(rounded).padStart(precision + 1, '0');
  const whole = digits.slice(0, digits.length - precision);
  const fraction = precision === 0 ? '' : `.${digits.slice(digits.length - precision)}`;
  return `${negative ? '-' : ''}${whole}${fraction}`;
}

const formatFixed4 = (value: number): string => formatFixed(value, 4);
const formatFixed1 = (value: number): string => formatFixed(value, 1);

// ── Secondary entitlement / referral / activation-secret seams ───────────────

/** `billing::apply_secondary_entitlements` — minted key + plan. */
export interface SecondaryEntitlementResult {
  readonly access_key: string;
  readonly plan: string;
}

export type SecondaryEntitlementHook = (
  handle: Db,
  cfg: Config,
  order: PaymentOrder,
  user: SettledUser,
) => Promise<SecondaryEntitlementResult | null>;

let secondaryEntitlementHook: SecondaryEntitlementHook | null = null;

/** Test/bootstrap seam. Production registers the billing-side implementation. */
export function setSecondaryEntitlementHook(hook: SecondaryEntitlementHook | null): void {
  secondaryEntitlementHook = hook;
}

async function applySecondaryEntitlements(
  handle: Db,
  cfg: Config,
  order: PaymentOrder,
  user: SettledUser,
): Promise<SecondaryEntitlementResult | null> {
  if (secondaryEntitlementHook === null) return null;
  return secondaryEntitlementHook(handle, cfg, order, user);
}

let referralRewardHook: ((handle: Db, cfg: Config, storage: ProductId, userId: string) => Promise<void>) | null =
  null;

/** Test/bootstrap seam for `routes::referral::grant_referral_reward_after_purchase`. */
export function setReferralRewardHook(
  hook: ((handle: Db, cfg: Config, storage: ProductId, userId: string) => Promise<void>) | null,
): void {
  referralRewardHook = hook;
}

async function grantReferralReward(
  handle: Db,
  cfg: Config,
  storage: ProductId,
  userId: string,
): Promise<void> {
  if (referralRewardHook === null) return;
  await referralRewardHook(handle, cfg, storage, userId);
}

/** Alias matching the refund-side naming used by `impl-commerce`. */
export const setRevocationHook = setSecondaryEntitlementRevoker;

// ── `impl-commerce`'s call sites: synchronize + activation-secret recovery ────

/**
 * `synchronize_user_to_license` (`billing.rs:1232-1326`).
 *
 * Reconcile a Secondary user row against its single active license key. Returns
 * `true` when the user now carries that key's plan/hash (either because the
 * guarded write matched, or because a concurrent writer already did it).
 */
export async function synchronizeUserToLicense(
  handle: Db,
  userId: string,
  keyId: string,
): Promise<boolean> {
  const keys = accessKeysSecondary(handle);
  const key = await keys.findOne(idFilter({ _id: keyId, user_id: userId, active: true }));
  if (key === null) return false;
  const currentUser = await usersSecondary(handle).findOne(idFilter({ _id: userId }));
  if (currentUser === null) return false;
  const keyHash = readString(key, 'key_hash');
  const plan = readString(key, 'plan');
  // Rust fails the whole call when either field is present-but-wrong-typed.
  if (keyHash === null || plan === null) {
    throw internal('active license has no key hash');
  }
  const sort = readString(key, 'license_order_sort') ?? '';
  const orderId = readString(key, 'license_order_id') ?? '';
  const keyRank = planRank(plan);
  const userRank = planRank(readString(currentUser, 'plan') ?? '');

  // An unordered key is an explicitly issued/redeemed license, not a stale
  // billing-order projection. Once that exact key has been atomically bound and
  // is the account's sole active key, its plan/hash are authoritative even when
  // the customer deliberately replaces a higher plan with a lower one. Anything
  // carrying either order field is order-backed, including partial legacy rows.
  // Only a key with BOTH fields absent is an explicitly issued unordered
  // license eligible for deliberate plan replacement.
  const explicitUnorderedKey = sort.length === 0 && orderId.length === 0;
  const ordering: Document | null =
    explicitUnorderedKey || keyRank > userRank
      ? null
      : {
          $or: [
            { license_order_sort: { $exists: false } },
            { license_order_sort: null },
            { license_order_sort: { $lte: sort } },
            { license_order_id: orderId },
            { access_key_hash: keyHash },
          ],
        };
  const set: Document = { plan, access_key_hash: keyHash, updated_at: new Date() };
  if (sort.length > 0) set['license_order_sort'] = sort;
  if (orderId.length > 0) set['license_order_id'] = orderId;

  const filter: Document = { _id: userId };
  if (!explicitUnorderedKey) {
    filter['$expr'] = { $gte: [keyRank, planRankExpression()] };
  }
  if (ordering === null) {
    // `doc! {}` in Rust — no `$or` clause.
  } else {
    filter['$or'] = (ordering as { $or: unknown }).$or;
  }
  const update: Document = { $set: set };
  if (explicitUnorderedKey) {
    // Do not leave a prior order's ownership/sort metadata pointing at a
    // license the customer just replaced. The next paid activation/upgrade must
    // start from this explicit key's actual plan and hash.
    update['$unset'] = { license_order_id: '', license_order_sort: '' };
  }

  const updated = await usersSecondary(handle).findOneAndUpdate(idFilter(filter), update, {
    returnDocument: 'after',
  });
  if (updated !== null) return true;
  const already = await usersSecondary(handle).findOne(
    idFilter({ _id: userId, plan, access_key_hash: keyHash }),
  );
  return already !== null;
}

/** `plan_rank_expression` (`billing.rs:907-918`). */
function planRankExpression(): Document {
  return {
    $switch: {
      branches: [
        { case: { $eq: [{ $toLower: { $ifNull: ['$plan', ''] } }, 'starter'] }, then: 1 },
        { case: { $eq: [{ $toLower: { $ifNull: ['$plan', ''] } }, 'creator'] }, then: 2 },
        { case: { $eq: [{ $toLower: { $ifNull: ['$plan', ''] } }, 'pro'] }, then: 3 },
      ],
      default: 0,
    },
  };
}

/**
 * `activation_plaintext_for_order` (`billing.rs:1737-1765`).
 *
 * The activation secret is DETERMINISTIC for an order and stable across
 * retries, so a crashed/retried recovery can reproduce it from
 * (jwt_secret, product, user_id, order_id) alone — hence the rotation guard
 * below, which refuses to invalidate a key already bound to a device.
 */
export function activationPlaintextForOrder(cfg: Config, order: PaymentOrder): string {
  if (order.kind !== 'activation') {
    throw badRequest('activation secret requested for a non-activation order');
  }
  const mac = createHmac('sha256', cfg.jwtSecret);
  mac.update(Buffer.from('livemorph-secondary-activation-secret-v1\0', 'utf8'));
  mac.update(Buffer.from(productAsStr('secondary'), 'utf8'));
  mac.update(Buffer.from('\0', 'utf8'));
  mac.update(Buffer.from(order.user_id, 'utf8'));
  mac.update(Buffer.from('\0', 'utf8'));
  mac.update(Buffer.from(order._id, 'utf8'));
  const encoded = mac.digest('hex').slice(0, 48).toUpperCase();
  return `SS-${encoded.slice(0, 16)}-${encoded.slice(16, 32)}-${encoded.slice(32, 48)}`;
}

/** `recover_activation_secret_for_order` (`billing.rs:1852-1868`). */
export async function recoverActivationSecretForOrder(
  handle: Db,
  cfg: Config,
  order: PaymentOrder,
): Promise<string | null> {
  if (order.kind !== 'activation') return null;
  const key = await accessKeysSecondary(handle).findOne(
    idFilter({ user_id: order.user_id, active: true }),
  );
  if (key === null) return null;
  return recoverActivationSecretWithDocument(handle, cfg, key, order);
}

/** `recover_activation_secret_for_key` (`billing.rs:1869-1882`). */
export async function recoverActivationSecretForKey(
  handle: Db,
  cfg: Config,
  userId: string,
  keyId: string,
): Promise<string | null> {
  const key = await accessKeysSecondary(handle).findOne(
    idFilter({ _id: keyId, user_id: userId, active: true }),
  );
  if (key === null) return null;
  return recoverActivationSecretWithDocument(handle, cfg, key, null);
}

/** `recover_activation_secret_with_document` (`billing.rs:1767-1850`). */
async function recoverActivationSecretWithDocument(
  handle: Db,
  cfg: Config,
  key: Document,
  fallbackOrder: PaymentOrder | null,
): Promise<string | null> {
  const keyId = readString(key, '_id') ?? '';
  const userId = readString(key, 'user_id') ?? '';
  const storedKeyHash = readString(key, 'key_hash') ?? '';
  const activationOrderId = readString(key, 'activation_order_id') ?? '';

  let activationOrder: PaymentOrder | null = null;
  if (activationOrderId.length > 0) {
    const found = await paymentOrdersSecondary(handle).findOne(
      idFilter({ _id: activationOrderId, user_id: userId }),
    );
    if (found !== null) activationOrder = decodeOrderDocument(found);
  }
  if (activationOrder === null) {
    const found = await paymentOrdersSecondary(handle).findOne(
      idFilter({
        user_id: userId,
        kind: 'activation',
        status: 'provisioned',
        access_key_hash: storedKeyHash,
      }),
    );
    if (found !== null) activationOrder = decodeOrderDocument(found);
  }
  if (activationOrder === null && fallbackOrder !== null) {
    const linked =
      readString(key, 'license_order_id') === fallbackOrder._id ||
      (fallbackOrder.access_key_hash !== null && fallbackOrder.access_key_hash === storedKeyHash);
    if (linked) activationOrder = fallbackOrder;
  }
  if (activationOrder === null) return null;
  if (activationOrder.kind !== 'activation' || activationOrder.status !== 'provisioned') {
    return null;
  }

  const plaintext = activationPlaintextForOrder(cfg, activationOrder);
  const derivedHash = hashTokenSecret(plaintext);
  if (storedKeyHash === derivedHash) return plaintext;

  // A pre-deterministic random key whose plaintext was lost can be rotated only
  // while undelivered/unbound. Never invalidate a key already activated on a
  // device or explicitly marked delivered.
  const deviceId = readString(key, 'device_id');
  const bound = deviceId !== null && deviceId.length > 0;
  if (bound || hasField(key, 'secret_delivered_at')) return null;

  const rotated = await accessKeysSecondary(handle).updateOne(
    idFilter({ _id: keyId, active: true, key_hash: storedKeyHash }),
    {
      $set: {
        key_hash: derivedHash,
        activation_order_id: activationOrder._id,
        secret_version: 'order-derived-v1',
        updated_at: new Date(),
      },
    },
  );
  if (rotated.matchedCount === 0) return null;
  await paymentOrdersSecondary(handle)
    .updateOne(idFilter({ _id: activationOrder._id }), { $set: { access_key_hash: derivedHash } });
  const reconciled = await synchronizeUserToLicense(handle, userId, keyId);
  if (!reconciled) {
    throw conflict('activation secret rotated but user/license reconciliation was rejected; retry recovery');
  }
  return plaintext;
}

/** `routes::auth::hash_token` — HMAC-SHA256 with the server pepper. */
function hashTokenSecret(token: string): string {
  return createHmac('sha256', otpPepper()).update(token, 'utf8').digest('hex');
}

// ── The audit reconciler (billing.rs:2170-2242) ──────────────────────────────

/**
 * `reconcile_orphaned_provisions` — crash-recovery reconciler.
 *
 * Finds `provisioned` orders that set `credit_applied = true` but are missing
 * their `purchase` ledger row (an audit gap from a crash between the credit and
 * the ledger insert).
 *
 * AUDIT-ONLY. In the settle path the ledger row is inserted BEFORE the order is
 * finalized to `provisioned`, so a `provisioned` row implies the credit already
 * landed — the reconciler must NEVER re-`$inc` the user, because that would
 * double-credit. It only writes the missing audit ledger row; genuinely
 * uncredited orders stuck in `provisioning` are healed by the 120 s reclaim.
 *
 * This is what `credit_applied` is FOR: an observability flag the reconciler
 * selects on. It is not a mutex — the exactly-once anchor is
 * `provisioned_orders` (`billing.rs:764-770`, read at `:2199`).
 */
export async function reconcileOrphanedProvisions(handle: Db): Promise<number> {
  let fixed = 0;
  for (const isSecondary of [false, true]) {
    const orders = ordersCollection(handle, isSecondary);
    const ledgerColl = isSecondary ? ledgerSecondary(handle) : ledger(handle);
    const users = usersForOrderLocation(handle, isSecondary);

    const cursor = orders.find({ status: 'provisioned', credit_applied: true });
    for await (const document of cursor) {
      const orderId = readString(document, '_id');
      if (orderId === null) continue;
      const existing = await ledgerColl.findOne(idFilter({ ref_id: orderId, kind: 'purchase' }));
      if (existing !== null) continue;

      const userId = readString(document, 'user_id');
      if (userId === null) continue;
      const user = await users.findOne(idFilter({ _id: userId }));
      if (user === null) {
        // `tracing::warn!(order, "skipping ledger reconciliation because the user is missing")`
        warn(`skipping ledger reconciliation because the user is missing order=${orderId}`);
        continue;
      }
      // The historical post-purchase balance was not persisted and must not be
      // invented. Record the actual balance observed NOW and label both the
      // field and the note accordingly. The numeric value preserves the
      // existing CreditLedgerEntry/API schema; `balance_after_basis` prevents
      // it from being mistaken for historical semantics.
      const entry: DocumentRow = {
        _id: newId(),
        user_id: userId,
        delta: readNumber(document, 'credits') ?? 0.0,
        balance_after:
          (readNumber(user, 'credit_balance') ?? 0.0) + (readNumber(user, 'bonus_balance') ?? 0.0),
        balance_after_basis: 'current_at_reconciliation',
        kind: 'purchase',
        ref_id: orderId,
        note:
          'reconciled audit row after crash; balance_after is the current balance ' +
          'observed at reconciliation, not the historical post-purchase balance',
        created_at: new Date(),
      };
      try {
        await ledgerColl.insertOne(entry);
      } catch (cause) {
        if (isDuplicateKeyError(cause)) continue;
        throw internal(`credit ledger reconcile: ${String(cause)}`);
      }
      warn(`reconciled missing purchase ledger row (audit only; current balance labeled) order=${orderId}`);
      fixed += 1;
    }
  }
  return fixed;
}
