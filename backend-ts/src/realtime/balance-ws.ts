/**
 * Shared live balance WebSocket for LiveMorph + Secondary.
 *
 * Port of `backend/src/realtime/balance_ws.rs` (250 lines).
 *
 * `GET WS /api/v1/ws` pushes live credit state to a signed-in client:
 *
 * ```text
 * server → client:
 *   { "type": "hello",           "product", "user_id", "config_revision",
 *                                 "hint", "public_base_url" }
 *   { "type": "balance_update",  "product", "user_id", "credit_balance",
 *                                 "bonus_balance", "total", "credits", "plan" }
 *   { "type": "force_disconnect","product", "user_id", "reason" }
 *   { "type": "config_update",   "product", "user_id", "config_revision",
 *                                 "action" }
 *   { "type": "pong",            "product", "user_id" }
 * ```
 *
 * Every key above is the literal `json!` body from the Rust source (PARITY-SPEC
 * §2b): there is no rename pass on a hand-built JSON object, so the port emits
 * exactly these key spellings, and `product` is rendered with
 * `productAsStr(product)` (§2c) rather than a literal `secondary`.
 *
 * ## Node/`ws` boundary
 *
 * `actix_ws::handle` is replaced by a deferred `upgrade.accept()` supplied by the
 * route/upgrade layer, called only after every handshake gate has passed — the
 * same position the Rust call occupies (`balance_ws.rs:112`).
 */

import { decodeAccess, type Claims } from '../auth/jwt.js';
import { parseBearerToken } from '../auth/middleware.js';
import type { Config } from '../lib/config.js';
import { configRevision, isProductionConfig } from '../lib/config.js';
import type { Db } from '../lib/db.js';
import { users as usersCollection, usersSecondary as usersSecondaryCollection } from '../lib/db.js';
import { idFilter, readBool, readNumber, readString, type Document } from '../lib/document.js';
import type { WebSocket } from 'ws';
import { error, info, warn } from '../lib/logger.js';
import { clientIp, wsOriginOk, type ForwardedRequest } from '../lib/net.js';
import { parseProduct, productAsStr, productFromRequest, type ProductId } from '../lib/product.js';
import { checkRateLimit } from '../lib/ratelimit.js';
import { realtimeSocketFromWebSocket, type ClientFrame, type RealtimeSocket } from './proxy.js';

/** Balance tick interval (`balance_ws.rs:141`). */
const BALANCE_TICK_MS = 10_000;
/** Silence bound on the client read (`balance_ws.rs:225`). */
const BALANCE_SILENCE_TIMEOUT_MS = 120_000;
/** Config revalidation cadence: every 3rd tick (`balance_ws.rs:205`). */
const BALANCE_CONFIG_EVERY = 3;
/** Global socket bound (`balance_ws.rs:106-107`). */
const BALANCE_MAX_SOCKETS = 1024;
/**
 * Bound on the socket writes Rust leaves unbounded (`session.text(...).await`).
 * Node has no awaitable sink write, so the proxy's 2 s client-write bound is
 * reused; every caller already treats a failed write as terminal (§14.9).
 */
const BALANCE_WRITE_TIMEOUT_MS = 2_000;
/** `ws-balance` 10 per 60 s (`balance_ws.rs:48`). */
const BALANCE_USER_LIMIT = 10;
const BALANCE_USER_WINDOW = 60;
/** `ws-balance-ip` 30 per 60 s (`balance_ws.rs:49`). */
const BALANCE_IP_LIMIT = 30;
const BALANCE_IP_WINDOW = 60;

/** The literal `json!` bodies, so the key sets stay verbatim in one place. */
const BALANCE_HELLO_HINT = 'poll GET /api/v1/bootstrap when config_revision changes';
const BALANCE_FORCE_REASON = 'credits_depleted';
const BALANCE_CONFIG_ACTION = 'refetch_bootstrap';

/**
 * `static SLOTS: LazyLock<Semaphore>` (`balance_ws.rs:106-107`).
 *
 * The permit is moved into the spawned task, so it is released when the task
 * exits for ANY reason — including a panic or an early break.
 */
class BalanceSlots {
  private available: number;

  constructor(capacity: number) {
    this.available = capacity;
  }

