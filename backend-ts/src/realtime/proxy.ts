/**
 * Decart realtime signaling proxy.
 *
 * Port of `backend/src/realtime/proxy.rs` (3292 lines).
 *
 * `GET WS /api/v1/realtime?model=...&tier=...` proxies WebRTC *signaling*
 * (offer / ice-candidate / prompt / set_image) to the Decart upstream at
 * `wss://api3.decart.ai/v1/stream`. **MEDIA NEVER PASSES THROUGH THIS PROCESS** —
 * the SDP answer and the ICE candidates are relayed, the RTP streams are not.
 *
 * ## Module boundary
 *
 * `realtime/proxy.rs` calls into `routes/streaming.rs` (slot claim, stop
 * barriers, revocation lookups) and `services/{streaming,billing}.rs` (operator
 * kill switch, platform wallet). Those primitives are ported once in
 * `src/routes/streaming.ts` and `src/services/streaming.ts` and imported here, so
 * there is exactly one implementation of each — the same split the Rust module
 * graph has. This file owns only what `realtime/proxy.rs` itself owns: the
 * handshake gates, the signaling relay, the billing *commit* points, the
 * teardown ordering and the `ProxyTasks` registry.
 *
 * ## Node/`ws` boundaries (streaming.md §14)
 *
 * - There is no `actix_ws`, so `realtimeWs` is handed a **deferred**
 *   `upgrade.accept()` and invokes it at the exact position of
 *   `actix_ws::handle` (`proxy.rs:499`): after the origin gate, the operator
 *   kill switch and the IP rate limit. Rejections before that point stay plain
 *   HTTP responses on the upgrade request, and no Mongo write happens.
 * - The frame cap is `ws`'s `maxPayload` (= `cfg.max_body_bytes`), and the
 *   per-direction `ByteBudget` (`4 * max_body_bytes` each way, `proxy.rs:1266`)
 *   is ported explicitly because `ws` has no send-side budget.
 * - The `select!` in `run_proxy` (`proxy.rs:1798-1806`) is biased and rebuilt
 *   from six interruptible branches; losing branches are disposed, which is what
 *   `select!` dropping them does.
 * - `close()` reasons are truncated to 123 **UTF-8 bytes** on a UTF-8 boundary
 *   (§14.2); `ws` throws on an over-long reason and the close frame is lost.
 * ## Exports (`realtime/mod.rs`)
 *
 * `pub use proxy::{claim_livekit_handshake, note_upstream_generation,
 * realtime_ws, ProxyTasks}` — plus, for the route/upgrade layer that has no
 * actix, the socket abstraction, the frame types and the `ws` adapter.
 *
 * ### How the WS upgrade is expressed in this codebase
 *
 * `src/lib/http.ts` is an HTTP handler contract (`Handler`), and a WebSocket
 * upgrade is not an HTTP response. So this module takes the transport in as a
 * parameter: the upgrade listener (`server.on('upgrade')`, owned by
 * `impl-platform`) calls `upgrade.accept()` **only after** every gate has passed
 * and hands the resulting socket in:
 *
 * ```ts
 * const result = await realtimeWs(
 *   { headers: nodeHeaders(req), query: req.url?.slice(1) ?? '', path: req.url ?? '/', peerAddress: req.socket.remoteAddress ?? null },
 *   { cfg, db, tasks: proxyTasks, upgrade: { accept: () => realtimeSocketFromWebSocket(new WebSocket(...)) } },
 * );
 * // result.kind === 'rejected' → write `status` + `message` on the raw socket
 * // result.kind === 'handled'  → answer Sec-WebSocket-Protocol with result.subprotocol
 * ```
 * */

import { Double } from 'mongodb';

import WebSocket from 'ws';

import type { Config } from '../lib/config.js';
import { isProductionConfig, resolveModel } from '../lib/config.js';
import { hashToken, instanceId, newId } from '../lib/crypto.js';
import {
  users as usersPrimary,
  usersSecondary as usersSecondaryPrimary,
  type AnyCollection,
  type Db,
} from '../lib/db.js';
import { idFilter, readBool, readNumber, readString, type Document, type DocumentRow } from '../lib/document.js';
import { fromMongoError, isAppError } from '../lib/errors.js';
import { debug, error, info, warn } from '../lib/logger.js';
import { clientIp, wsOriginOk, type ForwardedRequest } from '../lib/net.js';
import { parseBearerToken } from '../auth/middleware.js';
import { hdEntitled as hdEntitledFor, totalCredits, userFromDocument, type User, type UserDocument } from '../models/user.js';
import { decodeAccess, type Claims } from '../auth/jwt.js';
import { productAsStr, productFromRequest, type ProductId } from '../lib/product.js';
import { parseJsonStrict } from '../lib/json.js';
import { checkRateLimit } from '../lib/ratelimit.js';
import { streamingDisabledByOperator } from '../services/streaming.js';
import type * as StreamingModule from '../routes/streaming.js';

/**
 * The session state machine (`routes/streaming.rs`) is reached through a LAZY
 * import, and that is deliberate:
 *
 * `routes/streaming.ts` imports the proxy registry from `./realtime.js`, and
 * `routes/realtime.ts:69` instantiates `ProxyTasks` — which this module exports
 * — at module scope. A static import here closes that cycle, and ESM then
 * evaluates whichever of the two bodies runs first: with this module as the
 * entry (a unit test, or any module that imports it before the route module)
 * `new ProxyTasks()` throws `Cannot access 'ProxyTasks' before initialization`.
 *
 * Everything this module needs from the state machine is reached per request,
 * so the one-time dynamic import never lands on a hot path. The clean fix is for
 * `routes/streaming.ts:75` to import the registry from `../realtime/proxy.js`
 * instead of `./realtime.js`; when that lands this indirection can collapse.
 */
let streamingModule: Promise<typeof StreamingModule> | undefined;

function streaming(): Promise<typeof StreamingModule> {
  streamingModule ??= import('../routes/streaming.js');
  return streamingModule;
}

// ── Constants, in Rust declaration order ────────────────────────────────────

/** `CLIENT_WRITE_TIMEOUT` (`proxy.rs:135`). */
const CLIENT_WRITE_TIMEOUT_MS = 2_000;
/** `CLIENT_CLOSE_TIMEOUT` (`proxy.rs:136`). */
const CLIENT_CLOSE_TIMEOUT_MS = 250;
/** `CLIENT_DRAIN_TIMEOUT` (`proxy.rs:137`). */
const CLIENT_DRAIN_TIMEOUT_MS = 500;
/** `CLIENT_PING_INTERVAL` (`proxy.rs:157`). */
const CLIENT_PING_INTERVAL_MS = 30_000;
/** `CLIENT_SILENCE_TIMEOUT` (`proxy.rs:158`). */
const CLIENT_SILENCE_TIMEOUT_MS = 90_000;

/** Originated ping payload: the literal bytes `livemorph-rtc` (`proxy.rs:1310`). */
const CLIENT_PING_PAYLOAD = new Uint8Array(Buffer.from('livemorph-rtc', 'utf8'));

/** `MAX_PENDING_PROMPT_ACKS` (`proxy.rs:196`). */
const MAX_PENDING_PROMPT_ACKS = 256;
/** `MAX_PROXY_SESSIONS` (`proxy.rs:1037`). */
const MAX_PROXY_SESSIONS = 1024;
/** mpsc channel capacity for each direction (`proxy.rs:1268-1269`). */
const CHANNEL_CAPACITY = 256;
/** Upstream connect bound (`proxy.rs:1243`). */
const UPSTREAM_CONNECT_TIMEOUT_MS = 15_000;
/** Upstream per-write bound (`proxy.rs:1280`). */
const UPSTREAM_WRITE_TIMEOUT_MS = 10_000;
/** Signaling forward bound (`proxy.rs:1415`, `:1429`). */
const SIGNALING_FORWARD_TIMEOUT_MS = 5_000;
/** Client channel send bound, upstream → client (`proxy.rs:1732`). */
const CLIENT_CHANNEL_SEND_TIMEOUT_MS = 10_000;
/** Billing terminal-error send bound (`proxy.rs:1640`). */
const BILLING_ERROR_SEND_TIMEOUT_MS = 2_000;
/** Activity-touch throttle (`proxy.rs:1331`, `:1500`). */
const ACTIVITY_TOUCH_THROTTLE_MS = 1_000;
/** Revocation poll interval (`proxy.rs:1758`). */
const REVOCATION_INTERVAL_MS = 1_000;
/** Identity revalidation cadence (`proxy.rs:1772`). */
const REVOCATION_IDENTITY_EVERY = 10;
/** Prompt char cap (`proxy.rs:1374`) — characters, not bytes (§14.11). */
const PROMPT_CHAR_CAP = 4000;
/** Slot reclaim retries (`proxy.rs:788`). */
const SLOT_RECLAIM_ATTEMPTS = 5;
/** Slot reclaim backoff base (`proxy.rs:803`). */
const SLOT_RECLAIM_BACKOFF_MS = 50;
/** Slot release retries (`proxy.rs:2471`). */
/** Slot release backoff base (`proxy.rs:2482`). */
/** Refund attempts (`proxy.rs:2336`). */
/** Refund backoff base (`proxy.rs:2363`). */
/** `billed_charges` / `refunded_charges` / `charge_operations` cap (`proxy.rs:2093`). */
/** Recent-intent fallback window (`proxy.rs:639`). */
const RECENT_INTENT_WINDOW_MS = 60_000;
/** Subprotocol credential byte cap (`proxy.rs:441`). */
const SUBPROTOCOL_CREDENTIAL_CAP = 512;
/** `REVOCATION_LOOKUP_ATTEMPTS` (`streaming.rs:226`). */
/** `REVOCATION_LOOKUP_TIMEOUT` (`streaming.rs:227`). */
// ── Small utilities ─────────────────────────────────────────────────────────

/** `Value` in Rust: a parsed JSON object. Index signatures read via `obj[key]`. */
export type JsonObject = Record<string, unknown>;

/** `str::len()` on a WS text frame is UTF-8 bytes (`proxy.rs:1347`), not chars. */
export function byteLength(text: string): number {
  return Buffer.byteLength(text, 'utf8');
}

/** `[...str].len()`, i.e. Rust's `chars().count()` (§14.11). */
export function charCount(text: string): number {
  // Rust's `chars().count()` counts Unicode scalar values; `Array.from` walks
  // the same code points that `str.length` (UTF-16 units) does not (§14.11).
  return Array.from(text).length;
}

/**
 * `urlencoding::encode` — every byte except ASCII letters, digits and `-_.~` is
 * percent-encoded. `encodeURIComponent` also leaves `!*'()` alone, which is not
 * what the Rust crate does (`proxy.rs:1224-1225`).
 */
function encodeUrlComponent(value: string): string {
  const bytes = Buffer.from(value, 'utf8');
  let out = '';
  for (const byte of bytes) {
    const isUnreserved =
      (byte >= 0x41 && byte <= 0x5a) ||
      (byte >= 0x61 && byte <= 0x7a) ||
      (byte >= 0x30 && byte <= 0x39) ||
      byte === 0x2d ||
      byte === 0x5f ||
      byte === 0x2e ||
      byte === 0x7e;
    if (isUnreserved) {
      out += String.fromCharCode(byte);
    } else {
      out += `%${byte.toString(16).toUpperCase().padStart(2, '0')}`;
    }
  }
  return out;
}

/** `v.get("type").and_then(|x| x.as_str()).unwrap_or("")` (`proxy.rs:1368`). */
function jsonType(value: unknown): string {
  if (typeof value !== 'object' || value === null) return '';
  const field = (value as JsonObject)['type'];
  return typeof field === 'string' ? field : '';
}

/** `v.get("prompt").and_then(|x| x.as_str())` (`proxy.rs:1354`, `:1392`). */
function jsonPrompt(value: unknown): string | null {
  if (typeof value !== 'object' || value === null) return null;
  const field = (value as JsonObject)['prompt'];
  return typeof field === 'string' ? field : null;
}

