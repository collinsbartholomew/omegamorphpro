/**
 * The Fastify application: middleware chain + route registration.
 *
 * Port of the `App::new()` factory and its `.wrap()`/`.configure()` chain in
 * `backend/src/main.rs:484-549`.
 *
 * Middleware runs in the REVERSE of the Rust `.wrap()` registration order, so the
 * chain is registered here in that reverse order and a request flows:
 *
 *   logger → HtmlCsp → DefaultHeaders → Cors → JwtAuth → routes
 *
 * exactly as `main.rs:520-523` documents. CSP is content-type aware
 * (`main.rs:655-718`): strict `default-src 'none'; frame-ancestors 'none'` for
 * every API response, with inline script/style allowed only for the two
 * `text/html` fallback pages (OAuth return + payment browser return).
 *
 * `main.rs:488-490` keeps the whole service under a single `/api/v1` scope, and
 * product identity travels only in headers/query/body, so there are no
 * product-named scopes or root-level aliases.
 */

import Fastify, {
  type FastifyInstance,
  type FastifyReply,
  type FastifyRequest,
} from 'fastify';
import cors from '@fastify/cors';

import type { Config } from './lib/config.js';
import { isProductionConfig } from './lib/config.js';
import type { Db } from './lib/db.js';
import { authenticateRequest, type AuthOutcome } from './auth/middleware.js';
import { internal, isAppError, type AppError } from './lib/errors.js';
import {
  applyResponse,
  requestFromFastify,
  storeRawBody,
  type RouteDefinition,
  type RouteModule,
} from './lib/http.js';
import { info, error as logError } from './lib/logger.js';
import { healthRoutes } from './routes/health.js';
import { bootstrapRoutes } from './routes/bootstrap.js';
import { authModule } from './routes/auth.js';
import { catalogRoutes } from './routes/catalog.js';
import { webrtcRoutes } from './routes/webrtc.js';
import { paymentsRoutes } from './routes/payments.js';
import { routes as creditsRoutes } from './routes/credits.js';
import { streamRoutes } from './routes/stream.js';
import { recordingRoutes } from './routes/recording.js';
import { realtimeRoutes } from './routes/realtime.js';
import { routes as keysRoutes } from './routes/keys.js';
import { routes as settingsRoutes } from './routes/settings.js';
import { routes as appRoutes } from './routes/app.js';
import { streamingRoutes } from './routes/streaming.js';
import { routes as referralRoutes } from './routes/referral.js';
import { routes as creatorRoutes } from './routes/creator.js';
import { routes as activationRoutes } from './routes/activation.js';
import { routes as publicRoutes } from './routes/public.js';
import { routes as userCharacterRoutes } from './routes/user-characters.js';
import { routes as downloadsRoutes } from './routes/downloads.js';
import { presetsRoutes } from './routes/presets.js';
import { userRoutes } from './routes/user.js';
import { realtimeTokenRoutes } from './routes/realtime_token.js';
import { miscRoutes } from './routes/misc.js';

/** Everything the app needs to build. `db` is null until the DB step runs. */
export interface AppDeps {
  readonly cfg: Config;
  readonly db: Db | null;
}

/** JwtAuth attaches the optional-auth outcome here; handlers re-read identity. */
declare module 'fastify' {
  interface FastifyRequest {
    auth?: AuthOutcome;
  }
}

/** API/JSON responses: no script, no styles, no framing. */
const CSP_API = "default-src 'none'; frame-ancestors 'none'";

/** The two `text/html` fallback pages need inline script (the redirect) + style. */
const CSP_HTML =
  "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; frame-ancestors 'none'";

/** Fastify headers are `string | string[] | number | undefined`. */
function headerString(value: unknown): string {
  if (value === undefined || value === null) return '';
  if (typeof value === 'number') return String(value);
  if (Array.isArray(value)) {
    const first: unknown = value[0];
    return typeof first === 'string' ? first : '';
  }
  return typeof value === 'string' ? value : '';
}