  /** `try_acquire` — never blocks, never waits. */
  tryAcquire(): boolean {
    if (this.available <= 0) return false;
    this.available -= 1;
    return true;
  }

  release(): void {
    this.available += 1;
  }

  get inUse(): number {
    return BALANCE_MAX_SOCKETS - this.available;
  }
}

/** Process-wide, exactly like the Rust `LazyLock`. */
const balanceSlots = new BalanceSlots(BALANCE_MAX_SOCKETS);

/**
 * Test-only reset of the global socket bound: release exactly the permits that
 * are currently held, restoring the initial `Semaphore::new(1024)` state.
 */
export function resetBalanceSlotsForTests(): void {
  for (let index = 0; index < balanceSlots.inUse; index += 1) balanceSlots.release();
}

/** The five columns of `last_state` (`balance_ws.rs:143`, `:166`). */
interface BalanceState {
  readonly total: number;
  readonly credit_balance: number;
  readonly plan: string | null;
  readonly token_version: number;
  readonly is_active: boolean;
}

/**
 * Compare the full visible state, not just the total (`balance_ws.rs:167-168`):
 * equal totals can still hide a bonus purchase, a burn, or a plan change.
 */
function sameBalanceState(left: BalanceState, right: BalanceState): boolean {
  return (
    left.total === right.total &&
    left.credit_balance === right.credit_balance &&
    left.plan === right.plan &&
    left.token_version === right.token_version &&
    left.is_active === right.is_active
  );
}

/** `db.users()` / `db.users_secondary()` for the resolved product. */
function balanceUsersStore(db: Db, product: ProductId): ReturnType<typeof usersCollection> {
  return product === 'secondary' ? usersSecondaryCollection(db) : usersCollection(db);
}

/**
 * `db.users().find_one(doc!{ "_id": &user_id })` as the typed `User` the loop
 * needs. The frozen document accessors reproduce Rust's typed deserialization:
 * a missing or wrong-typed field reads as the Rust default rather than throwing.
 */
interface BalanceUser {
  readonly total: number;
  readonly credit_balance: number;
  readonly bonus_balance: number;
  readonly plan: string | null;
  readonly token_version: number;
  readonly is_active: boolean;
}

async function loadBalanceUser(db: Db, product: ProductId, userId: string): Promise<BalanceUser | null> {
  const row = await balanceUsersStore(db, product).findOne(idFilter({ _id: userId }));
  if (row === null) return null;
  const creditBalance = readNumber(row, 'credit_balance') ?? 0;
  const bonusBalance = readNumber(row, 'bonus_balance') ?? 0;
  return {
    total: creditBalance + bonusBalance,
    credit_balance: creditBalance,
    bonus_balance: bonusBalance,
    plan: readString(row, 'plan'),
    token_version: readNumber(row, 'token_version') ?? 0,
    is_active: readBool(row, 'is_active', false),
  };
}

/** One upgrade request, in the actix shape (`HttpRequest` minus the payload). */
export interface BalanceHandshakeRequest extends ForwardedRequest {
  /** Raw query string WITHOUT the leading `?` — `req.query_string()`. */
  readonly query: string;
}

/**
 * Deferred `actix_ws::handle` (`balance_ws.rs:112`). The route/upgrade layer
 * completes the handshake only once every gate has passed, so a rejection is a
 * plain HTTP response on the upgrade request.
 */
export interface BalanceUpgradeHandle {
  accept(): RealtimeSocket;
}

export interface BalanceDeps {
  readonly cfg: Config;
  readonly db: Db;
  readonly upgrade: BalanceUpgradeHandle;
}

/**
 * What the caller must do with the upgrade request.
 *
 * `rejected` carries an actix `Error*`: write the plain `message` body with
 * `status` on the raw socket. These are NOT the AppError envelope.
 */
export type BalanceHandshakeResult =
  | { readonly kind: 'handled' }
  | { readonly kind: 'rejected'; readonly status: number; readonly message: string };

function reject(status: number, message: string): BalanceHandshakeResult {
  return { kind: 'rejected', status, message };
}

