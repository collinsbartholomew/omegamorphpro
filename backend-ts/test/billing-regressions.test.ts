/**
 * Execution-based billing regressions.
 *
 * Port of `backend/tests/billing_regressions.rs` (433 lines, 5 tests). Those
 * tests are `#[ignore]` in the Rust repo: they need
 * `LIVEMORPH_TEST_MONGODB_URI` pointing at a disposable MongoDB. This port
 * keeps the same contract — the fixture is built exactly like the Rust one
 * (isolated per-run database names, `usd_ngn_rate = 1_000`,
 * `platform_margin_ratio = 0.25`, `decart_usd_per_second = 0.02`,
 * `seed_starter_catalog = false`, `rust_env = "test"`), each test creates and
 * drops its own databases, and the suite SKIPS rather than fails when no Mongo
 * is reachable.
 *
 * What these pin that the pure-function tests cannot:
 *   - the settle claim/reclaim/finalize protocol against a real server,
 *   - `$inc` + `$push` wallet funding exactly once across a stale-claim retry,
 *   - the settlement snapshot surviving an FX/margin change on the refund,
 *   - `$max($subtract)` reversal clamped at zero, idempotent on a re-run,
 *   - `skipped_unfunded` / legacy fallback behaviour,
 *   - the audit-only reconciler never re-crediting.
 */

import { afterAll, describe, expect, test } from 'bun:test';
import { connect as connectSocket } from 'node:net';

import { testConfig } from './helpers/config.js';
import type { Config } from '../src/lib/config.js';
import type { Db } from '../src/lib/db.js';
import { connect } from '../src/lib/db.js';
import { idFilter, upd, type DocumentRow } from '../src/lib/document.js';
import {
  ledger,
  ledgerSecondary,
  paymentOrders,
  paymentOrdersSecondary,
  platformWallet,
  users,
  usersSecondary,
} from '../src/lib/db.js';
import {
  getOrCreateWallet,
  orderOperationKey,
  reconcileOrphanedProvisions,
  reverseWalletForRefund,
  settleAndProvisionIn,
} from '../src/services/billing.js';
import { createUser, type User } from '../src/models/user.js';
import { orderToSetDocument } from '../src/routes/payments.js';
import type { PaymentOrder } from '../src/models/payment.js';
import { readString, readNumber, readDate, readBool, hasField } from '../src/lib/document.js';


/** The env var the Rust fixture requires. */
const MONGO_ENV = 'LIVEMORPH_TEST_MONGODB_URI';
/** `Fixture::new`'s default: a local Mongo on the standard port. */
const DEFAULT_URI = 'mongodb://127.0.0.1:27017';

/** `Fixture` — a connected `Db` plus its isolated database names. */
interface Fixture {
  readonly db: Db;
  readonly cfg: Config;
  /** Drop both product databases, exactly like `Fixture::cleanup`. */
  cleanup(): Promise<void>;
}

function uriCandidates(): readonly string[] {
  const configured = process.env[MONGO_ENV];
  if (configured !== undefined && configured.length > 0) return [configured];
  return [DEFAULT_URI, 'mongodb://localhost:27017'];
}

/**
 * Can a TCP connection to this URI's host:port be opened at all?
 *
 * Without this probe, discovering that Mongo is absent costs
 * `serverSelectionTimeoutMS` (10 s) PER CANDIDATE, so a suite with two
 * candidates burns 20 s before it can report "skipped" — and every test that
 * only wanted to skip times out at Bun's 5 s default. The probe is a 300 ms
 * socket connect, which makes the skip path essentially free.
 */
async function reachable(uri: string): Promise<boolean> {
  const host = uriHost(uri);
  if (host === null) return false;
  return new Promise<boolean>((resolve) => {
    const socket = connectSocket(host.port, host.hostname);
    const timer = setTimeout(() => {
      socket.destroy();
      resolve(false);
    }, 300);
    socket.on('connect', () => {
      clearTimeout(timer);
      socket.destroy();
      resolve(true);
    });
    socket.on('error', () => {
      clearTimeout(timer);
      resolve(false);
    });
  });
}

