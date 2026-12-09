/**
 * Route-level parity tests for `src/routes/auth.ts`.
 *
 * These drive the ported handlers directly (the frozen `Handler` contract) with
 * an in-memory MongoDB stand-in and the frozen config/rate-limit/JWT helpers, so
 * they run without a live database and without Fastify. Exact HTTP status codes,
 * error detail strings, response field names (snake_case, `plan` omitted when
 * null), and the refresh rotation / cross-product / enumeration contracts from
 * `docs/specs/auth.md` are asserted against the behaviour transcribed from
 * `backend/src/routes/auth.rs`.
 */

import { describe, expect, test, beforeEach } from 'bun:test';

import { defaultConfig, type Config } from '../src/lib/config.js';
import { resetRateLimiterForTests } from '../src/lib/ratelimit.js';
import { resetProductForTests, type ProductId } from '../src/lib/product.js';
import { resetPasswordForTests } from '../src/auth/password.js';
import { headerReader } from '../src/lib/net.js';
import { resetUserActiveCacheForTests } from '../src/auth/middleware.js';
import { resetCryptoForTests, hashOtp, hashToken } from '../src/lib/crypto.js';
import { JsonFloat } from '../src/lib/format.js';
import { jsonSerialize } from '../src/lib/http.js';
import { isAppError } from '../src/lib/errors.js';
import type { AppContext, HandlerRequest } from '../src/lib/http.js';
import type { Db } from '../src/lib/db.js';
import {
  registerHandler,
  loginHandler,
  meHandler,
  refreshHandler,
  logoutHandler,
  logoutAllHandler,
  requestOtpHandler,
  verifyOtpLoginHandler,
  passwordResetRequestHandler,
  passwordResetCompleteHandler,
  oauthGoogleStartHandler,
  oauthGoogleCallbackHandler,
  oauthGooglePollHandler,
  oauthGoogleExchangeHandler,
  oauthGoogleStatusHandler,
  exportHandler,
  deleteAccountHandler,
  setMailSenderForTests,
} from '../src/routes/auth.js';

// ── Minimal in-memory Mongo (Promise-returning, no `async` fns to stay lint-clean) ──

type Doc = Record<string, unknown>;

function clone<T>(value: T): T {
  return structuredClone(value);
}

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
        if (op === '$gte' && !(typeof av === 'number' && typeof bv === 'number' && av >= bv)) return false;
        if (op === '$lt' && !(typeof av === 'number' && typeof bv === 'number' && av < bv)) return false;
        if (op === '$ne' && av === bv) return false;
        if (op === '$in' && !(Array.isArray(operand) && operand.includes(actual))) return false;
        if (op === '$exists' && (operand === true) !== (actual !== undefined)) return false;
        if (!['$gt', '$gte', '$lt', '$ne', '$in', '$exists'].includes(op)) return false;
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
  if (Array.isArray(update)) {
    for (const stage of update) {
      for (const [op, payload] of Object.entries(stage)) {
        if (op === '$set' && payload !== null && typeof payload === 'object') {
          for (const [field, value] of Object.entries(payload as Doc)) {
            if (value !== null && typeof value === 'object' && !Array.isArray(value) && Array.isArray(pick(value as Doc, '$ifNull'))) {
              const parts = pick(value as Doc, '$ifNull') as unknown[];
              const fieldName = String(parts[0]).replace(/^\$/, '');
              if (pick(doc, fieldName) === undefined) doc[fieldName] = parts[1];
            } else {
              doc[field] = value;
            }
          }
        }
      }
    }
    return;
  }
  for (const [op, payload] of Object.entries(update)) {
    if (op === '$set' && payload !== null && typeof payload === 'object') {
      for (const [field, value] of Object.entries(payload as Doc)) doc[field] = value;
    } else if (op === '$inc' && payload !== null && typeof payload === 'object') {
      for (const [field, value] of Object.entries(payload as Doc)) {
        const current = pick(doc, field);
        doc[field] = (typeof current === 'number' ? current : 0) + Number(value);
      }
    } else if (op === '$unset' && payload !== null && typeof payload === 'object') {
      for (const field of Object.keys(payload)) Reflect.deleteProperty(doc, field);
    }
  }
}

function previewUniqueFields(update: Doc | Doc[]): string[] {
  if (!Array.isArray(update)) {
    const set = pick(update, '$set');
    if (set !== null && typeof set === 'object') return Object.keys(set);
  }
  return [];
}

class FakeCollection {
  docs: Doc[] = [];
  constructor(
    readonly label: string,
    readonly name: string,
  ) {}

  private uniqueFields(): string[] {
    if (this.name === 'users') return ['email'];
    if (this.name === 'refresh_tokens' || this.name === 'password_reset_tokens') return ['token_hash'];
    return [];
  }

  private assertUnique(incoming: Doc): void {
    for (const field of this.uniqueFields()) {
      const value = pick(incoming, field);
      if (value === undefined || value === null) continue;
      if (this.docs.some((d) => pick(d, field) === value)) {
        throw new Error(`E11000 duplicate key error collection index: ${field}`);
      }
    }
  }

  private assertUniqueConflict(field: string, value: unknown, self: Doc): void {
    if (!this.uniqueFields().includes(field)) return;
    if (value === undefined || value === null) return;
    if (this.docs.some((d) => d !== self && pick(d, field) === value)) {
      throw new Error(`E11000 duplicate key error collection index: ${field}`);
    }
  }

