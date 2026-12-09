/**
 * Local MJPEG stream + virtual-camera intent endpoints.
 *
 * Port of `backend/src/routes/stream.rs` (90 lines).
 *
 * **These are echo endpoints**: no handler reads or writes the database, and
 * nothing persists. The actual MJPEG server lives on the desktop
 * (`StreamServer`), so the backend only records the client's intent and answers
 * with the port it should talk to. Adding persistence would change observable
 * behaviour for the Qt client (spec §11.41).
 *
 * `<port>` is `cfg.stream_default_port` (`config.rs:79`, default `4789`).
 */

import type { AuthUser } from '../auth/middleware.js';
import { authenticateRequest, requireUser } from '../auth/middleware.js';
import type { AppContext, HandlerRequest, HttpResponse } from '../lib/http.js';
import { jsonOk } from '../lib/http.js';
import type { RouteDefinition, RouteModule } from '../lib/http.js';

/**
 * `JwtAuth` + `require_user` — the Rust middleware is optional auth, so every
 * handler enforces identity itself with the exact Rust message
 * (`unauthorized: not authenticated`).
 */
async function authenticatedUser(request: HandlerRequest, app: AppContext): Promise<AuthUser> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  return requireUser(outcome);
}

/** `http://127.0.0.1:{port}/stream` — the local StreamServer endpoint. */
function streamUrl(port: number): string {
  return `http://127.0.0.1:${port}/stream`;
}

/** `start` (`stream.rs:20-29`). */
export async function start(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  await authenticatedUser(request, app);
  return jsonOk({
    ok: true,
    port: app.config.streamDefaultPort,
    url: streamUrl(app.config.streamDefaultPort),
    status: 'running',
  });
}

/** `stop` (`stream.rs:31-35`). */
export async function stop(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  await authenticatedUser(request, app);
  return jsonOk({ ok: true, status: 'stopped' });
}

/** `toggle` (`stream.rs:37-46`). */
export async function toggle(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  await authenticatedUser(request, app);
  return jsonOk({
    ok: true,
    port: app.config.streamDefaultPort,
    url: streamUrl(app.config.streamDefaultPort),
    status: 'toggled',
  });
}

/**
 * `frame` (`stream.rs:49-53`).
 * Desktop may push frames locally; the backend acknowledges for telemetry, and
 * the body is deliberately ignored.
 */
export async function frame(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  await authenticatedUser(request, app);
  return jsonOk({ ok: true });
}

/** `status` (`stream.rs:55-59`). */
export async function status(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  await authenticatedUser(request, app);
  return jsonOk({ status: 'idle' });
}

/** `url` (`stream.rs:61-67`). */
export async function url(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  await authenticatedUser(request, app);
  return jsonOk({ url: streamUrl(app.config.streamDefaultPort) });
}

/**
 * `vc_start` (`stream.rs:70-78`).
 * Virtual camera is a native helper on the desktop; the API records intent only.
 */
export async function vcStart(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  await authenticatedUser(request, app);
  return jsonOk({
    ok: true,
    status: 'requested',
    message: 'Start local virtual-camera helper if installed',
  });
}

/** `vc_stop` (`stream.rs:80-84`). */
export async function vcStop(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  await authenticatedUser(request, app);
  return jsonOk({ ok: true, status: 'stopped' });
}

/** `vc_status` (`stream.rs:86-90`). */
export async function vcStatus(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  await authenticatedUser(request, app);
  return jsonOk({ status: 'unavailable', active: false });
}

/** `configure` (`stream.rs:7-17`), in the Rust registration order. */
/** The route list, in Rust registration order (the `RouteModule` shape). */
export const routes: readonly RouteDefinition[] = [
    { method: 'POST', path: '/stream/start', handler: start },
    { method: 'POST', path: '/stream/stop', handler: stop },
    { method: 'POST', path: '/stream/toggle', handler: toggle },
    { method: 'POST', path: '/stream/frame', handler: frame },
    { method: 'GET', path: '/stream/status', handler: status },
    { method: 'GET', path: '/stream/url', handler: url },
    { method: 'POST', path: '/vc/start', handler: vcStart },
    { method: 'POST', path: '/vc/stop', handler: vcStop },
    { method: 'GET', path: '/vc/status', handler: vcStatus },
];

/** `configure` as a `RouteModule`, the shape `src/app.ts`'s registry consumes. */
export const streamRoutes: RouteModule = { routes };