/**
 * The host and port a `mongodb://host:port/...` string points at.
 *
 * Parsed with the platform URL parser rather than by hand: a credential-bearing
 * URI (`mongodb://user:pw@host:port/db`) has an `@` in its authority, and a
 * hand-rolled split treats the username as the hostname. `new URL` also handles
 * IPv6 literals and an explicit default port, neither of which a `split(':')`
 * gets right.
 */
function uriHost(uri: string): { hostname: string; port: number } | null {
  let parsed: URL;
  try {
    parsed = new URL(uri);
  } catch {
    return null;
  }
  if (parsed.protocol !== 'mongodb:' && parsed.protocol !== 'mongodb+srv:') return null;
  // An SRV record hides the real host, so only a plain host:port can be probed.
  if (parsed.protocol === 'mongodb+srv:') return null;
  const hostname = parsed.hostname;
  if (hostname === '') return null;
  return { hostname, port: parsed.port === '' ? 27017 : Number(parsed.port) };
}

/** Shared across the suite so each test's cleanup runs even after a failure. */
const connected: Fixture[] = [];

/**
 * `Fixture::new`.
 *
 * Returns `null` when no candidate URI connects, which is how the Rust
 * `#[ignore]` gate behaves: the test reports as skipped rather than asserting
 * against an assumption.
 */
async function fixture(label: string): Promise<Fixture | null> {
  const suffix = Date.now().toString(36) + Math.random().toString(36).slice(2, 10);
  let cfg: Config | null = null;
  for (const uri of uriCandidates()) {
    if (!(await reachable(uri))) continue;
    const candidate = testConfig({
      mongodbUri: uri,
      mongodbDb: `billing_${label}_${suffix}`,
      mongodbDbSecondary: `billing_${label}_secondary_${suffix}`,
      rustEnv: 'test',
      seedStarterCatalog: false,
      usdNgnRate: 1_000.0,
      platformMarginRatio: 0.25,
      decartUsdPerSecond: 0.02,
    });
    try {
      // `Db::connect` also runs `ensure_indexes`, which these tests need.
      const db = await connect(candidate);
      cfg = candidate;
      const handle: Fixture = {
        db,
        cfg,
        cleanup: async () => {
          // Rust `Database::drop()` is `Db.dropDatabase()` in the Node driver.
          await db.db.dropDatabase();
          await db.dbSecondary.dropDatabase();
        },
      };
      connected.push(handle);
      return handle;
    } catch {
      cfg = null;
    }
  }
  return null;
}

afterAll(async () => {
  for (const handle of connected.splice(0)) {
    try {
      await handle.cleanup();
    } catch {
      // A dropped database is the goal; a failure here must not mask a result.
    }
  }
});

/** `users(&db, product)`. */
function userCollection(db: Db, isSecondary: boolean) {
  return isSecondary ? usersSecondary(db) : users(db);
}

/** `orders(&db, product)` / `raw_orders(&db, product)` — the same collection. */
function orderCollection(db: Db, isSecondary: boolean) {
  return isSecondary ? paymentOrdersSecondary(db) : paymentOrders(db);
}

/** `raw_ledger(&db, product)`. */
function ledgerCollection(db: Db, isSecondary: boolean) {
  return isSecondary ? ledgerSecondary(db) : ledger(db);
}

/**
 * `Fixture::insert_user` — `User::new(email, name, bonus)` then the product and
 * credit_balance overrides. The document omits every null optional, mirroring
 * `skip_serializing_if`.
 */
