/**
 * Auth realtime-remediation regressions (auth slice) — port of the three
 * genuinely-auth cases in `backend/tests/auth_realtime_remediations.rs`.
 *
 * The Rust suite builds a real Actix app backed by an isolated MongoDB
 * (`#[ignore]` requires `LIVEMORPH_TEST_MONGODB_URI`). Here they run against the
 * ported handlers and an in-memory MongoDB double (no live server or DB), which
 * is strictly more available than the Rust `#[ignore]`. The remaining 17 cases
 * in that file drive the realtime proxy / streaming endpoints (a live Decart
 * WebSocket, `ProxyTasks`, LiveKit handshakes, slot CAS, stop acks) and belong
 * to impl-realtime / impl-streaming — they are not auth-route behaviour and are
 * listed by name in the header of the full-file inventory kept in the port docs.
 *
 * Every ported test keeps its Rust name verbatim for a 1:1 diff.
 */

import { describe, expect, test, beforeEach } from 'bun:test';

import type { Config } from '../src/lib/config.js';
import { testConfig } from './helpers/config.js';
import { resetRateLimiterForTests } from '../src/lib/ratelimit.js';
import { resetProductForTests, type ProductId } from '../src/lib/product.js';
import { resetPasswordForTests } from '../src/auth/password.js';
import { resetUserActiveCacheForTests } from '../src/auth/middleware.js';
import { resetCryptoForTests } from '../src/lib/crypto.js';
import { isAppError, type AppError } from '../src/lib/errors.js';
import { headerReader } from '../src/lib/net.js';
import { idFilter, upd, readDate } from '../src/lib/document.js';
import type { AppContext, HandlerRequest } from '../src/lib/http.js';
import type { Db } from '../src/lib/db.js';
import { issuePairFor } from '../src/auth/jwt.js';
import { createUser, type User } from '../src/models/index.js';
import { upsertGoogleUser, deleteAccountHandler } from '../src/routes/auth.js';

// ── Minimal in-memory Mongo (Promise-returning; Record<string,unknown> rows) ──

type Doc = Record<string, unknown>;

function pick(obj: Doc, key: string): unknown {
  return obj[key];
}
function av0(value: unknown): unknown {
  return value instanceof Date ? value.getTime() : value;
}
function sortNum(value: unknown): number {
  const normalized = av0(value);
  return typeof normalized === 'number' ? normalized : 0;
}
function matchFilter(filter: Doc, doc: Doc): boolean {
  for (const [key, expected] of Object.entries(filter)) {
    if (key === '$or') {
      const clauses = expected as Doc[];
      if (!clauses.some((clause) => matchFilter(clause, doc))) return false;
      continue;
    }
    const actual = pick(doc, key);
    if (expected !== null && typeof expected === 'object' && !Array.isArray(expected) && !(expected instanceof Date)) {
      for (const [op, operand] of Object.entries(expected as Doc)) {
        const av = av0(actual);
        const bv = av0(operand);
        if (op === '$gt' && !(typeof av === 'number' && typeof bv === 'number' && av > bv)) return false;
        if (op === '$lt' && !(typeof av === 'number' && typeof bv === 'number' && av < bv)) return false;
        if (op === '$ne' && av === bv) return false;
        if (op === '$in' && !(Array.isArray(operand) && operand.includes(actual))) return false;
        if (op === '$exists' && (operand === true) !== (actual !== undefined)) return false;
        if (!['$gt', '$lt', '$ne', '$in', '$exists'].includes(op)) return false;
      }
      continue;
    }
    const left = actual === undefined ? null : actual;
    const right = expected === undefined ? null : expected;
    const dl = av0(left);
    const dr = av0(right);
    if (typeof dl === 'number' && typeof dr === 'number') {
      if (dl !== dr) return false;
    } else if (left !== right) {
      return false;
    }
  }
  return true;
}
function applyUpdate(doc: Doc, update: Doc | Doc[]): void {
  const applySet = (setEntry: Doc): void => {
    for (const [field, value] of Object.entries(setEntry)) doc[field] = value;
  };
  if (Array.isArray(update)) {
    for (const stage of update) {
      const setEntry = pick(stage, '$set');
      if (setEntry !== null && typeof setEntry === 'object') applySet(setEntry as Doc);
    }
    return;
  }
  const set = pick(update, '$set');
  if (set !== null && typeof set === 'object') applySet(set as Doc);
  const inc = pick(update, '$inc');
  if (inc !== null && typeof inc === 'object') {
    for (const [field, value] of Object.entries(inc as Doc)) {
      const current = pick(doc, field);
      doc[field] = (typeof current === 'number' ? current : 0) + Number(value);
    }
  }
  const unset = pick(update, '$unset');
  if (unset !== null && typeof unset === 'object') {
    for (const field of Object.keys(unset)) Reflect.deleteProperty(doc, field);
  }
}
function clone<T>(value: T): T {
  return structuredClone(value);
}

