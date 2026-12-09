/**
 * `tests/livekit_handshake.rs` (181 lines) — `livekit_handshake_is_single_use_scoped_and_expiring`.
 *
 * The Rust test boots a real Actix app (`App::new().wrap(JwtAuth)` + the
 * `/api/v1` streaming scope) and drives the credential through it, so what it
 * pins is the full admission ladder rather than the unit helpers: the REST
 * `session-start` response shape, the intent row that carries
 * `handshake_token_hash` without ever storing the plaintext, and then
 * `claim_livekit_handshake`'s single-use / model-scoped / expiring behaviour.
 *
 * The MongoDB-backed machinery is replaced by an in-memory collection double
 * (ported here rather than imported from another agent's file), and the real
 * `sessionStart` handler from `routes/streaming.ts` is driven directly so the
 * assertion set is the same ladder, not a re-implementation of it.
 */

import { beforeEach, describe, expect, test } from 'bun:test';

import type { DocumentRow } from '../src/lib/document.js';
import { headerReader } from '../src/lib/net.js';
import { hashToken } from '../src/lib/crypto.js';
import { issuePairFor } from '../src/auth/jwt.js';
import { readNumber } from '../src/lib/document.js';
import { testConfig } from './helpers/config.js';
import { resetProductForTests, type ProductId } from '../src/lib/product.js';
import { resetRateLimiterForTests } from '../src/lib/ratelimit.js';
import { resetUserActiveCacheForTests } from '../src/auth/middleware.js';
import { claimLivekitHandshake } from '../src/realtime/proxy.js';
import { sessionStart } from '../src/routes/streaming.js';
import type { AppContext, HandlerRequest } from '../src/lib/http.js';
import type { Db } from '../src/lib/db.js';

// ── Minimal in-memory collection double ───────────────────────────────────

const OPERATORS = new Set(['$ne', '$in', '$exists', '$gt', '$gte', '$lt', '$lte']);

function matches(doc: DocumentRow, filter: DocumentRow): boolean {
  for (const [key, expected] of Object.entries(filter)) {
    const actual = doc[key];
    if (expected !== null && typeof expected === 'object' && !Array.isArray(expected) && !(expected instanceof Date)) {
      const keys = Object.keys(expected);
      if (keys.some((op) => OPERATORS.has(op))) {
        for (const [op, value] of Object.entries(expected)) {
          switch (op) {
            case '$ne':
              if (actual === value) return false;
              break;
            case '$in':
              if (!(value as unknown[]).includes(actual)) return false;
              break;
            case '$exists':
              if (Object.prototype.hasOwnProperty.call(doc, key) !== value) return false;
              break;
            case '$gt':
              if (!(actual instanceof Date) || !(actual > (value as Date))) return false;
              break;
            case '$gte':
              if (!(actual instanceof Date) || !(actual >= (value as Date))) return false;
              break;
            case '$lt':
              if (!(actual instanceof Date) || !(actual < (value as Date))) return false;
              break;
            case '$lte':
              if (!(actual instanceof Date) || !(actual <= (value as Date))) return false;
              break;
            default:
              return false;
          }
        }
        continue;
      }
    }
    if (actual !== expected) return false;
  }
  return true;
}

/** A partial `$set`/`$unset` document, in the Rust `doc!` macro's shape. */
type UpdateDoc = Record<string, unknown>;

interface FakeUpdateResult {
  matchedCount: number;
  modifiedCount: number;
  upsertedCount: number;
}

interface MemCollection {
  readonly collectionName: string;
  readonly docs: Map<string, DocumentRow>;
  findOne(filter: DocumentRow): Promise<DocumentRow | null>;
  findOneAndUpdate(
    filter: DocumentRow,
    update: UpdateDoc,
    options?: { returnDocument?: 'before' | 'after' },
  ): Promise<DocumentRow | null>;
  updateOne(filter: DocumentRow, update: UpdateDoc): Promise<FakeUpdateResult>;
  insertOne(doc: DocumentRow): Promise<{ insertedId: unknown }>;
  countDocuments(filter: DocumentRow): Promise<number>;
}

/** `$set` and `$unset` only — the re-key path is the only writer here. */
function applyUpdate(doc: DocumentRow, update: UpdateDoc): void {
  for (const [op, body] of Object.entries(update)) {
    if (op === '$set') {
      for (const [key, value] of Object.entries(body as Record<string, unknown>)) {
        if (value === undefined) Reflect.deleteProperty(doc, key);
        else doc[key] = value;
      }
    } else if (op === '$unset') {
      for (const key of Object.keys(body as Record<string, unknown>)) Reflect.deleteProperty(doc, key);
    }
  }
}