/**
 * DefaultHeaders (`main.rs:529-540`) + HtmlCsp (`main.rs:661-718`).
 *
 * Applied to EVERY response by one onSend hook: handler replies, error-handler
 * replies, and CORS preflight all carry the five security headers, the
 * content-type-aware CSP, and `cache-control: no-store`. A handler that set its
 * own cache policy (via `applyResponse`, which runs first) keeps it — the same
 * outcome as Rust's `HttpResponse` winning over the middleware default.
 */
function applyGlobalHeaders(reply: FastifyReply): void {
  reply.header('x-content-type-options', 'nosniff');
  reply.header('x-frame-options', 'DENY');
  reply.header('referrer-policy', 'no-referrer');
  reply.header('permissions-policy', 'camera=(), microphone=(), geolocation=()');
  reply.header('strict-transport-security', 'max-age=31536000; includeSubDomains; preload');
  if (reply.getHeader('cache-control') === undefined) {
    reply.header('cache-control', 'no-store');
  }
  const contentType = headerString(reply.getHeader('content-type')).toLowerCase();
  reply.header('content-security-policy', contentType.startsWith('text/html') ? CSP_HTML : CSP_API);
}

/** `build_cors` (`main.rs:608-653`): production allow-list vs permissive dev. */
function buildCors(cfg: Config): Record<string, unknown> {
  const methods = ['GET', 'POST', 'PUT', 'DELETE', 'OPTIONS'];
  const allowedHeaders = [
    'authorization',
    'accept',
    'content-type',
    'x-frontend-id',
    'x-client-product',
    'x-device-id',
    'x-app-version',
  ];
  if (isProductionConfig(cfg)) {
    const origins = (cfg.corsOrigins ?? '')
      .split(',')
      .map((origin) => origin.trim())
      .filter((origin) => origin !== '');
    if (origins.length === 0) {
      info('CORS: production with empty CORS_ORIGINS — denying browser cross-origin');
      return { origin: false, methods, allowedHeaders, maxAge: 3600 };
    }
    return { origin: origins, methods, allowedHeaders, maxAge: 3600 };
  }
  return { origin: true, methods, allowedHeaders, maxAge: 3600 };
}

/** One slot of the route table, in Rust registration order (`main.rs:491-513`). */
interface RouteSlot {
  readonly name: string;
  readonly owner: string;
  /** Set to the module once its route file exports a `routes` array (RouteModule). */
  readonly module: RouteModule | undefined;
}

/**
 * `main.rs:491-513` — the order is the contract. `payments:webhooks` precedes
 * `payments` because the webhook routes must never fall through to the
 * authenticated payment scope. Each `module` is wired in by its owner as the
 * route file lands and conforms to the `RouteModule` shape in `lib/http.ts`;
 * `undefined` means "not ported yet".
 */
