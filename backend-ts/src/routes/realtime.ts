/**
 * Realtime route registration — the Rust 10-line `routes/realtime.rs`.
 *
 * `routes/realtime.rs:7-11` registers exactly three routes, once, under
 * `/api/v1`:
 *
 *   GET /api/v1/realtime            → Decart signaling proxy
 *   GET /api/v1/realtime/v1/stream  → same, subprotocol/`?api_key=` credential form
 *   GET /api/v1/ws                  → balance push socket
 *
 * ## This module owns none of the proxy
 *
 * The ownership split follows the Rust module graph, and this file is the thin
 * edge of it:
 *
 *   - `src/realtime/proxy.ts` (`realtime/proxy.rs`, 3,292 lines) owns
 *     `realtime_ws`, `ProxyTasks`, the admission gates, the upstream dial, the
 *     signaling relay, billing and teardown, and the balance socket's peer
 *     `src/realtime/balance-ws.ts` owns `balance_ws`.
 *   - `./streaming.ts` (`routes/streaming.rs`, 1,320 lines) owns the session
 *     state machine: `claimSessionSlot`, `commitConnectingSlot`,
 *     `endSessionRowAndRelease`, `finishPendingSessionStop`, the reaper, the
 *     reconcilers, the slot healer and the billing watermark.
 *   - `src/services/streaming.ts` (`services/streaming.rs`) owns the operator
 *     kill switch.
 *
 * ## Why an upgrade adapter exists here at all
 *
 * `src/lib/http.ts` is an HTTP handler contract, and a WebSocket upgrade is not
 * an HTTP response. Fastify exposes upgrades through `server.on('upgrade')`,
 * which hands over a raw `(req, socket, head)` triple with no reply to hijack
 * (spec §14 hazard 4). This module is therefore the seam that:
 *
 *   1. runs every gate that can still be answered with a plain HTTP response
 *      (origin, kill switch, IP limit, credential parse, throttles, credit),
 *   2. completes the 101 handshake — including the `Sec-WebSocket-Protocol`
 *      echo, which carries only the public marker and never the credential —
 *      exactly where Rust calls `actix_ws::handle` (`proxy.rs:499`),
 *   3. translates a WS close code/reason back onto the raw socket when the
 *      proxy decides the session must die after the upgrade.
 *
 * No session, claim, billing, reaper or reconciliation logic lives here.
 */

import type { Duplex } from 'stream';
import type { IncomingMessage } from 'http';
import { WebSocket, WebSocketServer } from 'ws';

import { parseLivekitProtocols, ProxyTasks, realtimeSocketFromWebSocket, realtimeWs } from '../realtime/proxy.js';
import { setSessionCloser } from './streaming.js';
import type {
  RealtimeDeps,
  RealtimeHandshakeRequest,
  RealtimeUpgradeHandle,
} from '../realtime/proxy.js';
import { balanceWs, balanceSocketFromWebSocket } from '../realtime/balance-ws.js';
import type { BalanceDeps, BalanceHandshakeRequest, BalanceUpgradeHandle } from '../realtime/balance-ws.js';
import type { AppContext, RouteDefinition, RouteModule } from '../lib/http.js';

/**
 * `web::Data<ProxyTasks>` (`main.rs:300`, `main.rs:547`).
 *
 * Rust installs one registry as actix app data; the singleton is the Node
 * equivalent, and `installRealtimeRegistry` below hands it to the server so the
 * runtime reaper and the graceful-shutdown drain can close an orphaned Decart
 * stream. `realtime/proxy.ts` exports the class but not an instance, because
 * the instance belongs to whoever mounts the routes.
 */
export const proxyTasks: ProxyTasks = new ProxyTasks();

/**
 * Install the registry with `src/server.ts`'s `installProxyRegistry`, so
 * `reapStaleSessions` / `cleanupStartupOrphans` re-signal locally registered
 * proxies and shutdown drains them (`server.ts` `ProxyRegistry extends
 * SessionCloser`). Imported lazily: a static import would put a cycle through
 * `app.ts` into the module graph.
 */
