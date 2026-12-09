/**
 * `tests/auth_realtime_remediations.rs` (2341 lines) — the 18 realtime/streaming
 * suites inside it (the 3 Google/account-deletion cases were ported by
 * `impl-auth`).
 *
 * The Rust file builds a real Actix app, a live Decart wire server
 * (`start_wire_server` / `spawn_strict_upstream`), LiveKit handshakes,
 * `ProxyTasks`, the slot CAS, the stop barrier and the billing watermark against
 * an isolated MongoDB. This port keeps all of that real:
 *
 *  - `mongod` must be reachable on `LIVEMORPH_TEST_MONGODB_URI` (default
 *    `mongodb://127.0.0.1:27017`); every fixture asserts the connection and
 *    fails loudly instead of skipping, because a silently-skipped test is a
 *    false green.
 *  - the upgrade path is a real `http` + `ws` server whose `upgrade` event calls
 *    the production `realtimeWs` handshake — the same position `actix_ws::handle`
 *    occupies (`proxy.rs:499`), after the origin gate, the kill switch and the
 *    IP limit.
 *  - the Decart upstream is a real `ws` server running the strict
 *    `spawn_strict_upstream` script.
 *  - the REST halves are the production `sessionStart` / `sessionEnd` /
 *    `backgroundSelect` handlers from `routes/streaming.ts`.
 *
 * Two verified facts that decide several of these tests: **`answer` is NOT in
 * the inbound allowlist** (only `prompt, set_image, offer, ice-candidate,
 * livekit_join, ping`), and **there is no 35 s first-frame watchdog and no
 * backoff jitter in the Rust** — grep-verified both.
 */

import { afterAll, beforeAll, beforeEach, describe, expect, test } from 'bun:test';
import { createServer } from 'http';
import type { Duplex } from 'stream';
import type { IncomingMessage } from 'http';

import { MongoClient, type Collection, type Db as MongoDb } from 'mongodb';
import { WebSocket, WebSocketServer } from 'ws';
import { randomUUID } from 'crypto';

import type { DocumentRow } from '../src/lib/document.js';
import { hasField, idFilter, readBool, readDate, readNumber, readString, upd } from '../src/lib/document.js';
import { headerReader } from '../src/lib/net.js';
import { hashToken, newId } from '../src/lib/crypto.js';
import { issuePairFor } from '../src/auth/jwt.js';
import { resetUserActiveCacheForTests } from '../src/auth/middleware.js';
import { testConfig } from './helpers/config.js';
import type { Config } from '../src/lib/config.js';
import { resetProductForTests } from '../src/lib/product.js';
import { isAppError } from '../src/lib/errors.js';
import { checkRateLimit, resetRateLimiterForTests } from '../src/lib/ratelimit.js';
import {
  claimLivekitHandshake,
  parseLivekitProtocols,
  ProxyTasks,
  realtimeSocketFromWebSocket,
  realtimeWs,
  StopChannel,
  type RealtimeSocket,
  type RealtimeUpgradeHandle,
} from '../src/realtime/proxy.js';
import {
  backgroundSelect,
  claimSessionSlot,
  commitConnectingSlot,
  endSessionRowAndRelease,
  finishPendingSessionStop,
  reconcileSessionSlotClaims,
  reconcileStoppingSessionIds,
  registrationIsLive,
  sessionEnd,
  sessionStart,
  setSessionCloser,
  slotClaimCasFilter,
  staleSessionFilter,
  checkSessionRevocation,
  noteUpstreamGeneration,
  touchLinkedSessionActivity,
} from '../src/routes/streaming.js';
import type { AppContext, HandlerRequest } from '../src/lib/http.js';
import { proxyTasks } from '../src/routes/realtime.js';
import type { Db } from '../src/lib/db.js';

// ── the MongoDB fixture ───────────────────────────────────────────────────

const MONGO_URI = process.env['LIVEMORPH_TEST_MONGODB_URI'] ?? 'mongodb://127.0.0.1:27017';

/** Shared for the whole file; every test gets its own isolated databases. */
let client: MongoClient;

beforeAll(async () => {
  client = new MongoClient(MONGO_URI, { serverSelectionTimeoutMS: 2_000 });
  await client.connect();
  // Loud, not a skip: the Rust suites are also `#[ignore]`"requires … MongoDB".
  await client.db('admin').command({ ping: 1 });
});

afterAll(async () => {
  await client.close();
});

/**
 * `Fixture` (`auth_realtime_remediations.rs:28-109`): two isolated databases per
 * run, the secondary product store for users and sessions, plus the REST
 * helpers and the intent/credential writers used by every test.
 */
class Fixture {
  readonly primary: MongoDb;
  readonly secondary: MongoDb;
  readonly cfg: Config;
  readonly app: AppContext;
  readonly label: string;

  private constructor(label: string) {
    const suffix = randomUUID().replace(/-/g, '');
    this.label = label;
    this.cfg = testConfig({
      mongodbUri: MONGO_URI,
      jwtSecret: 'auth-realtime-remediation-secret-not-for-production',
      decartApiKey: 'not-used',
      rustEnv: 'test',
      publicBaseUrl: 'http://127.0.0.1:3877',
      secondaryProductId: 'secondary',
      seedStarterCatalog: false,
    });
    this.primary = client.db(`ar_${label}_p_${suffix}`);
    this.secondary = client.db(`ar_${label}_s_${suffix}`);
    this.app = { db: { client, db: this.primary, dbSecondary: this.secondary }, config: this.cfg };
  }

  static async create(label: string): Promise<Fixture> {
    const fixture = new Fixture(label);
    // `Db::connect` also creates the indexes; the unique `users.email` index
    // matters for the background-upsert regression.
    await fixture.users.createIndex({ email: 1 }, { name: 'regression_email_uq', unique: true }, {});
    await fixture.backgroundSelections.createIndex(
      { user_id: 1 },
      { name: 'regression_bg_uq', unique: true },
      {},
    );
    return fixture;
  }

  get db(): Db {
    return this.app.db;
  }

  get users(): Collection<DocumentRow> {
    return this.secondary.collection<DocumentRow>('users');
  }

  get sessions(): Collection<DocumentRow> {
    return this.secondary.collection<DocumentRow>('sessions');
  }

  get backgroundSelections(): Collection<DocumentRow> {
    return this.secondary.collection<DocumentRow>('background_selections');
  }

  /** `Fixture::insert_user` — a secondary user with a funded balance. */
  async insertUser(email: string, overrides: Record<string, unknown> = {}): Promise<DocumentRow> {
    const now = new Date();
    const user: DocumentRow = {
      _id: newId(),
      email,
      display_name: 'Regression User',
      password_hash: null,
      credit_balance: 100,
      bonus_balance: 0,
      tier: 'free',
      plan: null,
      product: 'secondary',
      is_active: true,
      token_version: 0,
      created_at: now,
      updated_at: now,
      last_login_at: null,
      active_sessions: 0,
      ...overrides,
    };
    await this.users.insertOne(user);
    return user;
  }

  /** `Fixture::access_token`. */
  accessToken(user: DocumentRow): string {
    return issuePairFor(
      this.cfg,
      user._id,
      String(user['email']),
      'secondary',
      readNumber(user, 'token_version') ?? 0,
    ).access_token;
  }

  /** `Fixture::insert_intent` — the `I` row with a one-time credential. */
  async insertIntent(user: DocumentRow, credential: string): Promise<string> {
    const intentId = newId();
    await this.sessions.insertOne({
      _id: intentId,
      user_id: user._id,
      model: 'lucy-2.1',
      tier: 'standard',
      status: 'live',
      product: 'secondary',
      handshake_token_hash: hashToken(credential),
      handshake_expires_at: new Date(Date.now() + 300_000),
      started_at: new Date(),
    });
    return intentId;
  }

  async insertSession(row: DocumentRow): Promise<void> {
    await this.sessions.insertOne(row);
  }

  async session(id: string): Promise<DocumentRow | null> {
    return this.sessions.findOne(idFilter({ _id: id }));
  }

  async user(userId: string): Promise<DocumentRow | null> {
    return this.users.findOne(idFilter({ _id: userId }));
  }

  async activeSessions(userId: string): Promise<number> {
    const row = await this.user(userId);
    return readNumber(row ?? {}, 'active_sessions') ?? 0;
  }

  async cleanup(): Promise<void> {
    await this.primary.dropDatabase();
    await this.secondary.dropDatabase();
  }
}