/** `web::Query::<HashMap<String, String>>::from_query` (`balance_ws.rs:30-31`). */
function parseBalanceQuery(query: string): Map<string, string> | null {
  const map = new Map<string, string>();
  if (query === '') return map;
  for (const segment of query.split('&')) {
    if (segment === '') continue;
    const eq = segment.indexOf('=');
    if (eq === -1) return null;
    const key = decodeQueryValue(segment.slice(0, eq));
    const value = decodeQueryValue(segment.slice(eq + 1));
    if (key === null || value === null) return null;
    map.set(key, value);
  }
  return map;
}

/** serde_urlencoded percent-decoding; `+` is NOT a space here. */
function decodeQueryValue(value: string): string | null {
  let out = '';
  let index = 0;
  while (index < value.length) {
    const char = value[index];
    if (char === '%') {
      const hex = value.slice(index + 1, index + 3);
      if (hex.length < 2 || !/^[0-9a-fA-F]{2}$/.test(hex)) return null;
      out += String.fromCharCode(parseInt(hex, 16));
      index += 3;
      continue;
    }
    out += char ?? '';
    index += 1;
  }
  return out;
}

/**
 * `balance_ws` (`balance_ws.rs:24-250`).
 *
 * Gate order, exactly as the Rust source:
 * query → token → decode → rate limits → product → aud binding → user lookup →
 * origin → global semaphore → upgrade.
 */
export async function balanceWs(
  req: BalanceHandshakeRequest,
  deps: BalanceDeps,
): Promise<BalanceHandshakeResult> {
  const { cfg, db, upgrade } = deps;

  // 1. Query params (`balance_ws.rs:30-31`).
  const q = parseBalanceQuery(req.query);
  if (q === null) return reject(400, 'bad query');

  // 2. Token: Authorization: Bearer first, else `?token=` only outside
  // production (`balance_ws.rs:33-38`). Query strings land in access logs.
  const header = req.headers.get('Authorization') ?? req.headers.get('authorization') ?? null;
  const bearer = header === null ? null : parseBearerToken(header);
  const token = bearer ?? (isProductionConfig(cfg) ? null : (q.get('token') ?? null));
  if (token === null) return reject(401, 'missing token');

  // 3. `decode_access` (`balance_ws.rs:41-42`).
  let claims: Claims;
  try {
    claims = decodeAccess(cfg, token);
  } catch {
    warn('balance WS token decode failed');
    return reject(401, 'invalid token');
  }

  // 4. Rate-limit balance WS handshakes per (user, ip) BEFORE any DB write
  // (`balance_ws.rs:44-53`).
  const ip = clientIp(req);
  if (
    !checkRateLimit(`${claims.sub}:${ip}`, 'ws-balance', BALANCE_USER_LIMIT, BALANCE_USER_WINDOW) ||
    !checkRateLimit(ip, 'ws-balance-ip', BALANCE_IP_LIMIT, BALANCE_IP_WINDOW)
  ) {
    return reject(429, 'too many balance connections');
  }

  // 5. Product: `?product=` / `?frontend_id=` when either parses, else the same
  // header+query walk every other route uses (`balance_ws.rs:55-59`).
  const productQuery = q.get('product') ?? q.get('frontend_id') ?? null;
  const product: ProductId =
    (productQuery === null ? null : parseProduct(productQuery)) ?? productFromRequest(req.headers, req.query);

  // 6. Same product binding + revocation as the realtime WS and REST middleware.
  // Require an explicit aud — an aud-less token must not reach any product's WS.
  if (claims.aud === undefined) {
    return reject(401, 'token missing product binding');
  }
  if (claims.aud !== productAsStr(product)) {
    return reject(401, 'token bound to another product');
  }

  // 7. Verify the user exists in the correct DB (`balance_ws.rs:70-97`).
  let user: Document | null = null;
  try {
    user = await balanceUsersStore(db, product).findOne(idFilter({ _id: claims.sub }));
  } catch (err) {
    error(`db error: ${String(err)}`);
    return reject(500, 'database error');
  }
  const userOk =
    user !== null && readBool(user, 'is_active', false) && (readNumber(user, 'token_version') ?? 0) === claims.ver;
  if (!userOk) {
    return reject(401, 'user not found for product');
  }

  // 8. Reject cross-origin WS upgrades (defense-in-depth; the desktop client
  // sends no Origin header and is allowed through) (`balance_ws.rs:99-103`).
  if (!wsOriginOk(req.headers.get('Origin') ?? null, cfg.publicBaseUrl, cfg.corsOrigins)) {
    return reject(403, 'cross-origin websocket rejected');
  }

  // 9. Bound long-lived balance sockets globally, not just by handshake rate
  // (`balance_ws.rs:105-110`). The permit is moved into the spawned task.
  if (!balanceSlots.tryAcquire()) {
    return reject(429, 'too many balance sockets');
  }

  // 10. Upgrade (`balance_ws.rs:112`).
  const socket = upgrade.accept();

  const userId = claims.sub;
  const productStr = productAsStr(product);
  const minCredits = cfg.minCreditsToStart;
  const expectedVer = claims.ver;
  const publicBaseUrl = cfg.publicBaseUrl;

  info(`balance WS connected user_id=${userId} product=${productStr}`);

  const runTask = async (): Promise<void> => {
    // The semaphore permit is released when this task exits for ANY reason.
    try {
      await runBalanceLoop(socket, {
        db,
        product,
        userId,
        productStr,
        minCredits,
        expectedVer,
        configRevision: configRevision(),
        publicBaseUrl,
      });
    } finally {
      balanceSlots.release();
    }
  };
  void runTask();

  return { kind: 'handled' };
}

