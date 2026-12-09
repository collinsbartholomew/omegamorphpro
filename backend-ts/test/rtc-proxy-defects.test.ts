/**
 * `tests/rtc_proxy_defects.rs` (720 lines) — the four focused regressions:
 *
 *  1. `shared_admission_threshold_is_max_of_minimum_and_effective_first_tick`
 *  2. `rest_and_ws_enforce_standard_and_hd_first_tick_boundaries`
 *  3. `mongo_failcommand_lookup_errors_do_not_revoke_healthy_realtime_sessions`
 *  4. `decart_033_prompt_validation_failures_are_nonfatal_wire_acks`
 *
 * The Rust file needs `LIVEMORPH_TEST_MONGODB_URI` plus loopback Actix servers
 * and a fake Decart upstream. The Mongo machinery is replaced by an in-memory
 * collection double (ported here, not imported across owners), the loopback
 * Decart upstream by a scripted `UpstreamSocket` injected through the proxy's
 * dial seam, and the REST half is driven through the real `sessionStart`
 * handler so the shared admission ladder is exercised rather than restated.
 *
 * Two facts that decide several of these tests, verified against the Rust:
 *  - `answer` is NOT in the inbound allowlist — only `prompt, set_image, offer,
 *    ice-candidate, livekit_join, ping`. Anything else is `unknown_message_type`.
 *  - There is no 35 s first-frame watchdog and no backoff jitter anywhere.
 */

import { beforeEach, describe, expect, test } from 'bun:test';

import type { DocumentRow } from '../src/lib/document.js';
import { hasField, readNumber, readString } from '../src/lib/document.js';
import { headerReader } from '../src/lib/net.js';
import { hashToken } from '../src/lib/crypto.js';
import { testConfig } from './helpers/config.js';
import { resetProductForTests } from '../src/lib/product.js';
import { resetRateLimiterForTests } from '../src/lib/ratelimit.js';
import { resetUserActiveCacheForTests } from '../src/auth/middleware.js';
import { issuePairFor } from '../src/auth/jwt.js';
import { isAppError } from '../src/lib/errors.js';
import {
  ProxyTasks,
  realtimeWs,
  type ClientFrame,
  type RealtimeDeps,
  type RealtimeHandshakeRequest,
  type RealtimeSocket,
  type UpstreamMessage,
  type UpstreamSocket,
} from '../src/realtime/proxy.js';
import {
  admissionCreditsSufficient,
  checkLiveIntentRevocation,
  checkSessionRevocation,
  requiredCreditsToStart,
  sessionStart,
} from '../src/routes/streaming.js';
import type { AppContext, HandlerRequest } from '../src/lib/http.js';
import type { Db } from '../src/lib/db.js';

// ── Minimal in-memory collection double with failCommand injection ────────

const OPERATORS = new Set(['$ne', '$in', '$exists', '$gt', '$gte', '$lt', '$lte']);

