/**
 * Health, version and metrics.
 *
 * Port of `backend/src/routes/health.rs` (117 lines).
 *
 * `/health/live` is a dependency-free liveness probe for load balancers: the
 * process is alive even when Mongo is degraded (`health.rs:17-22`). Readiness
 * stays on `/health`.
 *
 * `/health` is unauthenticated, so it must NOT disclose which payment providers
 * or products are configured — only a status, a version and the secondary
 * store's reachability (`health.rs:61-64`).
 */

import type { AuthUser } from '../auth/middleware.js';
import { authenticateRequest, requireUser } from '../auth/middleware.js';
import { PACKAGE_VERSION } from '../lib/config.js';
import type { AnyCollection, Db } from '../lib/db.js';
import { sessions, users } from '../lib/db.js';
import { forbidden, rateLimited } from '../lib/errors.js';
import type { AppContext, HandlerRequest, HttpResponse } from '../lib/http.js';
import { jsonOk, requestClientIp } from '../lib/http.js';
import type { RouteDefinition, RouteModule } from '../lib/http.js';
import { checkRateLimit } from '../lib/ratelimit.js';
import { productAsStr } from '../lib/product.js';

/** `JwtAuth` + `require_user`. */
async function authenticatedUser(request: HandlerRequest, app: AppContext): Promise<AuthUser> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  return requireUser(outcome);
}

/**
 * The 5-second Mongo ping cache (`health.rs:28-47`).
 * LB probes can hit this constantly; caching keeps a health flood from turning
 * into a Mongo read storm. Process-local, exactly like the Rust `LazyLock`.
 */
interface PingCacheEntry {
  readonly at: number;
  readonly mongo_ok: boolean;
  readonly mongo_secondary_ok: boolean;
}

let pingCache: PingCacheEntry | null = null;
const PING_CACHE_MS = 5_000;

/** Test-only reset of the process-local ping cache. */
export function resetHealthPingCacheForTests(): void {
  pingCache = null;
}

async function pingBoth(handle: Db): Promise<readonly [boolean, boolean]> {
  const cached = pingCache;
  if (cached !== null && Date.now() - cached.at < PING_CACHE_MS) {
    return [cached.mongo_ok, cached.mongo_secondary_ok];
  }
  const mongoOk = await ping(handle.db);
  const mongoSecondaryOk = await ping(handle.dbSecondary);
  pingCache = { at: Date.now(), mongo_ok: mongoOk, mongo_secondary_ok: mongoSecondaryOk };
  return [mongoOk, mongoSecondaryOk];
}

async function ping(database: Db['db']): Promise<boolean> {
  try {
    await database.command({ ping: 1 });
    return true;
  } catch {
    return false;
  }
}

/** `health_live` (`health.rs:19-22`). */
export function healthLive(): Promise<HttpResponse> {
  return Promise.resolve(jsonOk({ status: 'ok' }));
}

/** `health` (`health.rs:24-66`). */
export async function health(_request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const [mongoOk, mongoSecondaryOk] = await pingBoth(app.db);
  const healthy = mongoOk && mongoSecondaryOk;
  return jsonOk(
    {
      status: healthy ? 'ok' : 'degraded',
      version: PACKAGE_VERSION,
      // Kept for the integration suite; no provider flags / product list /
      // latency here — /health is unauthenticated, so it must not disclose
      // which payment providers or products are configured.
      mongo_secondary: mongoSecondaryOk,
    },
    healthy ? 200 : 503,
  );
}

/** `version` (`health.rs:68-75`). */
export function version(): Promise<HttpResponse> {
  return Promise.resolve(
    jsonOk({
    version: PACKAGE_VERSION,
      name: 'platform-backend',
      products: ['livemorph', productAsStr('secondary')],
    }),
  );
}

/** The rate-limit tuple for `/metrics` (`health.rs:87`). */
const METRICS_RATE_MAX = 10;
const METRICS_RATE_WINDOW = 60;

/** `metrics` (`health.rs:77-116`). */
export async function metrics(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  await authenticatedUser(request, app);
  // Admin-only: global counts are operational data, not user data. Rate-limit
  // BEFORE the secret compare (no timing oracle on the secret).
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'metrics', METRICS_RATE_MAX, METRICS_RATE_WINDOW)) {
    throw rateLimited('too many metrics requests');
  }
  const expected = app.config.adminSecret ?? '';
  const provided = request.headers.get('x-admin-secret') ?? '';
  if (expected === '' || !constantTimeEqual(expected, provided)) {
    throw forbidden('admin secret required');
  }
  // Lightweight operational snapshot (not Prometheus text — JSON for simplicity).
  const userCount = await countAll(users(app.db));
  const sessionsLive = await sessions(app.db).countDocuments({
    status: { $in: ['connecting', 'live', 'generating'] },
  });
  return jsonOk({
    users: userCount,
    live_sessions: sessionsLive,
    credits_per_second: app.config.creditsPerSecond,
    version: PACKAGE_VERSION,
  });
}

async function countAll(collection: AnyCollection): Promise<number> {
  try {
    return await collection.estimatedDocumentCount();
  } catch {
    return 0;
  }
}

/** `subtle::ConstantTimeEq::ct_eq` on the two byte strings. */
function constantTimeEqual(expected: string, provided: string): boolean {
  const a = Buffer.from(expected, 'utf8');
  const b = Buffer.from(provided, 'utf8');
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let index = 0; index < a.length; index += 1) {
    diff |= (a[index] ?? 0) ^ (b[index] ?? 0);
  }
  return diff === 0;
}

/** `configure` (`health.rs:10-15`), in the Rust registration order. */
/** The route list, in Rust registration order (the `RouteModule` shape). */
export const routes: readonly RouteDefinition[] = [
    { method: 'GET', path: '/health/live', handler: healthLive },
    { method: 'GET', path: '/health', handler: health },
    { method: 'GET', path: '/app/version', handler: version },
    { method: 'GET', path: '/metrics', handler: metrics },
  ];

/** `configure` as a `RouteModule`, the shape `src/app.ts`'s registry consumes. */
export const healthRoutes: RouteModule = { routes };