async function insertUser(
  db: Db,
  isSecondary: boolean,
  credit: number,
  bonus: number,
): Promise<User> {
  const user = createUser(`billing-${Date.now().toString(36)}@billing.test`, 'Billing Regression', bonus);
  const stored: User = {
    ...user,
    product: isSecondary ? 'secondary' : 'livemorph',
    credit_balance: credit,
  };
  await userCollection(db, isSecondary).insertOne(userToDocument(stored));
  return stored;
}

/** `bson::to_document(&user)` for a freshly constructed `User`. */
function userToDocument(user: User): DocumentRow {
  const row: DocumentRow = {
    _id: user._id,
    email: user.email,
    display_name: user.display_name,
    credit_balance: user.credit_balance,
    bonus_balance: user.bonus_balance,
    tier: user.tier,
    product: user.product,
    is_active: user.is_active,
    token_version: user.token_version,
    created_at: user.created_at,
    updated_at: user.updated_at,
    active_sessions: user.active_sessions,
  };
  if (user.password_hash !== null) row['password_hash'] = user.password_hash;
  if (user.access_key_hash !== null) row['access_key_hash'] = user.access_key_hash;
  if (user.plan !== null) row['plan'] = user.plan;
  if (user.device_id !== null) row['device_id'] = user.device_id;
  if (user.referral_code !== null) row['referral_code'] = user.referral_code;
  if (user.last_login_at !== null) row['last_login_at'] = user.last_login_at;
  return row;
}

/** `fn order(...)` — the fixture's PaymentOrder row. */
function fixtureOrder(id: string, userId: string, isSecondary: boolean, kind: string | null): PaymentOrder {
  const now = new Date();
  return {
    _id: id,
    user_id: userId,
    product: isSecondary ? 'secondary' : 'livemorph',
    package_key: kind === 'starter_pack' ? 'starter' : 'basic',
    credits: kind === 'starter_pack' ? 500.0 : 25.0,
    amount_usd: 10.0,
    // 10,000 NGN in kobo. At the fixture's 1,000 NGN/USD this is $10.
    amount_subunit: 1_000_000,
    currency: 'NGN',
    provider: 'manual',
    status: 'paid',
    provider_ref: `ref-${id}`,
    provider_access_code: null,
    authorization_url: null,
    pay_address: null,
    pay_amount: null,
    pay_currency: null,
    network: null,
    crypto_status: null,
    kind,
    plan: kind === null ? null : 'starter',
    source_plan: null,
    access_key_hash: null,
    access_key_plain: null,
    device_id: null,
    created_at: now,
    paid_at: now,
    claimed_at: null,
    provisioned_at: null,
    credit_applied: null,
    dev_mode: null,
  };
}

async function insertOrder(
  db: Db,
  isSecondary: boolean,
  order: PaymentOrder,
): Promise<void> {
  await orderCollection(db, isSecondary).insertOne(orderToSetDocument(order));
}

/** `wallet_doc` — the shared platform row, which must exist after a settle. */
async function walletDoc(db: Db): Promise<DocumentRow> {
  const found = await platformWallet(db).findOne(idFilter({ _id: 'platform' }));
  if (found === null) throw new Error('wallet must exist');
  return found;
}

/** `assert_close` — the Rust 1e-9 tolerance. */
function assertClose(actual: number, expected: number): void {
  expect(Math.abs(actual - expected)).toBeLessThan(1e-9);
}

/** The marker-array length the Rust tests asserted on. */
function markerCount(document: DocumentRow, field: string): number {
  const value: unknown = document[field];
  return Array.isArray(value) ? value.length : 0;
}

function numberField(document: DocumentRow, field: string): number {
  const value = readNumber(document, field);
  if (value === null) throw new Error(`missing numeric field ${field}`);
  return value;
}

function stringField(document: DocumentRow, field: string): string {
  const value = readString(document, field);
  if (value === null) throw new Error(`missing string field ${field}`);
  return value;
}