/** `v.get("seconds").and_then(|x| x.as_f64())` (`proxy.rs:1572`). */
function jsonSeconds(value: unknown): number | null {
  if (typeof value !== 'object' || value === null) return null;
  const field = (value as JsonObject)['seconds'];
  return typeof field === 'number' && Number.isFinite(field) ? field : null;
}

/** `v.get("session_id").or(v.get("room_name"))` as a string (`proxy.rs:1526-1529`). */
function jsonSessionOrRoom(value: unknown): string | null {
  if (typeof value !== 'object' || value === null) return null;
  const sessionId = (value as JsonObject)['session_id'];
  if (typeof sessionId === 'string' && sessionId !== '') return sessionId;
  const roomName = (value as JsonObject)['room_name'];
  return typeof roomName === 'string' && roomName !== '' ? roomName : null;
}

/** Serde JSON object built by hand: `json!({ "type": ..., ... })`. */
function jsonText(body: JsonObject): string {
  return JSON.stringify(body);
}

interface Deferred<T> {
  readonly promise: Promise<T>;
  resolve(value: T): void;
}

function createDeferred<T>(): Deferred<T> {
  let resolve: (value: T) => void = () => undefined;
  const promise = new Promise<T>((innerResolve) => {
    resolve = innerResolve;
  });
  return { promise, resolve };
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

/** `tokio::time::timeout(d, fut)` — resolves `null` when the bound elapses. */
async function withTimeout<T>(timeoutMs: number, work: Promise<T>): Promise<T | null> {
  const timer = sleepUntil(Date.now() + timeoutMs);
  try {
    return await Promise.race([work, timer.promise.then(() => null)]);
  } finally {
    timer.cancel();
  }
}

/** Bounded delay used for every Rust `tokio::time::sleep` backoff (§14.9). */
function sleep(ms: number): Promise<void> {
  return sleepUntil(Date.now() + ms).promise;
}

/**
 * `byteLength`-safe close reason. `ws` throws on a reason longer than 123 bytes,
 * which would drop the close frame entirely and leave the socket to be reaped
 * by the 90 s silence timer instead of the 250 ms bound (§14.2).
 */
export function truncateCloseReason(reason: string): string {
  const limit = 123;
  if (Buffer.byteLength(reason, 'utf8') <= limit) return reason;
  let out = '';
  let used = 0;
  for (const char of reason) {
    const charBytes = Buffer.byteLength(char, 'utf8');
    if (used + charBytes > limit) break;
    out += char;
    used += charBytes;
  }
  return out;
}

// ── ByteBudget (`proxy.rs:32-118`) ──────────────────────────────────────────

/**
 * CAS-bounded byte counter shared by a channel and its writers.
 *
 * `reserve` rejects an overflow or a `> cap` sum; `try_send_text` refunds a
 * failed `try_send`; `send_text` holds a reservation that is refunded unless the
 * enqueue committed; `recv`/`try_recv` subtract the received length.
 */
export class ByteBudget {
  private used = 0;

  constructor(private readonly cap: number) {}

  reserve(bytes: number): boolean {
    let current = this.used;
    for (;;) {
      const next = current + bytes;
      // `checked_add`: an overflow is a rejection, never a wrap.
      if (!Number.isSafeInteger(next) || next > this.cap) return false;
      // Node's single-threaded event loop cannot interleave another `reserve`
      // between the read and the write, so the CAS loop in Rust reduces to this
      // check-and-set (`proxy.rs:46-65`).
      if (current === this.used) {
        this.used = next;
        return true;
      }
      current = this.used;
    }
  }

  /** `fetch_sub` — the counterpart of every refund in `BudgetReservation::drop`. */
  release(bytes: number): void {
    this.used -= bytes;
  }

  get usedBytes(): number {
    return this.used;
  }
}

// ── mpsc channel + budget (`proxy.rs:1268-1269`) ────────────────────────────

/**
 * An interruptible `mpsc::channel::<String>` paired with its `ByteBudget`.
 *
 * `dispose()` resolves every pending `recv`/`send` waiter with the Rust
 * equivalent of a closed channel: `recv_text` returning `None`. That is what
 * makes the six `run_proxy` branches cancellable the way `select!` drops them.
 */
export class SignalingChannel {
  private readonly queue: string[] = [];
  private readonly receiverWaiters: Deferred<string | null>[] = [];
  private readonly roomWaiters: Deferred<boolean>[] = [];
  private disposed = false;

  readonly budget: ByteBudget;

  constructor(private readonly capacity: number, capBytes: number) {
    this.budget = new ByteBudget(capBytes);
  }

  /** `ByteBudget::try_send_text` (`proxy.rs:67-80`). */
  trySend(text: string): boolean {
    if (this.disposed) return false;
    const bytes = byteLength(text);
    if (!this.budget.reserve(bytes)) return false;
    if (this.queue.length >= this.capacity) {
      this.budget.release(bytes);
      return false;
    }
    this.push(text);
    return true;
  }

  /** `ByteBudget::send_text` (`proxy.rs:82-103`) — awaits capacity. */
  async send(text: string): Promise<boolean> {
    const bytes = byteLength(text);
    if (!this.budget.reserve(bytes)) return false;
    let committed = false;
    try {
      while (this.queue.length >= this.capacity) {
        if (this.disposed) return false;
        const room = await this.awaitRoom();
        if (!room) return false;
      }
      this.push(text);
      committed = true;
      return true;
    } finally {
      // `BudgetReservation::drop` (`proxy.rs:21-30`): an unsuccessful send
      // always returns its bytes, because select! drops the losing send future.
      if (!committed) this.budget.release(bytes);
    }
  }

  /** `ByteBudget::recv_text` (`proxy.rs:105-110`). */
  async recv(): Promise<string | null> {
    for (;;) {
      const text = this.queue.shift();
      if (text !== undefined) {
        this.budget.release(byteLength(text));
        this.signalRoom();
        return text;
      }
      if (this.disposed) return null;
      const next = await this.awaitItem();
      if (next !== null) return next;
    }
  }

  /** `ByteBudget::try_recv_text` (`proxy.rs:112-117`). */
  tryRecv(): string | null {
    const text = this.queue.shift();
    if (text === undefined) return null;
    this.budget.release(byteLength(text));
    this.signalRoom();
    return text;
  }

  /** Dropping the receiver side releases every waiter, as a closed `mpsc` does. */
  dispose(): void {
    if (this.disposed) return;
    this.disposed = true;
    while (this.receiverWaiters.length > 0) {
      this.receiverWaiters.shift()?.resolve(null);
    }
    while (this.roomWaiters.length > 0) {
      this.roomWaiters.shift()?.resolve(false);
    }
  }

  private push(text: string): void {
    const receiver = this.receiverWaiters.shift();
    if (receiver !== undefined) {
      // Hand the item straight to the waiting receiver, exactly as `mpsc` does.
      receiver.resolve(text);
      this.budget.release(byteLength(text));
      this.signalRoom();
      return;
    }
    this.queue.push(text);
  }

  private async awaitItem(): Promise<string | null> {
    const waiter = createDeferred<string | null>();
    this.receiverWaiters.push(waiter);
    return waiter.promise;
  }

  private async awaitRoom(): Promise<boolean> {
    const waiter = createDeferred<boolean>();
    this.roomWaiters.push(waiter);
    return waiter.promise;
  }

  private signalRoom(): void {
    if (this.disposed) return;
    if (this.queue.length >= this.capacity) return;
    this.roomWaiters.shift()?.resolve(true);
  }
}

// ── Interruptible frame source (`futures_util::StreamExt::next`) ────────────

/**
 * A frame queue whose `next()` is cancellable: `dispose()` resolves every
 * pending waiter with `null`, which is what `StreamExt::next` returning `None`
 * means. `requeue` puts a frame back at the front so a `select!` branch that
 * lost to a due ping does not swallow a frame that arrived a moment later.
 */
class FrameQueue<T> {
  private readonly queue: T[] = [];
  private readonly waiters: Deferred<T | null>[] = [];
  private closed = false;

  push(item: T): void {
    if (this.closed) return;
    const waiter = this.waiters.shift();
    if (waiter !== undefined) {
      waiter.resolve(item);
      return;
    }
    this.queue.push(item);
  }

  requeueFrame(item: T): void {
    if (this.closed) return;
    const waiter = this.waiters.shift();
    if (waiter !== undefined) {
      // The frame returns to the head of the line, never behind a newer one.
      waiter.resolve(item);
      return;
    }
    this.queue.unshift(item);
  }

  nextFrame(): Promise<T | null> {
    const item = this.queue.shift();
    if (item !== undefined) return Promise.resolve(item);
    if (this.closed) return Promise.resolve(null);
    const waiter = createDeferred<T | null>();
    this.waiters.push(waiter);
    return waiter.promise;
  }

  dispose(): void {
    if (this.closed) return;
    this.closed = true;
    while (this.waiters.length > 0) {
      this.waiters.shift()?.resolve(null);
    }
  }
}

// ── ClientControlLiveness (`proxy.rs:163-187`) ──────────────────────────────

/**
 * Native Decart 0.3.3 does not originate transport heartbeats, so the backend
 * schedules its own bounded pings while EVERY inbound frame — including the
 * corresponding pong — advances the silence deadline (`proxy.rs:160-162`).
 */
class ClientControlLiveness {
  private lastActivityMs: number;
  private nextPingMs: number;

  constructor(nowMs: number) {
    this.lastActivityMs = nowMs;
    this.nextPingMs = nowMs + CLIENT_PING_INTERVAL_MS;
  }

  frameReceived(nowMs: number): void {
    this.lastActivityMs = nowMs;
  }

  pingSent(nowMs: number): void {
    this.nextPingMs = nowMs + CLIENT_PING_INTERVAL_MS;
  }

  silenceDeadline(): number {
    return this.lastActivityMs + CLIENT_SILENCE_TIMEOUT_MS;
  }

  get nextPing(): number {
    return this.nextPingMs;
  }
}

// ── PromptAckCorrelator (`proxy.rs:190-242`) ────────────────────────────────

/**
 * Decart 0.3.3 `sendPrompt` matches `PromptAck && ack.prompt == text`. Provider
 * ACKs may omit that field, so a prompt is correlated with the accepted client
 * command before either a success or a validation error is forwarded.
 *
 * The Rust `Mutex` has no analogue in Node's single-threaded event loop, so the
 * plain array is the exact equivalent (the poisoning recovery in Rust is a
 * no-op-safe path, not a behaviour).
 */
export class PromptAckCorrelator {
  private readonly pending: string[] = [];

  /** `track` — appends, rejecting at `MAX_PENDING_PROMPT_ACKS`. */
  track(prompt: string): boolean {
    if (this.pending.length >= MAX_PENDING_PROMPT_ACKS) return false;
    this.pending.push(prompt);
    return true;
  }

  /**
   * `correlate` — rewrites only `type == "prompt_ack"`. A supplied `prompt` that
   * matches a pending entry consumes it and returns `false`; a missing `prompt`
   * pops the front and inserts it, returning `true`.
   */
  correlate(ack: JsonObject): boolean {
    if (jsonType(ack) !== 'prompt_ack') return false;
    const supplied = jsonPrompt(ack);
    if (supplied !== null) {
      const position = this.pending.indexOf(supplied);
      if (position !== -1) this.pending.splice(position, 1);
      return false;
    }
    if (this.pending.length === 0) return false;
    const prompt = this.pending.shift();
    if (prompt === undefined) return false;
    ack['prompt'] = prompt;
    return true;
  }

  /** Test-only inspection of the deque depth. */
  get pendingCount(): number {
    return this.pending.length;
  }
}

/**
 * `nonfatal_validation_event` (`proxy.rs:244-264`).
 *
 * Decart 0.3.3 treats every `type:error` as a terminal WEBRTC_SERVER_ERROR, so
 * command validation answers on the ack channel the pinned SDK already
 * understands. The key sets below are the literal `json!` bodies — `prompt` is
 * inserted only for `type == "prompt"` and only when the prompt was supplied.
 */
export function nonfatalValidationEvent(
  messageType: string | null,
  prompt: string | null,
  code: string,
): JsonObject {
  let event: JsonObject;
  if (messageType === 'prompt') {
    event = { type: 'prompt_ack', success: false, error: code };
  } else if (messageType === 'set_image') {
    event = { type: 'set_image_ack', success: false, error: code };
  } else {
    event = { type: 'validation_ack', success: false, error: code };
  }
  if (messageType === 'prompt' && prompt !== null) {
    event['prompt'] = prompt;
  }
  return event;
}

// ── next_client_frame (`proxy.rs:266-296`) ──────────────────────────────────

/** The two things `next_client_frame` races a frame against. */
/**
 * The inbound half of both client sockets: `stream.next()` plus the requeue a
 * losing `select!` branch needs. `RealtimeSocket` satisfies it structurally.
 */
interface FrameSource<T> {
  nextFrame(): Promise<T | null>;
  requeueFrame(item: T): void;
}

/**
 * Biased `select!` over the inbound stream, the due-ping timer and the silence
 * deadline:
 *
 * ```text
 * biased;
 * frame   = stream.next()  => { liveness.frame_received(now); return frame }
 * _       = ping           => { if !send_ping().await { return None } ; ping_sent }
 * _       = silence        => return None
 * ```
 *
 * A frame always wins over a ping that is due in the same tick, and any inbound
 * frame — including the pong to a ping we originated — resets the silence clock.
 * A frame that arrives while the ping branch is being serviced is re-queued at
 * the front of the source so it cannot be swallowed.
 */
async function nextClientFrame<T>(
  source: FrameSource<T>,
  liveness: ClientControlLiveness,
  sendPing: () => Promise<boolean>,
): Promise<T | null> {
  for (;;) {
    const silence = sleepUntil(liveness.silenceDeadline());
    const ping = sleepUntil(liveness.nextPing);
    const framePromise = source.nextFrame();
    try {
      const outcome = await Promise.race([
        framePromise.then((frame) => ({ kind: 'frame' as const, frame })),
        ping.promise.then(() => ({ kind: 'ping' as const, frame: null as T | null })),
        silence.promise.then(() => ({ kind: 'silence' as const, frame: null as T | null })),
      ]);
      if (outcome.kind === 'frame') {
        liveness.frameReceived(Date.now());
        return outcome.frame;
      }
      if (outcome.kind === 'ping') {
        // A failed control ping is terminal immediately — it never waits out
        // the silence deadline (`proxy.rs:288-290`).
        if (!(await sendPing())) return null;
        liveness.pingSent(Date.now());
        // The frame that raced this ping is still in flight: put it back.
        void framePromise.then((frame) => {
          if (frame !== null) source.requeueFrame(frame);
        });
        continue;
      }
      return null;
    } finally {
      silence.cancel();
      ping.cancel();
    }
  }
}

// ── Stop channel (`tokio::sync::watch<bool>`) ───────────────────────────────

/**
 * The control channel of one proxy session.
 *
 * Rust hands `watch::channel(false)` a sender into the registry and keeps a
 * second clone alive inside the spawned task (`proxy.rs:916`, `:959`). A
 * dropped sender is a stop request — the comment at `proxy.rs:1195-1196` calls
 * this fail-closed-on-drop — so the sender count is modelled explicitly.
 */
export class StopChannel {
  private stopped = false;
  private senders = 2;
  private readonly waiters: Deferred<undefined>[] = [];

  get isStopped(): boolean {
    return this.stopped;
  }

  /** `stop.send(true)` (`proxy.rs:1077`, `:1104`). */
  signal(): void {
    if (this.stopped) return;
    this.stopped = true;
    this.flush();
  }

  /** One of the two senders was dropped. */
  releaseSender(): void {
    this.senders -= 1;
    if (this.senders <= 0) {
      // Fail closed rather than leave an orphaned billable upstream session.
      if (!this.stopped) {
        this.stopped = true;
        this.flush();
      }
    }
  }

  /** `wait_for_stop` (`proxy.rs:1186-1197`). */
  wait(): Promise<undefined> {
    if (this.stopped) return Promise.resolve(undefined);
    const waiter = createDeferred<undefined>();
    this.waiters.push(waiter);
    return waiter.promise;
  }

  private flush(): void {
    while (this.waiters.length > 0) {
      this.waiters.shift()?.resolve(undefined);
    }
  }
}

// ── Socket abstractions ────────────────────────────────────────────────────

/** `actix_ws::AggregatedMessage`, the frames the client loop matches on. */
export type ClientFrame =
  | { readonly kind: 'text'; readonly data: string }
  | { readonly kind: 'ping'; readonly payload: Uint8Array }
  | { readonly kind: 'pong' }
  | { readonly kind: 'close'; readonly code: number; readonly reason: string }
  | { readonly kind: 'error'; readonly error: unknown }
  /** Binary frames are read as activity but not otherwise handled (`proxy.rs:1477`). */
  | { readonly kind: 'ignored' };

/** The sink half of `actix_ws::Session` plus its message stream. */
export interface RealtimeSocket {
  /** `client_text(client, text, wait)` (`proxy.rs:139-141`). */
  sendText(text: string, timeoutMs: number): Promise<boolean>;
  /** `client_ping` (`proxy.rs:150-155`). */
  ping(payload: Uint8Array, timeoutMs: number): Promise<boolean>;
  /** `client_pong` (`proxy.rs:143-148`). */
  pong(payload: Uint8Array, timeoutMs: number): Promise<boolean>;
  /**
   * `timeout(CLIENT_CLOSE_TIMEOUT, session.close(Some(CloseReason …)))`
   * (`proxy.rs:1079-1086`). The reason is truncated to 123 UTF-8 bytes (§14.2)
   * and the bound is real: `ws.close()` only queues the frame, so the promise
   * settles when the closing handshake completes or the bound elapses.
   */
  closeFrame(code: number, reason: string): Promise<void>;
  /** `stream.next()` (`proxy.rs:283`). */
  nextFrame(): Promise<ClientFrame | null>;
  /** Re-queue a frame a losing `select!` branch still holds. */
  requeueFrame(frame: ClientFrame): void;
  /** End frame delivery; every pending `nextFrame` resolves `null`. */
  dispose(): void;
}

/** `tungstenite::Message` as the upstream loop reads it (`proxy.rs:1512`). */
export type UpstreamMessage =
  | { readonly kind: 'text'; readonly data: string }
  | { readonly kind: 'close' }
  | { readonly kind: 'ignored' };

/** The upstream half of `run_proxy`'s split socket. */
export interface UpstreamSocket {
  /** `up_write.send(WsMessage::Text(...))` bounded by the caller. */
  sendText(text: string, timeoutMs: number): Promise<boolean>;
  /** `up_read.next()` (`proxy.rs:1499`). */
  nextMessage(): Promise<UpstreamMessage | null>;
  /** Stop message delivery and end the socket. */
  dispose(): void;
}

/** Raised inside `run_proxy` when the stop branch wins; maps to `return Ok(())`. */
class ProxyStopRequested extends Error {}

/** `connect_async` timed out: `io::ErrorKind::TimedOut` (`proxy.rs:1247-1251`). */
class UpstreamConnectTimedOut extends Error {}

/** The query-stripped upstream URL used for every log line (`proxy.rs:1229-1233`). */
function upstreamLogUrl(url: string): string {
  const split = url.split('?');
  return split[0] ?? url;
}

/**
 * `ws` reports a successful write with `callback(undefined)` on some paths and
 * `callback(null)` on others, so "an error occurred" needs both checks.
 */
function writeFailed(error: Error | null | undefined): boolean {
  return error !== undefined && error !== null;
}

/** Convert a `ws` write callback into a bounded `Result` (`proxy.rs:139-155`). */
function boundedWrite(work: (onDone: (failed: boolean) => void) => void, timeoutMs: number): Promise<boolean> {
  return new Promise<boolean>((resolve) => {
    let settled = false;
    const timer = setTimeout(() => {
      if (settled) return;
      settled = true;
      resolve(false);
    }, timeoutMs);
    work((failed) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      resolve(!failed);
    });
  });
}