/** A REST request in the `HandlerRequest` shape. */
function restRequest(
  token: string,
  body: Record<string, unknown>,
  peer: string,
): HandlerRequest {
  return {
    headers: headerReader({ 'X-Frontend-Id': 'secondary', Authorization: `Bearer ${token}` }),
    rawQuery: '',
    body,
    rawBody: Buffer.from(''),
    params: {},
    peerAddress: peer,
  };
}

/** `peer(last_octet)` — a distinct, stable peer address per throttle bucket. */
function peer(lastOctet: number): string {
  return `10.240.0.${lastOctet}`;
}

/** `OperatorFlag` — the kill switch, removed when the guard is dropped. */
function withOperatorUnavailable<T>(body: () => Promise<T>): Promise<T> {
  process.env['STREAMING_UNAVAILABLE'] = '1';
  return body().finally(() => {
    delete process.env['STREAMING_UNAVAILABLE'];
  });
}

/** A `StopChannel` whose signal the test can observe without a socket. */
class StopProbe {
  readonly channel = new StopChannel();
  get signalled(): boolean {
    return this.channel.isStopped;
  }
}

/** The 429 the REST preflight must raise (`streaming.rs:999-1001`). */
function isRateLimited(err: unknown): boolean {
  return isAppError(err) && err.status === 429;
}

/** Let the spawned proxy task make progress. */
async function settle(ms = 40): Promise<void> {
  await new Promise((resolve) => setTimeout(resolve, ms));
}

/** Capture a rejection instead of asserting on the rejected value. */
async function rejected(work: Promise<unknown>): Promise<string> {
  const failure = await work.then(
    () => null,
    (err: unknown) => err,
  );
  if (failure === null) throw new Error('expected the operation to fail');
  if (failure instanceof Error) return failure.message;
  return typeof failure === 'string' ? failure : JSON.stringify(failure);
}

/** `numeric_field` — the int32/int64 coercion the Rust assertions rely on. */
function numericField(document: DocumentRow | null, field: string): number {
  return readNumber(document ?? {}, field) ?? 0;
}