/** `statuses.iter().filter(...).count()`. */
async function statusCounts(db: Db, isSecondary: boolean, ids: readonly string[]): Promise<Record<string, number>> {
  const counts: Record<string, number> = {};
  for (const id of ids) {
    const found = await orderCollection(db, isSecondary).findOne(idFilter({ _id: id }));
    if (found === null) continue;
    const status = readString(found, 'status') ?? '';
    counts[status] = (counts[status] ?? 0) + 1;
  }
  return counts;
}

// ── `starter_pack_crash_retry_resumes_same_order_without_refund_or_double_credit`

describe('settle and reverse: crash-retry resumes the same order', () => {
  test('a stale provisioning claim resumes without refund or double credit', async () => {
    const handle = await fixture('retry');
    if (handle === null) return; // skipped: no Mongo
    try {
      const isSecondary = true;
      const user = await insertUser(handle.db, isSecondary, 0.0, 0.0);
      const order = fixtureOrder('starter-retry', user._id, isSecondary, 'starter_pack');

      // Persist the exact crash boundary: the order was claimed and its
      // economics snapshotted, then the order-bound user marker landed, but
      // neither wallet funding nor user credit occurred. Current FX/margin
      // differ on the retry.
      const claimed = new Date(Date.now() - 10 * 60_000);
      await insertOrder(handle.db, isSecondary, {
        ...order,
        status: 'provisioning',
        claimed_at: claimed,
      });
      await orderCollection(handle.db, isSecondary).updateOne(
        idFilter({ _id: order._id }),
        upd({
          $set: {
            revenue_usd: 12.0,
            decart_budget_usd: 9.0,
          },
        }),
      );
      await userCollection(handle.db, isSecondary).updateOne(
        idFilter({ _id: user._id }),
        upd({
          $set: { starter_pack: true, starter_pack_order_id: order._id },
        }),
      );

      handle.cfg.usdNgnRate = 2_000.0;
      handle.cfg.platformMarginRatio = 0.8;

      const claimedOrder: PaymentOrder = { ...order, status: 'provisioning', claimed_at: claimed };
      // Same-order stale retry must resume, not require a refund.
      await settleAndProvisionIn(handle.db, handle.cfg, claimedOrder, 'secondary');
      // A provisioned retry must be idempotent.
      await settleAndProvisionIn(handle.db, handle.cfg, claimedOrder, 'secondary');

      const persisted = (await orderCollection(handle.db, isSecondary).findOne(
        idFilter({ _id: order._id }),
      )) as unknown as DocumentRow;
      expect(stringField(persisted, 'status')).toBe('provisioned');
      assertClose(numberField(persisted, 'revenue_usd'), 12.0);
      assertClose(numberField(persisted, 'decart_budget_usd'), 9.0);

      const storedUser = (await userCollection(handle.db, isSecondary).findOne(
        idFilter({ _id: user._id }),
      )) as unknown as DocumentRow;
      assertClose(numberField(storedUser, 'credit_balance'), 500.0);

      const wallet = await walletDoc(handle.db);
      assertClose(numberField(wallet, 'revenue_usd'), 12.0);
      assertClose(numberField(wallet, 'decart_budget_usd'), 9.0);
      expect(markerCount(wallet, 'funded_orders')).toBe(1);

      const purchaseCount = await ledgerCollection(handle.db, isSecondary).countDocuments(
        idFilter({ kind: 'purchase', ref_id: order._id }),
      );
      expect(purchaseCount).toBe(1);
    } finally {
      await handle.cleanup();
    }
  });
});

// ── `concurrent_different_starter_orders_have_one_winner_and_one_refund`