/**
 * `ws.WebSocket` → `RealtimeSocket`.
 *
 * The route/upgrade layer constructs the socket. Two options matter for parity:
 *   - `maxPayload: cfg.max_body_bytes` replaces actix's
 *     `max_frame_size(...).aggregate_continuations().max_continuation_size(...)`
 *     (`proxy.rs:902-906`); `ws`'s cap covers the reassembled message, which is
 *     the composite behaviour (§14.3).
 *   - `autoPong: false` so the proxy's explicit `client_pong`
 *     (`proxy.rs:1471-1475`) is the only pong, matching actix-ws. With `ws`'s
 *     default `autoPong: true` a client ping produces two pongs.
 */
class WebSocketRealtimeSocket implements RealtimeSocket {
  private readonly frames = new FrameQueue<ClientFrame>();
  private disposed = false;

  constructor(private readonly socket: WebSocket) {
    socket.on('message', (data: unknown, isBinary: boolean) => {
      if (this.disposed) return;
      if (isBinary) {
        this.frames.push({ kind: 'ignored' });
        return;
      }
      this.frames.push({ kind: 'text', data: String(data) });
    });
    socket.on('ping', (payload: Uint8Array) => {
      if (this.disposed) return;
      this.frames.push({ kind: 'ping', payload });
    });
    socket.on('pong', () => {
      if (this.disposed) return;
      this.frames.push({ kind: 'pong' });
    });
    socket.on('close', (code: number, reason: Buffer) => {
      if (this.disposed) return;
      this.frames.push({ kind: 'close', code, reason: reason.toString() });
    });
    socket.on('error', (error: unknown) => {
      if (this.disposed) return;
      this.frames.push({ kind: 'error', error });
    });
  }

  sendText(text: string, timeoutMs: number): Promise<boolean> {
    return boundedWrite(
      (done) => {
        this.socket.send(text, (err?: Error) => {
          done(writeFailed(err));
        });
      },
      timeoutMs,
    );
  }

  ping(payload: Uint8Array, timeoutMs: number): Promise<boolean> {
    return boundedWrite(
      (done) => {
        this.socket.ping(payload, undefined, (err?: Error) => {
          done(writeFailed(err));
        });
      },
      timeoutMs,
    );
  }

  pong(payload: Uint8Array, timeoutMs: number): Promise<boolean> {
    return boundedWrite(
      (done) => {
        this.socket.pong(payload, undefined, (err?: Error) => {
          done(writeFailed(err));
        });
      },
      timeoutMs,
    );
  }

  async closeFrame(code: number, reason: string): Promise<void> {
    if (this.socket.readyState === WebSocket.CLOSED) return;
    try {
      this.socket.close(code, truncateCloseReason(reason));
    } catch {
      // A malformed close reason must not throw into the teardown path; the
      // 90 s silence timer would reap the socket instead of the 250 ms bound.
      return;
    }
    // `ws.close()` is fire-and-forget, so the 250 ms bound is honoured by
    // waiting for the closing handshake or the timer, whichever lands first.
    const closed = new Promise<void>((resolve) => {
      this.socket.once('close', () => {
        resolve();
      });
    });
    const settled = await withTimeout(CLIENT_CLOSE_TIMEOUT_MS, closed);
    if (settled === null) {
      debug('client close frame not flushed within the 250 ms bound');
    }
  }

  nextFrame(): Promise<ClientFrame | null> {
    return this.frames.nextFrame();
  }

  requeueFrame(frame: ClientFrame): void {
    this.frames.requeueFrame(frame);
  }