  matches(filter: Doc): Doc[] {
    return this.docs.filter((d) => matchFilter(filter, d));
  }

  findOne(filter: Doc, options?: { sort?: Doc }): Promise<Doc | null> {
    let found = this.matches(filter);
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
    const found = this.matches(filter).map((d) => clone(d));
    return { toArray: () => Promise.resolve(found) };
  }

  insertOne(doc: Doc): Promise<void> {
    this.assertUnique(doc);
    this.docs.push(clone(doc));
    return Promise.resolve();
  }

  updateOne(filter: Doc, update: Doc | Doc[]): Promise<{ matchedCount: number; modifiedCount: number }> {
    const idx = this.docs.findIndex((d) => matchFilter(filter, d));
    const target = idx === -1 ? undefined : this.docs[idx];
    if (target === undefined) return Promise.resolve({ matchedCount: 0, modifiedCount: 0 });
    const candidate: Doc = { ...target };
    for (const field of previewUniqueFields(update)) this.assertUniqueConflict(field, pick(candidate, field), target);
    applyUpdate(target, update);
    return Promise.resolve({ matchedCount: 1, modifiedCount: 1 });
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
    const idx = this.docs.findIndex((d) => matchFilter(filter, d));
    const target = idx === -1 ? undefined : this.docs[idx];
    if (target === undefined) return Promise.resolve(null);
    applyUpdate(target, update);
    return Promise.resolve(clone(target));
  }