interface TimerHandle {
  readonly promise: Promise<void>;
  cancel(): void;
}

/** `tokio::time::sleep_until` — a cancellable timer that fires at a deadline. */
function sleepUntil(deadlineMs: number): TimerHandle {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const promise = new Promise<void>((resolve) => {
    timer = setTimeout(resolve, Math.max(0, deadlineMs - Date.now()));
  });
  return {
    promise,
    cancel: () => {
      if (timer !== undefined) clearTimeout(timer);
    },
  };
}

interface BalanceLoopDeps {
  readonly db: Db;
  readonly product: ProductId;
  readonly userId: string;
  readonly productStr: string;
  readonly minCredits: number;
  readonly expectedVer: number;
  readonly configRevision: string;
  readonly publicBaseUrl: string;
}

/** One iteration outcome of the loop; `end` is the Rust `break`. */
type BalanceStep = 'continue' | 'end';

/**
 * The push loop (`balance_ws.rs:121-247`).
 *
 * A 10 s interval races the client read. `tokio::time::interval` completes its
 * first tick immediately, so the first balance_update is sent right after the
 * hello frame rather than 10 s later — that is the shipped behaviour.
 */
async function runBalanceLoop(socket: RealtimeSocket, deps: BalanceLoopDeps): Promise<void> {
  const { db, product, userId, productStr, minCredits, expectedVer, publicBaseUrl } = deps;
  let lastConfigRev = deps.configRevision;

  // First frame (`balance_ws.rs:124-139`). `config_revision` is captured once at
  // task start and every 3rd tick, never per message.
  await socket.sendText(
    JSON.stringify({
      type: 'hello',
      product: productStr,
      user_id: userId,
      config_revision: lastConfigRev,
      hint: BALANCE_HELLO_HINT,
      public_base_url: publicBaseUrl,
    }),
    BALANCE_WRITE_TIMEOUT_MS,
  );

  let tickCount = 0;
  let lastState: BalanceState | null = null;
  const loopState = { ended: false };

  /**
   * Read the flag through a function: the initializer would otherwise narrow
   * every later guard to its literal value, hiding the `end()` assignment.
   */
  const hasEnded = (): boolean => loopState.ended;

  const end = (): BalanceStep => {
    loopState.ended = true;
    return 'end';
  };

  /** The tick branch (`balance_ws.rs:148-218`). */
  const step = async (): Promise<BalanceStep> => {
    // 1. Reload the user from the product store; a missing user breaks the loop.
    const user = await loadBalanceUser(db, product, userId);
    if (user === null) return end();
    // 2. Identity change → close 1008 "session revoked" and break.
    if (!user.is_active || user.token_version !== expectedVer) {
      await socket.closeFrame(1008, 'session revoked');
      return end();
    }
    // 3. Compare the FULL visible state (`balance_ws.rs:166-169`).
    const total = user.total;
    const state: BalanceState = {
      total,
      credit_balance: user.credit_balance,
      plan: user.plan,
      token_version: user.token_version,
      is_active: user.is_active,
    };
    const changed = lastState === null || !sameBalanceState(lastState, state);
    if (changed) {
      lastState = state;
      const sent = await socket.sendText(
        JSON.stringify({
          type: 'balance_update',
          product: productStr,
          user_id: userId,
          credit_balance: user.credit_balance,
          bonus_balance: user.bonus_balance,
          total,
          credits: total,
          plan: user.plan,
        }),
        BALANCE_WRITE_TIMEOUT_MS,
      );
      if (!sent) return end();
    }
    // 4. Low-balance force disconnect (`balance_ws.rs:186-202`). `force_sent` is
    // dead code in Rust — the "send once" contract is satisfied only because
    // this branch closes the socket and breaks, so the port does the same.
    if (total < minCredits) {
      await socket.sendText(
        JSON.stringify({
          type: 'force_disconnect',
          product: productStr,
          user_id: userId,
          reason: BALANCE_FORCE_REASON,
        }),
        BALANCE_WRITE_TIMEOUT_MS,
      );
      await socket.closeFrame(1000, BALANCE_FORCE_REASON);
      return end();
    }
    // 5. Every 3rd tick, notify only on an ACTUAL revision change.
    tickCount += 1;
    if (tickCount % BALANCE_CONFIG_EVERY === 0) {
      const rev = configRevision();
      if (rev !== lastConfigRev) {
        lastConfigRev = rev;
        await socket.sendText(
          JSON.stringify({
            type: 'config_update',
            product: productStr,
            user_id: userId,
            config_revision: rev,
            action: BALANCE_CONFIG_ACTION,
          }),
          BALANCE_WRITE_TIMEOUT_MS,
        );
      }
    }
    return 'continue';
  };

  /** The read branch (`balance_ws.rs:225-243`), bounded by 120 s of silence. */
  const handleFrame = async (frame: ClientFrame | null): Promise<BalanceStep> => {
    if (frame === null) return end();
    switch (frame.kind) {
      case 'close':
        return end();
      case 'ping':
        await socket.pong(frame.payload, BALANCE_WRITE_TIMEOUT_MS);
        return 'continue';
      case 'pong':
        return 'continue';
      case 'text':
        // Client ping as JSON: a plain substring test, not a JSON parse.
        if (frame.data.includes('ping')) {
          await socket.sendText(
            JSON.stringify({ type: 'pong', product: productStr, user_id: userId }),
            BALANCE_WRITE_TIMEOUT_MS,
          );
        }
        return 'continue';
      default:
        return 'continue';
    }
  };

  // `tokio::time::interval` completes its first tick immediately, then every
  // 10 s; the deadline is advanced AFTER the immediate first tick so the loop
  // cannot spin on an already-expired timer.
  let nextTickAt = Date.now();
  for (;;) {
    if (hasEnded()) return;
    if ((await step()) === 'end') return;
    if (hasEnded()) return;

    const dueAt = nextTickAt;
    nextTickAt = Math.max(nextTickAt, Date.now()) + BALANCE_TICK_MS;
    const tick = sleepUntil(dueAt);
    const frame = socket.nextFrame();
    const silence = sleepUntil(Date.now() + BALANCE_SILENCE_TIMEOUT_MS);
    const outcome = await Promise.race([
      tick.promise.then(() => ({ kind: 'tick' as const })),
      silence.promise.then(() => ({ kind: 'silence' as const })),
      frame.then((value) => { return { kind: 'frame' as const, value }; }),
    ]);
    tick.cancel();
    silence.cancel();
    if (outcome.kind === 'tick') {
      // The frame that raced this tick is still in flight: put it back.
      void frame.then((value) => {
        if (value !== null) socket.requeueFrame(value);
      });
      continue;
    }
    if (outcome.kind === 'silence') {
      // A peer that vanished without a TCP FIN is only detected by the kernel
      // after ~15 min, leaking a task plus a Mongo read every 10 s.
      info(`balance WS silence timeout user_id=${userId}`);
      return;
    }
    if ((await handleFrame(outcome.value)) === 'end') return;
  }
}

/** Adapter so the route/upgrade layer can hand a raw `ws` socket to `balanceWs`. */
export function balanceSocketFromWebSocket(socket: WebSocket): RealtimeSocket {
  return realtimeSocketFromWebSocket(socket);
}