  dispose(): void {
    if (this.disposed) return;
    this.disposed = true;
    this.frames.dispose();
  }
}

/** Adapter for the already-upgraded client socket. */
export function realtimeSocketFromWebSocket(socket: WebSocket): RealtimeSocket {
  return new WebSocketRealtimeSocket(socket);
}

/** `ws.WebSocket` → `UpstreamSocket` (client role towards Decart). */
class WebSocketUpstreamSocket implements UpstreamSocket {
  private readonly messages = new FrameQueue<UpstreamMessage>();
  private disposed = false;

  constructor(private readonly socket: WebSocket) {
    socket.on('message', (data: unknown, isBinary: boolean) => {
      if (this.disposed) return;
      this.messages.push(isBinary ? { kind: 'ignored' } : { kind: 'text', data: String(data) });
    });
    socket.on('ping', () => {
      if (this.disposed) return;
      this.messages.push({ kind: 'ignored' });
    });
    socket.on('pong', () => {
      if (this.disposed) return;
      this.messages.push({ kind: 'ignored' });
    });
    socket.on('close', () => {
      if (this.disposed) return;
      this.messages.push({ kind: 'close' });
    });
    socket.on('error', (error: unknown) => {
      if (this.disposed) return;
      warn(`decart upstream socket error: ${error instanceof Error ? error.message : String(error)}`);
      this.messages.push({ kind: 'ignored' });
    });
  }

  sendText(text: string, timeoutMs: number): Promise<boolean> {
    return boundedWrite(
      (done) => {
        this.socket.send(text, (err?: Error | null) => {
          done(writeFailed(err));
        });
      },
      timeoutMs,
    );
  }

  nextMessage(): Promise<UpstreamMessage | null> {
    return this.messages.nextFrame();
  }

  dispose(): void {
    if (this.disposed) return;
    this.disposed = true;
    this.socket.terminate();
    this.messages.dispose();
  }
}

type DialOutcome =
  | { readonly kind: 'stopped' }
  | { readonly kind: 'connected'; readonly socket: WebSocket }
  | { readonly kind: 'failed'; readonly error: unknown };

/**
 * `connect_async(&upstream_url)` bounded at 15 s and cancellable by the stop
 * channel (`proxy.rs:1239-1246`). The select is **biased**: an already-signalled
 * stop wins before the dial is even attempted.
 */
async function connectUpstream(url: string, stop: StopChannel): Promise<UpstreamSocket> {
  const dial = new Promise<WebSocket>((resolve, reject) => {
    const socket = new WebSocket(url);
    socket.once('open', () => {
      resolve(socket);
    });
    socket.once('error', (error: unknown) => {
      reject(error instanceof Error ? error : new Error(String(error)));
    });
  }).then(
    (socket): DialOutcome => ({ kind: 'connected', socket }),
    (error: unknown): DialOutcome => ({ kind: 'failed', error }),
  );
  const bounded = withTimeout(UPSTREAM_CONNECT_TIMEOUT_MS, dial).then(
    (outcome): DialOutcome =>
      outcome ?? { kind: 'failed', error: new UpstreamConnectTimedOut('upstream connect timed out') },
  );
  const outcome = await Promise.race([
    stop.wait().then((): DialOutcome => ({ kind: 'stopped' })),
    bounded,
  ]);
  if (outcome.kind === 'stopped') {
    // The dial future is abandoned; never leave the half-open socket behind.
    void dial.then((inner) => {
      if (inner.kind === 'connected') inner.socket.terminate();
    });
    throw new ProxyStopRequested('stop requested before upstream connect');
  }
  if (outcome.kind === 'failed') {
    const failure = outcome.error;
    if (failure instanceof UpstreamConnectTimedOut) {
      error('decart upstream connect timed out after 15s');
      throw failure;
    }
    const kind =
      failure instanceof Error && 'kind' in failure
        ? `io:${String((failure as Error & { kind?: unknown }).kind)}`
        : 'other';
    error(`decart upstream connect failed url=${upstreamLogUrl(url)} error_kind=${kind}`);
    throw failure instanceof Error ? failure : new Error('upstream connect failed');
  }
  return new WebSocketUpstreamSocket(outcome.socket);
}

// ── forward_signaling_frame (`proxy.rs:123-133`) ───────────────────────────

/**
 * Forward a signaling frame with a hard backpressure bound. `false` is a
 * terminal instruction for the proxy loop: continuing would acknowledge (and
 * bill) a session after silently losing SDP/ICE state.
 */
async function forwardSignalingFrame(
  channel: SignalingChannel,
  text: string,
  waitMs: number,
): Promise<boolean> {
  // The byte budget is the channel's own (`proxy.rs:1266-1269`): `send`
  // reserves, commits on enqueue and refunds on a failed/abandoned send.
  const sent = await withTimeout(waitMs, channel.send(text));
  // `matches!(timeout(wait, budget.send_text(tx, text)).await, Ok(Ok(()))`: only
  // a completed, in-capacity enqueue counts as forwarded.
  return sent === true;
}

// ── Product-aware collections (`proxy.rs:1122-1127`) ───────────────────────

/**
 * `routes/streaming.rs:27-31` — the product's own user store, as the frozen
 * `db.ts` accessor pair the shared helpers expect. (The session collection
 * switch is the state machine's `sessionsCollection`, reached through `state`.)
 */
function usersColl(db: Db, product: ProductId): AnyCollection {
  return product === 'secondary' ? usersSecondaryPrimary(db) : usersPrimary(db);
}



/**
 * `doc!` for the update half.
 *
 * `idFilter` hands the driver a raw BSON `Document` filter, which narrows the
 * collection's `TSchema` to `Document`. The driver's `UpdateFilter<Document>`
 * then rejects perfectly ordinary operator forms — `$pull: { field: <string> }`
 * is rejected because `PullOperator<Document>` wants operators, not a plain
 * value. Declaring the update as a raw document is the typographic equivalent of
 * Rust's `doc!` macro and bypasses that narrowing without a cast.
 */
function updateDoc(document: Document): Document {
  return document;
}

/** `services/billing.rs:45-47` — the single shared platform wallet. */

/**
 * `note_upstream_generation` (`proxy.rs:1134-1154`).
 *
 * Promote a row only while it is still active; `matched_count == 0` is the
 * terminal signal that a late provider event must not resurrect an `ended` row.
 */

/**
 * `previous_billing_watermark` (`proxy.rs:1156-1184`).
 *
 * A Decart room identifier is not a user identity: without the `user_id`
 * predicate another user's watermark could suppress this user's charges. The
 * value is read through `readNumber` so a wrong-typed BSON field reads as
 * absent rather than throwing (PARITY-SPEC §7).
 */

/**
 * `note_upstream_generation` (`proxy.rs:1134-1154`), part of this module's Rust
 * `mod.rs` re-export surface. The implementation is the shared state machine's.
 */
export async function noteUpstreamGeneration(
  db: Db,
  product: ProductId,
  sessionId: string,
  decartSessionId: string | null,
): Promise<boolean> {
  const sm = await streaming();
  return sm.noteUpstreamGeneration(db, product, sessionId, decartSessionId);
}

/** Immutable per-connection metadata (`proxy.rs:1006-1014`). */
interface ProxySessionCtx {
  readonly user_id: string;
  readonly session_id: string;
  readonly model: string;
  readonly product: ProductId;
  readonly tier_multiplier: number;
  readonly token_version: number;
  readonly intent_id: string | null;
}

/** Immutable per-connection metadata (`proxy.rs:1006-1014`). */
interface ProxySessionCtx {
  readonly user_id: string;
  readonly session_id: string;
  readonly model: string;
  readonly product: ProductId;
  readonly tier_multiplier: number;
  readonly token_version: number;
  readonly intent_id: string | null;
}

/** `From<mongodb::error::Error> for AppError` → `Internal("database error")`. */
async function mongo<T>(work: Promise<T>): Promise<T> {
  try {
    return await work;
  } catch (err) {
    if (isAppError(err)) throw err;
    throw fromMongoError(err, (detail) => {
      error(detail);
    });
  }
}

/**
 * `e.to_string()` of the `anyhow::Error` thrown by `chargeUser`
 * (`proxy.rs:1619`) — the input of the terminal classifier. The shared
 * `routes/streaming.ts` `chargeUser` throws the same Rust bail strings:
 * `insufficient_credits`, `platform_budget_exhausted: …`,
 * `platform_budget_error: …`.
 */