function memCollection(name: string, seed: readonly DocumentRow[] = []): MemCollection {
  const docs = new Map<string, DocumentRow>();
  for (const row of seed) docs.set(row._id, { ...row });
  return {
    collectionName: name,
    docs,
    findOne(filter) {
      for (const doc of docs.values()) {
        if (matches(doc, filter)) return Promise.resolve({ ...doc });
      }
      return Promise.resolve(null);
    },
    findOneAndUpdate(filter, update, options) {
      for (const doc of docs.values()) {
        if (!matches(doc, filter)) continue;
        // The Node driver defaults to `returnDocument: 'before'`.
        const before = { ...doc };
        applyUpdate(doc, update);
        const after = { ...doc };
        return Promise.resolve(options?.returnDocument === 'after' ? after : before);
      }
      return Promise.resolve(null);
    },
    updateOne(filter, update) {
      for (const doc of docs.values()) {
        if (!matches(doc, filter)) continue;
        applyUpdate(doc, update);
        return Promise.resolve({ matchedCount: 1, modifiedCount: 1, upsertedCount: 0 });
      }
      return Promise.resolve({ matchedCount: 0, modifiedCount: 0, upsertedCount: 0 });
    },
    insertOne(doc) {
      docs.set(doc._id, { ...doc });
      return Promise.resolve({ insertedId: doc._id });
    },
    countDocuments(filter) {
      let found = 0;
      for (const doc of docs.values()) if (matches(doc, filter)) found += 1;
      return Promise.resolve(found);
    },
  };
}

/**
 * The single test-double `Db` injection (documented; no other cast in this file).
 *
 * The two product databases stay SEPARATE, exactly like the Rust fixture's two
 * isolated databases: `claim_livekit_handshake` walks `[LiveMorph, Secondary]`
 * (`proxy.rs:330`), and a shared store would make the LiveMorph probe find the
 * secondary intent and report the wrong product.
 */
function memDb(
  primary: Record<string, MemCollection>,
  secondary: Record<string, MemCollection>,
): { db: Db; sessions: MemCollection; users: MemCollection } {
  const pickPrimary = (name: string): MemCollection => primary[name] ?? memCollection(name);
  const pickSecondary = (name: string): MemCollection => secondary[name] ?? memCollection(name);
  const handle = {
    client: {},
    db: { collection: (name: string) => pickPrimary(name) },
    dbSecondary: { collection: (name: string) => pickSecondary(name) },
  } as unknown as Db;
  return {
    db: handle,
    sessions: secondary['sessions'] ?? pickSecondary('sessions'),
    users: secondary['users'] ?? pickSecondary('users'),
  };
}

// ── the fixture ───────────────────────────────────────────────────────────

const USER_ID = 'livekit-user';

function fixture(): {
  db: Db;
  sessions: MemCollection;
  users: MemCollection;
  user: DocumentRow;
  cfg: ReturnType<typeof testConfig>;
  app: AppContext;
} {
  const cfg = testConfig({
    jwtSecret: 'livekit-loopback-secret-not-for-production',
    decartApiKey: 'not-used',
    rustEnv: 'test',
    publicBaseUrl: 'http://127.0.0.1:3877',
    secondaryProductId: 'secondary',
    seedStarterCatalog: false,
  });
  // The user lives in the SECONDARY store, like the Rust fixture.
  const users = memCollection('users', [
    {
      _id: USER_ID,
      email: 'livekit@example.test',
      display_name: 'LiveKit Test',
      password_hash: null,
      credit_balance: 1000,
      bonus_balance: 0,
      tier: 'free',
      plan: null,
      product: 'secondary',
      is_active: true,
      token_version: 0,
      created_at: new Date(),
      updated_at: new Date(),
      last_login_at: null,
      active_sessions: 0,
    },
  ]);
  const sessions = memCollection('sessions');
  const store = memDb({ 'morph_sessions': memCollection('morph_sessions') }, { users, sessions });
  const user = users.docs.get(USER_ID);
  if (user === undefined) throw new Error('fixture user missing');
  return {
    db: store.db,
    sessions: store.sessions,
    users: store.users,
    user,
    cfg,
    app: { db: store.db, config: cfg },
  };
}

let peerCounter = 0;
function nextPeer(): number {
  peerCounter += 1;
  return peerCounter;
}

/**
 * `routes/auth.rs::issue_pair_for` — the frozen token issuer, so the test drives
 * the real signing path rather than a hand-built JWT.
 */
function mintToken(cfg: ReturnType<typeof testConfig>, user: DocumentRow): string {
  const pair = issuePairFor(cfg, user._id, String(user['email']), 'secondary', readNumber(user, 'token_version') ?? 0);
  return pair.access_token;
}

/** Narrow an `unknown` JSON field to a string, failing the test otherwise. */
function asString(value: unknown): string {
  expect(typeof value).toBe('string');
  if (typeof value !== 'string') throw new Error('expected a string payload field');
  return value;
}