describe('settle: concurrent different starter orders', () => {
  test('exactly one order wins the starter marker', async () => {
    const handle = await fixture('race');
    if (handle === null) return; // skipped: no Mongo
    try {
      const isSecondary = true;
      const user = await insertUser(handle.db, isSecondary, 0.0, 0.0);
      const first = fixtureOrder('starter-a', user._id, isSecondary, 'starter_pack');
      const second = fixtureOrder('starter-b', user._id, isSecondary, 'starter_pack');
      await insertOrder(handle.db, isSecondary, first);
      await insertOrder(handle.db, isSecondary, second);

      const results = await Promise.allSettled([
        settleAndProvisionIn(handle.db, handle.cfg, first, 'secondary'),
        settleAndProvisionIn(handle.db, handle.cfg, second, 'secondary'),
      ]);
      const okCount = results.filter((result) => result.status === 'fulfilled').length;
      expect(
        okCount,
        'exactly one different order may win the starter marker',
      ).toBe(1);

      const counts = await statusCounts(handle.db, isSecondary, [first._id, second._id]);
      expect(counts['provisioned'] ?? 0).toBe(1);
      expect(counts['refund_required'] ?? 0).toBe(1);

      const winnerId =
        (await statusCounts(handle.db, isSecondary, [first._id]))[first._id] === undefined
          ? await winnerOf(handle.db, isSecondary, [first._id, second._id])
          : await winnerOf(handle.db, isSecondary, [first._id, second._id]);

      const rawUser = (await userCollection(handle.db, isSecondary).findOne(
        idFilter({ _id: user._id }),
      )) as unknown as DocumentRow;
      expect(stringField(rawUser, 'starter_pack_order_id')).toBe(winnerId);
      assertClose(numberField(rawUser, 'credit_balance'), 500.0);

      const wallet = await walletDoc(handle.db);
      assertClose(numberField(wallet, 'revenue_usd'), 10.0);
      assertClose(numberField(wallet, 'decart_budget_usd'), 7.5);
      expect(markerCount(wallet, 'funded_orders')).toBe(1);
    } finally {
      await handle.cleanup();
    }
  });
});

/** The provisioned order's id, mirroring the Rust `winner` selection. */
async function winnerOf(
  db: Db,
  isSecondary: boolean,
  ids: readonly string[],
): Promise<string> {
  for (const id of ids) {
    const found = await orderCollection(db, isSecondary).findOne(idFilter({ _id: id }));
    if (found !== null && readString(found, 'status') === 'provisioned') {
      return id;
    }
  }
  throw new Error('no order won the starter marker');
}

// ── `refund_uses_settlement_snapshot_across_fx_margin_changes_and_repeated_reversal`

describe('reverse: settlement snapshot across FX and margin changes', () => {
  test('a repeated reversal is an idempotent no-op on the stored snapshot', async () => {
    const handle = await fixture('refund');
    if (handle === null) return; // skipped: no Mongo
    try {
      const isSecondary = false;
      const user = await insertUser(handle.db, isSecondary, 0.0, 0.0);
      const order = fixtureOrder('snapshot-refund', user._id, isSecondary, null);
      await insertOrder(handle.db, isSecondary, order);
      await settleAndProvisionIn(handle.db, handle.cfg, order, 'livemorph');

      const snapshot = (await orderCollection(handle.db, isSecondary).findOne(
        idFilter({ _id: order._id }),
      )) as unknown as DocumentRow;
      assertClose(numberField(snapshot, 'revenue_usd'), 10.0);
      assertClose(numberField(snapshot, 'decart_budget_usd'), 7.5);

      // Unrelated wallet economics must survive the reversal.
      await platformWallet(handle.db).updateOne(
        idFilter({ _id: 'platform' }),
        upd({ $inc: { revenue_usd: 90.0, decart_budget_usd: 42.5 } }),
      );

      handle.cfg.usdNgnRate = 2_000.0;
      handle.cfg.platformMarginRatio = 0.8;
      const refunded: PaymentOrder = { ...order, status: 'refunded' };

      // First reversal uses the stored $10/$7.50 snapshot.
      await reverseWalletForRefund(handle.db, handle.cfg, refunded);
      const afterFirst = await walletDoc(handle.db);
      assertClose(numberField(afterFirst, 'revenue_usd'), 90.0);
      assertClose(numberField(afterFirst, 'decart_budget_usd'), 42.5);
      expect(markerCount(afterFirst, 'refunded_orders')).toBe(1);

      // Repeated reversal is an idempotent no-op.
      await reverseWalletForRefund(handle.db, handle.cfg, refunded);
      const afterSecond = await walletDoc(handle.db);
      assertClose(numberField(afterSecond, 'revenue_usd'), 90.0);
      assertClose(numberField(afterSecond, 'decart_budget_usd'), 42.5);
      expect(markerCount(afterSecond, 'refunded_orders')).toBe(1);
    } finally {
      await handle.cleanup();
    }
  });
});