const ROUTE_REGISTRY: readonly RouteSlot[] = [
  // `main.rs:491-513`. The order is the contract, and `payments:webhooks` MUST
  // precede `payments` so a webhook never falls through to the authenticated
  // payment scope. Each entry names its Rust module and its owner.
  { name: 'health', owner: 'main.rs:492', module: healthRoutes },
  { name: 'bootstrap', owner: 'main.rs:493', module: bootstrapRoutes },
  { name: 'auth:public + protected', owner: 'main.rs:494-497', module: authModule },
  { name: 'catalog', owner: 'main.rs:498', module: catalogRoutes },
  { name: 'webrtc', owner: 'main.rs:499', module: webrtcRoutes },
  // Rust registers `configure_webhooks` before `configure` on the SAME service
  // config (main.rs:500-501), so a webhook is matched before any authenticated
  // payment route. `routes/payments.ts` therefore emits its webhook routes first
  // in its own `routes` array (impl-payments verified this), which reproduces the
  // order inside one module. Registering the module twice would be a duplicate
  // route, not a replica of the Rust order.
  { name: 'payments (webhooks first)', owner: 'main.rs:500-501', module: paymentsRoutes },
  { name: 'credits', owner: 'main.rs:502', module: creditsRoutes },
  { name: 'stream', owner: 'main.rs:503', module: streamRoutes },
  { name: 'recording', owner: 'main.rs:504', module: recordingRoutes },
  // The three WS routes are upgrades, not request/response handlers: they are
  // mounted by `server.on('upgrade')` via `realtimeUpgradeHandler`, so the
  // module's `routes` array is deliberately empty.
  { name: 'realtime', owner: 'main.rs:505', module: realtimeRoutes },
  { name: 'keys', owner: 'main.rs:506', module: keysRoutes },
  { name: 'settings', owner: 'main.rs:507', module: settingsRoutes },
  { name: 'app', owner: 'main.rs:508', module: appRoutes },
  { name: 'streaming', owner: 'main.rs:509', module: streamingRoutes },
  { name: 'referral', owner: 'main.rs:510', module: referralRoutes },
  { name: 'creator', owner: 'main.rs:511', module: creatorRoutes },
  { name: 'activation', owner: 'main.rs:512', module: activationRoutes },
  { name: 'public', owner: 'main.rs:513', module: publicRoutes },
  { name: 'user_characters', owner: 'main.rs:514', module: userCharacterRoutes },
  { name: 'downloads', owner: 'main.rs:515', module: downloadsRoutes },
  // Additive routes for the decart HTML/Electron bundle's API surface (see
  // backend-ts/docs/OMEGAMORPH_GAP_ANALYSIS.md). Same unified /api/v1 scope,
  // product identity still only in X-Frontend-Id / X-Client-Product.
  { name: 'presets', owner: 'main.rs:516', module: { routes: presetsRoutes } },
  { name: 'user', owner: 'main.rs:517', module: { routes: userRoutes } },
  { name: 'realtime_token', owner: 'main.rs:518', module: { routes: realtimeTokenRoutes } },
  { name: 'misc', owner: 'main.rs:519', module: { routes: miscRoutes } },
];

/** Mount one `RouteDefinition` under the unified `/api/v1` scope. */
function registerRoute(
  app: FastifyInstance,
  def: RouteDefinition,
  db: Db | null,
  config: Config,
): void {
  app.route({
    method: def.method,
    url: `/api/v1${def.path}`,
    // A `parseBody: 'raw'` route reads `request.rawBody`, which the app-level
    // content-type parser below captures for EVERY JSON body, so the signature
    // covers the exact bytes the provider signed.
    handler: async (request: FastifyRequest, reply: FastifyReply) => {
      if (db === null) {
        // No store wired (a unit or parity construction without Mongo): handlers
        // that reach the DB fail closed as a 500, identity-free routes still work.
        throw internal('database not configured');
      }
      const response = await def.handler(requestFromFastify(request, def.parseBody), {
        db,
        config,
      });
      applyResponse(reply, response);
    },
  });
}