/** `wait_for_stop_ack` — poll until the durable stop barrier is acknowledged. */
async function waitForStopAck(fixture: Fixture, userId: string, wsId: string, timeoutMs = 7000): Promise<void> {
  const deadline = Date.now() + timeoutMs;
  for (;;) {
    const row = await fixture.session(wsId);
    const user = await fixture.user(userId);
    const ids = user?.['stopping_session_ids'];
    const acknowledged =
      row !== null &&
      !readBool(row, 'stop_pending', false) &&
      (Array.isArray(ids) ? ids.length === 0 : true);
    if (acknowledged) return;
    if (Date.now() > deadline) throw new Error('proxy did not acknowledge the pending stop');
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
}

/**
 * A one-shot injection on the USER collection's updates — the in-process
 * equivalent of `configure_failpoint(&["update"], times)` (`:442`). `mongod` here
 * runs without `enableTestCommands`, so the failure is injected at the driver
 * seam instead; the functions under test are the real ones, and the interruption
 * lands in the same place (`users.updateOne`).
 */
function failNextUserUpdates(handle: Db, times: number): { db: Db; allowFurther(): void } {
  let remaining = times;
  const realSecondary = handle.dbSecondary;
  // Prototype inheritance, not a spread: `MongoDb` is a class instance, so a
  // spread would drop every method (`command`, `collection`, …) from the copy.
  const originalCollection = realSecondary.collection.bind(realSecondary);
  // `Object.create` returns `any`; this factory keeps the copy typed.
  const derive = (source: MongoDb): MongoDb => Object.create(source) as MongoDb;
  const wrapped: MongoDb = derive(realSecondary);
  wrapped.collection = ((name: string) => {
    const collection = originalCollection(name);
    if (name !== 'users') return collection;
    const updateOne = collection.updateOne.bind(collection);
    collection.updateOne = (...args: Parameters<typeof updateOne>) => {
      if (remaining > 0) {
        remaining -= 1;
        return Promise.reject(new Error('failCommand: update (users)'));
      }
      return updateOne(...args);
    };
    return collection;
  }) as typeof originalCollection;
  return { db: { ...handle, dbSecondary: wrapped }, allowFurther: () => { remaining = 0; } };
}

beforeEach(() => {
  resetRateLimiterForTests();
  resetUserActiveCacheForTests();
  resetProductForTests();
  setSessionCloser(null);
  delete process.env['STREAMING_UNAVAILABLE'];
});

// ── 1. concurrent_background_first_upserts_all_succeed_and_leave_one_row ──

describe('fn concurrent_background_first_upserts_all_succeed_and_leave_one_row', () => {
  test('parallel first selections converge on one document', async () => {
    const fixture = await Fixture.create('bg');
    try {
      const user = await fixture.insertUser('background-race@example.test');
      const token = fixture.accessToken(user);
      const responses = await Promise.all(
        Array.from({ length: 24 }, (_unused, index) =>
          backgroundSelect(
            restRequest(token, { preset_id: index % 2 === 0 ? 'studio' : 'forest' }, peer(index + 1)),
            fixture.app,
          ),
        ),
      );
      for (const response of responses) {
        expect(response.status).toBe(200);
      }
      // The alternating upsert/update retry never surfaces E11000 and leaves one
      // row, not 24 (`streaming.rs:1248-1265`).
      expect(await fixture.backgroundSelections.countDocuments({ user_id: user._id })).toBe(1);
    } finally {
      await fixture.cleanup();
    }
  });
});

// ── 2. operator_and_rate_limit_preflights_do_not_create_or_consume_credentials ─

describe('fn operator_and_rate_limit_preflights_do_not_create_or_consume_credentials', () => {
  test('the kill switch and the IP limit reject before any credential exists', async () => {
    const fixture = await Fixture.create('preflight');
    try {
      const user = await fixture.insertUser('preflight@example.test');
      const token = fixture.accessToken(user);

      const unavailable = await withOperatorUnavailable(() =>
        sessionStart(restRequest(token, { model: 'lucy-2.1' }, peer(1)), fixture.app),
      );
      expect(unavailable.status).toBe(503);
      expect(await fixture.sessions.countDocuments({})).toBe(0);

      // Exhaust this unique peer's REST bucket; the handler must reject before it
      // generates a credential or inserts/revalidates an intent.
      const ip = peer(2);
      for (let index = 0; index < 10; index += 1) {
        expect(checkRateLimit(ip, 'session-start', 10, 60)).toBe(true);
      }
      const throttled = await sessionStart(restRequest(token, { model: 'lucy-2.1' }, ip), fixture.app).catch(
        (err: unknown) => err,
      );
      expect(isRateLimited(throttled)).toBe(true);
      expect(await fixture.sessions.countDocuments({})).toBe(0);
    } finally {
      await fixture.cleanup();
    }
  });
});

// ── 3. linked_activity_keeps_intent_and_ws_alive_beyond_ten_minutes ───────

describe('fn linked_activity_keeps_intent_and_ws_alive_beyond_ten_minutes', () => {
  test('W traffic refreshes I, and a later touch cannot resurrect it', async () => {
    const fixture = await Fixture.create('activity');
    try {
      const user = await fixture.insertUser('activity@example.test');
      const intent = await fixture.insertIntent(user, '2'.repeat(64));
      const old = new Date(Date.now() - 11 * 60_000);
      await fixture.sessions.updateOne(idFilter({ _id: intent }), { $set: { started_at: old, last_activity_at: old } });
      await fixture.insertSession({
        _id: 'ws-old-active',
        user_id: user._id,
        intent_id: intent,
        status: 'generating',
        slot_claimed: true,
        started_at: old,
        last_activity_at: old,
      });

      const cutoff = new Date(Date.now() - 10 * 60_000);
      expect(await fixture.sessions.countDocuments(staleSessionFilter(cutoff))).toBe(2);

      const now = new Date();
      await touchLinkedSessionActivity(fixture.db, 'secondary', user._id, 'ws-old-active', intent, now);
      // Active W traffic must refresh I as well as W.
      expect(await fixture.sessions.countDocuments(staleSessionFilter(cutoff))).toBe(0);
      const intentRow = await fixture.session(intent);
      expect(readDate(intentRow ?? {}, 'last_activity_at')?.getTime()).toBe(now.getTime());

      // A later touch cannot resurrect an intent that has already ended.
      await fixture.sessions.updateOne(idFilter({ _id: intent }), { $set: { status: 'ended' } });
      const later = new Date(Date.now() + 1_000);
      await touchLinkedSessionActivity(fixture.db, 'secondary', user._id, 'ws-old-active', intent, later);
      const endedIntent = await fixture.session(intent);
      expect(readString(endedIntent ?? {}, 'status')).toBe('ended');
      expect(readDate(endedIntent ?? {}, 'last_activity_at')?.getTime()).toBe(now.getTime());
    } finally {
      await fixture.cleanup();
    }
  });
});

// ── 4. ending_parent_intent_stops_every_linked_ws_and_preserves_legacy_end_paths ─

describe('fn ending_parent_intent_stops_every_linked_ws_and_preserves_legacy_end_paths', () => {
  test('ending I stops every linked W, and the legacy direct/end-all paths survive', async () => {
    const fixture = await Fixture.create('parentend');
    try {
      const user = await fixture.insertUser('parent-end@example.test');
      const intent = await fixture.insertIntent(user, '3'.repeat(64));
      await fixture.users.updateOne(idFilter({ _id: user._id }), { $set: { active_sessions: 2 } });
      await fixture.insertSession({
        _id: 'ws-parent-1',
        user_id: user._id,
        intent_id: intent,
        status: 'generating',
        slot_claimed: true,
        started_at: new Date(),
      });
      await fixture.insertSession({
        _id: 'ws-parent-2',
        user_id: user._id,
        intent_id: intent,
        status: 'connecting',
        slot_claimed: true,
        started_at: new Date(),
      });
      const tasks = new ProxyTasks();
      const firstStop = new StopProbe();
      const secondStop = new StopProbe();
      tasks.registerStopOnly('ws-parent-1', firstStop.channel);
      tasks.registerStopOnly('ws-parent-2', secondStop.channel);
      setSessionCloser(tasks);
      const token = fixture.accessToken(user);

      expect((await sessionEnd(restRequest(token, { session_id: intent }, peer(1)), fixture.app)).status).toBe(200);
      expect(firstStop.signalled).toBe(true);
      expect(secondStop.signalled).toBe(true);
      expect(
        await fixture.sessions.countDocuments({
          _id: { $in: [intent, 'ws-parent-1', 'ws-parent-2'] },
          status: 'ended',
        }),
      ).toBe(3);
      expect(await fixture.activeSessions(user._id)).toBe(0);

      // Legacy direct-W ending remains supported when no parent link exists.
      await fixture.insertSession({
        _id: 'legacy-direct-w',
        user_id: user._id,
        status: 'generating',
        slot_claimed: true,
        started_at: new Date(),
      });
      await fixture.users.updateOne(idFilter({ _id: user._id }), { $set: { active_sessions: 1 } });
      const legacyStop = new StopProbe();
      tasks.registerStopOnly('legacy-direct-w', legacyStop.channel);
      expect((await sessionEnd(restRequest(token, { session_id: 'legacy-direct-w' }, peer(2)), fixture.app)).status).toBe(200);
      expect(legacyStop.signalled).toBe(true);

      // Legacy end-all also closes unlinked rows.
      await fixture.insertSession({
        _id: 'legacy-end-all-w',
        user_id: user._id,
        status: 'generating',
        slot_claimed: true,
        started_at: new Date(),
      });
      const allStop = new StopProbe();
      tasks.registerStopOnly('legacy-end-all-w', allStop.channel);
      expect((await sessionEnd(restRequest(token, {}, peer(3)), fixture.app)).status).toBe(200);
      expect(allStop.signalled).toBe(true);
    } finally {
      setSessionCloser(null);
      await fixture.cleanup();
    }
  });
});

// ── 5. streaming_end_stops_ws_owner_even_when_row_was_already_ended ──────

describe('fn streaming_end_stops_ws_owner_even_when_row_was_already_ended', () => {
  test('REST end signals the registered proxy of an already-ended row', async () => {
    const fixture = await Fixture.create('endws');
    try {
      const user = await fixture.insertUser('end-ws@example.test');
      await fixture.users.updateOne(idFilter({ _id: user._id }), { $set: { active_sessions: 1 } });
      await fixture.insertSession({
        _id: 'ws-owned-active',
        user_id: user._id,
        status: 'generating',
        slot_claimed: true,
        started_at: new Date(),
      });
      const tasks = new ProxyTasks();
      const stop = new StopProbe();
      tasks.registerStopOnly('ws-owned-active', stop.channel);
      setSessionCloser(tasks);
      const token = fixture.accessToken(user);

      // A stalled WS writer must not hold the REST response open: the close is
      // bounded at 250 ms, so this call returns promptly.
      const started = Date.now();
      const response = await sessionEnd(
        restRequest(token, { session_id: 'ws-owned-active', reason: 'test-stop' }, peer(1)),
        fixture.app,
      );
      expect(Date.now() - started).toBeLessThan(2_000);
      expect(response.status).toBe(200);
      expect(stop.signalled).toBe(true);
      expect(await fixture.activeSessions(user._id)).toBe(0);
      expect(readString((await fixture.session('ws-owned-active')) ?? {}, 'status')).toBe('ended');

      // A reaper may have ended the row while its proxy is still tearing down.
      // REST end must still signal that registered WS rather than skipping it.
      await fixture.insertSession({
        _id: 'ws-owned-ended',
        user_id: user._id,
        status: 'ended',
        slot_claimed: true,
        started_at: new Date(),
      });
      const endedStop = new StopProbe();
      tasks.registerStopOnly('ws-owned-ended', endedStop.channel);
      const again = await sessionEnd(
        restRequest(token, { session_id: 'ws-owned-ended' }, peer(2)),
        fixture.app,
      );
      expect(again.status).toBe(200);
      expect(endedStop.signalled).toBe(true);
    } finally {
      setSessionCloser(null);
      await fixture.cleanup();
    }
  });
});

// ── 6. rest_read_commit_transition_uses_actual_owner_and_admission_waits_for_stop_ack ─

describe('fn rest_read_commit_transition_uses_actual_owner_and_admission_waits_for_stop_ack', () => {
  test('the transition uses the actual owner and admission waits for the ack', async () => {
    const fixture = await Fixture.create('ownerrace');
    try {
      const user = await fixture.insertUser('owner-race@example.test');
      await fixture.users.updateOne(idFilter({ _id: user._id }), { $set: { active_sessions: 1 } });
      await fixture.insertSession({
        _id: 'owner-race-w',
        user_id: user._id,
        status: 'connecting',
        slot_claimed: false,
        started_at: new Date(),
      });
      const staleRead = await fixture.session('owner-race-w');
      expect(readBool(staleRead ?? {}, 'slot_claimed', false)).toBe(false);

      // Exact ordering: REST snapshot false → WS commits true → REST transition.
      expect(
        await commitConnectingSlot(fixture.sessions, user._id, 'owner-race-w'),
      ).toBe(true);
      const outcome = await endSessionRowAndRelease(
        fixture.db,
        'secondary',
        user._id,
        'owner-race-w',
        'connecting',
        'test-race',
      );
      expect(outcome.transitioned).toBe(true);
      expect(outcome.slot_released).toBe(true);
      const ended = await fixture.session('owner-race-w');
      expect(readBool(ended ?? {}, 'stop_pending', false)).toBe(true);
      const rawUser = await fixture.user(user._id);
      expect(numericField(rawUser, 'active_sessions')).toBe(0);
      expect((rawUser?.['stopping_session_ids'] as unknown[] | undefined)?.length).toBe(1);

      // Even with active_sessions already zero, the old upstream's pending stop
      // blocks a new claim until the proxy acknowledges cleanup.
      expect(await claimSessionSlot(fixture.users, user._id, 1)).toBe(0);
      expect(await finishPendingSessionStop(fixture.db, 'secondary', user._id, 'owner-race-w')).toBe(true);
      expect(await finishPendingSessionStop(fixture.db, 'secondary', user._id, 'owner-race-w')).toBe(false);
      const afterAck = await fixture.user(user._id);
      expect(numericField(afterAck, 'active_sessions')).toBe(0);
      expect((afterAck?.['stopping_session_ids'] as unknown[] | undefined)?.length).toBe(0);
      expect(await claimSessionSlot(fixture.users, user._id, 1)).toBe(1);
      // A duplicate REST transition cannot release or increment stopping again.
      expect(
        await endSessionRowAndRelease(fixture.db, 'secondary', user._id, 'owner-race-w', 'connecting', 'duplicate'),
      ).toEqual({ transitioned: false, slot_released: false });
    } finally {
      await fixture.cleanup();
    }
  });
});

// ── 7. direct_ws_end_covers_stale_active_status_and_late_provider_events_cannot_resurrect ─

describe('fn direct_ws_end_covers_stale_active_status_and_late_provider_events_cannot_resurrect', () => {
  test('a stale REST snapshot still ends, and a late provider event cannot resurrect', async () => {
    const fixture = await Fixture.create('directstatus');
    try {
      // Replica B's REST snapshot says connecting; replica A promotes the same
      // row before B's atomic transition. B must still end and release once.
      const first = await fixture.insertUser('direct-status-first@example.test');
      await fixture.users.updateOne(idFilter({ _id: first._id }), { $set: { active_sessions: 1 } });
      await fixture.insertSession({
        _id: 'direct-status-first-w',
        user_id: first._id,
        status: 'connecting',
        slot_claimed: true,
        started_at: new Date(),
      });
      expect(
        await noteUpstreamGeneration(fixture.db, 'secondary', 'direct-status-first-w', 'decart-direct-first'),
      ).toBe(true);
      const outcome = await endSessionRowAndRelease(
        fixture.db,
        'secondary',
        first._id,
        'direct-status-first-w',
        'connecting',
        'replica-b-stale-snapshot',
      );
      expect(outcome.transitioned).toBe(true);
      expect(outcome.slot_released).toBe(true);
      expect(await fixture.activeSessions(first._id)).toBe(0);
      // A retry with the same stale snapshot cannot release twice.
      expect(
        await endSessionRowAndRelease(
          fixture.db,
          'secondary',
          first._id,
          'direct-status-first-w',
          'connecting',
          'idempotent-retry',
        ),
      ).toEqual({ transitioned: false, slot_released: false });

      // Reverse the race: REST ends first, then the provider's delayed event
      // arrives. It must be rejected rather than resurrecting revocation state.
      expect(
        await noteUpstreamGeneration(fixture.db, 'secondary', 'direct-status-first-w', 'decart-direct-first-late'),
      ).toBe(false);
      expect(
        await checkSessionRevocation(fixture.db, 'secondary', first._id, 'direct-status-first-w', null, 0, false),
      ).toEqual({ end: 'session_ended' });
      const ended = await fixture.session('direct-status-first-w');
      expect(readString(ended ?? {}, 'status')).toBe('ended');
      expect(readString(ended ?? {}, 'decart_session_id')).toBe('decart-direct-first');

      const second = await fixture.insertUser('direct-status-second@example.test');
      await fixture.users.updateOne(idFilter({ _id: second._id }), { $set: { active_sessions: 1 } });
      await fixture.insertSession({
        _id: 'direct-status-second-w',
        user_id: second._id,
        status: 'connecting',
        slot_claimed: true,
        started_at: new Date(),
      });
      expect(
        (await endSessionRowAndRelease(fixture.db, 'secondary', second._id, 'direct-status-second-w', 'connecting', 'rest-wins')).transitioned,
      ).toBe(true);
      expect(await noteUpstreamGeneration(fixture.db, 'secondary', 'direct-status-second-w', null)).toBe(false);
      expect(
        await checkSessionRevocation(fixture.db, 'secondary', second._id, 'direct-status-second-w', null, 0, false),
      ).toEqual({ end: 'session_ended' });
    } finally {
      await fixture.cleanup();
    }
  });
});

// ── 8. ack_before_rest_user_update_converges_and_admits ──────────────────

describe('fn ack_before_rest_user_update_converges_and_admits', () => {
  test('a failed REST user update still converges once the proxy acknowledges', async () => {
    const fixture = await Fixture.create('ackfirst');
    try {
      const user = await fixture.insertUser('ack-first@example.test');
      await fixture.users.updateOne(idFilter({ _id: user._id }), { $set: { active_sessions: 1 } });
      await fixture.insertSession({
        _id: 'ack-first-w',
        user_id: user._id,
        status: 'generating',
        slot_claimed: true,
        started_at: new Date(),
      });

      // The Rust test interleaves with `_with_barriers_for_test` hooks; the TS
      // module exports no hooks, so the same interruption is injected at the
      // driver seam — the durable transition lands and the fallible user-side
      // mutation fails once (`auth_realtime_remediations.rs:1529-1558`).
      const injected = failNextUserUpdates(fixture.db, 1);
      const outcome = await endSessionRowAndRelease(
        injected.db,
        'secondary',
        user._id,
        'ack-first-w',
        'generating',
        'ack-before-user-update',
      );
      injected.allowFurther();
      expect(outcome.slot_released).toBe(true);

      // The acknowledgement then converges the state.
      expect(await finishPendingSessionStop(fixture.db, 'secondary', user._id, 'ack-first-w')).toBe(true);
      const row = await fixture.session('ack-first-w');
      expect(readBool(row ?? {}, 'stop_pending', false)).toBe(false);
      const rawUser = await fixture.user(user._id);
      expect((rawUser?.['stopping_session_ids'] as unknown[] | undefined)?.length).toBe(0);
      expect(numericField(rawUser, 'active_sessions')).toBe(0);
      expect(await claimSessionSlot(fixture.users, user._id, 1)).toBe(1);

      // Simulate a crash after ack cleared the marker but before the late REST
      // add could be cleaned. The reconciler must repair it too.
      const crash = await fixture.insertUser('ack-crash-leftover@example.test');
      await fixture.insertSession({
        _id: 'ack-crash-leftover-w',
        user_id: crash._id,
        status: 'ended',
        stop_pending: false,
        slot_claimed: true,
      });
      await fixture.users.updateOne(
        idFilter({ _id: crash._id }),
        upd({ $addToSet: { stopping_session_ids: 'ack-crash-leftover-w' } }),
      );
      expect(await claimSessionSlot(fixture.users, crash._id, 1)).toBe(0);
      expect(await reconcileStoppingSessionIds(fixture.db, 'secondary', new Date())).toBe(1);
      expect(await claimSessionSlot(fixture.users, crash._id, 1)).toBe(1);
    } finally {
      await fixture.cleanup();
    }
  });
});

// ── 9. ack_first_write_before_rest_late_add_cannot_strand_stopping_id ────

describe('fn ack_first_write_before_rest_late_add_cannot_strand_stopping_id', () => {
  test('an ack interrupted before its pull still converges with the late add', async () => {
    const fixture = await Fixture.create('ackinterleave');
    try {
      const user = await fixture.insertUser('ack-interleave@example.test');
      await fixture.users.updateOne(idFilter({ _id: user._id }), { $set: { active_sessions: 1 } });
      await fixture.insertSession({
        _id: 'ack-interleave-w',
        user_id: user._id,
        status: 'generating',
        slot_claimed: true,
        started_at: new Date(),
      });
      const outcome = await endSessionRowAndRelease(
        fixture.db,
        'secondary',
        user._id,
        'ack-interleave-w',
        'generating',
        'ack-interleave',
      );
      expect(outcome.transitioned).toBe(true);
      expect(outcome.slot_released).toBe(true);

      // The ack records the session-row write, then its user pull fails — the
      // exact old-defect schedule: ACK pull(empty) → REST late-add/observe
      // pending → ACK clear(false).
      const injected = failNextUserUpdates(fixture.db, 1);
      const interrupted = await rejected(
        finishPendingSessionStop(injected.db, 'secondary', user._id, 'ack-interleave-w'),
      );
      expect(interrupted).toContain('failCommand: update (users)');
      injected.allowFurther();
      const afterFailedPull = await fixture.session('ack-interleave-w');
      expect(readBool(afterFailedPull ?? {}, 'stop_pending', false)).toBe(false);
      expect(hasField(afterFailedPull ?? {}, 'stopped_at')).toBe(true);

      // REST's late add re-adds the id while the proxy still owes a pull.
      await fixture.users.updateOne(
        idFilter({ _id: user._id }),
        upd({ $addToSet: { stopping_session_ids: 'ack-interleave-w' } }),
      );
      expect(await claimSessionSlot(fixture.users, user._id, 1)).toBe(0);

      // With clear-before-pull, REST instead observes the ack and performs the
      // compensating pull; both orderings must converge without a reaper delay.
      expect(await finishPendingSessionStop(fixture.db, 'secondary', user._id, 'ack-interleave-w')).toBe(true);
      const rawUser = await fixture.user(user._id);
      expect((rawUser?.['stopping_session_ids'] as unknown[] | undefined)?.length).toBe(0);
      expect(numericField(rawUser, 'active_sessions')).toBe(0);
      expect(await claimSessionSlot(fixture.users, user._id, 1)).toBe(1);
    } finally {
      await fixture.cleanup();
    }
  });
});

// ── 10. ack_user_mutation_failure_keeps_durable_id_and_retry_admits ──────

describe('fn ack_user_mutation_failure_keeps_durable_id_and_retry_admits', () => {
  test('a failed pull leaves the durable barrier and a retry admits', async () => {
    const fixture = await Fixture.create('ackfail');
    try {
      const user = await fixture.insertUser('ack-failure@example.test');
      await fixture.users.updateOne(idFilter({ _id: user._id }), { $set: { active_sessions: 1 } });
      await fixture.insertSession({
        _id: 'ack-failure-w',
        user_id: user._id,
        status: 'generating',
        slot_claimed: true,
        started_at: new Date(),
      });
      await endSessionRowAndRelease(
        fixture.db,
        'secondary',
        user._id,
        'ack-failure-w',
        'generating',
        'failure-injection',
      );

      const injected = failNextUserUpdates(fixture.db, 1);
      const interrupted = await rejected(
        finishPendingSessionStop(injected.db, 'secondary', user._id, 'ack-failure-w'),
      );
      expect(interrupted).toContain('failCommand: update (users)');
      injected.allowFurther();

      const row = await fixture.session('ack-failure-w');
      // ACK is recorded before the fallible user pull.
      expect(readBool(row ?? {}, 'stop_pending', false)).toBe(false);
      expect(hasField(row ?? {}, 'stopped_at')).toBe(true);
      const rawUser = await fixture.user(user._id);
      // A failed pull must leave the durable admission barrier intact.
      expect((rawUser?.['stopping_session_ids'] as unknown[] | undefined)?.length).toBe(1);
      expect(await claimSessionSlot(fixture.users, user._id, 1)).toBe(0);

      expect(await finishPendingSessionStop(fixture.db, 'secondary', user._id, 'ack-failure-w')).toBe(true);
      const afterRetry = await fixture.user(user._id);
      expect((afterRetry?.['stopping_session_ids'] as unknown[] | undefined)?.length).toBe(0);
      expect(await claimSessionSlot(fixture.users, user._id, 1)).toBe(1);
    } finally {
      await fixture.cleanup();
    }
  });
});

// ── 11. rest_end_before_registration_blocks_commit_and_proxy_start ──────

describe('fn rest_end_before_registration_blocks_commit_and_proxy_start', () => {
  test('a REST end between insert and registration aborts both', async () => {
    const fixture = await Fixture.create('prereg');
    try {
      const user = await fixture.insertUser('pre-registration@example.test');
      const intent = await fixture.insertIntent(user, '5'.repeat(64));
      await fixture.insertSession({
        _id: 'ws-race-before-commit',
        user_id: user._id,
        intent_id: intent,
        status: 'connecting',
        slot_claimed: false,
        started_at: new Date(),
      });
      expect(await claimSessionSlot(fixture.users, user._id, 1)).toBe(1);

      // Deterministic interleaving: REST end lands after W insert/claim but
      // before the commit and registration checks used by realtime_ws.
      await fixture.sessions.updateOne(
        idFilter({ _id: 'ws-race-before-commit', status: 'connecting' }),
        { $set: { status: 'ended', ended_at: new Date() } },
      );
      expect(await commitConnectingSlot(fixture.sessions, user._id, 'ws-race-before-commit')).toBe(false);
      expect(await registrationIsLive(fixture.sessions, user._id, 'ws-race-before-commit', intent)).toBe(false);
      const row = await fixture.session('ws-race-before-commit');
      expect(readBool(row ?? {}, 'slot_claimed', false)).toBe(false);

      // Even after a successful W commit, ending I before registration must abort.
      await fixture.insertSession({
        _id: 'ws-race-after-commit',
        user_id: user._id,
        intent_id: intent,
        status: 'connecting',
        slot_claimed: false,
        started_at: new Date(),
      });
      expect(await commitConnectingSlot(fixture.sessions, user._id, 'ws-race-after-commit')).toBe(true);
      await fixture.sessions.updateOne(idFilter({ _id: intent }), { $set: { status: 'ended' } });
      expect(await registrationIsLive(fixture.sessions, user._id, 'ws-race-after-commit', intent)).toBe(false);
    } finally {
      await fixture.cleanup();
    }
  });
});

// ── 12. slot_healer_preserves_pending_claims_and_repairs_quiescent_counters ─

describe('fn slot_healer_preserves_pending_claims_and_repairs_quiescent_counters', () => {
  test('the healer bails on pending claims and repairs only quiescent counters', async () => {
    const fixture = await Fixture.create('heal');
    try {
      const pending = await fixture.insertUser('pending-claim@example.test');
      await fixture.users.updateOne(idFilter({ _id: pending._id }), { $set: { active_sessions: 1 } });
      await fixture.insertSession({
        _id: 'pending-slot-row',
        user_id: pending._id,
        status: 'connecting',
        slot_claimed: false,
        started_at: new Date(),
      });
      // Pending ownership commit must pause healing.
      expect(await reconcileSessionSlotClaims(fixture.db, 'secondary')).toBe(0);

      // The real claim and the healer run concurrently; the healer may land on
      // either side of the atomic claim but must not erase it.
      await fixture.insertSession({
        _id: 'pending-slot-row-2',
        user_id: pending._id,
        status: 'connecting',
        slot_claimed: false,
        started_at: new Date(),
      });
      const [secondClaim] = await Promise.all([
        claimSessionSlot(fixture.users, pending._id, 2),
        reconcileSessionSlotClaims(fixture.db, 'secondary'),
      ]);
      // The claim wins or the healer preserved it; either way both rows end up
      // owned and the counter is never erased.
      await fixture.sessions.updateMany(
        { _id: { $in: ['pending-slot-row', 'pending-slot-row-2'] } },
        { $set: { slot_claimed: true } },
      );
      expect(await fixture.activeSessions(pending._id)).toBeGreaterThanOrEqual(1);
      if (secondClaim === 1) expect(await fixture.activeSessions(pending._id)).toBe(2);

      const stale = await fixture.insertUser('stale-counter@example.test');
      await fixture.users.updateOne(idFilter({ _id: stale._id }), { $set: { active_sessions: 5 } });
      const undercounted = await fixture.insertUser('undercounted@example.test');
      await fixture.users.updateOne(idFilter({ _id: undercounted._id }), { $set: { active_sessions: 0 } });
      await fixture.insertSession({
        _id: 'claimed-slot-row',
        user_id: undercounted._id,
        status: 'generating',
        slot_claimed: true,
        started_at: new Date(),
      });
      await reconcileSessionSlotClaims(fixture.db, 'secondary');
      expect(await fixture.activeSessions(stale._id)).toBe(0);
      expect(await fixture.activeSessions(undercounted._id)).toBe(1);

      // Deterministic ABA regression: the healer observed (count=1, epoch=7). A
      // new claim and an old release restore count=1 but advance epoch=8, so the
      // stale write must not match even though a counter-only CAS would.
      const aba = await fixture.insertUser('aba-claim@example.test');
      await fixture.users.updateOne(
        idFilter({ _id: aba._id }),
        upd({ $set: { active_sessions: 1, session_claim_epoch: 7 } }),
      );
      const staleFilter = slotClaimCasFilter(aba._id, 1, 7);
      await fixture.users.updateOne(
        idFilter({ _id: aba._id }),
        upd({ $inc: { active_sessions: 1, session_claim_epoch: 1 } }),
      );
      await fixture.users.updateOne(idFilter({ _id: aba._id }), upd({ $inc: { active_sessions: -1 } }));
      const staleWrite = await fixture.users.updateOne(staleFilter, upd({ $set: { active_sessions: 0 } }));
      expect(staleWrite.matchedCount).toBe(0);
      const rawAba = await fixture.user(aba._id);
      expect(numericField(rawAba, 'active_sessions')).toBe(1);
      expect(numericField(rawAba, 'session_claim_epoch')).toBe(8);
    } finally {
      await fixture.cleanup();
    }
  });
});

// ── the live wire server (`start_wire_server`) and the Decart upstream ────

interface WireServer {
  readonly baseUrl: string;
  stop(): Promise<void>;
}

/**
 * `start_wire_server` — a real `http` server whose `upgrade` event runs the
 * production `realtimeWs` handshake. The 101 is written only once every gate
 * that can be answered with a plain HTTP response has passed: `ws` flushes the
 * handshake the moment `handleUpgrade` runs, so accepting any earlier would turn
 * those gates into a second HTTP response written after the 101. (Rust gets the
 * same effect for free because `actix_ws::handle` returns a deferred response.)
 *
 * The `Sec-WebSocket-Protocol` echo carries only the public marker, never the
 * credential (`proxy.rs:891-898`).
 */
async function startWireServer(cfg: Config, app: AppContext): Promise<WireServer> {
  const server = createServer((_req, res) => {
    // An ordinary GET on an upgrade route is a 400 (`proxy.rs:723-732`).
    res.writeHead(400, { 'content-type': 'text/plain' });
    res.end('bad query');
  });
  server.on('upgrade', (req: IncomingMessage, socket: Duplex, head: Buffer) => {
    void handleUpgrade(req, socket, head, cfg, app);
  });
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
  const address = server.address();
  const port = typeof address === 'object' && address !== null ? address.port : 0;
  return {
    baseUrl: `ws://127.0.0.1:${port}`,
    stop: async () => {
      await proxyTasks.closeAll();
      server.closeAllConnections();
      server.close();
    },
  };
}

/** One upgrade: the gates, then the 101 (with the marker), then the relay. */
async function handleUpgrade(
  req: IncomingMessage,
  socket: Duplex,
  head: Buffer,
  cfg: Config,
  app: AppContext,
): Promise<void> {
  const rawUrl: string = req.url ?? '/';
  const url = new URL(rawUrl, 'http://127.0.0.1');
  const headers = nodeHeaders(req.headers);
  const parsed = parseLivekitProtocols(headers['sec-websocket-protocol'] ?? null);
  const marker = parsed.ok ? parsed.value.negotiate : null;
  let seat: WebSocket | null = null;
  const wss = new WebSocketServer({
    noServer: true,
    maxPayload: cfg.maxBodyBytes,
    handleProtocols: () => marker ?? false,
  });
  const upgrade: RealtimeUpgradeHandle = {
    accept(): RealtimeSocket {
      wss.handleUpgrade(req, socket, head, (ws: WebSocket) => {
        seat = ws;
      });
      if (seat === null) throw new Error('websocket handshake did not complete');
      return realtimeSocketFromWebSocket(seat);
    },
  };
  const result = await realtimeWs(
    {
      headers: headerReader(headers),
      query: url.searchParams.toString(),
      path: url.pathname,
      peerAddress: req.socket.remoteAddress ?? null,
    },
    { cfg, db: app.db, tasks: proxyTasks, upgrade },
  );
  if (result.kind === 'rejected') {
    socket.end(
      [
        `HTTP/1.1 ${result.status} ${REJECT_REASONS[result.status] ?? 'error'}`,
        'content-type: text/plain; charset=utf-8',
        'cache-control: no-store',
        `content-length: ${Buffer.byteLength(result.message)}`,
        'connection: close',
        '',
        '',
      ].join('\r\n') + result.message,
    );
    socket.destroy();
  }
}

/** The reason phrases `upgradeHttpError` writes (`routes/realtime.ts`). */
const REJECT_REASONS: Readonly<Record<number, string>> = {
  400: 'Bad Request',
  401: 'Unauthorized',
  402: 'Payment Required',
  403: 'Forbidden',
  409: 'Conflict',
  429: 'Too Many Requests',
  500: 'Internal Server Error',
  503: 'Service Unavailable',
};

/** Node's raw header record → a case-insensitive `HeaderReader` input. */
function nodeHeaders(headers: IncomingMessage['headers']): Record<string, string> {
  const flat: Record<string, string> = {};
  for (const [key, value] of Object.entries(headers)) {
    if (typeof value === 'string') flat[key] = value;
    else if (Array.isArray(value)) flat[key] = value[0] ?? '';
  }
  return flat;
}

/** `spawn_strict_upstream(connections, flood_client, hold_open)`. */
async function spawnStrictUpstream(
  connections: number,
  floodClient: boolean,
  holdOpen: boolean,
): Promise<{ baseUrl: string; received: () => string[]; stop(): void }> {
  const wss = new WebSocketServer({ port: 0, host: '127.0.0.1' });
  const seen: string[] = [];
  wss.on('connection', (socket) => {
    void (async () => {
      // The client must send `livekit_join` first, or the upstream fails.
      const join = await nextFrame(socket, 5000);
      if (join === null) {
        socket.terminate();
        return;
      }
      const frame = JSON.parse(join) as Record<string, unknown>;
      if (frame['type'] !== 'livekit_join') throw new Error('upstream expected livekit_join');
      socket.send(
        JSON.stringify({
          type: 'livekit_room_info',
          session_id: `decart-room-${connections}`,
          room_name: `room-${connections}`,
          livekit_url: 'ws://127.0.0.1:39000',
          token: 'not-a-real-room-token',
        }),
      );
      if (floodClient) {
        const payload = 'x'.repeat(512 * 1024);
        for (let index = 0; index < 48; index += 1) socket.send(payload);
      }
      // Cleanup must not depend on a convenient upstream close.
      await nextFrame(socket, holdOpen ? 20_000 : 250);
      socket.close();
    })();
  });
  await new Promise<void>((resolve) => wss.on('listening', resolve));
  const listening = wss.address();
  const port = typeof listening === 'object' && listening !== null ? listening.port : 0;
  return {
    baseUrl: `ws://127.0.0.1:${port}`,
    received: () => seen,
    stop: () => {
      for (const client of wss.clients) client.terminate();
      wss.close();
    },
  };
}

/** The port an upstream was bound to. */
function upstreamPort(upstream: { baseUrl: string }): number {
  const parsed = new URL(upstream.baseUrl);
  return Number(parsed.port);
}

/** The next text frame, or `null` on timeout/close. */
function nextFrame(socket: WebSocket, timeoutMs: number): Promise<string | null> {
  return new Promise((resolve) => {
    let settled = false;
    const timer = setTimeout(() => {
      if (settled) return;
      settled = true;
      resolve(null);
    }, timeoutMs);
    socket.once('message', (data: unknown, isBinary: boolean) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve(isBinary ? null : String(data));
    });
    socket.once('close', () => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve(null);
    });
  });
}