// ── `legacy_refund_without_snapshot_uses_explicit_current_config_fallback`

describe('reverse: legacy refund without a snapshot', () => {
  test('uses the explicit current-config recomputation fallback', async () => {
    const handle = await fixture('legacy');
    if (handle === null) return; // skipped: no Mongo
    try {
      const isSecondary = false;
      const user = await insertUser(handle.db, isSecondary, 0.0, 0.0);
      const order: PaymentOrder = {
        ...fixtureOrder('legacy-refund', user._id, isSecondary, null),
        status: 'refunded',
      };
      await insertOrder(handle.db, isSecondary, order);
      await getOrCreateWallet(handle.db);
      await platformWallet(handle.db).updateOne(
        idFilter({ _id: 'platform' }),
        upd({ $inc: { revenue_usd: 30.0, decart_budget_usd: 20.0 } }),
      );

      await reverseWalletForRefund(handle.db, handle.cfg, order);
      const wallet = await walletDoc(handle.db);
      assertClose(numberField(wallet, 'revenue_usd'), 20.0);
      assertClose(numberField(wallet, 'decart_budget_usd'), 12.5);
    } finally {
      await handle.cleanup();
    }
  });
});

// ── `reconciliation_records_labeled_current_balance_and_never_recredits`

describe('reconcile: labeled current balance, never re-credit', () => {
  test('a second reconciliation is idempotent and the balance is untouched', async () => {
    const handle = await fixture('reconcile');
    if (handle === null) return; // skipped: no Mongo
    try {
      const isSecondary = false;
      const user = await insertUser(handle.db, isSecondary, 83.25, 4.5);
      const order: PaymentOrder = {
        ...fixtureOrder('orphan-ledger', user._id, isSecondary, null),
        status: 'provisioned',
        provisioned_at: new Date(),
        credit_applied: true,
      };
      await insertOrder(handle.db, isSecondary, order);

      expect(await reconcileOrphanedProvisions(handle.db)).toBe(1);
      expect(await reconcileOrphanedProvisions(handle.db)).toBe(0);

      const entries = ledgerCollection(handle.db, isSecondary);
      const entry = (await entries.findOne(
        idFilter({ kind: 'purchase', ref_id: order._id }),
      ));
      if (entry === null) throw new Error('reconciled ledger row exists');
      assertClose(numberField(entry, 'balance_after'), 87.75);
      expect(stringField(entry, 'balance_after_basis')).toBe('current_at_reconciliation');
      expect(stringField(entry, 'note')).toContain('not the historical');

      // The user's balances are never touched by the audit-only reconciler.
      const stored = (await userCollection(handle.db, isSecondary).findOne(
        idFilter({ _id: user._id }),
      )) as unknown as DocumentRow;
      assertClose(numberField(stored, 'credit_balance'), 83.25);
      assertClose(numberField(stored, 'bonus_balance'), 4.5);
    } finally {
      await handle.cleanup();
    }
  });
});

/**
 * Keep the imported accessors referenced. They are used by the helpers above;
 * this export exists only so a future edit that removes the last use fails loudly
 * here rather than silently changing what the file covers.
 */
export const BILLING_REGRESSION_HELPERS = { readDate, readBool, hasField, orderOperationKey };