export async function installRealtimeRegistry(): Promise<void> {
  const { installProxyRegistry } = await import('../server.js');
  // `ProxyTasks.closeSession` / `closeAll` now return `Promise<void>` (impl-realtime
  // made them async to match `SessionCloser`), so the seam needs no adapter.
  installProxyRegistry(proxyTasks);
}

/**
 * Publish the registry to the streaming state machine.
 *
 * Rust hands `session_end` the `ProxyTasks` app data at request time; this module
 * is the upgrade layer that owns the registry, so it installs the same instance
 * into `./streaming.js` when it is loaded. That import is one-directional —
 * `streaming.ts` imports nothing from this module — which is what keeps the
 * module graph acyclic (`realtime/proxy.ts` → `streaming.ts` for the state
 * machine, this module → `proxy.ts` for the class).
 */
setSessionCloser(proxyTasks);

/** The three WS routes are upgrades, not request/response handlers. */
export const routes: readonly RouteDefinition[] = [];

/** The `RouteModule` shape `src/app.ts`'s registry consumes for this slot. */
export const realtimeRoutes: RouteModule = { routes };

// ── the upgrade transport ─────────────────────────────────────────────────

/** One header value as a string (Node gives `string | string[] | undefined`). */
function singleHeader(value: string | string[] | undefined): string | null {
  if (typeof value === 'string') return value;
  if (Array.isArray(value)) return value[0] ?? null;
  return null;
}

/** A `HeaderReader` over Node's raw header map, for the frozen helpers. */
function nodeHeaders(request: IncomingMessage): { get(name: string): string | null } {
  return {
    get: (name: string): string | null => singleHeader(request.headers[name.toLowerCase()]),
  };
}

/**
 * The subprotocol marker to answer, computed from the request itself: the SDK
 * paths carry the credential as a subprotocol, and only the marker
 * (`livekit` or `livemorph.realtime`) may ever be echoed back
 * (`proxy.rs:891-898`, spec §11.12).
 */
function negotiatedMarker(request: IncomingMessage): string | null {
  const parsed = parseLivekitProtocols(singleHeader(request.headers['sec-websocket-protocol']));
  return parsed.ok ? parsed.value.negotiate : null;
}

/** Subprotocol markers, installed before each `handleUpgrade` call. */
const selectedProtocols = new WeakMap<IncomingMessage, string>();

/**
 * Complete the 101 handshake, answering the negotiated marker when there is
 * one. `maxPayload` stands in for actix's `max_frame_size` +
 * `aggregate_continuations()` (`proxy.rs:902-906`, spec §14 hazard 3).
 */
function performHandshake(
  request: IncomingMessage,
  socket: Duplex,
  head: Buffer,
  marker: string | null,
  maxBodyBytes: number,
): WebSocket {
  const key = singleHeader(request.headers['sec-websocket-key']);
  if (key === null) throw new Error('missing sec-websocket-key');
  if (marker !== null) selectedProtocols.set(request, marker);
  const server = new WebSocketServer({
    noServer: true,
    maxPayload: maxBodyBytes,
    handleProtocols: (_protocols: Set<string>, req: IncomingMessage): string | false =>
      selectedProtocols.get(req) ?? false,
  });
  // `ws` invokes the callback synchronously at the end of `completeUpgrade`,
  // which is what lets `accept()` stay synchronous like actix's handle.
  const seat: { opened: WebSocket | null } = { opened: null };
  try {
    server.handleUpgrade(request, socket, head, (ws: WebSocket) => {
      seat.opened = ws;
    });
  } catch (err: unknown) {
    throw err instanceof Error ? err : new Error(String(err));
  }
  if (seat.opened === null) throw new Error('websocket handshake did not complete');
  return seat.opened;
}

/**
 * Write one pre-upgrade rejection. These are actix `Error*` responses: a plain
 * `message` body with `status`, never the `AppError` envelope (spec §8).
 */