/** `Fixture::start_intent` — the REST ladder plus the row assertions. *//** `Fixture::start_intent` — the REST ladder plus the row assertions. */
async function startIntent(
  f: ReturnType<typeof fixture>,
  options: { reconnect?: string; tier?: string; peer: number },
): Promise<{ credential: string; intentId: string }> {
  const body: Record<string, unknown> = { model: 'lucy-2.1', tier: options.tier ?? 'standard' };
  if (options.reconnect !== undefined) body['session_id'] = options.reconnect;
  const token = mintToken(f.cfg, f.user);
  const request: HandlerRequest = {
    headers: headerReader({ 'X-Frontend-Id': 'secondary', Authorization: `Bearer ${token}` }),
    rawQuery: '',
    body,
    rawBody: Buffer.from(''),
    params: {},
    peerAddress: `203.0.113.${options.peer}`,
  };
  const response = await sessionStart(request, f.app);
  expect(response.status).toBe(200);
  const payload = response.body as Record<string, unknown>;
  expect(payload['realtime_base_url']).toBe('ws://127.0.0.1:3877/api/v1/realtime');
  expect(payload['realtime_url']).toBe('ws://127.0.0.1:3877/api/v1/realtime');
  const credential: unknown = payload['api_key'];
  // `new_id()` is a DASHED uuid4 (`db/mod.rs:883-885`), so `new_id() + new_id()`
  // is 72 chars — the Rust test asserts `>= 64`, which this satisfies.
  expect(String(credential).length).toBe(72);
  expect(String(credential).length).toBeGreaterThanOrEqual(64);
  const intentId = asString(payload['session_id']);
  const credentialValue = asString(credential);

  const row = f.sessions.docs.get(intentId);
  expect(row).toBeDefined();
  if (row === undefined) throw new Error('intent row missing');
  expect(row['handshake_token_hash']).toBe(hashToken(credentialValue));
  // The plaintext credential is never stored (`livekit_handshake.rs:114`).
  expect(JSON.stringify(row)).not.toContain(credentialValue);
  return { credential: credentialValue, intentId };
}

beforeEach(() => {
  resetRateLimiterForTests();
  resetUserActiveCacheForTests();
  resetProductForTests();
  peerCounter = 0;
  delete process.env['STREAMING_UNAVAILABLE'];
});

describe('fn livekit_handshake_is_single_use_scoped_and_expiring', () => {
  test('a credential is single-use, model-scoped and expiring', async () => {
    const f = fixture();

    const { credential, intentId } = await startIntent(f, { peer: nextPeer() });

    // The first claim succeeds and reports the owning identity.
    const first = await claimLivekitHandshake(f.db, credential, 'lucy-2.1');
    expect(first.ok).toBe(true);
    if (!first.ok) return;
    expect(first.value.user_id).toBe(USER_ID);
    expect(first.value.product).toBe<ProductId>('secondary');
    expect(first.value.intent_id).toBe(intentId);
    expect(first.value.token_version).toBe(0);

    // A second claim of the SAME credential fails: the handshake is single-use.
    const replay = await claimLivekitHandshake(f.db, credential, 'lucy-2.1');
    expect(replay.ok).toBe(false);
    if (replay.ok) return;
    expect(replay.failure.status).toBe(401);
    expect(replay.failure.message).toBe('invalid, expired, or already-used realtime credential');

    // A wrong-model claim does not match, and therefore does not consume.
    const { credential: second, intentId: secondIntent } = await startIntent(f, { peer: nextPeer() });
    const wrongModel = await claimLivekitHandshake(f.db, second, 'lucy-2.5');
    expect(wrongModel.ok).toBe(false);
    const correctModel = await claimLivekitHandshake(f.db, second, 'lucy-2.1');
    expect(correctModel.ok).toBe(true);
    if (!correctModel.ok) return;
    expect(correctModel.value.intent_id).toBe(secondIntent);

    // A re-key keeps the same intent id and rotates the credential.
    const { credential: rotated, intentId: rotatedIntent } = await startIntent(f, {
      peer: nextPeer(),
      reconnect: secondIntent,
    });
    expect(rotatedIntent).toBe(secondIntent);
    const rotatedClaim = await claimLivekitHandshake(f.db, rotated, 'lucy-2.1');
    expect(rotatedClaim.ok).toBe(true);
    if (!rotatedClaim.ok) return;
    expect(rotatedClaim.value.intent_id).toBe(secondIntent);

    // An expired credential is refused.
    const { credential: expired, intentId: expiredIntent } = await startIntent(f, { peer: nextPeer() });
    await f.sessions.updateOne({ _id: expiredIntent }, {
      $set: { handshake_expires_at: new Date(Date.now() - 1_000) },
    });
    const expiredClaim = await claimLivekitHandshake(f.db, expired, 'lucy-2.1');
    expect(expiredClaim.ok).toBe(false);
  });
});