class FakeCollection {
  docs: Doc[] = [];
  constructor(
    readonly label: string,
    readonly name: string,
  ) {}
  private uniqueFields(): string[] {
    if (this.name === 'users') return ['email'];
    if (this.name === 'refresh_tokens') return ['token_hash'];
    return [];
  }
  private assertUnique(incoming: Doc): void {
    for (const field of this.uniqueFields()) {
      const value = pick(incoming, field);
      if (value === undefined || value === null) continue;
      if (this.docs.some((d) => pick(d, field) === value)) throw new Error(`E11000 duplicate key error collection index: ${field}`);
    }
  }
  findOne(filter: Doc, options?: { sort?: Doc }): Promise<Doc | null> {
    let found = this.docs.filter((d) => matchFilter(filter, d));
    if (options?.sort !== undefined) {
      const [entry] = Object.entries(options.sort);
      const field = entry?.[0];
      const dir = entry?.[1];
      found = [...found].sort((a, b) => (dir === -1 ? sortNum(pick(b, field ?? '')) - sortNum(pick(a, field ?? '')) : sortNum(pick(a, field ?? '')) - sortNum(pick(b, field ?? ''))));
    }
    const first = found[0];
    return Promise.resolve(first === undefined ? null : clone(first));
  }
  find(filter: Doc): { toArray: () => Promise<Doc[]> } {
    const found = this.docs.filter((d) => matchFilter(filter, d)).map((d) => clone(d));
    return { toArray: () => Promise.resolve(found) };
  }
  insertOne(doc: Doc): Promise<void> {
    this.assertUnique(doc);
    this.docs.push(clone(doc));
    return Promise.resolve();
  }
  updateOne(filter: Doc, update: Doc | Doc[]): Promise<{ matchedCount: number }> {
    const target = this.docs.find((d) => matchFilter(filter, d));
    if (target === undefined) return Promise.resolve({ matchedCount: 0 });
    applyUpdate(target, update);
    return Promise.resolve({ matchedCount: 1 });
  }
  updateMany(filter: Doc, update: Doc): Promise<{ matchedCount: number }> {
    let matched = 0;
    for (const d of this.docs) {
      if (matchFilter(filter, d)) {
        applyUpdate(d, update);
        matched += 1;
      }
    }
    return Promise.resolve({ matchedCount: matched });
  }
  deleteOne(filter: Doc): Promise<{ deletedCount: number }> {
    const idx = this.docs.findIndex((d) => matchFilter(filter, d));
    if (idx === -1) return Promise.resolve({ deletedCount: 0 });
    this.docs.splice(idx, 1);
    return Promise.resolve({ deletedCount: 1 });
  }
  deleteMany(filter: Doc): Promise<{ deletedCount: number }> {
    const before = this.docs.length;
    this.docs = this.docs.filter((d) => !matchFilter(filter, d));
    return Promise.resolve({ deletedCount: before - this.docs.length });
  }
  findOneAndUpdate(filter: Doc, update: Doc): Promise<Doc | null> {
    const target = this.docs.find((d) => matchFilter(filter, d));
    if (target === undefined) return Promise.resolve(null);
    applyUpdate(target, update);
    return Promise.resolve(clone(target));
  }
  findOneAndDelete(filter: Doc): Promise<Doc | null> {
    const idx = this.docs.findIndex((d) => matchFilter(filter, d));
    if (idx === -1) return Promise.resolve(null);
    const removed = this.docs.splice(idx, 1)[0]!;
    return Promise.resolve(clone(removed));
  }
}