async function upgradeHttpError(socket: Duplex, status: number, message: string): Promise<void> {
  const reason = REASONS[status] ?? 'error';
  await new Promise<void>((resolve) => {
    socket.end(
      [
        `HTTP/1.1 ${status} ${reason}`,
        'content-type: text/plain; charset=utf-8',
        'cache-control: no-store',
        `content-length: ${Buffer.byteLength(message, 'utf8')}`,
        '',
        message,
      ].join('\r\n'),
      () => {
        resolve();
      },
    );
  });
}

const REASONS: Readonly<Record<number, string>> = {
  400: 'Bad Request',
  401: 'Unauthorized',
  403: 'Forbidden',
  409: 'Conflict',
  429: 'Too Many Requests',
  500: 'Internal Server Error',
  502: 'Bad Gateway',
  503: 'Service Unavailable',
};

/** Bounded close, mirroring every `timeout(CLIENT_CLOSE_TIMEOUT, …)` in Rust. */
async function closeWithCode(socket: WebSocket, code: number, reason: string): Promise<void> {
  if (socket.readyState !== WebSocket.OPEN) return;
  await new Promise<void>((resolve) => {
    let settled = false;
    const settle = (): void => {
      if (settled) return;
      settled = true;
      resolve();
    };
    try {
      socket.close(code, truncate(reason));
    } catch {
      settle();
      return;
    }
    setTimeout(settle, 250);
    socket.once('close', settle);
  });
}

/**
 * `ws`'s `close()` rejects a reason longer than 123 **bytes** and throws on a
 * non-UTF-8 boundary, so every dynamic reason is truncated here
 * (spec §14 hazard 2).
 */
function truncate(reason: string): string {
  const encoded = Buffer.from(reason, 'utf8');
  if (encoded.length <= 123) return reason;
  let end = 123;
  for (;;) {
    const byte = encoded[end];
    if (byte === undefined || (byte & 0xc0) !== 0x80) break;
    end -= 1;
  }
  return encoded.subarray(0, end).toString('utf8');
}

/** The request shape both WS entry points consume, in the actix form. */
function handshakeRequest(request: IncomingMessage, path: string): { query: string; path: string } {
  const url = request.url ?? '/';
  const questionMark = url.indexOf('?');
  return {
    // Raw, undecoded, WITHOUT the leading `?` — exactly `req.query_string()`.
    query: questionMark === -1 ? '' : url.slice(questionMark + 1),
    path,
  };
}

/** The deferred `actix_ws::handle` handle, completed only after every gate. */
/** A holder for the socket `accept()` produces, so the caller can still close it. */
interface UpgradeSeat {
  opened: WebSocket | null;
}

function realtimeUpgradeHandle(
  request: IncomingMessage,
  socket: Duplex,
  head: Buffer,
  maxBodyBytes: number,
  seat: UpgradeSeat,
): RealtimeUpgradeHandle {
  return {
    accept(): ReturnType<typeof realtimeSocketFromWebSocket> {
      if (seat.opened !== null) throw new Error('upgrade already accepted');
      seat.opened = performHandshake(request, socket, head, negotiatedMarker(request), maxBodyBytes);
      return realtimeSocketFromWebSocket(seat.opened);
    },
  };
}

/** The same deferred handle for the balance socket (`balance_ws.rs:112`). */
function balanceUpgradeHandle(
  request: IncomingMessage,
  socket: Duplex,
  head: Buffer,
  maxBodyBytes: number,
  seat: UpgradeSeat,
): BalanceUpgradeHandle {
  return {
    accept(): ReturnType<typeof balanceSocketFromWebSocket> {
      if (seat.opened !== null) throw new Error('upgrade already accepted');
      seat.opened = performHandshake(request, socket, head, null, maxBodyBytes);
      return balanceSocketFromWebSocket(seat.opened);
    },
  };
}

// ── the two upgrade entry points ──────────────────────────────────────────

/**
 * `GET /api/v1/realtime` and `GET /api/v1/realtime/v1/stream`.
 *
 * Every gate inside `realtimeWs` runs before `upgrade.accept()`, so a rejection
 * never burns a one-time credential and never writes to Mongo (spec §6.1,
 * §11.11). Only a rejection that arrives *after* the upgrade is answered with a
 * WS close frame, exactly as Rust does with `session.close(Some(CloseReason))`.
 */