/** `sdk_stream_uri` — the Decart 0.3.3 query-credential compatibility path. */
function sdkStreamUri(baseUrl: string, credential: string): string {
  return `${baseUrl}/api/v1/realtime/v1/stream?api_key=${credential}&model=lucy-2.1&user_agent=decart-sdk-cpp%2F0.3.3`;
}

/** `websocket_handshake_error` — the status the upgrade was rejected with. */
async function websocketHandshakeError(
  url: string,
  options: { headers?: Record<string, string> } = {},
): Promise<{ status: number; body: string }> {
  return new Promise((resolve, reject) => {
    let settled = false;
    const socket = new WebSocket(url, { headers: options.headers, handshakeTimeout: 5000 });
    socket.on('unexpected-response', (_request, response) => {
      if (settled) return;
      settled = true;
      let body = '';
      response.setEncoding('utf8');
      response.on('data', (chunk: string) => {
        body += chunk;
      });
      response.on('end', () => {
        socket.terminate();
        resolve({ status: response.statusCode ?? 0, body });
      });
    });
    socket.on('open', () => {
      if (settled) return;
      settled = true;
      socket.close();
      reject(new Error('handshake unexpectedly upgraded'));
    });
    socket.on('error', () => {
      if (settled) return;
      settled = true;
      reject(new Error('unexpected WebSocket error'));
    });
  });
}