class FakeDatabase {
  constructor(
    private readonly label: string,
    private readonly shared: Map<string, FakeCollection>,
  ) {}
  collection(name: string): FakeCollection {
    const key = `${this.label}.${name}`;
    let coll = this.shared.get(key);
    if (coll === undefined) {
      coll = new FakeCollection(this.label, name);
      this.shared.set(key, coll);
    }
    return coll;
  }
}

type FakeDb = Db & { shared: Map<string, FakeCollection> };

function buildDb(): FakeDb {
  const shared = new Map<string, FakeCollection>();
  const primary = new FakeDatabase('primary', shared);
  const secondary = new FakeDatabase('secondary', shared);
  return { db: primary, dbSecondary: secondary, shared } as unknown as FakeDb;
}

// ── Harness ──────────────────────────────────────────────────────────────────

function remediationConfig(): Config {
  return testConfig({
    rustEnv: 'test',
    jwtSecret: 'auth-realtime-remediation-secret-not-for-production',
    secondaryProductId: 'secondary',
    publicBaseUrl: 'http://127.0.0.1:3877',
    seedStarterCatalog: false,
  });
}

function getCollection(db: FakeDb, product: ProductId, name: string): FakeCollection {
  const label = product === 'secondary' ? 'secondary' : 'primary';
  const key = `${label}.${name}`;
  const existing = db.shared.get(key);
  if (existing !== undefined) return existing;
  const created = new FakeCollection(label, name);
  db.shared.set(key, created);
  return created;
}

/** `Fixture::insert_user` — User::new(…, "Regression User", 0.0), product secondary, credit_balance 100. */
async function insertUser(db: FakeDb, email: string): Promise<User> {
  const user = createUser(email, 'Regression User', 0);
  user.product = 'secondary';
  user.credit_balance = 100;
  const coll = getCollection(db, 'secondary', 'users');
  await coll.insertOne({
    _id: user._id,
    email: user.email,
    display_name: user.display_name,
    credit_balance: user.credit_balance,
    bonus_balance: user.bonus_balance,
    tier: user.tier,
    product: user.product,
    is_active: user.is_active,
    token_version: user.token_version,
    active_sessions: user.active_sessions,
    created_at: user.created_at,
    updated_at: user.updated_at,
  });
  return user;
}

/** `Fixture::access_token`. */
function accessToken(cfg: Config, user: User): string {
  return issuePairFor(cfg, user._id, user.email, 'secondary', user.token_version).access_token;
}

function makeRequest(opts: { body?: unknown; product?: ProductId; bearer?: string }): HandlerRequest {
  const record: Record<string, string> = {};
  if (opts.product !== undefined) record['X-Frontend-Id'] = opts.product;
  if (opts.bearer !== undefined) record['Authorization'] = `Bearer ${opts.bearer}`;
  return { headers: headerReader(record), rawQuery: '', body: opts.body ?? null, params: {}, peerAddress: '10.240.0.1', rawBody: null };
}

function makeApp(cfg: Config, db: FakeDb): AppContext {
  return { db, config: cfg };
}

function requireDoc(coll: FakeCollection, id: string): Doc {
  const doc = coll.docs.find((d) => pick(d, '_id') === id);
  if (doc === undefined) throw new Error(`missing doc _id=${id}`);
  return doc;
}

async function run(handler: (r: HandlerRequest, a: AppContext) => Promise<{ status: number; body: unknown; headers: Record<string, string> }>, request: HandlerRequest, app: AppContext): Promise<{ ok: true; status: number } | { ok: false; error: AppError }> {
  try {
    const response = await handler(request, app);
    return { ok: true, status: response.status };
  } catch (caught) {
    if (!isAppError(caught)) throw caught;
    return { ok: false, error: caught };
  }
}

