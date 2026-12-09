/**
 * WebRTC helper endpoints (ICE servers for clients).
 *
 * Port of `backend/src/routes/webrtc.rs` (39 lines).
 *
 * Authenticated: the STUN/TURN list is handed to the Qt `WebRtcPeer` and may
 * contain paid TURN credentials, so it must never be public (`webrtc.rs:12-13`).
 *
 * ## Field naming (`docs/PARITY-SPEC.md` §2b)
 * The response is built with `serde_json::json!`, so the wire keys are the
 * **literal** macro keys — `iceServers` is camelCase and must stay that way
 * (`webrtc.rs:31`, `:35`). Verified against the two Rust call sites: an array
 * value is wrapped, an object that already carries `iceServers` is echoed
 * verbatim, and the fallback is wrapped too.
 */

import type { AuthUser } from '../auth/middleware.js';
import { authenticateRequest, requireUser } from '../auth/middleware.js';
import type { AppContext, HandlerRequest, HttpResponse, RouteDefinition, RouteModule } from '../lib/http.js';
import { jsonOk } from '../lib/http.js';
import { parseJsonStrict } from '../lib/json.js';

/** `JwtAuth` + `require_user` (`webrtc.rs:16-17`). */
async function authenticatedUser(request: HandlerRequest, app: AppContext): Promise<AuthUser> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  return requireUser(outcome);
}

/**
 * The STUN fallback (`webrtc.rs:18-21`).
 * Public Google STUN servers, in the Rust order, with the literal
 * `urls` key from the `json!` macro body.
 */
const ICE_SERVERS_FALLBACK: readonly unknown[] = [
  { urls: 'stun:stun.l.google.com:19302' },
  { urls: 'stun:stun1.l.google.com:19302' },
];

/** `ice_servers` handler (`webrtc.rs:14-38`). */
export async function iceServers(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  await authenticatedUser(request, app);
  let servers: unknown = ICE_SERVERS_FALLBACK;
  const raw = app.config.iceServersJson;
  if (raw !== null && raw.trim() !== '') {
    // A parse failure silently falls back to the STUN list (`webrtc.rs:23-28`).
    const parsed = parseJsonStrict(raw);
    if (parsed.ok) servers = parsed.value;
  }
  if (Array.isArray(servers)) {
    return jsonOk({ iceServers: servers });
  }
  if (isObjectWithIceServers(servers)) {
    // Echo the whole object unchanged, including any extra operator keys.
    return jsonOk(servers);
  }
  return jsonOk({ iceServers: ICE_SERVERS_FALLBACK });
}

function isObjectWithIceServers(value: unknown): boolean {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return false;
  return Object.prototype.hasOwnProperty.call(value, 'iceServers');
}

/** `configure` (`webrtc.rs:8-10`). */
/** The route list, in Rust registration order (the `RouteModule` shape). */
export const routes: readonly RouteDefinition[] = [{ method: 'GET', path: '/webrtc/ice-servers', handler: iceServers }];

/** `configure` as a `RouteModule`, the shape `src/app.ts`'s registry consumes. */
export const webrtcRoutes: RouteModule = { routes };