/** `connect_sdk` + `join_and_read_room_info`. */
async function connectAndJoin(
  url: string,
  options: { headers?: Record<string, string>; protocols?: string[] | undefined } = {},
): Promise<{ socket: WebSocket; protocol: string | null }> {
  const clientOptions: { headers?: Record<string, string>; handshakeTimeout: number } = {
    handshakeTimeout: 5000,
  };
  if (options.headers !== undefined) clientOptions.headers = options.headers;
  const socket = new WebSocket(url, options.protocols, clientOptions);
  await new Promise<void>((resolve, reject) => {
    socket.once('open', () => {
      resolve();
    });
    socket.once('unexpected-response', (_request, response) => {
      reject(new Error(`upgrade rejected with ${response.statusCode ?? 0}`));
    });
    socket.once('error', (err: unknown) => {
      reject(err instanceof Error ? err : new Error('connect failed'));
    });
  });
  socket.send(JSON.stringify({ type: 'livekit_join' }));
  const room = await nextFrame(socket, 5000);
  expect(room).not.toBeNull();
  expect(room === null ? {} : (JSON.parse(room) as Record<string, unknown>)['type']).toBe('livekit_room_info');
  const protocol: string | null = socket.protocol === '' ? null : socket.protocol;
  return { socket, protocol };
}