  findOneAndDelete(filter: Doc): Promise<Doc | null> {
    const idx = this.docs.findIndex((d) => matchFilter(filter, d));
    if (idx === -1) return Promise.resolve(null);
    const removed = this.docs.splice(idx, 1)[0];
    return Promise.resolve(removed === undefined ? null : clone(removed));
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

let counter = 0;

function makeConfig(overrides: Partial<Config> = {}): Config {
  return defaultConfig({ rustEnv: 'development', ...overrides });
}

function makeRequest(opts: { body?: unknown; product?: ProductId; bearer?: string; ip?: string; query?: string; headers?: Record<string, string> }): HandlerRequest {
  const record: Record<string, string> = { ...opts.headers };
  if (opts.product !== undefined) record['X-Frontend-Id'] = opts.product;
  if (opts.bearer !== undefined) record['Authorization'] = `Bearer ${opts.bearer}`;
  return { headers: headerReader(record), rawQuery: opts.query ?? '', body: opts.body ?? null, params: {}, peerAddress: opts.ip ?? '10.0.0.1', rawBody: null };
}

function makeApp(config: Config, db: FakeDb): AppContext {
  return { db, config };
}

type Outcome =
  | { ok: true; status: number; body: unknown; headers: Record<string, string> }
  | { ok: false; code: string; message: string; status: number; retryAfterSecs: number | undefined };

async function run(handler: (r: HandlerRequest, a: AppContext) => Promise<{ status: number; body: unknown; headers: Record<string, string> }>, request: HandlerRequest, app: AppContext): Promise<Outcome> {
  try {
    const response = await handler(request, app);
    return { ok: true, status: response.status, body: response.body, headers: response.headers };
  } catch (caught) {
    if (!isAppError(caught)) throw caught;
    return { ok: false, code: caught.code, message: caught.wireMessage(), status: caught.status, retryAfterSecs: caught.retryAfterSecs };
  }
}

/** bcrypt cost-12 is ~fixed; give multi-op tests a longer per-test timeout. */
function slowTest(name: string, fn: () => Promise<void>): void {
  test(name, fn, 30_000);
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

function uniqueIp(): string {
  counter += 1;
  return `10.1.${Math.floor(counter / 250)}.${(counter % 250) + 1}`;
}

function uniqueEmail(): string {
  counter += 1;
  return `user${counter}@example.com`;
}

beforeEach(() => {
  resetRateLimiterForTests();
  resetProductForTests();
  resetUserActiveCacheForTests();
  resetPasswordForTests();
  resetCryptoForTests();
  setMailSenderForTests(null);
});

// ── Error guards reachable without a DB (exact status + detail strings) ─────────

describe('auth error guards', () => {
  test('oauth google status is unmetered and unconfigured in dev', async () => {
    const result = await run(oauthGoogleStatusHandler, makeRequest({}), makeApp(makeConfig(), buildDb()));
    expect(result.ok).toBe(true);
    if (result.ok) {
      expect(result.status).toBe(200);
      expect(result.body).toEqual({ enabled: false, provider: 'google' });
    }
  });

  test('oauth google start is a 400 when Google is not configured', async () => {
    const result = await run(oauthGoogleStartHandler, makeRequest({ ip: uniqueIp() }), makeApp(makeConfig(), buildDb()));
    expect(result.ok).toBe(false);
    if (!result.ok) {
      expect(result.status).toBe(400);
      expect(result.message).toBe('bad request: Google sign-in is not configured on this server');
    }
  });

  test('otp/request rejects an invalid email before touching the rate limiter', async () => {
    const result = await run(requestOtpHandler, makeRequest({ body: { email: 'bad' }, ip: uniqueIp() }), makeApp(makeConfig(), buildDb()));
    expect(result.ok).toBe(false);
    if (!result.ok) expect(result.message).toBe('bad request: invalid email');
  });

  test('register enforces terms then the password byte range (distinct strings)', async () => {
    const cfg = makeConfig();
    const missingTerms = await run(registerHandler, makeRequest({ body: { email: uniqueEmail(), password: 'abcdefgh' }, ip: uniqueIp() }), makeApp(cfg, buildDb()));
    expect(missingTerms.ok).toBe(false);
    if (!missingTerms.ok) {
      expect(missingTerms.status).toBe(400);
      expect(missingTerms.message).toBe('bad request: You must accept the Terms & Conditions to continue.');
    }
    const short = await run(registerHandler, makeRequest({ body: { email: uniqueEmail(), password: 'short', accepted_terms: true }, ip: uniqueIp() }), makeApp(cfg, buildDb()));
    expect(short.ok).toBe(false);
    if (!short.ok) expect(short.message).toBe('bad request: password must be 8 to 72 bytes');
  });

  test('password-reset guard strings (missing token, password range)', async () => {
    const app = makeApp(makeConfig(), buildDb());
    const missingToken = await run(passwordResetCompleteHandler, makeRequest({ body: { token: 'abc', password: 'abcdefgh' }, ip: uniqueIp() }), app);
    expect(missingToken.ok).toBe(false);
    if (!missingToken.ok) expect(missingToken.message).toBe('bad request: Reset token is missing.');
    const badPw = await run(passwordResetCompleteHandler, makeRequest({ body: { token: 'x'.repeat(32), password: 'abc' }, ip: uniqueIp() }), app);
    expect(badPw.ok).toBe(false);
    if (!badPw.ok) expect(badPw.message).toBe('bad request: Password must be 8 to 72 bytes.');
  });

  test('logout rejects a short refresh token', async () => {
    const result = await run(logoutHandler, makeRequest({ body: { refresh_token: 'short' }, ip: uniqueIp() }), makeApp(makeConfig(), buildDb()));
    expect(result.ok).toBe(false);
    if (!result.ok) expect(result.message).toBe('bad request: invalid refresh token');
  });

  test('oauth poll/exchange and refresh/me reject empty input', async () => {
    const app = makeApp(makeConfig(), buildDb());
    const poll = await run(oauthGooglePollHandler, makeRequest({ ip: uniqueIp() }), app);
    expect(poll.ok).toBe(false);
    if (!poll.ok) expect(poll.message).toBe('bad request: missing state');
    const exMissingTicket = await run(oauthGoogleExchangeHandler, makeRequest({ body: { ticket: '' }, ip: uniqueIp() }), app);
    expect(exMissingTicket.ok).toBe(false);
    if (!exMissingTicket.ok) expect(exMissingTicket.message).toBe('bad request: missing ticket');
    const exMissingVerifier = await run(oauthGoogleExchangeHandler, makeRequest({ body: { ticket: 'x'.repeat(32) }, ip: uniqueIp() }), app);
    expect(exMissingVerifier.ok).toBe(false);
    if (!exMissingVerifier.ok) expect(exMissingVerifier.message).toBe('bad request: missing code_verifier');
    const refreshGarbage = await run(refreshHandler, makeRequest({ body: { refresh_token: 'x'.repeat(40) }, ip: uniqueIp() }), app);
    expect(refreshGarbage.ok).toBe(false);
    if (!refreshGarbage.ok) expect(refreshGarbage.message).toBe('unauthorized: invalid token');
    const me = await run(meHandler, makeRequest({ ip: uniqueIp() }), app);
    expect(me.ok).toBe(false);
    if (!me.ok) expect(me.message).toBe('unauthorized: not authenticated');
  });
});

// ── Register: shape, duplicate 409, signup bonus ledger ─────────────────────────

describe('register', () => {
  test('201 AuthResponse, UserPublic omits plan, signup bonus ledger written', async () => {
    const db = buildDb();
    const email = uniqueEmail();
    const result = await run(registerHandler, makeRequest({ body: { email, password: 'abcdefgh', accepted_terms: true, display_name: 'Ada' }, ip: uniqueIp() }), makeApp(makeConfig(), db));
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(result.status).toBe(201);
    const body = result.body as Record<string, unknown>;
    expect(Object.keys(body)).toEqual(['access_token', 'refresh_token', 'expires_in', 'user']);
    expect(body['expires_in']).toBe(900);
    const user = body['user'] as Record<string, unknown>;
    expect(Object.keys(user)).toEqual(['id', 'email', 'display_name', 'credit_balance', 'bonus_balance', 'tier', 'product']);
    expect(renderedFloat(user['bonus_balance'])).toBe('100.0');
    expect(renderedFloat(user['credit_balance'])).toBe('0.0');
    expect(user['tier']).toBe('free');
    expect(user['product']).toBe('livemorph');
    expect('plan' in user).toBe(false);
    // signup bonus ledger row in the product's ledger
    const ledger = getCollection(db, 'livemorph', 'credit_ledger');
    expect(ledger.docs.length).toBe(1);
    expect(ledger.docs[0]?.['kind']).toBe('signup_bonus');
    expect(ledger.docs[0]?.['note']).toBe('welcome bonus');
    expect(ledger.docs[0]?.['delta']).toBe(100);
  });

  test('duplicate email is a 409 (enumeration oracle, by design)', async () => {
    const db = buildDb();
    const email = uniqueEmail();
    await run(registerHandler, makeRequest({ body: { email, password: 'abcdefgh', accepted_terms: true }, ip: uniqueIp() }), makeApp(makeConfig(), db));
    const dup = await run(registerHandler, makeRequest({ body: { email, password: 'abcdefgh', accepted_terms: true }, ip: uniqueIp() }), makeApp(makeConfig(), db));
    expect(dup.ok).toBe(false);
    if (!dup.ok) {
      expect(dup.status).toBe(409);
      expect(dup.message).toBe('conflict: email already registered');
    }
  });

  slowTest('the register IP lockout tuple: max 5, window 60s, lockout message + Retry-After', async () => {
    const ip = uniqueIp();
    const app = makeApp(makeConfig(), buildDb());
    let last: Outcome = { ok: false, code: '', message: '', status: 0, retryAfterSecs: undefined };
    for (let i = 0; i < 6; i += 1) {
      last = await run(registerHandler, makeRequest({ body: { email: uniqueEmail(), password: 'abcdefgh', accepted_terms: true }, ip }), app);
      if (!last.ok && last.status === 429) break;
    }
    expect(last.ok).toBe(false);
    if (!last.ok) {
      expect(last.status).toBe(429);
      expect(last.message).toBe('rate limited: too many registration attempts — try again in 60 seconds');
      expect(last.retryAfterSecs).toBe(60);
    }
  });
});

// ── Login: enumeration-safe, always one bcrypt verify ──────────────────────────

describe('login', () => {
  slowTest('unknown user, wrong password, and passwordless account all return one 401', async () => {
    const db = buildDb();
    const cfg = makeConfig();
    // unknown user (miss-path burns the real dummy hash, never a 500)
    const unknown = await run(loginHandler, makeRequest({ body: { email: uniqueEmail(), password: 'whatever' }, ip: uniqueIp() }), makeApp(cfg, db));
    expect(unknown.ok).toBe(false);
    if (!unknown.ok) {
      expect(unknown.status).toBe(401);
      expect(unknown.message).toBe('unauthorized: invalid credentials');
    }
    // register a real user
    const email = uniqueEmail();
    await run(registerHandler, makeRequest({ body: { email, password: 'correcthorse', accepted_terms: true }, ip: uniqueIp() }), makeApp(cfg, db));
    const wrong = await run(loginHandler, makeRequest({ body: { email, password: 'nope' }, ip: uniqueIp() }), makeApp(cfg, db));
    expect(wrong.ok).toBe(false);
    if (!wrong.ok) expect(wrong.message).toBe('unauthorized: invalid credentials');
    // passwordless (OTP-only) account -> same 401
    const users = getCollection(db, 'livemorph', 'users');
    // create a second user with no password_hash via direct insert
    const otpEmail = uniqueEmail();
    users.docs.push({
      _id: 'otp-only-id', email: otpEmail, display_name: 'otp', credit_balance: 0, bonus_balance: 0,
      tier: 'free', product: 'livemorph', is_active: true, token_version: 0, active_sessions: 0,
      created_at: new Date(), updated_at: new Date(),
    });
    const otpLogin = await run(loginHandler, makeRequest({ body: { email: otpEmail, password: 'whatever' }, ip: uniqueIp() }), makeApp(cfg, db));
    expect(otpLogin.ok).toBe(false);
    if (!otpLogin.ok) expect(otpLogin.message).toBe('unauthorized: invalid credentials');
  });

  slowTest('correct login issues an AuthResponse (200)', async () => {
    const db = buildDb();
    const cfg = makeConfig();
    const email = uniqueEmail();
    await run(registerHandler, makeRequest({ body: { email, password: 'correcthorse', accepted_terms: true }, ip: uniqueIp() }), makeApp(cfg, db));
    const ok = await run(loginHandler, makeRequest({ body: { email, password: 'correcthorse' }, ip: uniqueIp() }), makeApp(cfg, db));
    expect(ok.ok).toBe(true);
    if (ok.ok) {
      expect(ok.status).toBe(200);
      const body = ok.body as Record<string, unknown>;
      expect(typeof body['access_token']).toBe('string');
      expect(typeof body['refresh_token']).toBe('string');
      expect((body['user'] as Record<string, unknown>)['email']).toBe(email);
    }
  });
});

// ── me ─────────────────────────────────────────────────────────────────────────

describe('me', () => {
  test('returns a bare UserPublic for a valid access token', async () => {
    const db = buildDb();
    const cfg = makeConfig();
    const email = uniqueEmail();
    const reg = await run(registerHandler, makeRequest({ body: { email, password: 'abcdefgh', accepted_terms: true }, ip: uniqueIp() }), makeApp(cfg, db));
    expect(reg.ok).toBe(true);
    if (!reg.ok) return;
    const token = (reg.body as { access_token: string }).access_token;
    const me = await run(meHandler, makeRequest({ bearer: token, ip: uniqueIp() }), makeApp(cfg, db));
    expect(me.ok).toBe(true);
    if (me.ok) {
      const user = me.body as Record<string, unknown>;
      expect(Object.keys(user)).toEqual(['id', 'email', 'display_name', 'credit_balance', 'bonus_balance', 'tier', 'product']);
      expect(user['email']).toBe(email);
    }
  });
});

// ── Refresh: rotation CAS + cross-product + reuse ────────────────────────────

describe('refresh', () => {
  test('rotation consumes the old row and stores a new one; roast reuse is revoked', async () => {
    const db = buildDb();
    const cfg = makeConfig();
    const email = uniqueEmail();
    const reg = await run(registerHandler, makeRequest({ body: { email, password: 'abcdefgh', accepted_terms: true }, ip: uniqueIp() }), makeApp(cfg, db));
    if (!reg.ok) throw new Error('register failed');
    const refresh = (reg.body as { refresh_token: string }).refresh_token;
    const tokens = getCollection(db, 'livemorph', 'refresh_tokens');
    expect(tokens.docs.length).toBe(1);

    const first = await run(refreshHandler, makeRequest({ body: { refresh_token: refresh }, ip: uniqueIp() }), makeApp(cfg, db));
    expect(first.ok).toBe(true);
    if (!first.ok) return;
    expect(tokens.docs.length).toBe(1); // old deleted, new inserted
    const newRefresh = (first.body as { refresh_token: string }).refresh_token;
    expect(newRefresh).not.toBe(refresh);

    // reuse the ORIGINAL token -> reuse detection wipes the user's rows.
    const reuse = await run(refreshHandler, makeRequest({ body: { refresh_token: refresh }, ip: uniqueIp() }), makeApp(cfg, db));
    expect(reuse.ok).toBe(false);
    if (!reuse.ok) {
      expect(reuse.status).toBe(401);
      expect(reuse.message).toBe('unauthorized: refresh token revoked — sign in again');
    }
    expect(tokens.docs.length).toBe(0); // per-product session wipe
  });

  test('a cross-product request is a 401 and preserves the token row', async () => {
    const db = buildDb();
    const cfg = makeConfig();
    const reg = await run(registerHandler, makeRequest({ body: { email: uniqueEmail(), password: 'abcdefgh', accepted_terms: true }, ip: uniqueIp() }), makeApp(cfg, db));
    if (!reg.ok) throw new Error('register failed');
    const refresh = (reg.body as { refresh_token: string }).refresh_token;
    const tokens = getCollection(db, 'livemorph', 'refresh_tokens');
    const cross = await run(refreshHandler, makeRequest({ body: { refresh_token: refresh }, product: 'secondary', ip: uniqueIp() }), makeApp(cfg, db));
    expect(cross.ok).toBe(false);
    if (!cross.ok) expect(cross.message).toBe('unauthorized: token product mismatch');
    expect(tokens.docs.length).toBe(1); // not tripped / not wiped
  });

  test('an access token presented to refresh is rejected for typ', async () => {
    const db = buildDb();
    const cfg = makeConfig();
    const reg = await run(registerHandler, makeRequest({ body: { email: uniqueEmail(), password: 'abcdefgh', accepted_terms: true }, ip: uniqueIp() }), makeApp(cfg, db));
    if (!reg.ok) throw new Error('register failed');
    const access = (reg.body as { access_token: string }).access_token;
    const result = await run(refreshHandler, makeRequest({ body: { refresh_token: access }, ip: uniqueIp() }), makeApp(cfg, db));
    expect(result.ok).toBe(false);
    if (!result.ok) expect(result.message).toBe('unauthorized: expected refresh token');
  });
});

// ── Logout + logout_all ─────────────────────────────────────────────────────

describe('logout / logout_all', () => {
  test('single-device logout deletes the presented row and keeps token_version', async () => {
    const db = buildDb();
    const cfg = makeConfig();
    const reg = await run(registerHandler, makeRequest({ body: { email: uniqueEmail(), password: 'abcdefgh', accepted_terms: true }, ip: uniqueIp() }), makeApp(cfg, db));
    if (!reg.ok) throw new Error('register failed');
    const body = reg.body as { access_token: string; refresh_token: string; user: { id: string } };
    const out = await run(logoutHandler, makeRequest({ body: { refresh_token: body.refresh_token }, ip: uniqueIp() }), makeApp(cfg, db));
    expect(out.ok).toBe(true);
    if (out.ok) expect(out.body).toEqual({ ok: true });
    expect(getCollection(db, 'livemorph', 'refresh_tokens').docs.length).toBe(0);
    const userDoc = getCollection(db, 'livemorph', 'users').docs.find((d) => d['_id'] === body.user.id);
    expect(userDoc?.['token_version']).toBe(0); // logout does NOT bump
  });

  test('logout_all deletes rows and bumps token_version', async () => {
    const db = buildDb();
    const cfg = makeConfig();
    const reg = await run(registerHandler, makeRequest({ body: { email: uniqueEmail(), password: 'abcdefgh', accepted_terms: true }, ip: uniqueIp() }), makeApp(cfg, db));
    if (!reg.ok) throw new Error('register failed');
    const body = reg.body as { access_token: string; user: { id: string } };
    const out = await run(logoutAllHandler, makeRequest({ bearer: body.access_token, ip: uniqueIp() }), makeApp(cfg, db));
    expect(out.ok).toBe(true);
    expect(getCollection(db, 'livemorph', 'refresh_tokens').docs.length).toBe(0);
    const userDoc = getCollection(db, 'livemorph', 'users').docs.find((d) => d['_id'] === body.user.id);
    expect(userDoc?.['token_version']).toBe(1);
  });
});

// ── OTP: passwordless signup, wrong-code accounting ──────────────────────────

describe('otp verify (passwordless signup)', () => {
  function seedChallenge(db: FakeDb, email: string, code: string): void {
    getCollection(db, 'livemorph', 'otp_challenges').docs.push({
      _id: 'otp-chal-1', email, product: 'livemorph', code_hash: hashOtp(code),
      attempts: 0, max_attempts: 5, expires_at: new Date(Date.now() + 600_000), created_at: new Date(), consumed: false,
    });
  }

  test('a correct code creates the account with the signup bonus and returns tokens', async () => {
    const db = buildDb();
    const cfg = makeConfig();
    const email = uniqueEmail();
    seedChallenge(db, email, '12345678');
    const result = await run(verifyOtpLoginHandler, makeRequest({ body: { email, code: '12345678', device_id: 'device-xyz' }, ip: uniqueIp() }), makeApp(cfg, db));
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    const body = result.body as Record<string, unknown>;
    expect(typeof body['access_token']).toBe('string');
    const userDoc = getCollection(db, 'livemorph', 'users').docs.find((d) => d['email'] === email);
    expect(userDoc).toBeDefined();
    expect(userDoc?.['device_id']).toBe('device-xyz');
    expect('password_hash' in (userDoc ?? {})).toBe(false); // passwordless
    expect(getCollection(db, 'livemorph', 'credit_ledger').docs.some((d) => d['kind'] === 'signup_bonus')).toBe(true);
  });

  test('wrong code -> 400 invalid code; wrong length -> enter the full N-digit code', async () => {
    const db = buildDb();
    const cfg = makeConfig();
    const email = uniqueEmail();
    seedChallenge(db, email, '12345678');
    const wrong = await run(verifyOtpLoginHandler, makeRequest({ body: { email, code: '00000000' }, ip: uniqueIp() }), makeApp(cfg, db));
    expect(wrong.ok).toBe(false);
    if (!wrong.ok) expect(wrong.message).toBe('bad request: invalid code');
    const email2 = uniqueEmail();
    seedChallenge(db, email2, '12345678');
    const wrongLen = await run(verifyOtpLoginHandler, makeRequest({ body: { email: email2, code: '123' }, ip: uniqueIp() }), makeApp(cfg, db));
    expect(wrongLen.ok).toBe(false);
    if (!wrongLen.ok) expect(wrongLen.message).toBe('bad request: enter the full 8-digit code');
  });
});

// ── Password reset: consume, rollback, one-shot ───────────────────────────────

describe('password reset', () => {
  test('request always returns the same 200 body', async () => {
    const result = await run(passwordResetRequestHandler, makeRequest({ body: { email: uniqueEmail() }, ip: uniqueIp() }), makeApp(makeConfig(), buildDb()));
    expect(result.ok).toBe(true);
    if (result.ok) {
      expect(result.body).toEqual({ ok: true, message: 'If your email is registered, a reset link has been sent.' });
    }
  });

  slowTest('confirm consumes the token, sets the hash, bumps token_version, deletes refresh rows', async () => {
    const db = buildDb();
    const cfg = makeConfig();
    const email = uniqueEmail();
    await run(registerHandler, makeRequest({ body: { email, password: 'abcdefgh', accepted_terms: true }, ip: uniqueIp() }), makeApp(cfg, db));
    const token = 'a'.repeat(32);
    getCollection(db, 'livemorph', 'password_reset_tokens').docs.push({
      _id: 'rt-1', email, product: 'livemorph', token_hash: hashToken(token), consumed: false,
      created_at: new Date(), expires_at: new Date(Date.now() + 15 * 60_000),
    });
    const result = await run(passwordResetCompleteHandler, makeRequest({ body: { token, password: 'newpassword1' }, ip: uniqueIp() }), makeApp(cfg, db));
    expect(result.ok).toBe(true);
    if (result.ok) expect(result.body).toEqual({ ok: true, message: 'Password reset successfully. Please sign in.' });
    const userDoc = getCollection(db, 'livemorph', 'users').docs.find((d) => d['email'] === email);
    expect(userDoc?.['token_version']).toBe(1);
    expect(typeof userDoc?.['password_hash']).toBe('string');
    // refresh rows revoked
    expect(getCollection(db, 'livemorph', 'refresh_tokens').docs.filter((d) => d['user_id'] === userDoc?.['_id']).length).toBe(0);
    // one-shot: replay is rejected
    const replay = await run(passwordResetCompleteHandler, makeRequest({ body: { token, password: 'newpassword1' }, ip: uniqueIp() }), makeApp(cfg, db));
    expect(replay.ok).toBe(false);
    if (!replay.ok) expect(replay.message).toBe('bad request: Reset token is invalid or expired.');
  });

  test('confirm restores the consumed flag when the account lookup misses (404 user)', async () => {
    const db = buildDb();
    const cfg = makeConfig();
    const token = 'b'.repeat(32);
    getCollection(db, 'livemorph', 'password_reset_tokens').docs.push({
      _id: 'rt-orphan', email: 'ghost@example.com', product: 'livemorph', token_hash: hashToken(token), consumed: false,
      created_at: new Date(), expires_at: new Date(Date.now() + 15 * 60_000),
    });
    const result = await run(passwordResetCompleteHandler, makeRequest({ body: { token, password: 'newpassword1' }, ip: uniqueIp() }), makeApp(cfg, db));
    expect(result.ok).toBe(false);
    if (!result.ok) {
      expect(result.status).toBe(404);
      expect(result.message).toBe('not found: user');
    }
    const row = getCollection(db, 'livemorph', 'password_reset_tokens').docs[0];
    expect(row?.['consumed']).toBe(false); // rolled back, not stranded
  });
});

// ── OAuth callback URL-encoding + exchange ────────────────────────────────────

describe('oauth callback + exchange', () => {
  test('error branch percent-encodes the state (%20 not +) after sanitizing the error', async () => {
    const db = buildDb();
    const stateId = 'st.1 2/3'; // space + slash must survive into the row lookup
    getCollection(db, 'livemorph', 'oauth_states').docs.push({
      _id: stateId, provider: 'google', product: 'livemorph', verifier: 'x', expires_at: new Date(Date.now() + 15 * 60_000),
    });
    const result = await run(oauthGoogleCallbackHandler, makeRequest({ query: `error=hello world!&state=${encodeURIComponent(stateId)}`, ip: uniqueIp() }), makeApp(makeConfig(), db));
    expect(result.ok).toBe(true);
    if (result.ok) {
      expect(result.status).toBe(302);
      expect(result.headers['Location']).toBe(`omegarevelation://oauth/callback?error=helloworld&state=${urlencodingSimpleProbe(stateId)}`);
    }
  });

  test('error branch rejects an unissued state (no open redirect)', async () => {
    const result = await run(oauthGoogleCallbackHandler, makeRequest({ query: 'error=access_denied&state=nope', ip: uniqueIp() }), makeApp(makeConfig(), buildDb()));
    expect(result.ok).toBe(false);
    if (!result.ok) expect(result.message).toBe('bad request: invalid or expired OAuth state');
  });

  test('exchange mints tokens; a wrong verifier does NOT burn the ticket', async () => {
    const db = buildDb();
    const cfg = makeConfig();
    const email = uniqueEmail();
    const reg = await run(registerHandler, makeRequest({ body: { email, password: 'abcdefgh', accepted_terms: true }, ip: uniqueIp() }), makeApp(cfg, db));
    if (!reg.ok) throw new Error('register failed');
    const userId = (reg.body as { user: { id: string } }).user.id;
    getCollection(db, 'livemorph', 'oauth_tickets').docs.push({
      _id: 'tick-1', user_id: userId, email, product: 'livemorph', verifier: 'secret-verifier',
      expires_at: new Date(Date.now() + 5 * 60_000), consumed: false,
    });
    const bad = await run(oauthGoogleExchangeHandler, makeRequest({ body: { ticket: 'tick-1', verifier: 'wrong' }, ip: uniqueIp() }), makeApp(cfg, db));
    expect(bad.ok).toBe(false);
    if (!bad.ok) expect(bad.message).toBe('bad request: invalid or expired OAuth ticket');
    const row = getCollection(db, 'livemorph', 'oauth_tickets').docs[0];
    expect(row?.['consumed']).toBe(false); // ticket preserved for retry
    const good = await run(oauthGoogleExchangeHandler, makeRequest({ body: { ticket: 'tick-1', verifier: 'secret-verifier' }, ip: uniqueIp() }), makeApp(cfg, db));
    expect(good.ok).toBe(true);
    if (good.ok) {
      const body = good.body as Record<string, unknown>;
      expect(typeof body['access_token']).toBe('string');
      expect(body['email']).toBe(email); // extra top-level email
    }
  });
});

// ── Production SMTP guards ────────────────────────────────────────────────────

describe('production smtp guards', () => {
  test('otp/request in production without SMTP is a flat 500 internal error', async () => {
    const cfg = makeConfig({ rustEnv: 'production' });
    const result = await run(requestOtpHandler, makeRequest({ body: { email: uniqueEmail() }, ip: uniqueIp() }), makeApp(cfg, buildDb()));
    expect(result.ok).toBe(false);
    if (!result.ok) {
      expect(result.status).toBe(500);
      expect(result.message).toBe('internal error');
    }
  });

  test('otp/request in production with a failing SMTP sender returns 500 internal error', async () => {
    setMailSenderForTests({
      sendOtp: () => Promise.reject(new Error('smtp down')),
      sendPasswordReset: () => Promise.resolve(),
    });
    const cfg = makeConfig({ rustEnv: 'production', smtpHost: 'smtp.example.com' });
    const result = await run(requestOtpHandler, makeRequest({ body: { email: uniqueEmail() }, ip: uniqueIp() }), makeApp(cfg, buildDb()));
    expect(result.ok).toBe(false);
    if (!result.ok) {
      expect(result.status).toBe(500);
      expect(result.message).toBe('internal error');
    }
  });
});

/** Unwrap a `JsonFloat` so float response fields assert on their wire rendering. */
function renderedFloat(value: unknown): string {
  return value instanceof JsonFloat ? value.rendered : `NOT_FLOAT:${String(value)}`;
}

/** Mirror of the ported `urlencoding_simple` for asserting deep-link encoding. */
function urlencodingSimpleProbe(value: string): string {
  const allowed = (b: number): boolean =>
    (b >= 0x41 && b <= 0x5a) || (b >= 0x61 && b <= 0x7a) || (b >= 0x30 && b <= 0x39) || b === 0x2d || b === 0x5f || b === 0x2e || b === 0x7e;
  let out = '';
  for (const byte of Buffer.from(value, 'utf8')) {
    out += allowed(byte) ? String.fromCharCode(byte) : `%${byte.toString(16).toUpperCase().padStart(2, '0')}`;
  }
  return out;
}

// ── GDPR export + account deletion ───────────────────────────────────────────

describe('account export + deletion', () => {
  slowTest('export returns the GDPR shape with bson-extended-JSON datetimes', async () => {
    const db = buildDb();
    const cfg = makeConfig();
    const reg = await run(registerHandler, makeRequest({ body: { email: uniqueEmail(), password: 'abcdefgh', accepted_terms: true }, ip: uniqueIp() }), makeApp(cfg, db));
    if (!reg.ok) throw new Error('register failed');
    const token = (reg.body as { access_token: string }).access_token;
    const out = await run(exportHandler, makeRequest({ bearer: token, ip: uniqueIp() }), makeApp(cfg, db));
    expect(out.ok).toBe(true);
    if (!out.ok) return;
    const body = out.body as Record<string, unknown>;
    expect(Object.keys(body)).toEqual(['user', 'ledger', 'ledger_truncated', 'sessions', 'sessions_truncated', 'exported_at']);
    const ledger = body['ledger'] as Record<string, unknown>[];
    expect(ledger.length).toBe(1);
    expect(ledger[0]?.['kind']).toBe('signup_bonus');
    expect(Object.keys(ledger[0] ?? {})).toEqual(['id', 'delta', 'kind', 'note', 'created_at']);
    const created = ledger[0]?.['created_at'] as { $date: { $numberLong: string } };
    expect(typeof created.$date.$numberLong).toBe('string');
    expect(boxString(body['exported_at'])).toMatch(/\d{2}:\d{2}:\d{2}\.\d{9}\+00:00$/); // chrono rfc3339 shape
  });

  slowTest('delete_account tombstones the row (token_version 999999, google_sub removed) and purges sessions', async () => {
    const db = buildDb();
    const cfg = makeConfig();
    const email = uniqueEmail();
    const reg = await run(registerHandler, makeRequest({ body: { email, password: 'abcdefgh', accepted_terms: true }, ip: uniqueIp() }), makeApp(cfg, db));
    if (!reg.ok) throw new Error('register failed');
    const body = reg.body as { access_token: string; user: { id: string } };
    const out = await run(deleteAccountHandler, makeRequest({ bearer: body.access_token, ip: uniqueIp() }), makeApp(cfg, db));
    expect(out.ok).toBe(true);
    if (out.ok) expect(out.body).toEqual({ ok: true });
    const userDoc = getCollection(db, 'livemorph', 'users').docs.find((d) => d['_id'] === body.user.id);
    expect(userDoc).toBeDefined();
    expect(userDoc?.['is_active']).toBe(false);
    expect(userDoc?.['token_version']).toBe(999999);
    expect(userDoc?.['display_name']).toBe('Deleted User');
    expect(userDoc?.['credit_balance']).toBe(0);
    expect(userDoc?.['bonus_balance']).toBe(0);
    expect(boxString(userDoc?.['email'])).toBe(`deleted+${body.user.id}@invalid.local`);
    expect('google_sub' in (userDoc ?? {})).toBe(false); // $unset removes the key
    expect(getCollection(db, 'livemorph', 'refresh_tokens').docs.filter((d) => d['user_id'] === body.user.id).length).toBe(0);
    const auditRows = getCollection(db, 'livemorph', 'audit_log').docs.filter((d) => d['action'] === 'account_deleted');
    expect(auditRows.length).toBe(1); // written after the audit-log purge
  });
});

function boxString(value: unknown): string {
  return typeof value === 'string' ? value : String(value);
}

describe('email validation (validateEmail fix)', () => {
  test('an underscore in the local part is accepted (oracle-verified)', async () => {
    const result = await run(requestOtpHandler, makeRequest({ body: { email: 'a_b@example.com' }, ip: uniqueIp() }), makeApp(makeConfig(), buildDb()));
    expect(result.ok).toBe(true);
    if (result.ok) {
      const body = result.body as Record<string, unknown>;
      expect(body['ok']).toBe(true);
      expect(body['email']).toBe('a_b@example.com');
    }
  });

  test('a slash in the local part is still rejected', async () => {
    const result = await run(requestOtpHandler, makeRequest({ body: { email: 'a/b@example.com' }, ip: uniqueIp() }), makeApp(makeConfig(), buildDb()));
    expect(result.ok).toBe(false);
    if (!result.ok) expect(result.message).toBe('bad request: invalid email');
  });
});

describe('float byte-parity via the frozen serializer', () => {
  slowTest('register serialises f64 balances as 100.0/0.0 while expires_in stays an i64 integer', async () => {
    const db = buildDb();
    const cfg = makeConfig();
    const email = uniqueEmail();
    const result = await run(registerHandler, makeRequest({ body: { email, password: 'abcdefgh', accepted_terms: true }, ip: uniqueIp() }), makeApp(cfg, db));
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    const wire = jsonSerialize(result.body);
    expect(wire).toContain('"credit_balance":0.0');
    expect(wire).toContain('"bonus_balance":100.0');
    expect(wire).toContain('"expires_in":900'); // i64 -> integer, NOT 900.0
    expect(wire).toContain('"tier":"free"');
  });
});