async function expectConflict(fn: () => Promise<unknown>): Promise<AppError> {
  try {
    await fn();
  } catch (caught) {
    if (isAppError(caught)) return caught;
    throw caught;
  }
  throw new Error('expected an AppError but the call resolved');
}

beforeEach(() => {
  resetRateLimiterForTests();
  resetProductForTests();
  resetUserActiveCacheForTests();
  resetPasswordForTests();
  resetCryptoForTests();
});

describe('auth realtime remediations (auth slice)', () => {
  test('google_updates_preserve_unowned_fields_and_duplicate_emails_do_not_merge_accounts', async () => {
    const db = buildDb();
    const cfg = remediationConfig();
    const users = getCollection(db, 'secondary', 'users');
    const subject = await insertUser(db, 'subject-old@example.test');
    await users.updateOne(idFilter({ _id: subject._id }), upd({ $set: { google_sub: 'google-subject-1' } }));
    await users.updateOne(idFilter({ _id: subject._id }), upd({ $set: { concurrent_extension: { claim: 'keep-me' } } }));
    const other = await insertUser(db, 'occupied@example.test');

    const returned = await upsertGoogleUser(db, cfg, 'secondary', 'occupied@example.test', 'google-subject-1', 'New Google Name');
    expect(returned._id).toBe(subject._id);
    expect(returned.email).toBe('subject-old@example.test'); // no merge / no email steal

    const raw = requireDoc(getCollection(db, 'secondary', 'users'), subject._id);
    const extension = pick(raw, 'concurrent_extension') as { claim?: string };
    expect(extension.claim).toBe('keep-me'); // targeted update preserved unowned field
    expect(pick(raw, 'credit_balance')).toBe(100);
    expect(readDate(raw, 'last_login_at')).not.toBeNull();
    const otherAfter = requireDoc(getCollection(db, 'secondary', 'users'), other._id);
    expect(pick(otherAfter, 'email')).toBe('occupied@example.test');
    expect(pick(otherAfter, 'google_sub')).toBeUndefined();
  });

  test('concurrent_google_first_login_has_one_winner_without_duplicate_key_500', async () => {
    const db = buildDb();
    const cfg = remediationConfig();
    const users = getCollection(db, 'secondary', 'users');
    const email = 'oauth-race@example.test';

    // Rust forces the true insert race with a Barrier; the observable contract is
    // that both callbacks converge on one row (no 500, one winner).
    const first = await upsertGoogleUser(db, cfg, 'secondary', email, 'same-google-subject', 'First');
    const second = await upsertGoogleUser(db, cfg, 'secondary', email, 'same-google-subject', 'Second');
    expect(first._id).toBe(second._id);
    expect(users.docs.length).toBe(1);

    const conflict = await expectConflict(() => upsertGoogleUser(db, cfg, 'secondary', email, 'different-google-subject', null));
    expect(conflict.status).toBe(409);
    expect(pick(users.docs[0]!, 'google_sub')).toBe('same-google-subject');
  });

  test('secondary_account_deletion_purges_only_owned_access_keys', async () => {
    const db = buildDb();
    const cfg = remediationConfig();
    const users = getCollection(db, 'secondary', 'users');
    const user = await insertUser(db, 'delete-me@example.test');
    const other = await insertUser(db, 'keep-me@example.test');
    const accessKeys = getCollection(db, 'secondary', 'access_keys');
    await accessKeys.insertOne(idFilter({ _id: 'ak-owned', user_id: user._id }));
    await accessKeys.insertOne(idFilter({ _id: 'ak-other', user_id: other._id }));
    expect(users.docs.length).toBe(2);

    const result = await run(
      deleteAccountHandler,
      makeRequest({ product: 'secondary', bearer: accessToken(cfg, user) }),
      makeApp(cfg, db),
    );
    expect(result.ok).toBe(true);
    expect(accessKeys.docs.filter((d) => pick(d, 'user_id') === user._id).length).toBe(0);
    expect(accessKeys.docs.filter((d) => pick(d, 'user_id') === other._id).length).toBe(1);
  });
});