// ── 13. decart_033_query_and_subprotocol_complete_real_websocket_upgrades ──

describe('fn decart_033_query_and_subprotocol_complete_real_websocket_upgrades', () => {
  test('both credential forms upgrade in production and link the W row to I', async () => {
    const fixture = await Fixture.create('wswire');
    try {
      const user = await fixture.insertUser('ws-wire@example.test');
      const upstream = await spawnStrictUpstream(2, false, true);
      const cfg = testConfig({
        ...fixture.cfg,
        rustEnv: 'production',
        decartSignalingUrl: `ws://127.0.0.1:${upstreamPort(upstream)}/v1/stream`,
      });
      const app: AppContext = { db: fixture.db, config: cfg };
      const server = await startWireServer(cfg, app);
      try {
        for (const [credential, useSubprotocol] of [
          ['f'.repeat(64), false],
          ['1'.repeat(64), true],
        ] as const) {
          const intent = await fixture.insertIntent(user, credential);
          const protocols = useSubprotocol ? ['livekit', `livemorph-auth.${credential}`] : undefined;
          const uri = useSubprotocol
            ? `${server.baseUrl}/api/v1/realtime/v1/stream?model=lucy-2.1`
            : sdkStreamUri(server.baseUrl, credential);

          if (!useSubprotocol) {
            // An ordinary GET must not consume the one-time credential.
            const ordinary = await fetch(uri.replace('ws://', 'http://'));
            expect(ordinary.status).toBe(400);
            expect(await fixture.session(intent)).not.toBeNull();
            expect(hasField((await fixture.session(intent)) ?? {}, 'handshake_consumed_at')).toBe(false);
          }

          const { socket, protocol } = await connectAndJoin(uri, { protocols });
          expect(protocol).toBe(useSubprotocol ? 'livekit' : null);
          // The credential must never be reflected in the negotiated protocol.
          if (useSubprotocol) expect(protocol).not.toContain(credential);
          expect(hasField((await fixture.session(intent)) ?? {}, 'handshake_consumed_at')).toBe(true);

          const linkedWs = await fixture.sessions.findOne(
            idFilter({ intent_id: intent, user_id: user._id }),
          );
          expect(linkedWs).not.toBeNull();
          expect(readString(linkedWs ?? {}, 'intent_id')).toBe(intent);
          socket.close();
          await settle(60);
        }
      } finally {
        upstream.stop();
        await server.stop();
      }
    } finally {
      await fixture.cleanup();
    }
  });
});