function matches(doc: DocumentRow, filter: DocumentRow): boolean {
  for (const [key, expected] of Object.entries(filter)) {
    const actual = doc[key];
    if (
      expected !== null &&
      typeof expected === 'object' &&
      !Array.isArray(expected) &&
      !(expected instanceof Date)
    ) {
      const ops = Object.keys(expected);
      if (ops.some((op) => OPERATORS.has(op))) {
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

type UpdateDoc = Record<string, unknown>;

interface FakeUpdateResult {
  matchedCount: number;
  modifiedCount: number;
  upsertedCount: number;
}

interface MemCollection {
  readonly collectionName: string;
  readonly docs: Map<string, DocumentRow>;
  readonly calls: Record<string, number>;
  failCount: number;
  failFind: number;
  findOne(filter: DocumentRow): Promise<DocumentRow | null>;
  findOneAndUpdate(
    filter: DocumentRow,
    update: UpdateDoc,
    options?: { returnDocument?: 'before' | 'after' },
  ): Promise<DocumentRow | null>;
  updateOne(filter: DocumentRow, update: UpdateDoc): Promise<FakeUpdateResult>;
  countDocuments(filter: DocumentRow): Promise<number>;
  insertOne(doc: DocumentRow): Promise<{ insertedId: unknown }>;
}

/** `$set`/`$unset`/`$inc` — every writer in these tests' path. */
function applyUpdate(doc: DocumentRow, update: UpdateDoc): void {
  for (const [op, body] of Object.entries(update)) {
    if (op === '$set') {
      for (const [key, value] of Object.entries(body as Record<string, unknown>)) {
        if (value === undefined) Reflect.deleteProperty(doc, key);
        else doc[key] = value;
      }
    } else if (op === '$unset') {
      for (const key of Object.keys(body as Record<string, unknown>)) Reflect.deleteProperty(doc, key);
    } else if (op === '$inc') {
      for (const [key, value] of Object.entries(body as Record<string, unknown>)) {
        const current = doc[key];
        doc[key] = (typeof current === 'number' ? current : 0) + Number(value);
      }
    }
  }
}

function memCollection(name: string, seed: readonly DocumentRow[] = []): MemCollection {
  const docs = new Map<string, DocumentRow>();
  for (const row of seed) docs.set(row._id, { ...row });
  const calls: Record<string, number> = {};
  const collection: MemCollection = {
    collectionName: name,
    docs,
    calls,
    // `configureFailPoint`'s `mode: { times: n }` semantics: a bounded number of
    // failures, then the command works again.
    failCount: 0,
    failFind: 0,
    findOne(filter) {
      calls['findOne'] = (calls['findOne'] ?? 0) + 1;
      if (collection.failFind > 0) {
        collection.failFind -= 1;
        return Promise.reject(new Error(`failCommand: find (${name})`));
      }
      for (const doc of docs.values()) {
        if (matches(doc, filter)) return Promise.resolve({ ...doc });
      }
      return Promise.resolve(null);
    },
    findOneAndUpdate(filter, update, options) {
      calls['findOneAndUpdate'] = (calls['findOneAndUpdate'] ?? 0) + 1;
      if (collection.failFind > 0) {
        collection.failFind -= 1;
        return Promise.reject(new Error(`failCommand: find (${name})`));
      }
      for (const doc of docs.values()) {
        if (!matches(doc, filter)) continue;
        const before = { ...doc };
        applyUpdate(doc, update);
        const after = { ...doc };
        return Promise.resolve(options?.returnDocument === 'after' ? after : before);
      }
      return Promise.resolve(null);
    },
    updateOne(filter, update) {
      calls['updateOne'] = (calls['updateOne'] ?? 0) + 1;
      for (const doc of docs.values()) {
        if (!matches(doc, filter)) continue;
        applyUpdate(doc, update);
        return Promise.resolve({ matchedCount: 1, modifiedCount: 1, upsertedCount: 0 });
      }
      return Promise.resolve({ matchedCount: 0, modifiedCount: 0, upsertedCount: 0 });
    },
    countDocuments(filter) {
      calls['countDocuments'] = (calls['countDocuments'] ?? 0) + 1;
      if (collection.failCount > 0) {
        collection.failCount -= 1;
        return Promise.reject(new Error(`failCommand: count (${name})`));
      }
      let found = 0;
      for (const doc of docs.values()) if (matches(doc, filter)) found += 1;
      return Promise.resolve(found);
    },
    insertOne(doc) {
      calls['insertOne'] = (calls['insertOne'] ?? 0) + 1;
      docs.set(doc._id, { ...doc });
      return Promise.resolve({ insertedId: doc._id });
    },
  };
  return collection;
}

/**
 * The single test-double `Db` injection (documented; no other cast in this
 * file). The two product databases stay separate, like the Rust fixture.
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

const USER_ID = 'rtc-proxy-user';

function fixture(): {
  db: Db;
  cfg: ReturnType<typeof testConfig>;
  app: AppContext;
  users: MemCollection;
  sessions: MemCollection;
  user: DocumentRow;
} {
  const cfg = testConfig({
    jwtSecret: 'rtc-proxy-defects-secret-not-for-production',
    decartApiKey: 'not-used',
    rustEnv: 'test',
    publicBaseUrl: 'http://127.0.0.1:3877',
    secondaryProductId: 'secondary',
    seedStarterCatalog: false,
    // "These tests exercise admission and wire behavior, not slot ownership."
    maxConcurrentSessions: 0,
    minCreditsToStart: 5,
    creditsPerSecond: 6,
    hdCreditMultiplier: 1.5,
  });
  const user: DocumentRow = {
    _id: USER_ID,
    email: 'rtc-sdk-wire@example.test',
    display_name: 'RTC Regression',
    password_hash: null,
    credit_balance: 100,
    bonus_balance: 0,
    tier: 'pro',
    plan: null,
    product: 'secondary',
    is_active: true,
    token_version: 0,
    created_at: new Date(),
    updated_at: new Date(),
    last_login_at: null,
    active_sessions: 0,
  };
  const users = memCollection('users', [user]);
  const sessions = memCollection('sessions');
  const store = memDb({ 'morph_sessions': memCollection('morph_sessions') }, { users, sessions });
  return { db: store.db, cfg, app: { db: store.db, config: cfg }, users: store.users, sessions: store.sessions, user };
}

function mintToken(cfg: ReturnType<typeof testConfig>, user: DocumentRow): string {
  return issuePairFor(cfg, user._id, String(user['email']), 'secondary', readNumber(user, 'token_version') ?? 0)
    .access_token;
}

/** `Fixture::insert_intent` — the `I` row, exactly as `streaming.rs:1034-1048` writes it. */
async function insertIntent(
  f: ReturnType<typeof fixture>,
  credential: string,
  tier: string,
  options: { id?: string } = {},
): Promise<string> {
  const id = options.id ?? `intent-${f.sessions.docs.size + 1}`;
  await f.sessions.insertOne({
    _id: id,
    user_id: USER_ID,
    model: 'lucy-2.1',
    tier,
    status: 'live',
    product: 'secondary',
    handshake_token_hash: hashToken(credential),
    handshake_expires_at: new Date(Date.now() + 300_000),
    started_at: new Date(),
    last_activity_at: new Date(),
  });
  return id;
}

/** `Fixture::set_balance` — written through the store, not the seed object. */
function setBalance(f: ReturnType<typeof fixture>, balance: number): void {
  const stored = f.users.docs.get(USER_ID);
  if (stored === undefined) throw new Error('fixture user missing');
  stored['credit_balance'] = balance;
  stored['bonus_balance'] = 0;
}

let peerCounter = 0;
function nextPeer(): string {
  peerCounter += 1;
  return `203.0.113.${peerCounter}`;
}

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

// ── the loopback Decart upstream (`spawn_upstream`) ───────────────────────

/**
 * The fake provider from `spawn_upstream(connections, acknowledge_valid_prompt)`:
 * it requires `livekit_join` first, answers `livekit_room_info`, and asserts
 * that the ONLY frames it receives afterwards are the join and the one valid
 * prompt — so neither rejected client command reached the provider.
 */
class ScriptedUpstream implements UpstreamSocket {
  readonly received: string[] = [];
  disposed = false;

  private readonly queue: UpstreamMessage[] = [];
  private readonly waiters: ((message: UpstreamMessage | null) => void)[] = [];

  constructor(private readonly roomName: string) {}

  sendText(text: string): Promise<boolean> {
    this.received.push(text);
    const frame = JSON.parse(text) as Record<string, unknown>;
    if (frame['type'] === 'livekit_join') {
      this.deliver({
        kind: 'text',
        data: JSON.stringify({
          type: 'livekit_room_info',
          session_id: this.roomName,
          room_name: this.roomName,
          livekit_url: 'ws://127.0.0.1:39000',
          token: 'not-a-real-room-token',
        }),
      });
    } else if (frame['type'] === 'prompt') {
      // The fake provider deliberately OMITS `prompt` from its success ACK: the
      // proxy must restore it before the native waiter's exact-match check.
      this.deliver({ kind: 'text', data: JSON.stringify({ type: 'prompt_ack', success: true }) });
    }
    return Promise.resolve(true);
  }

  /** Hand the reply straight to the parked reader, exactly as `mpsc` would. */
  private deliver(message: UpstreamMessage): void {
    const waiter = this.waiters.shift();
    if (waiter !== undefined) {
      waiter(message);
      return;
    }
    this.queue.push(message);
  }

  nextMessage(): Promise<UpstreamMessage | null> {
    const message = this.queue.shift();
    if (message !== undefined) return Promise.resolve(message);
    return new Promise((resolve) => {
      this.waiters.push(resolve);
    });
  }

  dispose(): void {
    if (this.disposed) return;
    this.disposed = true;
    for (const waiter of this.waiters) waiter(null);
    this.waiters.length = 0;
  }
}

// ── a client socket the relay can be driven through ───────────────────────

class ScriptedSocket implements RealtimeSocket {
  readonly sent: string[] = [];
  readonly closed: { code: number; reason: string }[] = [];
  disposed = false;

  private readonly queue: ClientFrame[] = [];
  private readonly waiters: ((frame: ClientFrame | null) => void)[] = [];

  sendText(text: string): Promise<boolean> {
    this.sent.push(text);
    return Promise.resolve(true);
  }

  ping(): Promise<boolean> {
    return Promise.resolve(true);
  }

  pong(): Promise<boolean> {
    return Promise.resolve(true);
  }

  closeFrame(code: number, reason: string): Promise<void> {
    this.closed.push({ code, reason });
    return Promise.resolve();
  }

  nextFrame(): Promise<ClientFrame | null> {
    const frame = this.queue.shift();
    if (frame !== undefined) return Promise.resolve(frame);
    return new Promise((resolve) => {
      this.waiters.push(resolve);
    });
  }

  requeueFrame(frame: ClientFrame): void {
    const waiter = this.waiters.shift();
    if (waiter !== undefined) {
      waiter(frame);
      return;
    }
    this.queue.unshift(frame);
  }

  dispose(): void {
    if (this.disposed) return;
    this.disposed = true;
    for (const waiter of this.waiters) waiter(null);
    this.waiters.length = 0;
  }

  push(frame: ClientFrame): void {
    const waiter = this.waiters.shift();
    if (waiter !== undefined) {
      waiter(frame);
      return;
    }
    this.queue.push(frame);
  }

  frames(): Record<string, unknown>[] {
    return this.sent.map((text) => JSON.parse(text) as Record<string, unknown>);
  }
}

/** Let the spawned proxy task make progress. */
async function settle(ms = 40): Promise<void> {
  await new Promise((resolve) => setTimeout(resolve, ms));
}

beforeEach(() => {
  resetRateLimiterForTests();
  resetUserActiveCacheForTests();
  resetProductForTests();
  peerCounter = 0;
  delete process.env['STREAMING_UNAVAILABLE'];
});

// ── 1. shared_admission_threshold_is_max_of_minimum_and_effective_first_tick ─

describe('fn shared_admission_threshold_is_max_of_minimum_and_effective_first_tick', () => {
  test('the threshold is max(minimum, effective first tick) for both tiers', () => {
    const cfg = testConfig();
    cfg.minCreditsToStart = 5;
    cfg.creditsPerSecond = 6;
    cfg.hdCreditMultiplier = 1.5;

    for (const [tier, firstTick] of [
      ['standard', 6],
      ['hd', 9],
    ] as const) {
      // Expected values are intentionally independent of the helper under test.
      expect(requiredCreditsToStart(cfg, tier)).toBe(firstTick);
      expect(admissionCreditsSufficient(firstTick - 0.001, cfg, tier)).toBe(false);
      expect(admissionCreditsSufficient(firstTick, cfg, tier)).toBe(true);
      expect(admissionCreditsSufficient(firstTick + 0.001, cfg, tier)).toBe(true);
    }

    // The first tick does not weaken a deliberately higher operator floor.
    cfg.minCreditsToStart = 12;
    expect(requiredCreditsToStart(cfg, 'standard')).toBe(12);
    expect(requiredCreditsToStart(cfg, 'hd')).toBe(12);
    expect(admissionCreditsSufficient(11.999, cfg, 'hd')).toBe(false);
    expect(admissionCreditsSufficient(12, cfg, 'hd')).toBe(true);
  });
});

// ── 2. rest_and_ws_enforce_standard_and_hd_first_tick_boundaries ──────────

interface Relay {
  readonly socket: ScriptedSocket;
  readonly upstream: ScriptedUpstream;
  readonly tasks: ProxyTasks;
}

function relay(): Relay {
  const socket = new ScriptedSocket();
  const upstream = new ScriptedUpstream(`decart-room-${nextPeer()}`);
  const tasks = new ProxyTasks();
  return { socket, upstream, tasks };
}

/** `sdk_stream_uri` — the Decart 0.3.3 query-credential compatibility path. */
function sdkStreamUri(credential: string): string {
  return `api_key=${credential}&model=lucy-2.1&user_agent=decart-sdk-cpp%2F0.3.3`;
}

/** `websocket_handshake_error` / `connect_sdk` against the real handshake. */
async function connectSdk(
  f: ReturnType<typeof fixture>,
  query: string,
  wire: Relay,
): Promise<Awaited<ReturnType<typeof realtimeWs>>> {
  const request: RealtimeHandshakeRequest = {
    headers: headerReader({}),
    query,
    path: '/api/v1/realtime/v1/stream',
    peerAddress: nextPeer(),
  };
  const deps: RealtimeDeps = {
    cfg: f.cfg,
    db: f.db,
    tasks: wire.tasks,
    upgrade: { accept: () => wire.socket },
    dialUpstream: () => Promise.resolve(wire.upstream),
  };
  return realtimeWs(request, deps);
}

/** `join_and_read_room_info`. */
async function joinAndReadRoomInfo(socket: ScriptedSocket): Promise<Record<string, unknown>> {
  socket.push({ kind: 'text', data: JSON.stringify({ type: 'livekit_join' }) });
  await settle();
  const room = socket.frames().at(-1);
  expect(room?.['type']).toBe('livekit_room_info');
  return room ?? {};
}

/** `next_json`. */
async function nextJson(socket: ScriptedSocket): Promise<Record<string, unknown>> {
  await settle();
  const frame = socket.frames().at(-1);
  expect(frame).toBeDefined();
  return frame ?? {};
}

describe('fn rest_and_ws_enforce_standard_and_hd_first_tick_boundaries', () => {
  test('REST and WS admit at the exact boundary and refuse one milli-credit below', async () => {
    for (const [tier, firstTick] of [
      ['standard', 6],
      ['hd', 9],
    ] as const) {
      const f = fixture();
      const token = mintToken(f.cfg, f.user);

      // ── below the first tick ───────────────────────────────────────────
      setBalance(f, firstTick - 0.001);
      const belowRest = await sessionStart(restRequest(token, { model: 'lucy-2.1', tier }, nextPeer()), f.app).catch(
        (err: unknown) => err,
      );
      expect(isAppError(belowRest)).toBe(true);
      if (isAppError(belowRest)) {
        expect(belowRest.status).toBe(402);
        expect(belowRest.wireMessage()).toBe('insufficient credits');
      }

      const belowCredential = 'b'.repeat(64);
      const belowIntent = await insertIntent(f, belowCredential, tier);
      const belowWire = relay();
      const belowResult = await connectSdk(f, sdkStreamUri(belowCredential), belowWire);
      expect(belowResult).toEqual({
        kind: 'rejected',
        status: 402,
        message: 'insufficient credits for first billing tick',
      });
      // The rejected attempt must NOT consume the one-time credential.
      const belowRow = f.sessions.docs.get(belowIntent);
      expect(belowRow).toBeDefined();
      if (belowRow !== undefined) expect(hasField(belowRow, 'handshake_consumed_at')).toBe(false);

      // ── exactly at the first tick ─────────────────────────────────────
      setBalance(f, firstTick);
      const atRest = await sessionStart(restRequest(token, { model: 'lucy-2.1', tier }, nextPeer()), f.app);
      expect(atRest.status).toBe(200);
      const start = atRest.body as Record<string, unknown>;
      const credential = String(start['api_key']);
      const intentId = String(start['session_id']);
      const intentRow = f.sessions.docs.get(intentId);
      expect(readString(intentRow ?? {}, 'tier')).toBe(tier);

      const wire = relay();
      const upgraded = await connectSdk(f, sdkStreamUri(credential), wire);
      expect(upgraded.kind).toBe('handled');
      await joinAndReadRoomInfo(wire.socket);
      // The join reached the provider, which answered the room info.
      expect(wire.upstream.received).toEqual([JSON.stringify({ type: 'livekit_join' })]);
      wire.socket.push({ kind: 'close', code: 1000, reason: 'bye' });
      await settle(80);
      expect(wire.upstream.disposed).toBe(true);
      expect(wire.socket.closed).toEqual([{ code: 1000, reason: 'client_or_upstream_closed' }]);
    }
  });
});

// ── 3. mongo_failcommand_lookup_errors_do_not_revoke_healthy_realtime_sessions ─

describe('fn mongo_failcommand_lookup_errors_do_not_revoke_healthy_realtime_sessions', () => {
  test('a storage failure is never evidence of revocation', async () => {
    const f = fixture();
    await f.sessions.insertOne({
      _id: 'ws-healthy',
      user_id: USER_ID,
      status: 'generating',
      started_at: new Date(),
    });
    await f.sessions.insertOne({
      _id: 'intent-healthy',
      user_id: USER_ID,
      status: 'live',
      started_at: new Date(),
    });

    // Healthy storage: nothing terminates.
    expect(
      await checkSessionRevocation(f.db, 'secondary', USER_ID, 'ws-healthy', 'intent-healthy', 0, true),
    ).toBe('continue');

    // `configureFailPoint(&["count","aggregate"], 3)` on the WS count: three
    // bounded attempts, each failing, then the retry budget is spent.
    f.sessions.failCount = 3;
    const wsCountBefore = f.sessions.calls['countDocuments'] ?? 0;
    expect(
      await checkSessionRevocation(f.db, 'secondary', USER_ID, 'ws-healthy', null, 0, true),
    ).toBe('continue');
    // The bounded budget is exercised, not an unbounded retry.
    expect((f.sessions.calls['countDocuments'] ?? 0) - wsCountBefore).toBe(3);

    // The same for the user lookup.
    f.users.failFind = 3;
    const findBefore = f.users.calls['findOne'] ?? 0;
    expect(
      await checkSessionRevocation(f.db, 'secondary', USER_ID, 'ws-healthy', null, 0, true),
    ).toBe('continue');
    expect((f.users.calls['findOne'] ?? 0) - findBefore).toBe(3);

    // And for the live-intent count.
    f.sessions.failCount = 3;
    const intentBefore = f.sessions.calls['countDocuments'] ?? 0;
    expect(
      await checkLiveIntentRevocation(f.db, 'secondary', USER_ID, 'intent-healthy'),
    ).toBe('continue');
    expect((f.sessions.calls['countDocuments'] ?? 0) - intentBefore).toBe(3);

    // Successful terminal evidence still terminates; only storage errors are
    // nonfatal.
    await f.sessions.updateOne({ _id: 'ws-healthy' }, { $set: { status: 'ended' } });
    expect(await checkSessionRevocation(f.db, 'secondary', USER_ID, 'ws-healthy', null, 0, true)).toEqual({
      end: 'session_ended',
    });

    await f.sessions.updateOne({ _id: 'ws-healthy' }, { $set: { status: 'generating' } });
    await f.users.updateOne({ _id: USER_ID }, { $set: { is_active: false } });
    expect(await checkSessionRevocation(f.db, 'secondary', USER_ID, 'ws-healthy', null, 0, true)).toEqual({
      end: 'session_revoked',
    });

    await f.sessions.updateOne({ _id: 'intent-healthy' }, { $set: { status: 'ended' } });
    expect(await checkLiveIntentRevocation(f.db, 'secondary', USER_ID, 'intent-healthy')).toEqual({
      end: 'intent_ended',
    });
  });

  test('a token-version bump revokes and an intent id is re-checked', async () => {
    const f = fixture();
    await f.sessions.insertOne({
      _id: 'ws-live',
      user_id: USER_ID,
      status: 'generating',
      started_at: new Date(),
    });
    await f.sessions.insertOne({
      _id: 'intent-live',
      user_id: USER_ID,
      status: 'live',
      started_at: new Date(),
    });
    // A stale token version is a revocation even though the row is healthy.
    expect(await checkSessionRevocation(f.db, 'secondary', USER_ID, 'ws-live', 'intent-live', 7, true)).toEqual({
      end: 'session_revoked',
    });
    // The same version keeps the session (and its linked intent) alive.
    expect(await checkSessionRevocation(f.db, 'secondary', USER_ID, 'ws-live', 'intent-live', 0, true)).toBe(
      'continue',
    );
    // Ending the intent alone terminates through the linked-intent path.
    await f.sessions.updateOne({ _id: 'intent-live' }, { $set: { status: 'ended' } });
    expect(await checkSessionRevocation(f.db, 'secondary', USER_ID, 'ws-live', 'intent-live', 0, true)).toEqual({
      end: 'intent_ended',
    });
  });
});

// ── 4. decart_033_prompt_validation_failures_are_nonfatal_wire_acks ───────

describe('fn decart_033_prompt_validation_failures_are_nonfatal_wire_acks', () => {
  test('prompt/set_image validation answers on the ack channel and keeps the socket', async () => {
    const f = fixture();
    const credential = 'a'.repeat(64);
    await insertIntent(f, credential, 'standard');

    const wire = relay();
    const upgraded = await connectSdk(f, sdkStreamUri(credential), wire);
    expect(upgraded.kind).toBe('handled');
    await joinAndReadRoomInfo(wire.socket);

    const tooLong = 'x'.repeat(4001);
    wire.socket.push({ kind: 'text', data: JSON.stringify({ type: 'prompt', prompt: tooLong }) });
    expect(await nextJson(wire.socket)).toEqual({
      type: 'prompt_ack',
      prompt: tooLong,
      success: false,
      error: 'prompt_too_long',
    });

    wire.socket.push({
      kind: 'text',
      data: JSON.stringify({ type: 'set_image', image_data: 'aGVsbG8=', prompt: tooLong }),
    });
    expect(await nextJson(wire.socket)).toEqual({
      type: 'set_image_ack',
      success: false,
      error: 'prompt_too_long',
    });

    // v0.3.3 sendPrompt waits for PromptAck with the EXACT original prompt;
    // setImageData/setImageRef wait only for SetImageAck's type. The local
    // validation failures above therefore need prompt correlation only for
    // `prompt`. A successful subsequent command proves validation did not close
    // the socket and that neither rejected command reached the provider. The
    // fake provider deliberately omits prompt from its success ACK; the proxy
    // must restore it before the native waiter's exact-match check.
    wire.socket.push({ kind: 'text', data: JSON.stringify({ type: 'prompt', prompt: 'still-connected' }) });
    expect(await nextJson(wire.socket)).toEqual({
      type: 'prompt_ack',
      prompt: 'still-connected',
      success: true,
    });

    // `answer` is NOT in the inbound allowlist — it is a nonfatal unknown type,
    // never relayed upstream (`proxy.rs:1444-1457`, spec §11.13).
    wire.socket.push({ kind: 'text', data: JSON.stringify({ type: 'answer', sdp: 'v=0' }) });
    expect(await nextJson(wire.socket)).toEqual({
      type: 'validation_ack',
      success: false,
      error: 'unknown_message_type',
    });

    wire.socket.push({ kind: 'close', code: 1000, reason: 'bye' });
    await settle(80);

    // The upstream saw only the join and the ONE valid prompt: neither the
    // over-long prompt, the over-long set_image, nor the `answer` reached it.
    expect(wire.upstream.received).toEqual([
      JSON.stringify({ type: 'livekit_join' }),
      JSON.stringify({ type: 'prompt', prompt: 'still-connected' }),
    ]);
    expect(wire.upstream.disposed).toBe(true);
    expect(wire.socket.closed).toEqual([{ code: 1000, reason: 'client_or_upstream_closed' }]);
  });
});