function chargeErrorMessage(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

// ── ProxyTasks (`proxy.rs:1019-1119`) ──────────────────────────────────────

interface RegisteredProxy {
  readonly session_id: string;
  readonly socket: RealtimeSocket | null;
  readonly stop: StopChannel;
}

/**
 * Registry of live realtime proxy sessions.
 *
 * Shutdown closes every socket with a coded frame (1001 GoingAway) and lets
 * each task run its billing tail + `mark_session_ended` before the process
 * exits. `register` returning `false` is a hard resource bound: a reconnect
 * loop cannot grow the registry without limit.
 */
export class ProxyTasks {
  private readonly sessions: RegisteredProxy[] = [];

  /** `register` — push or return `false`; Rust's poisoned-lock path also returns `false`. */
  register(sessionId: string, socket: RealtimeSocket, stop: StopChannel): boolean {
    if (this.sessions.length >= MAX_PROXY_SESSIONS) return false;
    this.sessions.push({ session_id: sessionId, socket, stop });
    return true;
  }

  /**
   * `register_stop_only` (`proxy.rs:1057-1063`) — registers only the
   * cancellation half, for callers with no socket of their own.
   */
  registerStopOnly(sessionId: string, stop: StopChannel): void {
    this.sessions.push({ session_id: sessionId, socket: null, stop });
  }

  /**
   * `close_session` (`proxy.rs:1068-1089`).
   *
   * Stop the proxy task FIRST, then close its socket with a bounded wait: the
   * watch signal interrupts the upstream dial/read and billing immediately, so
   * socket backpressure cannot hold a REST response open.
   */
  async closeSession(sessionId: string): Promise<void> {
    const index = this.sessions.findIndex((entry) => entry.session_id === sessionId);
    if (index === -1) return;
    const entry = this.sessions[index];
    if (entry === undefined) return;
    this.sessions.splice(index, 1);
    entry.stop.signal();
    entry.stop.releaseSender();
    await this.closeSocket(entry, 1000, 'session ended');
  }

  /**
   * `unregister` (`proxy.rs:1093-1097`) — called when the proxy task ends for
   * ANY reason, otherwise the registry leaks one handle per connection.
   */
  unregister(sessionId: string): void {
    const index = this.sessions.findIndex((entry) => entry.session_id === sessionId);
    if (index === -1) return;
    const entry = this.sessions[index];
    if (entry === undefined) return;
    this.sessions.splice(index, 1);
    entry.stop.releaseSender();
  }

  /** `close_all` (`proxy.rs:1098-1118`): every stop first, then every close. */
  async closeAll(): Promise<void> {
    const taken = this.sessions.splice(0, this.sessions.length);
    for (const entry of taken) {
      entry.stop.signal();
    }
    for (const entry of taken) {
      entry.stop.releaseSender();
      await this.closeSocket(entry, 1001, 'server shutdown');
    }
  }

  /**
   * `timeout(CLIENT_CLOSE_TIMEOUT, session.close(..))` (`proxy.rs:1079-1086`).
   *
   * Awaited so this type satisfies the frozen `server.ts` `ProxyRegistry`
   * contract — `SessionCloser.closeSession(sessionId): Promise<void>` plus
   * `closeAll(): Promise<void>` — with no adapter in between.
   */
  private async closeSocket(entry: RegisteredProxy, code: number, reason: string): Promise<void> {
    if (entry.socket === null) return;
    await entry.socket.closeFrame(code, reason);
  }

  /** Test-only inspection of the registry depth. */
  get size(): number {
    return this.sessions.length;
  }

  /** Test-only lookup used to assert the stop signal was delivered. */
  isRegistered(sessionId: string): boolean {
    return this.sessions.some((entry) => entry.session_id === sessionId);
  }
}

// ── run_proxy (`proxy.rs:1199-1833`) ───────────────────────────────────────

/** `anyhow::Result<()>` of `run_proxy`, flattened for the caller. */
type ProxyRunOutcome =
  | { readonly kind: 'ok' }
  | { readonly kind: 'error'; readonly error: unknown };

/**
 * The whole relay: dial Decart, then race client→upstream, upstream→client,
 * the client writer, the upstream writer, the revocation poll and the stop
 * signal. `false` from `forward_signaling_frame` is terminal everywhere,
 * because continuing would bill a session after silently losing SDP/ICE state.
 */
async function runProxy(
  cfg: Config,
  db: Db,
  ctx: ProxySessionCtx,
  client: RealtimeSocket,
  stop: StopChannel,
  dial: (url: string, stop: StopChannel) => Promise<UpstreamSocket>,
  state: typeof StreamingModule,
): Promise<ProxyRunOutcome> {
  const { user_id, session_id, model, product, tier_multiplier, token_version, intent_id } = ctx;

  // API key must be query-encoded (keys can contain + / =). Never log the full
  // URL: error variants can embed the request URI, which carries ?api_key=…
  const upstreamUrl = `${cfg.decartSignalingUrl.replace(/\/+$/, '')}?api_key=${encodeUrlComponent(
    cfg.decartApiKey,
  )}&model=${encodeUrlComponent(model)}`;
  const upstreamLog = upstreamLogUrl(upstreamUrl);

  // Bound the upstream dial: while it hangs the claimed slot is held with no
  // stream and no billing (and client Pings keep the 90s silence break from
  // firing), so an unbounded connect would self-lock the user out with 429s.
  info(`run_proxy: connecting to decart upstream session=${session_id}`);
  let upstream: UpstreamSocket;
  try {
    upstream = await dial(upstreamUrl, stop);
  } catch (err) {
    if (err instanceof ProxyStopRequested) return { kind: 'ok' };
    return { kind: 'error', error: err };
  }
  info(`run_proxy: decart upstream connected session=${session_id} url=${upstreamLog}`);

  // Message count alone is not a memory bound: each queue is also capped at 4
  // request bodies, so stalled peers cannot accumulate unbounded strings. The
  // budget and the channel are one object here because `ByteBudget` has no
  // independent existence outside `send`/`recv` (`proxy.rs:1266-1269`).
  const budgetCapBytes = cfg.maxBodyBytes * 4;
  const txUp = new SignalingChannel(CHANNEL_CAPACITY, budgetCapBytes);
  const txClient = new SignalingChannel(CHANNEL_CAPACITY, budgetCapBytes);

  // `select!` drops every losing branch; this flag stops a branch that is still
  // waiting on Mongo or on the socket from doing more work after the race. It
  // is held in an object because the branches read it from a closure.
  const proxyState = { ended: false };

  // Upstream writer task: a stalled upstream must not park this task forever
  // with the session slot held. Bound each write; the select! disposing the
  // losing branches guarantees cancellation when any other branch ends.
  const upWriter = (async (): Promise<void> => {
    for (;;) {
      if (proxyState.ended) return;
      const text = await txUp.recv();
      if (text === null) return;
      if (!(await upstream.sendText(text, UPSTREAM_WRITE_TIMEOUT_MS))) return;
    }
  })();

  const promptAcks = new PromptAckCorrelator();

  // Client → upstream (`proxy.rs:1301-1480`).
  const clientToUp = async (): Promise<void> => {
    const liveness = new ClientControlLiveness(Date.now());
    let lastTouch = Date.now();
    for (;;) {
      if (proxyState.ended) return;
      const msg = await nextClientFrame(client, liveness, async () =>
        client.ping(CLIENT_PING_PAYLOAD, CLIENT_WRITE_TIMEOUT_MS),
      );
      // ping write failure or 90s without a frame/pong
      if (msg === null) return;
      if (msg.kind === 'error') {
        // Frame-level error (e.g. overflow past the configured cap): tell the
        // client why, then end — don't silently kill a healthy billing session.
        warn('client WS frame error — ending session');
        txClient.trySend(jsonText({ type: 'error', error: 'frame_too_large' }));
        return;
      }
      if (Date.now() - lastTouch >= ACTIVITY_TOUCH_THROTTLE_MS) {
        lastTouch = Date.now();
        await state.touchLinkedSessionActivity(db, product, user_id, session_id, intent_id, new Date());
      }
      switch (msg.kind) {
        case 'text': {
          const text = msg.data;
          // Cap inbound control frames (set_image base64 can be huge) — anything
          // past the API body limit is rejected, not forwarded.
          if (byteLength(text) > cfg.maxBodyBytes) {
            warn(`oversized client frame rejected len=${byteLength(text)}`);
            const command = parseJsonStrict(text);
            const messageType = command.ok && jsonType(command.value) !== '' ? jsonType(command.value) : null;
            const prompt = command.ok ? jsonPrompt(command.value) : null;
            txClient.trySend(
              jsonText(nonfatalValidationEvent(messageType, prompt, 'frame_too_large')),
            );
            // Drop the frame but KEEP the session: one oversized image must not
            // end an otherwise healthy stream.
            continue;
          }
          const parsed = parseJsonStrict(text);
          if (!parsed.ok) {
            // Non-JSON input is rejected explicitly instead of disappearing
            // silently into the signaling channel.
            txClient.trySend(jsonText(nonfatalValidationEvent(null, null, 'invalid_json')));
            continue;
          }
          const typ = jsonType(parsed.value);
          if (typ === 'prompt' || typ === 'set_image') {
            // Cap prompt text server-side too (chars, not bytes, to match the
            // REST 4000-char cap on characters).
            const prompt = jsonPrompt(parsed.value);
            if (prompt !== null && charCount(prompt) > PROMPT_CHAR_CAP) {
              txClient.trySend(
                jsonText(nonfatalValidationEvent(typ, prompt, 'prompt_too_long')),
              );
              continue;
            }
            // Register before enqueueing: a fast provider ACK cannot overtake
            // the correlation state. Native set_image waiters match only their
            // ACK type, so they need no prompt/image correlation field.
            if (typ === 'prompt' && prompt !== null && !promptAcks.track(prompt)) {
              // Raw clients cannot use missing provider ACKs to grow correlation
              // state without bound.
              txClient.trySend(jsonText({ type: 'error', error: 'too_many_pending_prompts' }));
              return;
            }
            // Bounded send: a full/closed upstream channel must terminate the
            // session, never drop state and keep billing.
            if (!(await forwardSignalingFrame(txUp, text, SIGNALING_FORWARD_TIMEOUT_MS))) {
              warn('upstream channel unavailable — ending signaling session');
              txClient.trySend(jsonText({ type: 'error', error: 'upstream_backpressure' }));
              return;
            }
            continue;
          }
          if (typ === 'offer' || typ === 'ice-candidate' || typ === 'livekit_join') {
            if (!(await forwardSignalingFrame(txUp, text, SIGNALING_FORWARD_TIMEOUT_MS))) {
              warn('upstream channel unavailable for offer/ICE — ending session instead of dropping signaling');
              txClient.trySend(jsonText({ type: 'error', error: 'upstream_backpressure' }));
              return;
            }
            continue;
          }
          if (typ === 'ping') {
            txClient.trySend(jsonText({ type: 'pong' }));
            continue;
          }
          // Allowlist only the known signaling/prompt types — never relay
          // unknown client JSON upstream.
          warn(`unknown client message type — rejected type=${typ}`);
          txClient.trySend(jsonText(nonfatalValidationEvent(typ, null, 'unknown_message_type')));
          continue;
        }
        case 'close':
          return;
        case 'ping': {
          // Protocol-level keepalive: answer Ping with Pong so clients that rely
          // on transport pings don't drop the connection.
          if (!(await client.pong(msg.payload, CLIENT_WRITE_TIMEOUT_MS))) return;
          continue;
        }
        case 'pong':
          continue;
        default:
          continue;
      }
    }
  };

  // Upstream → client + billing (`proxy.rs:1482-1746`).
  let lastBilledSeconds = 0;
  // Billing identity starts as this WS row, then becomes Decart's stable session
  // id once known, so reconnects with a new WS row cannot re-bill.
  let billingEpoch = session_id;
  const effectiveCps = cfg.creditsPerSecond * tier_multiplier;
  let lastUpstreamTouch = Date.now();

  const upstreamToClient = async (): Promise<void> => {
    for (;;) {
      if (proxyState.ended) return;
      const msg = await upstream.nextMessage();
      if (msg === null) return;
      if (Date.now() - lastUpstreamTouch >= ACTIVITY_TOUCH_THROTTLE_MS) {
        lastUpstreamTouch = Date.now();
        await state.touchLinkedSessionActivity(db, product, user_id, session_id, intent_id, new Date());
      }
      if (msg.kind === 'close') return;
      if (msg.kind !== 'text') continue;
      let textStr = msg.data;
      const parsed = parseJsonStrict(textStr);
      let object: JsonObject | null = null;
      if (parsed.ok) {
        const value = parsed.value;
        if (typeof value === 'object' && value !== null && !Array.isArray(value)) {
          object = value as JsonObject;
          if (promptAcks.correlate(object)) textStr = JSON.stringify(object);
        }
      }
      if (object !== null) {
        const typ = jsonType(object);
        if (typ === 'session_id' || typ === 'livekit_room_info') {
          const dsid = jsonSessionOrRoom(object);
          if (dsid !== null) {
            billingEpoch = dsid;
            // Resume the watermark from the previous WS row for THIS Decart
            // session (not a different/new upstream session). Duplicate ticks
            // after reconnect become 0.
            const previous = await state.previousBillingWatermark(db, product, user_id, session_id, dsid);
            if (previous !== null) lastBilledSeconds = Math.max(lastBilledSeconds, previous);
            const noted = await state.noteUpstreamGeneration(db, product, session_id, dsid);
            if (!noted) {
              // REST won the active→ended race while this provider event was in
              // flight.
              return;
            }
          }
        } else if (typ === 'generation_started') {
          const noted = await state.noteUpstreamGeneration(db, product, session_id, null);
          if (!noted) return;
        } else if (typ === 'generation_tick') {
          const secs = jsonSeconds(object) ?? 0;
          // The local watermark advances only with the telemetry commit. Each
          // unrecorded whole second has a stable billing-epoch key, so a later
          // tick replays an orphaned debit instead of charging the entire
          // cumulative delta under a new event-specific id.
          if (secs > lastBilledSeconds) {
            try {
              const billed = await state.chargeGenerationSeconds(
                db,
                cfg,
                user_id,
                billingEpoch,
                lastBilledSeconds,
                secs,
                false,
                effectiveCps,
                product,
              );
              const billedWatermark = Math.max(lastBilledSeconds, billed.watermark);
              // Reporting and watermark are one commit: a telemetry failure
              // leaves the watermark unchanged so a retry replays the same
              // seconds.
              try {
                await mongo(
                  state.sessionsCollection(db, product).updateOne(
                    idFilter({ _id: session_id }),
                    updateDoc({
                      $set: {
                        generation_seconds: new Double(secs),
                        billed_watermark: new Double(billedWatermark),
                      },
                      $inc: { credits_charged: new Double(billed.charge) },
                    }),
                  ),
                );
                lastBilledSeconds = billedWatermark;
              } catch (telemetryError) {
                warn(`billing telemetry failed — watermark not advanced session=${session_id}: ${String(telemetryError)}`);
              }
            } catch (chargeError) {
              // Classify by stable machine-readable prefixes, never by prose
              // substring.
              const errMsg = chargeErrorMessage(chargeError);
              if (errMsg === 'insufficient_credits') {
                await sendBillingTerminalError(txClient, 'insufficient_credits');
                return;
              }
              if (errMsg.startsWith('platform_budget_exhausted')) {
                await sendBillingTerminalError(txClient, 'platform_budget_exhausted');
                return;
              }
              // Transient (DB/IO) — do NOT advance the watermark and do NOT kill
              // the session; the next tick retries the same delta.
              warn(`billing transient error session=${session_id} — will retry next tick: ${errMsg}`);
            }
          }
        } else if (typ === 'generation_ended') {
          const secs = jsonSeconds(object) ?? lastBilledSeconds;
          try {
            const billed = await state.chargeGenerationSeconds(
              db,
              cfg,
              user_id,
              billingEpoch,
              lastBilledSeconds,
              secs,
              true,
              effectiveCps,
              product,
            );
            const billedWatermark = Math.max(lastBilledSeconds, billed.watermark);
            try {
              await mongo(
                state.sessionsCollection(db, product).updateOne(
                  idFilter({ _id: session_id }),
                  updateDoc({
                    $set: {
                      generation_seconds: new Double(secs),
                      billed_watermark: new Double(billedWatermark),
                    },
                    $inc: { credits_charged: new Double(billed.charge) },
                  }),
                ),
              );
              lastBilledSeconds = billedWatermark;
            } catch (telemetryError) {
              // Commit the terminal telemetry and watermark together. If this
              // write fails, the charge ids remain retryable instead of
              // double-debiting.
              error(`final billing telemetry failed — watermark not advanced session=${session_id}: ${String(telemetryError)}`);
              await mongo(
                state.sessionsCollection(db, product).updateOne(
                  idFilter({ _id: session_id }),
                  updateDoc({ $set: { billing_tail_error: true } }),
                ),
              );
            }
          } catch (chargeError) {
            // Surface the failure on the session row so the unbilled tail is
            // auditable, not just a log line.
            error(`final generation charge failed — tail unbilled session=${session_id}: ${chargeErrorMessage(chargeError)}`);
            await mongo(
              state.sessionsCollection(db, product).updateOne(
                idFilter({ _id: session_id }),
                updateDoc({ $set: { billing_tail_error: true } }),
              ),
            );
          }
        }
      }
      // Bounded send: a full client channel means a stalled client — apply brief
      // backpressure instead of tearing down a healthy, billing session. Only
      // give up if the client is truly stuck.
      const sent = await withTimeout(CLIENT_CHANNEL_SEND_TIMEOUT_MS, txClient.send(textStr));
      if (sent === null) {
        warn('client channel full for 10s — ending session');
        return;
      }
    }
  };

  // Periodic revocation + intent revalidation: logout_all / password reset or an
  // ended REST intent must stop generation and billing, not just future
  // handshakes. The first poll runs immediately, like `interval.tick()` does.
  const revocation = async (): Promise<void> => {
    let identityTick = 0;
    for (;;) {
      if (proxyState.ended) return;
      const verdict = await state.checkSessionRevocation(
        db,
        product,
        user_id,
        session_id,
        intent_id,
        token_version,
        identityTick % REVOCATION_IDENTITY_EVERY === 0,
      );
      if (verdict !== 'continue') {
        txClient.trySend(jsonText({ type: 'error', error: verdict.end }));
        return;
      }
      identityTick = (identityTick + 1) >>> 0;
      await sleep(REVOCATION_INTERVAL_MS);
    }
  };

  // Client writer from channel (`proxy.rs:1790-1796`).
  const clientWriter = async (): Promise<void> => {
    for (;;) {
      if (proxyState.ended) return;
      const text = await txClient.recv();
      if (text === null) return;
      if (!(await client.sendText(text, CLIENT_WRITE_TIMEOUT_MS))) return;
    }
  };

  const branch = (name: string, work: Promise<void>): Promise<string> =>
    work.then(
      () => name,
      (err: unknown) => {
        error(`run_proxy branch ${name} failed session=${session_id}: ${String(err)}`);
        return name;
      },
    );

  const branchOf = (name: string, work: () => Promise<void>): Promise<string> => branch(name, work());

  const selectResult = await Promise.race([
    // `biased;` — the stop signal is tested first, exactly like the Rust select.
    stop.wait().then(() => 'rest_or_server_stop'),
    branchOf('client_to_up', clientToUp),
    branchOf('upstream_to_client', upstreamToClient),
    branchOf('client_writer', clientWriter),
    branch('up_writer', upWriter),
    branchOf('revocation', revocation),
  ]);
  proxyState.ended = true;
  info(`run_proxy: select! returned session=${session_id} branch=${selectResult}`);

  // No writer is allowed to outlive the proxy loop: abort even if the upstream
  // socket is blocked in send(), then drain the client error tail.
  txUp.dispose();
  txClient.dispose();
  await upWriter.then(
    () => undefined,
    () => undefined,
  );

  // Drain queued client-bound messages (e.g. a terminal billing error queued
  // right before teardown) so the client sees why the session ended instead of a
  // bare close. The uncompleted branches are disposed above, releasing their
  // borrows on the client queue.
  const drain = await withTimeout(CLIENT_DRAIN_TIMEOUT_MS, (async (): Promise<void> => {
    for (;;) {
      const text = txClient.tryRecv();
      if (text === null) return;
      if (!(await client.sendText(text, CLIENT_CLOSE_TIMEOUT_MS))) return;
    }
  })());
  if (drain === null) {
    debug(`client drain window elapsed session=${session_id}`);
  }
  upstream.dispose();
  client.dispose();

  // NOTE: do NOT mark the session ended here — the WS handler's spawned task
  // always calls markSessionEnded() right after runProxy returns, and that is
  // the ONLY place allowed to flip the row (its conditional transition is what
  // releases the active_sessions slot). Ending the row directly here made the
  // outer call a no-op, leaking the slot on every disconnect.
  return { kind: 'ok' };
}

/**
 * `timeout(BILLING_ERROR_SEND_TIMEOUT, budget_client.send_text(...))`
 * (`proxy.rs:1639-1651`). The code is duplicated into both `error` and `code`.
 */
async function sendBillingTerminalError(channel: SignalingChannel, code: string): Promise<void> {
  const sent = await withTimeout(
    BILLING_ERROR_SEND_TIMEOUT_MS,
    channel.send(jsonText({ type: 'error', error: code, code })),
  );
  if (sent === null) {
    warn(`terminal billing error not delivered code=${code}`);
  }
}

// ── LiveKit handshake credential (`proxy.rs:298-459`) ─────────────────────

/** `LiveKitHandshake` (`proxy.rs:298-303`). */
export interface LiveKitHandshake {
  user_id: string;
  product: ProductId;
  intent_id: string;
  token_version: number;
}

/** A rejection that is already an actix `Error*`: status + the plain wire string. */
interface HandshakeFailure {
  readonly status: number;
  readonly message: string;
}

type HandshakeResult<T> = { readonly ok: true; readonly value: T } | { readonly ok: false; readonly failure: HandshakeFailure };

function handshakeOk<T>(value: T): HandshakeResult<T> {
  return { ok: true, value };
}

function handshakeFailure(status: number, message: string): HandshakeResult<never> {
  return { ok: false, failure: { status, message } };
}

/**
 * `claim_livekit_handshake` (`proxy.rs:305-311`) — the atomic, consuming claim,
 * repeated after every throttle has already been applied.
 */
export async function claimLivekitHandshake(
  db: Db,
  token: string,
  model: string | null,
): Promise<HandshakeResult<LiveKitHandshake>> {
  const state = await streaming();
  return livekitHandshake(db, token, model, true, state);
}

/**
 * `preview_livekit_handshake` (`proxy.rs:315-321`) — a READ-ONLY lookup used to
 * apply all handshake throttles before consuming a one-time credential.
 */
async function previewLivekitHandshake(
  db: Db,
  token: string,
  model: string | null,
): Promise<HandshakeResult<LiveKitHandshake>> {
  const state = await streaming();
  return livekitHandshake(db, token, model, false, state);
}

/** `livekit_handshake` (`proxy.rs:323-389`). */
async function livekitHandshake(
  db: Db,
  token: string,
  model: string | null,
  consume: boolean,
  state: typeof StreamingModule,
): Promise<HandshakeResult<LiveKitHandshake>> {
  const tokenHash = hashToken(token);
  for (const product of ['livemorph', 'secondary'] as const) {
    // The intent row's `handshake_expires_at` is `now + 300 s`
    // (`streaming.rs:1017`); the `$gt` here is what enforces it.
    const filter: Document = {
      handshake_token_hash: tokenHash,
      handshake_expires_at: { $gt: new Date() },
      handshake_consumed_at: { $exists: false },
      status: 'live',
    };
    if (model !== null) {
      filter['model'] = model;
    }
    const sessions = state.sessionsCollection(db, product);
    let row: Document | null;
    try {
      row = consume
        ? await sessions.findOneAndUpdate(idFilter(filter), updateDoc({ $set: { handshake_consumed_at: new Date() } }))
        : await sessions.findOne(idFilter(filter));
    } catch (err) {
      warn(`LiveKit handshake lookup failed: ${String(err)}`);
      return handshakeFailure(500, 'database error');
    }
    if (row === null) continue;
    const userId = readString(row, 'user_id');
    const intentId = readString(row, '_id');
    if (userId === null || intentId === null) {
      return handshakeFailure(401, 'invalid session intent');
    }
    const users = usersColl(db, product);
    let user: Document | null;
    try {
      user = await users.findOne(idFilter({ _id: userId }));
    } catch (err) {
      warn(`LiveKit handshake user lookup failed: ${String(err)}`);
      return handshakeFailure(500, 'database error');
    }
    if (user === null) {
      return handshakeFailure(401, 'user not found');
    }
    return handshakeOk({
      user_id: userId,
      product,
      intent_id: intentId,
      token_version: readNumber(user, 'token_version') ?? 0,
    });
  }
  return handshakeFailure(401, 'invalid, expired, or already-used realtime credential');
}

/** `livekit_claims` (`proxy.rs:391-403`) — the synthetic access token. */
function livekitClaims(cfg: Config, intent: LiveKitHandshake): Claims {
  return {
    sub: intent.user_id,
    email: '',
    typ: 'access',
    iss: cfg.jwtIssuer,
    exp: Math.floor(Date.now() / 1000) + 300,
    iat: Math.floor(Date.now() / 1000),
    jti: newId(),
    aud: productAsStr(intent.product),
    ver: intent.token_version,
  };
}

/** `LiveKitProtocolAuth` (`proxy.rs:405-409`). */
export interface LiveKitProtocolAuth {
  readonly credential: string | null;
  readonly negotiate: string | null;
}

/**
 * `parse_livekit_protocols` (`proxy.rs:415-459`).
 *
 * Supported credential forms are `livemorph-auth.<credential>` (preferred),
 * `api_key.<credential>` (SDK compatibility) and `bearer.<credential>`, plus a
 * raw credential carried alongside the `livekit` marker. Only a non-secret marker
 * is ever selected for the server response.
 */
export function parseLivekitProtocols(header: string | null): HandshakeResult<LiveKitProtocolAuth> {
  let credential: string | null = null;
  let negotiate: string | null = null;
  if (header !== null) {
    for (const item of header.split(',')) {
      const protocol = item.trim();
      if (protocol === '') continue;
      if (protocol === 'livekit') {
        negotiate = 'livekit';
        continue;
      }
      if (protocol === 'livemorph.realtime') {
        negotiate ??= 'livemorph.realtime';
        continue;
      }
      let resolved = protocol;
      for (const prefix of ['livemorph-auth.', 'api_key.', 'bearer.']) {
        if (protocol.startsWith(prefix)) {
          resolved = protocol.slice(prefix.length);
          break;
        }
      }
      const bytes = Buffer.from(resolved, 'utf8');
      const printable = bytes.every((byte) => byte >= 33 && byte <= 126);
      if (resolved === '' || bytes.length > SUBPROTOCOL_CREDENTIAL_CAP || !printable) {
        return handshakeFailure(400, 'invalid realtime subprotocol credential');
      }
      if (credential !== null && credential !== resolved) {
        return handshakeFailure(400, 'ambiguous realtime subprotocol credentials');
      }
      credential = resolved;
    }
  }
  return handshakeOk({ credential, negotiate });
}

// ── Query parsing (`web::Query::<HashMap<String, String>>`) ────────────────

function decodeQueryComponent(value: string): string | null {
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
 * `web::Query::<HashMap<String, String>>::from_query` (`proxy.rs:469-470`).
 *
 * Duplicate keys keep the LAST value, a segment without `=` is a bad query, and
 * `+` is NOT a space (serde_urlencoded does not decode it as one). A malformed
 * percent-escape is also a bad query.
 */
function parseQuery(query: string): Map<string, string> | null {
  const map = new Map<string, string>();
  if (query === '') return map;
  for (const segment of query.split('&')) {
    if (segment === '') continue;
    const eq = segment.indexOf('=');
    if (eq === -1) return null;
    const key = decodeQueryComponent(segment.slice(0, eq));
    const value = decodeQueryComponent(segment.slice(eq + 1));
    if (key === null || value === null) return null;
    map.set(key, value);
  }
  return map;
}

// ── realtime_ws (`proxy.rs:462-1003`) ─────────────────────────────────────

/**
 * One WebSocket upgrade request, in the actix shape. `path` is the full request
 * path so the SDK sub-protocol route (`/realtime/v1/stream`) can be detected.
 */
export interface RealtimeHandshakeRequest extends ForwardedRequest {
  readonly path: string;
  /** Raw query string WITHOUT the leading `?` — exactly `req.query_string()`. */
  readonly query: string;
}

/**
 * Deferred `actix_ws::handle` (`proxy.rs:499`).
 *
 * The route/upgrade layer owns `server.on('upgrade')`. It must NOT complete the
 * handshake before calling this function: the origin gate, the operator kill
 * switch and the IP rate limit all run first, and those rejections are plain
 * HTTP responses on the upgrade request (never WS closes, never Mongo writes).
 */
export interface RealtimeUpgradeHandle {
  accept(): RealtimeSocket;
}

export interface RealtimeDeps {
  readonly cfg: Config;
  readonly db: Db;
  /** `ProxyTasks` app data; `null` for apps without a registry. */
  readonly tasks: ProxyTasks | null;
  readonly upgrade: RealtimeUpgradeHandle;
  /**
   * The upstream dial (`proxy.rs:1239-1246`). Defaults to the real
   * `connectUpstream`; the relay tests substitute a loopback upstream so the
   * signaling state machine can be driven without a Decart account.
   */
  readonly dialUpstream?: (url: string, stop: StopChannel) => Promise<UpstreamSocket>;
}

/**
 * What the caller must do with the upgrade request.
 *
 * - `rejected` — an actix `Error*`: write the plain `message` body with `status`
 *   on the raw socket. These are NOT the AppError envelope (§8 of
 *   `docs/specs/streaming.md`).
 * - `closed` — the socket was already upgraded; the coded close frame has been
 *   queued and nothing more is expected.
 * - `handled` — the proxy task is running. `subprotocol` is the marker the
 *   caller must answer in the `Sec-WebSocket-Protocol` handshake response
 *   (`proxy.rs:891-898`); the credential-bearing form is never echoed back.
 */
export type RealtimeHandshakeResult =
  | { readonly kind: 'handled'; readonly subprotocol: string | null }
  | { readonly kind: 'closed'; readonly code: number; readonly reason: string }
  | { readonly kind: 'rejected'; readonly status: number; readonly message: string };

function reject(status: number, message: string): RealtimeHandshakeResult {
  return { kind: 'rejected', status, message };
}



/**
 * `realtime_ws` — the WS entry point.
 *
 * Gate order is the contract (streaming.md §11.11): query → model → SDK path →
 * origin → kill switch → IP limit → **upgrade** → credential → user limit → tier
 * → credit → admission → credential consume. Everything before the upgrade is a
 * plain HTTP rejection, so no one-time credential is burned by a throttled or
 * cross-origin attempt and no Mongo write happens.
 */
export async function realtimeWs(
  req: RealtimeHandshakeRequest,
  deps: RealtimeDeps,
): Promise<RealtimeHandshakeResult> {
  const { cfg, db, tasks, upgrade } = deps;

  // 1. Query params (`proxy.rs:469-470`).
  const q = parseQuery(req.query);
  if (q === null) return reject(400, 'bad query');

  // 2. Model resolution (`proxy.rs:472-475`).
  const resolved = resolveModel(cfg, q.get('model') ?? null);
  if (!resolved.ok) return reject(400, resolved.error);
  const model = resolved.value;
  // 3. Only `/realtime/v1/stream` accepts the subprotocol / `?api_key=` form
  // (`proxy.rs:476`).
  const livekitSdkPath = req.path.endsWith('/realtime/v1/stream');

  // 4. Origin (`proxy.rs:480-484`).
  if (!wsOriginOk(req.headers.get('Origin') ?? null, cfg.publicBaseUrl, cfg.corsOrigins)) {
    return reject(403, 'cross-origin websocket rejected');
  }
  // 5. Operator kill switch (`proxy.rs:485-489`).
  if (streamingDisabledByOperator()) {
    return reject(503, 'streaming is temporarily unavailable');
  }
  // 6. IP rate limit (`proxy.rs:490-495`).
  const ip = clientIp(req);
  if (!checkRateLimit(ip, 'ws-realtime-ip', 40, 60)) {
    return reject(429, 'too many realtime connections');
  }
  // 7. Credential / identity resolution (`proxy.rs:503-566`) — every rejection in
  // this block is an HTTP status, so it must run before the upgrade is accepted.

  let negotiatedProtocol: string | null = null;
  let previewClaims: Claims;
  let productForUser: ProductId;
  let intentSessionId: string | null;
  let livekitCredential: string | null;

  if (livekitSdkPath) {
    // 8. Subprotocol path (`proxy.rs:503-529`).
    const parsedProtocols = parseLivekitProtocols(req.headers.get('sec-websocket-protocol') ?? null);
    if (!parsedProtocols.ok) return reject(400, parsedProtocols.failure.message);
    negotiatedProtocol = parsedProtocols.value.negotiate;
    const credential =
      parsedProtocols.value.credential ??
      // Decart C++ SDK 0.3.3 has no header hook: buildStreamUrl()
      // unconditionally emits ?api_key= and SignalingChannel only appends
      // user_agent. Keep that short-lived, single-use WSS credential path
      // working in production; newer clients can use the header form above.
      // Application access logs use %U (path only), and no request URI is
      // logged by this handler.
      q.get('api_key') ??
      null;
    if (credential === null) return reject(401, 'missing realtime credential');
    // This read-only lookup supplies the rate-limit subject. It does NOT consume
    // the credential; the atomic claim happens below.
    const preview = await previewLivekitHandshake(db, credential, q.get('model') ?? null);
    if (!preview.ok) return reject(preview.failure.status, preview.failure.message);
    previewClaims = livekitClaims(cfg, preview.value);
    productForUser = preview.value.product;
    intentSessionId = preview.value.intent_id;
    livekitCredential = credential;
  } else {
    // 8b. JWT path (`proxy.rs:530-566`).
    const header = req.headers.get('Authorization') ?? req.headers.get('authorization') ?? null;
    const bearer = header === null ? null : parseBearerToken(header);
    const token = bearer ??
      // Prefer Authorization: Bearer (avoids JWT in logs/proxies); the query
      // token still accepted outside production only, because query strings land
      // in access logs.
      (isProductionConfig(cfg) ? null : (q.get('token') ?? null));
    if (token === null) return reject(401, 'missing token');
    let claims: Claims;
    try {
      claims = decodeAccess(cfg, token);
    } catch {
      warn('WS token decode failed');
      return reject(401, 'invalid token');
    }
    // Product binding: the WS product comes from the same headers as REST.
    // Require an explicit aud (matching the REST middleware) — an aud-less
    // token must not be accepted by any product's WS.
    const product = productFromRequest(req.headers, req.query);
    if (claims.aud === undefined) {
      return reject(401, 'token missing product binding');
    }
    if (claims.aud !== productAsStr(product)) {
      warn(`cross-product realtime token rejected aud=${claims.aud}`);
      return reject(401, 'token bound to another product');
    }
    previewClaims = claims;
    productForUser = product;
    intentSessionId = q.get('session_id') ?? null;
    livekitCredential = null;
  }

  // The session state machine (`routes/streaming.rs`), loaded once per handshake.
  const state = await streaming();

  // 8c. Per-user limit, applied after the read-only preview but BEFORE the
  // consuming claim, so a throttled reconnect can retry the same credential
  // after its Retry-After interval (`proxy.rs:568-576`).
  const userRateKey = `${previewClaims.sub}:${ip}`;
  if (!checkRateLimit(userRateKey, 'ws-realtime', 20, 60)) {
    return reject(429, 'too many realtime connections');
  }

  const claims = previewClaims;
  const product = productForUser;

  // 9. HD tier selection: the client passes ?tier=hd or ?tier=standard
  // (default). The BILLED tier is overridden below from the server-side
  // session-start row, so a hand-crafted WS can't stream HD while being billed
  // standard.
  let tier = q.get('tier') ?? 'standard';
  if (tier !== 'hd') tier = 'standard';

  // 10. Credit gate — product-aware user store.
  let user: Document | null;
  try {
    user = await usersColl(db, product).findOne(idFilter({ _id: claims.sub }));
  } catch (err) {
    error(`realtime WS user lookup failed: ${String(err)}`);
    return reject(500, 'database error');
  }
  if (user === null) return reject(401, 'user not found');

  // 11. Revocation.
  if (!readBool(user, 'is_active', false) || (readNumber(user, 'token_version') ?? 0) !== claims.ver) {
    return reject(401, 'token revoked');
  }

  // 12. Bind the billed tier to the EXACT REST session-start intent when the
  // client supplies session_id. Older clients get a short-window fallback; an
  // arbitrary older "live" row can no longer change this stream's tier.
  let intentTier: string | null;
  if (intentSessionId !== null) {
    let row: Document | null;
    try {
      row = await state.sessionsCollection(db, product).findOne(
        idFilter({ _id: intentSessionId, user_id: claims.sub, status: 'live' }),
      );
    } catch (err) {
      error(`session intent lookup failed: ${String(err)}`);
      return reject(500, 'database error');
    }
    if (row === null) return reject(400, 'unknown session intent');
    intentTier = readString(row, 'tier');
  } else {
    const recent = new Date(Date.now() - RECENT_INTENT_WINDOW_MS);
    let row: Document | null;
    try {
      row = await state.sessionsCollection(db, product).findOne(
        idFilter({ user_id: claims.sub, status: 'live', started_at: { $gte: recent } }),
        { sort: { started_at: -1 } },
      );
    } catch (err) {
      error(`recent session intent lookup failed: ${String(err)}`);
      return reject(500, 'database error');
    }
    intentTier = row === null ? null : readString(row, 'tier');
  }
  // 13. HD is a request that requires entitlement: an HD-entitled user choosing
  // standard pays the standard rate, and a non-entitled user requesting HD is
  // rejected instead of silently receiving HD service or an HD surcharge.
  const requestedTier = intentTier ?? tier;
  if (requestedTier === 'hd' && !hdEntitledFor(userFromRow(user))) {
    return reject(403, 'HD tier requires an eligible paid plan');
  }
  tier = requestedTier === 'hd' ? 'hd' : 'standard';
  // 14.
  const tierMultiplier = tier === 'hd' ? cfg.hdCreditMultiplier : 1.0;
  // 15. Credit gate.
  const balance = totalCredits(userFromRow(user));
  if (!state.admissionCreditsSufficient(balance, cfg, tier)) {
    return reject(402, 'insufficient credits for first billing tick');
  }

  // 16. Concurrent session limit (edge case: double-start from two windows).
  // Counts in the product's own session store so Secondary sessions are never
  // counted against LiveMorph (and vice versa).
  //
  // IMPORTANT: clients call REST /streaming/session-start first (which stamps a
  // "live" intent row) and then connect here — ONE logical session, two rows.
  // Counting "live" would self-collide with our own REST row, so only rows that
  // actually own a Decart stream ("connecting"/"generating") count.
  const sessionId = newId();
  const sessionDoc: DocumentRow = {
    _id: sessionId,
    user_id: claims.sub,
    model,
    intent_id: intentSessionId,
    decart_session_id: null,
    status: 'connecting',
    // Slot ownership is committed separately from row creation, so an
    // unclaimed/failed handshake can never release another session's slot.
    slot_claimed: false,
    started_at: new Date(),
    last_activity_at: new Date(),
    ended_at: null,
    generation_seconds: new Double(0),
    credits_charged: new Double(0),
    end_reason: null,
    prompt: null,
    character_id: null,
    tier,
    tier_multiplier: new Double(tierMultiplier),
    product: productAsStr(product),
    instance_id: instanceId,
  };
  try {
    await state.sessionsCollection(db, product).insertOne(sessionDoc);
  } catch (err) {
    // Never echo the Mongo error text to the client — log it server-side.
    error(`session row insert failed session=${sessionId}: ${String(err)}`);
    return reject(500, 'internal error');
  }

  if (cfg.maxConcurrentSessions > 0) {
    // Atomic session claim on the user doc: a single conditional $inc lets
    // exactly one racing connection win the slot. The loser sees the winner's
    // freshly-inserted row in the probe below and is rejected cleanly.
    let claimed: number;
    try {
      claimed = await state.claimSessionSlot(usersColl(db, product), claims.sub, cfg.maxConcurrentSessions);
    } catch (err) {
      warn(`WS session claim failed: ${String(err)}`);
      return reject(500, 'internal error');
    }
    if (claimed === 0) {
      // Reconnect race: the counter may be stale (the previous session's slot
      // was never released even though its row is ended). The counter is only
      // provably stale if NO other session row owns a Decart stream
      // ("connecting"/"generating" — "live" REST intent rows never own a slot).
      // Exclude our own just-inserted row, and fail closed on a probe error
      // instead of guessing and clobbering a live claim.
      let liveRows: number;
      try {
        liveRows = await state.sessionsCollection(db, product).countDocuments(
          idFilter({
            user_id: claims.sub,
            _id: { $ne: sessionId },
            status: { $in: ['connecting', 'generating'] },
          }),
        );
      } catch (err) {
        warn(`WS session liveness probe failed — rejecting: ${String(err)}`);
        await mongo(
          state.sessionsCollection(db, product).updateOne(
            idFilter({ _id: sessionId }),
            updateDoc({
              $set: { status: 'ended', ended_at: new Date(), end_reason: 'probe_error' },
            }),
          ),
        ).catch((updateError: unknown) => {
          warn(`probe_error row update failed session=${sessionId}: ${String(updateError)}`);
        });
        return reject(429, 'maximum concurrent morph sessions reached');
      }
      if (liveRows === 0) {
        // No other row owns a slot, so the counter is stale (the prior holder's
        // row is already ended). Do NOT zero the counter unconditionally: in the
        // window where the prior holder flipped its row to "ended" but has not
        // yet released its slot, a `$set: 0` would clobber that pending release
        // and later double-decrement, over-admitting past MAX_CONCURRENT_SESSIONS.
        // Instead retry the conditional claim briefly — the legitimate holder
        // releases within milliseconds of flipping its row, so the claim wins
        // without clobbering. (A holder that died without releasing is healed by
        // the startup reset / reaper.)
        for (let attempt = 0; attempt < SLOT_RECLAIM_ATTEMPTS; attempt += 1) {
          try {
            claimed = await state.claimSessionSlot(usersColl(db, product), claims.sub, cfg.maxConcurrentSessions);
          } catch (err) {
            warn(`WS session reclaim failed: ${String(err)}`);
            return reject(500, 'internal error');
          }
          if (claimed > 0) break;
          if (attempt < SLOT_RECLAIM_ATTEMPTS - 1) {
            await sleep(SLOT_RECLAIM_BACKOFF_MS << attempt);
          }
        }
      }
    }
    if (claimed === 0) {
      // Slot genuinely held by another live session: end our row WITHOUT
      // releasing a slot (we never claimed one) and reject.
      await mongo(
        state.sessionsCollection(db, product).updateOne(
          idFilter({ _id: sessionId }),
          updateDoc({
            $set: { status: 'ended', ended_at: new Date(), end_reason: 'concurrent_limit' },
          }),
        ),
      ).catch((updateError: unknown) => {
        warn(`concurrent_limit row update failed session=${sessionId}: ${String(updateError)}`);
      });
      return reject(429, 'maximum concurrent morph sessions reached');
    }
    // Commit slot ownership only AFTER the conditional claim succeeds. If this
    // write fails, undo the counter increment and reject instead of creating an
    // unowned slot that a later release could double-count.
    const commit = await state.commitConnectingSlot(state.sessionsCollection(db, product), claims.sub, sessionId)
      .then(
        (value: boolean) => ({ ok: true as const, value }),
        (err: unknown) => ({ ok: false as const, error: err }),
      );
    if (!commit.ok || !commit.value) {
      if (!commit.ok) {
        error(`slot ownership commit failed — rolling back claim session=${sessionId}: ${String(commit.error)}`);
      } else {
        warn(`session ended before slot commit — rolling back claim session=${sessionId}`);
      }
      await mongo(
        usersColl(db, product).updateOne(
          idFilter({ _id: claims.sub }),
          [
            updateDoc({
              $set: {
                active_sessions: {
                  $max: [{ $subtract: [{ $ifNull: ['$active_sessions', 0] }, 1] }, 0],
                },
              },
            }),
          ],
        ),
      ).catch((rollbackError: unknown) => {
        error(`claim rollback failed session=${sessionId}: ${String(rollbackError)}`);
      });
      await mongo(
        state.sessionsCollection(db, product).updateOne(
          idFilter({ _id: sessionId, status: 'connecting' }),
          updateDoc({
            $set: { status: 'ended', ended_at: new Date(), end_reason: 'claim_commit_failed' },
          }),
        ),
      ).catch((updateError: unknown) => {
        warn(`claim_commit_failed row update failed session=${sessionId}: ${String(updateError)}`);
      });
      if (!commit.ok) return reject(500, 'internal error');
      return reject(409, 'session ended before realtime registration');
    }
  }

  // 17. Consume the one-time credential only after every pre-execution gate has
  // passed. Credit, tier, intent and concurrency failures therefore leave it
  // available for a corrected retry. Concurrent valid upgrades still have a
  // single atomic winner here.
  if (livekitCredential !== null) {
    const claimedIntent = await claimLivekitHandshake(db, livekitCredential, q.get('model') ?? null);
    if (!claimedIntent.ok) {
      await state.markSessionEnded(db, product, claims.sub, sessionId, 'handshake_claim_failed');
      return reject(claimedIntent.failure.status, claimedIntent.failure.message);
    }
    const intent = claimedIntent.value;
    if (
      intent.user_id !== claims.sub ||
      intent.product !== product ||
      intent.intent_id !== intentSessionId ||
      intent.token_version !== claims.ver
    ) {
      await state.markSessionEnded(db, product, claims.sub, sessionId, 'handshake_identity_changed');
      return reject(401, 'realtime credential changed during handshake; retry');
    }
  }

  info(`realtime WS accepting client user_id=${claims.sub} session=${sessionId} model=${model}`);

  // 18. THE UPGRADE (`proxy.rs:499`'s position in Rust, moved to the last HTTP
  // gate for `ws`) — every gate that can still be answered with a plain HTTP
  // response has now passed, so the 101 is written only for a kept session.
  // Rust calls `actix_ws::handle` here (`proxy.rs:499`) and gets a deferred
  // response, so a later rejection is still an HTTP error; `ws` writes the 101
  // the moment `handleUpgrade` runs, so accepting any earlier would turn the
  // gates below into a second HTTP response written after the 101.
  const socket = upgrade.accept();

  // Negotiate only the public marker, never the credential-bearing subprotocol
  // (which would reflect the secret into response logs).
  //
  // 19. Frame caps: `max_frame_size(cfg.max_body_bytes)`, `aggregate_continuations()`
  // and `max_continuation_size(cfg.max_body_bytes)`. The route layer maps these
  // to `ws`'s single `maxPayload` cap (§14.3).
  if (negotiatedProtocol !== null) {
    info(`realtime WS negotiated subprotocol marker=${negotiatedProtocol}`);
  }

  // 20. Registry registration (`proxy.rs:916-930`).
  const stop = new StopChannel();
  if (tasks !== null && !tasks.register(sessionId, socket, stop)) {
    await state.markSessionEnded(db, product, claims.sub, sessionId, 'server_capacity');
    await socket.closeFrame(1008, 'server session capacity reached');
    return { kind: 'closed', code: 1008, reason: 'server session capacity reached' };
  }

  // 21. Post-registration liveness recheck (`proxy.rs:932-954`).
  let registrationLive: boolean;
  try {
    registrationLive = await state.registrationIsLive(
      state.sessionsCollection(db, product),
      claims.sub,
      sessionId,
      intentSessionId,
    );
  } catch {
    registrationLive = false;
  }
  if (!registrationLive) {
    if (tasks !== null) await tasks.closeSession(sessionId);
    await state.markSessionEnded(db, product, claims.sub, sessionId, 'registration_ended');
    await socket.closeFrame(1008, 'session ended during registration');
    return { kind: 'closed', code: 1008, reason: 'session ended during registration' };
  }

  // 22. Spawn the proxy task and return (`proxy.rs:956-1002`).
  const tasksForTask = tasks;
  const ctx: ProxySessionCtx = {
    user_id: claims.sub,
    session_id: sessionId,
    model,
    product,
    tier_multiplier: tierMultiplier,
    token_version: claims.ver,
    intent_id: intentSessionId,
  };
  const dial = deps.dialUpstream ?? connectUpstream;
  const runTask = async (): Promise<void> => {
    // Keep one sender alive even when no registry is installed; a closed control
    // channel is treated as a stop request.
    const stopTx = stop;
    try {
      const proxyResult = await runProxy(cfg, db, ctx, socket, stop, dial, state);
      let reason: string;
      if (proxyResult.kind === 'ok') {
        reason = 'client_or_upstream_closed';
      } else {
        warn(`proxy ended with error session=${sessionId}: ${String(proxyResult.error)}`);
        await socket.sendText(jsonText({ type: 'error', error: 'proxy_error' }), CLIENT_CLOSE_TIMEOUT_MS);
        reason = 'error';
      }
      await state.markSessionEnded(db, product, claims.sub, sessionId, reason);
      // Drop the registry entry now that the task is ending — otherwise the
      // registry leaks one handle per WS connection for the process lifetime.
      tasksForTask?.unregister(sessionId);
      await socket.closeFrame(1000, reason);
    } finally {
      stopTx.releaseSender();
    }
  };
  // A teardown failure must never surface as an unhandled rejection: Node treats
  // one as fatal, which would take the whole process down instead of one session.
  void runTask().catch((err: unknown) => {
    error(`realtime proxy task failed session=${sessionId}: ${String(err)}`);
  });

  return { kind: 'handled', subprotocol: negotiatedProtocol };
}

/**
 * `db.users().find_one(...)` in Rust returns a typed `User`; the TS driver hands
 * back a raw document, so the frozen `userFromDocument` projection is applied
 * before the typed `total_credits()` / `hd_entitled()` helpers are used.
 */
function userFromRow(row: Document): User {
  return userFromDocument(row as UserDocument);
}