export async function realtimeUpgrade(
  request: IncomingMessage,
  socket: Duplex,
  head: Buffer,
  app: AppContext,
): Promise<void> {
  const { query, path } = handshakeRequest(request, request.url ?? '/');
  const req: RealtimeHandshakeRequest = {
    headers: nodeHeaders(request),
    query,
    path,
    peerAddress: request.socket.remoteAddress ?? null,
  };
  const seat: UpgradeSeat = { opened: null };
  const deps: RealtimeDeps = {
    cfg: app.config,
    db: app.db,
    tasks: proxyTasks,
    upgrade: realtimeUpgradeHandle(request, socket, head, app.config.maxBodyBytes, seat),
  };
  let result;
  try {
    result = await realtimeWs(req, deps);
  } catch (err: unknown) {
    // A gate threw rather than returning a rejection (a converter error): the
    // socket may already be upgraded, so close it rather than leave it hanging.
    if (seat.opened !== null) await closeWithCode(seat.opened, 1011, 'internal error');
    else await upgradeHttpError(socket, 500, err instanceof Error ? err.message : String(err));
    return;
  }
  if (result.kind === 'rejected') {
    await upgradeHttpError(socket, result.status, result.message);
    return;
  }
  if (result.kind === 'closed') {
    // The socket was already upgraded inside `accept()`; only the coded close
    // frame is left for this layer to write.
    if (seat.opened !== null) await closeWithCode(seat.opened, result.code, result.reason);
    return;
  }
  // `handled`: the 101 answer (with the public subprotocol marker) was written
  // by `accept()`; the proxy task now owns the socket.
}

/** `GET /api/v1/ws` — the balance push socket (`routes/realtime.rs:10`). */
export async function balanceUpgrade(
  request: IncomingMessage,
  socket: Duplex,
  head: Buffer,
  app: AppContext,
): Promise<void> {
  const { query } = handshakeRequest(request, request.url ?? '/');
  const req: BalanceHandshakeRequest = {
    headers: nodeHeaders(request),
    query,
    peerAddress: request.socket.remoteAddress ?? null,
  };
  const seat: UpgradeSeat = { opened: null };
  const deps: BalanceDeps = {
    cfg: app.config,
    db: app.db,
    upgrade: balanceUpgradeHandle(request, socket, head, app.config.maxBodyBytes, seat),
  };
  let result;
  try {
    result = await balanceWs(req, deps);
  } catch (err: unknown) {
    if (seat.opened !== null) await closeWithCode(seat.opened, 1011, 'internal error');
    else await upgradeHttpError(socket, 500, err instanceof Error ? err.message : String(err));
    return;
  }
  if (result.kind === 'rejected') {
    await upgradeHttpError(socket, result.status, result.message);
  }
}

/**
 * The `server.on('upgrade')` dispatcher for `src/app.ts` / `src/server.ts`.
 *
 * Path dispatch mirrors `routes/realtime.rs:8-10`: both `/realtime` and
 * `/realtime/v1/stream` reach the same handler — only the subprotocol/`?api_key=`
 * credential form differs, and that is decided inside the proxy.
 */
export async function realtimeUpgradeHandler(
  request: IncomingMessage,
  socket: Duplex,
  head: Buffer,
  app: AppContext,
): Promise<void> {
  const path = (request.url ?? '/').split('?')[0] ?? '';
  if (path.endsWith('/realtime')) {
    await realtimeUpgrade(request, socket, head, app);
    return;
  }
  if (path.endsWith('/realtime/v1/stream')) {
    await realtimeUpgrade(request, socket, head, app);
    return;
  }
  if (path === '/api/v1/ws' || path.endsWith('/ws')) {
    await balanceUpgrade(request, socket, head, app);
    return;
  }
  socket.destroy();
}

/** Re-exported for the app/upgrade wiring and the tests. */
export { closeWithCode as closeUpgradeSocket };