export async function buildApp(deps: AppDeps): Promise<FastifyInstance> {
  const { cfg, db } = deps;
  const app = Fastify({
    // `logger: false` also silences Fastify's own per-request access log; the
    // access line is emitted by the onResponse hook below, path-only, matching
    // Rust's `%U` so a `?token=` query never reaches a log.
    logger: false,
    bodyLimit: cfg.maxBodyBytes,
  });

  // Capture raw JSON bodies so `parseBody: 'raw'` routes can verify an HMAC over
  // the exact bytes, while every other route keeps its parsed body.
  installJsonParser(app);

  // Cors step (`main.rs:528`).
  await app.register(cors, buildCors(cfg));

  // JwtAuth step (`main.rs:524-527`) — optional auth, AFTER Cors on the request path.
  app.addHook('onRequest', async (request: FastifyRequest) => {
    if (db === null) return;
    const adapted = requestFromFastify(request);
    request.auth = await authenticateRequest(cfg, db, adapted.headers, adapted.rawQuery);
  });

  // DefaultHeaders + HtmlCsp: one onSend covers handler, error and preflight
  // responses. Rust wraps HtmlCsp OUTSIDE DefaultHeaders on the way out, which is
  // why the CSP is computed here from the final content type.
  // MUST be `async`. A synchronous onSend hook that returns its payload hangs the
  // request forever in Fastify 5 — the reply is never considered sent. Measured:
  // the sync form times out on every `app.inject` and on every real socket, so
  // the whole API was unreachable until this was corrected.
  app.addHook(
    'onSend',
    async (_request: FastifyRequest, reply: FastifyReply, payload: unknown) => {
      applyGlobalHeaders(reply);
      return payload;
    },
  );

  // Logger step (`main.rs:546`). The access log is path-only (`%U`), so a WS token
  // in the query string never reaches a log line.
  app.addHook('onResponse', (request: FastifyRequest, reply: FastifyReply, done: () => void) => {
    const rawUrl = request.raw.url ?? '';
    const cut = rawUrl.indexOf('?');
    const path = cut === -1 ? rawUrl : rawUrl.slice(0, cut);
    const ua = headerString(request.headers['user-agent']);
    const client = request.ip;
    const elapsed = elapsedMs(request);
    info(
      `access: ${client} "${request.method} ${path}" ${String(reply.statusCode)} ` +
        `${String(elapsed)}ms "${ua}"`,
    );
    done();
  });

  // AppError → status + envelope + headers; everything else → 500 internal.
  app.setErrorHandler((err: unknown, _request: FastifyRequest, reply: FastifyReply) => {
    const appError: AppError = isAppError(err) ? err : logAndWrap(err);
    for (const [name, value] of Object.entries(appError.headers())) {
      reply.header(name, value);
    }
    reply.status(appError.status);
    reply.send(appError.toBody());
  });

  // Route table, in contract order (`main.rs:491-513`).
  for (const entry of ROUTE_REGISTRY) {
    if (entry.module === undefined) continue;
    for (const def of entry.module.routes) {
      registerRoute(app, def, db, cfg);
    }
  }

  return app;
}

/**
 * Wall-clock time so far for this request.
 *
 * Rust's access log interpolates pino's `responseTime`. Node sets `receivedAt` on
 * the raw socket headers when the request is parsed; it is absent on synthetic
 * requests, which report 0 rather than throwing.
 */
function elapsedMs(request: FastifyRequest): number {
  const receivedAt: unknown = request.raw.headers['receivedAt'];
  if (typeof receivedAt !== 'number') return 0;
  return Math.max(0, Date.now() - receivedAt);
}

/**
 * Capture the raw bytes of every JSON request body, then parse it normally.
 *
 * `parseAs: 'buffer'` hands the parser the exact bytes, so a `parseBody: 'raw'`
 * route can verify an HMAC over them. `requestFromFastify` exposes them as
 * `HandlerRequest.rawBody` and sets `body` to null for a raw route, so a handler
 * can never accidentally MAC a re-serialised form — `{"a":1}` and `{"a":1.0}` are
 * the same JSON document but different bytes and therefore different MACs.
 */
function installJsonParser(app: FastifyInstance): void {
  app.addContentTypeParser(
    'application/json',
    { parseAs: 'buffer', bodyLimit: Number.POSITIVE_INFINITY },
    (_request: FastifyRequest, payload: unknown, done: (err: Error | null, body?: unknown) => void) => {
      const bytes = payload instanceof Uint8Array ? payload : new Uint8Array();
      storeRawBody(_request, bytes);
      if (bytes.length === 0) {
        done(null, null);
        return;
      }
      try {
        done(null, JSON.parse(Buffer.from(bytes).toString('utf8')) as unknown);
      } catch (err) {
        done(err instanceof Error ? err : new Error(String(err)));
      }
    },
  );
}

/** Log a non-AppError once, then map it to the generic 500 envelope. */
function logAndWrap(err: unknown): AppError {
  logError(err instanceof Error ? `${err.name}: ${err.message}` : String(err));
  return internal('unexpected failure');
}