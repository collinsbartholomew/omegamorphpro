/**
 * Unified update-check + support-ticket routes.
 *
 * Port of `backend/src/routes/app.rs` (231 lines). Note the Rust module is named
 * `app` but the mounted paths are `/update/check` and `/support/tickets` (not
 * under an `/app` prefix) — the `#[post]` attributes are authoritative.
 *
 * §2b: `update_payload` is a `json!` body, so the wire keys are the literal ones
 * (including the intentional duplicates `force`/`forceUpdate` and
 * `download_url`/`url`), NOT snake_case-renamed.
 */

import {
  type AppContext,
  type HandlerRequest,
  type HttpResponse,
  type RouteModule,
  requestClientIp,
  jsonOk,
} from '../lib/http.js';
import { authenticateRequest, requireUser, type AuthUser } from '../auth/middleware.js';
import { isAppError } from '../lib/errors.js';
import { checkRateLimit } from '../lib/ratelimit.js';
import { productFromHeadersQuery, productAsStr } from '../lib/product.js';
import { type DocumentRow } from '../lib/document.js';

import { newId } from '../lib/crypto.js';
import { PACKAGE_VERSION, isProductionConfig, type Config } from '../lib/config.js';
import {
  appDownloadUrl,
  appForceUpdate,
  appLatestVersion,
  appUpdateNotes,
  appUpdateSha256,
} from '../lib/runtime-env.js';

/** Every collection id in this service is a string uuid; relax the driver's
 *  `_id: ObjectId` default by declaring `_id: string` on the schema. */

/**
 * Substitute the `{platform}` placeholder in the artifact URL and its digest.
 *
 * Identical to Rust's `substitute_platform`: Qt's `QSysInfo::productType()`
 * yields "linux"/"windows"/"macos"/"osx"/"freebsd", so only the three supported
 * families are substituted; an unknown platform leaves the template literal and
 * `artifact_ready` stays false for it.
 */
export function substitutePlatform(value: string, platform: string): string {
  const normalized = normalizeUpdatePlatform(platform);
  if (normalized === null) return value;
  return value.replaceAll('{platform}', normalized);
}

/** The Qt product type → release-asset platform, or null for an unsupported OS. */
function normalizeUpdatePlatform(platform: string): 'linux' | 'windows' | 'macos' | null {
  switch (platform.trim().toLowerCase()) {
    case 'linux':
      return 'linux';
    case 'windows':
    case 'win':
      return 'windows';
    case 'macos':
    case 'osx':
    case 'mac':
    case 'darwin':
      return 'macos';
    default:
      return null;
  }
}

/** `update_payload(cfg, platform)` — the shared update/version payload. */
function updatePayload(cfg: Config, platform: string): Record<string, unknown> {
  const latest = appLatestVersion();
  const current = PACKAGE_VERSION;
  const download = substitutePlatform(appDownloadUrl(), platform);
  const notes = appUpdateNotes();
  const sha256 = substitutePlatform(appUpdateSha256(), platform);
  const force = appForceUpdate();
  const urlOk = isProductionConfig(cfg)
    ? download.startsWith('https://')
    : download.startsWith('https://') || download.startsWith('http://');
  const shaOk = sha256.length === 64 && /^[0-9a-fA-F]+$/.test(sha256);
  const artifactReady = urlOk && shaOk;
  const available = latest !== current && latest !== '' && artifactReady;
  return {
    update_available: available,
    artifact_ready: artifactReady,
    force,
    forceUpdate: force,
    current_version: current,
    latest_version: latest,
    latest,
    download_url: download,
    url: download,
    sha256,
    notes,
    products: [productAsStr('livemorph'), productAsStr('secondary')],
  };
}

/** `apply_client_version` — re-evaluate update_available against the client's version. */
function applyClientVersion(payload: Record<string, unknown>, clientVersion: string): void {
  const trimmed = clientVersion.trim();
  if (trimmed === '') return;
  const latest = typeof payload['latest_version'] === 'string' ? (payload['latest_version']) : '';
  const artifactReady = payload['artifact_ready'] === true;
  payload['current_version'] = trimmed;
  payload['update_available'] = latest !== '' && latest !== trimmed && artifactReady;
}

/** Rust `value.chars().take(count).collect::<String>()` — `count` Unicode scalars. */
function charsTake(value: string, count: number): string {
  return Array.from(value).slice(0, count).join('');
}

function checkUpdates(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const bodyObject =
    request.body !== null && typeof request.body === 'object'
      ? (request.body as Record<string, unknown>)
      : {};
  const rawPlatform = typeof bodyObject['platform'] === 'string' ? bodyObject['platform'] : '';
  const payload = updatePayload(app.config, rawPlatform);
  if (request.body !== null && typeof request.body === 'object') {
    const body = request.body as Record<string, unknown>;
    const platform = typeof body['platform'] === 'string' ? body['platform'] : null;
    payload['platform'] = platform;
    const version = typeof body['version'] === 'string' ? (body['version']) : '';
    applyClientVersion(payload, version);
  }
  return Promise.resolve(jsonOk(payload));
}

async function supportTickets(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'support-ticket', 5, 60)) {
    return jsonOk({ error: 'rate_limited', message: 'too many tickets — try again in 60 seconds' }, 429);
  }
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  let user: AuthUser;
  try {
    user = requireUser(outcome);
  } catch (error) {
    if (isAppError(error)) return jsonOk({ error: error.code, message: error.message }, 401);
    throw error;
  }
  const body =
    request.body !== null && typeof request.body === 'object'
      ? (request.body as Record<string, unknown>)
      : {};
  const subjectRaw = typeof body['subject'] === 'string' ? (body['subject']) : 'General';
  const subject = charsTake(subjectRaw.trim(), 200);
  const messageRaw = typeof body['message'] === 'string' ? (body['message']) : '';
  const message = charsTake(messageRaw.trim(), 4000);
  if (subject === '' || message === '') {
    return jsonOk({ ok: false, error: 'subject and message must not be empty' }, 400);
  }
  const dbHandle = product === 'secondary' ? app.db.dbSecondary : app.db.db;
  const coll = dbHandle.collection<DocumentRow>('support_tickets');
  let open: number;
  try {
    open = await coll.countDocuments({ user_id: user.user_id, status: 'open' });
  } catch {
    return jsonOk({ ok: false, error: 'failed to save ticket' }, 500);
  }
  if (open >= 20) {
    return jsonOk({ ok: false, error: 'too many open tickets — wait for support to respond' }, 429);
  }
  const ticketId = newId();
  try {
    await coll.insertOne({
      _id: ticketId,
      product: productAsStr(product),
      user_id: user.user_id,
      email: user.email,
      subject,
      message,
      status: 'open',
      created_at: new Date().toISOString(),
    });
  } catch {
    return jsonOk({ ok: false, error: 'failed to save ticket' }, 500);
  }
  return jsonOk({ ok: true, ticket_id: ticketId });
}

const routes: RouteModule = {
  routes: [
    { method: 'POST', path: '/update/check', handler: checkUpdates, parseBody: 'json' },
    { method: 'POST', path: '/support/tickets', handler: supportTickets, parseBody: 'json' },
  ],
};

export { routes };
export default routes;