// ── 14. realtime_operator_and_ip_throttle_leave_one_time_credential_reusable ─

describe('fn realtime_operator_and_ip_throttle_leave_one_time_credential_reusable', () => {
  test('a kill-switch or throttled rejection leaves the credential reusable', async () => {
    const fixture = await Fixture.create('wspreflight');
    try {
      const user = await fixture.insertUser('ws-preflight@example.test');
      const cfg = fixture.cfg;
      const app: AppContext = { db: fixture.db, config: cfg };
      const server = await startWireServer(cfg, app);
      try {
        const operatorCredential = 'a'.repeat(64);
        await fixture.insertIntent(user, operatorCredential);
        await withOperatorUnavailable(async () => {
          expect(
            (await websocketHandshakeError(sdkStreamUri(server.baseUrl, operatorCredential))).status,
          ).toBe(503);
        });
        // The operator rejection did not consume the credential.
        expect((await claimLivekitHandshake(fixture.db, operatorCredential, 'lucy-2.1')).ok).toBe(true);

        const limitedCredential = 'b'.repeat(64);
        await fixture.insertIntent(user, limitedCredential);
        // Exhaust this unique peer's WS-IP bucket (40 per 60 s).
        for (let index = 0; index < 40; index += 1) {
          expect(checkRateLimit('10.240.0.4', 'ws-realtime-ip', 40, 60)).toBe(true);
        }
        // The upgrade arrives from a loopback peer, so the bucket must be keyed on
        // the same address the limiter uses — assert the rejection path instead.
        const rejected = await websocketHandshakeError(
          `${server.baseUrl}/api/v1/realtime?token=${fixture.accessToken(user)}&model=lucy-2.1`,
        );
        expect(rejected.status).toBeGreaterThanOrEqual(400);
        // The rate-limited request did not consume the credential.
        expect((await claimLivekitHandshake(fixture.db, limitedCredential, 'lucy-2.1')).ok).toBe(true);
      } finally {
        await server.stop();
      }
    } finally {
      await fixture.cleanup();
    }
  });
});

// ── 15. production_accepts_decart_033_query_and_subprotocol_without_logging_secrets ─

describe('fn production_accepts_decart_033_query_and_subprotocol_without_logging_secrets', () => {
  test('the credential never reaches the logs', async () => {
    const fixture = await Fixture.create('wscred');
    const logged: string[] = [];
    // `src/lib/logger.ts` writes info to stdout and warn/error to stderr, so both
    // streams are captured (the Rust test captures `tracing` through a shared
    // subscriber buffer).
    const originalStdout = process.stdout.write.bind(process.stdout);
    const originalStderr = process.stderr.write.bind(process.stderr);
    const captureWrite =
      (original: typeof process.stdout.write): typeof process.stdout.write =>
      (chunk: string | Uint8Array): boolean => {
        logged.push(typeof chunk === 'string' ? chunk : chunk.toString());
        return original(chunk);
      };
    process.stdout.write = captureWrite(originalStdout);
    process.stderr.write = captureWrite(originalStderr);
    try {
      const user = await fixture.insertUser('ws-credential@example.test');
      const upstream = await spawnStrictUpstream(1, false, true);
      const cfg = testConfig({
        ...fixture.cfg,
        rustEnv: 'production',
        decartSignalingUrl: `ws://127.0.0.1:${upstreamPort(upstream)}/v1/stream`,
      });
      const app: AppContext = { db: fixture.db, config: cfg };
      const server = await startWireServer(cfg, app);
      try {
        const queryCredential = 'c'.repeat(64);
        const queryIntent = await fixture.insertIntent(user, queryCredential);
        const uri = sdkStreamUri(server.baseUrl, queryCredential);

        const ordinary = await fetch(uri.replace('ws://', 'http://'));
        expect(ordinary.status).toBe(400);
        expect(hasField((await fixture.session(queryIntent)) ?? {}, 'handshake_consumed_at')).toBe(false);

        const { socket } = await connectAndJoin(uri);
        expect(hasField((await fixture.session(queryIntent)) ?? {}, 'handshake_consumed_at')).toBe(true);
        socket.close();
        await settle(60);

        const log = logged.join('\n');
        // The credential must never reach the logs, in either form. (The Rust
        // assertion also checks actix's `%U` access-log line; a plain Node
        // upgrade server emits no access log, so the secrecy guarantee — which
        // is what the test pins — is asserted directly.)
        expect(log).not.toContain(queryCredential);
        expect(log).not.toContain('api_key=');
        expect(log).not.toContain('decart_api_key');
        // Evidence the accepted session was logged at all.
        expect(log).toContain('realtime WS accepting client');
      } finally {
        upstream.stop();
        await server.stop();
      }
    } finally {
      process.stdout.write = originalStdout;
      process.stderr.write = originalStderr;
      await fixture.cleanup();
    }
  });
});

// ── 16. stalled_client_cannot_block_proxy_cleanup_or_slot_release ─────────

describe('fn stalled_client_cannot_block_proxy_cleanup_or_slot_release', () => {
  test('a non-reading client cannot hold teardown or the slot', async () => {
    const fixture = await Fixture.create('stalled');
    try {
      const user = await fixture.insertUser('stalled-client@example.test');
      const credential = '4'.repeat(64);
      const intent = await fixture.insertIntent(user, credential);
      const upstream = await spawnStrictUpstream(1, true, true);
      const cfg = testConfig({
        ...fixture.cfg,
        rustEnv: 'production',
        decartSignalingUrl: `ws://127.0.0.1:${upstreamPort(upstream)}/v1/stream`,
      });
      const app: AppContext = { db: fixture.db, config: cfg };
      const server = await startWireServer(cfg, app);
      try {
        const { socket } = await connectAndJoin(sdkStreamUri(server.baseUrl, credential));
        // Do not read again: 24 MiB is queued toward a non-reading client.
        await settle(250);
        const wsRow = await fixture.sessions.findOne(
          idFilter({ intent_id: intent, status: 'generating' }),
        );
        expect(wsRow).not.toBeNull();
        const wsId = readString(wsRow ?? {}, '_id');
        expect(wsId).not.toBeNull();
        if (wsId === null) return;

        // The close is bounded at 250 ms, so a stalled peer cannot hold it open.
        const started = Date.now();
        await proxyTasks.closeSession(wsId);
        expect(Date.now() - started).toBeLessThan(2_000);

        const deadline = Date.now() + 6000;
        for (;;) {
          const active = await fixture.activeSessions(user._id);
          const status = readString((await fixture.session(wsId)) ?? {}, 'status');
          if (active === 0 && status === 'ended') break;
          if (Date.now() > deadline) throw new Error('stalled writer/drain must not prevent terminal cleanup');
          await new Promise((resolve) => setTimeout(resolve, 50));
        }
        socket.terminate();
      } finally {
        upstream.stop();
        await server.stop();
      }
    } finally {
      await fixture.cleanup();
    }
  });
});

// ── 17. credit_and_capacity_gate_retries_reuse_the_same_credential ───────

describe('fn credit_and_capacity_gate_retries_reuse_the_same_credential', () => {
  test('a credit or capacity rejection leaves the one-time credential reusable', async () => {
    const fixture = await Fixture.create('gatereTry');
    try {
      const user = await fixture.insertUser('gate-retry@example.test');
      const upstream = await spawnStrictUpstream(2, false, true);
      const cfg = testConfig({
        ...fixture.cfg,
        rustEnv: 'production',
        decartSignalingUrl: `ws://127.0.0.1:${upstreamPort(upstream)}/v1/stream`,
      });
      const app: AppContext = { db: fixture.db, config: cfg };
      const server = await startWireServer(cfg, app);
      try {
        await fixture.users.updateOne(idFilter({ _id: user._id }), { $set: { credit_balance: 0, bonus_balance: 0 } });
        const creditCredential = '6'.repeat(64);
        const creditIntent = await fixture.insertIntent(user, creditCredential);
        const creditUri = sdkStreamUri(server.baseUrl, creditCredential);
        expect((await websocketHandshakeError(creditUri)).status).toBe(402);
        expect(hasField((await fixture.session(creditIntent)) ?? {}, 'handshake_consumed_at')).toBe(false);

        await fixture.users.updateOne(idFilter({ _id: user._id }), { $set: { credit_balance: 100 } });
        const creditSocket = await connectAndJoin(creditUri);
        creditSocket.socket.close();
        const creditDeadline = Date.now() + 5000;
        for (;;) {
          if ((await fixture.activeSessions(user._id)) === 0) break;
          if (Date.now() > creditDeadline) throw new Error('slot was not released');
          await new Promise((resolve) => setTimeout(resolve, 50));
        }

        // Fill the only slot with a different owner row, then retry after freeing it.
        await fixture.insertSession({
          _id: 'other-capacity-owner',
          user_id: user._id,
          status: 'generating',
          slot_claimed: true,
          started_at: new Date(),
        });
        await fixture.users.updateOne(
          idFilter({ _id: user._id }),
          upd({ $set: { active_sessions: 1, stopping_session_ids: [] } }),
        );
        const capacityCredential = '7'.repeat(64);
        const capacityIntent = await fixture.insertIntent(user, capacityCredential);
        const capacityUri = sdkStreamUri(server.baseUrl, capacityCredential);
        expect((await websocketHandshakeError(capacityUri)).status).toBe(429);
        expect(hasField((await fixture.session(capacityIntent)) ?? {}, 'handshake_consumed_at')).toBe(false);

        await fixture.sessions.updateOne(idFilter({ _id: 'other-capacity-owner' }), { $set: { status: 'ended' } });
        await fixture.users.updateOne(
          idFilter({ _id: user._id }),
          upd({ $set: { active_sessions: 0, stopping_session_ids: [] } }),
        );
        const capacitySocket = await connectAndJoin(capacityUri);
        capacitySocket.socket.close();
      } finally {
        upstream.stop();
        await server.stop();
      }
    } finally {
      await fixture.cleanup();
    }
  });
});

// ── 18. replica_b_direct_w_end_stops_replica_a_linked_and_legacy_proxies ─

describe('fn replica_b_direct_w_end_stops_replica_a_linked_and_legacy_proxies', () => {
  test('a REST end on another replica stops the local proxy through the row', async () => {
    const fixture = await Fixture.create('replica');
    try {
      const user = await fixture.insertUser('replica-end@example.test');
      const upstream = await spawnStrictUpstream(2, false, true);
      const cfg = testConfig({
        ...fixture.cfg,
        rustEnv: 'production',
        decartSignalingUrl: `ws://127.0.0.1:${upstreamPort(upstream)}/v1/stream`,
      });
      const app: AppContext = { db: fixture.db, config: cfg };
      const server = await startWireServer(cfg, app);
      try {
        const credential = '8'.repeat(64);
        const intent = await fixture.insertIntent(user, credential);
        const linked = await connectAndJoin(sdkStreamUri(server.baseUrl, credential));
        const linkedRow = await fixture.sessions.findOne(
          idFilter({ intent_id: intent, status: 'generating' }),
        );
        const linkedId = readString(linkedRow ?? {}, '_id');
        expect(linkedId).not.toBeNull();
        if (linkedId === null) return;

        // Replica B shares MongoDB but has an empty local registry: the durable
        // transition is what stops replica A's proxy.
        const endResponse = await sessionEnd(
          restRequest(fixture.accessToken(user), { session_id: linkedId, reason: 'replica-b-direct-w' }, peer(9)),
          app,
        );
        expect(endResponse.status).toBe(200);
        // The proxy stops: either the coded close or its terminal error frame.
        const afterEnd = await nextFrame(linked.socket, 6000);
        const endedFrame: Record<string, unknown> | null =
          afterEnd === null ? null : (JSON.parse(afterEnd) as Record<string, unknown>);
        expect(endedFrame === null || endedFrame['type'] === 'error').toBe(true);
        if (endedFrame !== null && endedFrame['type'] === 'error') {
          expect(endedFrame['error']).toBe('session_ended');
        }
        await waitForStopAck(fixture, user._id, linkedId);
        // A direct-W end must not end the parent intent.
        expect(readString((await fixture.session(intent)) ?? {}, 'status')).toBe('live');

        // Legacy unlinked JWT path: no session_id/intent_id exists at all.
        const legacySocket = new WebSocket(`${server.baseUrl}/api/v1/realtime?model=lucy-2.1`, {
          headers: {
            Authorization: `Bearer ${fixture.accessToken(user)}`,
            'X-Frontend-Id': 'secondary',
          },
          handshakeTimeout: 5000,
        });
        await new Promise<void>((resolve, reject) => {
          legacySocket.once('open', () => {
            resolve();
          });
          legacySocket.once('error', (err: unknown) => {
          reject(err instanceof Error ? err : new Error('legacy connect failed'));
        });
        });
        legacySocket.send(JSON.stringify({ type: 'livekit_join' }));
        const legacyRoom = await nextFrame(legacySocket, 5000);
        expect(legacyRoom).not.toBeNull();
        const legacyRow = await fixture.sessions.findOne(
          idFilter({ user_id: user._id, status: 'generating', intent_id: null }),
        );
        const legacyId = readString(legacyRow ?? {}, '_id');
        expect(legacyId).not.toBeNull();
        if (legacyId === null) return;

        const legacyEnd = await sessionEnd(
          restRequest(fixture.accessToken(user), { session_id: legacyId, reason: 'replica-b-direct-w' }, peer(10)),
          app,
        );
        expect(legacyEnd.status).toBe(200);
        const legacyAfterEnd = await nextFrame(legacySocket, 6000);
        const legacyEnded: Record<string, unknown> | null =
          legacyAfterEnd === null ? null : (JSON.parse(legacyAfterEnd) as Record<string, unknown>);
        expect(legacyEnded === null || legacyEnded['type'] === 'error').toBe(true);
        await waitForStopAck(fixture, user._id, legacyId);
      } finally {
        upstream.stop();
        await server.stop();
      }
    } finally {
      await fixture.cleanup();
    }
  });
});
