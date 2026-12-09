/**
 * The route-handler contract every route module codes against.
 *
 * Ports the actix-web request/response surface that `backend/src/routes/*` uses,
 * so a ported handler reads the same way it did in Rust:
 *
 *   Rust:  `async fn handler(db: web::Data<Db>, cfg: web::Data<Arc<Config>>,
 *                           req: HttpRequest, body: web::Json<X>) -> AppResult<HttpResponse>`
 *   TS:   `async function handler(request: HandlerRequest, app: AppContext): Promise<HttpResponse>`
 *
 * Failures are `throw`n (`AppError`), exactly like Rust's `AppResult`. Success
 * returns one of the `HttpResponse` builders below.
 */

import type { FastifyReply, FastifyRequest } from 'fastify';
import type { Db } from './db.js';
import type { Config } from './config.js';
import type { AppError } from './errors.js';
import { isAppError } from './errors.js';
import { clientIp, headerReader, type HeaderReader } from './net.js';
import { badRequest } from './errors.js';
import { JsonFloat } from './format.js';
import { parseJsonStrict } from './json.js';

/** The process-wide services a handler may reach. */
export interface AppContext {
  readonly db: Db;
  readonly config: Config;
}

/**
 * One request, in the actix shape.
 *
 * `headers` is a case-insensitive `get(name)`. `rawQuery` is the query string
 * **without** the leading `?` — exactly what actix hands to
 * `req.query_string()`, which is what the product resolver consumes.
 */
export interface HandlerRequest {
  readonly headers: HeaderReader;
  readonly rawQuery: string;
  readonly body: unknown;
  readonly params: Readonly<Record<string, string>>;
  /** The direct peer address, or `null` when the transport did not provide one. */
  readonly peerAddress: string | null;
  /**
   * The exact request bytes, for routes declared `parseBody: 'raw'`. A webhook
   * signature covers the body as transmitted, so a parsed body must never be
   * substituted: `{"a":1}` and `{"a":1.0}` are the same JSON document but
   * different bytes and therefore different MACs.
   */
  readonly rawBody: Uint8Array | null;
}

/** A successful response body. Status defaults to 200. */
export interface HttpResponse {
  readonly status: number;
  /** `undefined` for an empty body (204/429-with-no-body). */
  readonly body: unknown;
  readonly contentType: string;
  readonly headers: Readonly<Record<string, string>>;
}

const JSON_CONTENT_TYPE = 'application/json';
const HTML_CONTENT_TYPE = 'text/html; charset=utf-8';

/** `HttpResponse::Ok().json(...)` */
export function jsonOk(body: unknown, status = 200, headers: Record<string, string> = {}): HttpResponse {
  return { status, body, contentType: JSON_CONTENT_TYPE, headers };
}

/** `HttpResponse::Created().json(...)` */
export function jsonCreated(body: unknown): HttpResponse {
  return { status: 201, body, contentType: JSON_CONTENT_TYPE, headers: {} };
}

/** `HttpResponse::Ok().content_type("text/html").body(...)` */
export function htmlOk(body: string, status = 200): HttpResponse {
  return { status, body, contentType: HTML_CONTENT_TYPE, headers: {} };
}

/** A bodyless response. Used for 204s and for hand-written empty bodies. */
export function emptyOk(status = 204): HttpResponse {
  return { status, body: undefined, contentType: JSON_CONTENT_TYPE, headers: {} };
}

/** A redirect to a provider callback, rendered as an HTML page rather than 302. */
export function redirectOk(location: string, title: string, message: string): HttpResponse {
  const body =
    `<!doctype html><html><head><meta name="referrer" content="no-referrer">` +
    `<title>${escapeHtml(title)}</title></head><body><h1>${escapeHtml(title)}</h1>` +
    `<p>${escapeHtml(message)}</p><script>location.replace(${JSON.stringify(location)})</script>` +
    `</body></html>`;
  return { status: 200, body, contentType: HTML_CONTENT_TYPE, headers: {} };
}

/**
 * The handler signature. `app` is passed separately so a handler never has to
 * reach into module state to get `db` or `config`.
 */
export type Handler = (
  request: HandlerRequest,
  app: AppContext,
) => Promise<HttpResponse>;

/** A route module's contribution to the app, in registration order. */
export interface RouteModule {
  /** Routes are registered in this order; the order is part of the contract. */
  readonly routes: readonly RouteDefinition[];
}

export interface RouteDefinition {
  readonly method: 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE';
  readonly path: string;
  readonly handler: Handler;
  /**
   * `raw` keeps the request body as bytes so a handler can verify an HMAC over
   * the exact bytes the provider signed. MAC-ing a re-serialised body is a
   * real vulnerability (key order and `1` vs `1.0` both change the MAC), so a
   * raw route must never fall back to a parsed body.
   */
  readonly parseBody?: 'json' | 'raw';
  /**
   * Set when the route must be mounted under `/api/v1` explicitly rather than
   * by the module's prefix. Empty means "the module already mounted its scope".
   */
  readonly prefix?: string;
}

/**
 * Parse a request body as strict JSON, the way `web::Json` does.
 *
 * A malformed body is a 400 whose detail is serde_json's message text; `null`
 * and numbers are returned as-is, and the caller's own shape validation runs
 * afterwards.
 */
export function parseJsonBody(raw: string): unknown {
  const result = parseJsonStrict(raw);
  if (!result.ok) {
    throw badRequest(result.error.message);
  }
  return result.value;
}

/**
 * Adapt a Fastify request to the actix shape a ported handler expects.
 *
 * `rawQuery` is derived from `request.raw.url` rather than Fastify's parsed
 * `query` object, because the product resolver and the WS paths must see the
 * *undecoded* string just as actix does.
 */
export function requestFromFastify(
  request: FastifyRequest,
  parseBody: RouteDefinition['parseBody'] = 'json',
): HandlerRequest {
  const rawUrl = request.raw.url ?? '/';
  const questionMark = rawUrl.indexOf('?');
  const rawQuery = questionMark === -1 ? '' : rawUrl.slice(questionMark + 1);
  const rawBody = fastifyRawBody(request);
  const parsedBody = request.body ?? null;
  const params: Record<string, string> = readParams(request.params);
  return {
    // Fastify's `request.headers` is a plain object (Node's IncomingHttpHeaders),
    // NOT a web `Headers` / actix `HeaderMap` with a `get()`. Casting it to
    // `HeaderReader` typechecks and then throws
    // `headers.get is not a function` on the first authenticated request, so the
    // reader is wrapped here instead.
    headers: headerReader(request.headers),
    rawQuery,
    // The app-level content-type parser stores the raw bytes on EVERY JSON body
    // so a `parseBody: 'raw'` route can verify an HMAC over them, so `body` is
    // only suppressed for a route that actually declared `raw`. Nulling it for
    // every route silently broke all 30+ JSON handlers.
    body: parseBody === 'raw' ? null : parsedBody,
    params,
    peerAddress: request.ip,
    rawBody,
  };
}

/**
 * Normalise Fastify's parsed path parameters into a plain string map.
 *
 * Fastify types `params` as `unknown` because a schema can contribute numbers;
 * every route in this service uses string segments, so a non-string value is
 * coerced rather than rejected, matching actix's path extractor.
 */
function readParams(params: unknown): Record<string, string> {
  if (typeof params !== 'object' || params === null) return {};
  const out: Record<string, string> = {};
  for (const [key, value] of Object.entries(params)) {
    out[key] = typeof value === 'string' ? value : String(value);
  }
  return out;
}

/** The effective client IP for a request, using the frozen resolver. */
export function requestClientIp(request: HandlerRequest): string {
  return clientIp(request);
}

/**
 * Read the raw body buffer `app.ts` attached for a `parseBody: 'raw'` route.
 *
 * Typed structurally rather than through a `declare module` augmentation so the
 * property has exactly one owner and cannot be widened by another file.
 */
function fastifyRawBody(request: FastifyRequest): Uint8Array | null {
  const stored: unknown = (request as unknown as { rawBody?: unknown }).rawBody;
  return stored instanceof Uint8Array ? stored : null;
}

/**
 * Attach the raw body buffer a `parseBody: 'raw'` route needs.
 *
 * Installed by `app.ts` as a per-route content-type parser so the bytes are read
 * before Fastify's JSON parser replaces them.
 */
export function storeRawBody(request: FastifyRequest, bytes: Uint8Array): void {
  Object.defineProperty(request, 'rawBody', {
    value: bytes,
    enumerable: false,
    configurable: true,
    writable: true,
  });
}

/**
 * Drain the request stream into one buffer, verbatim.
 *
 * The signature a provider computes covers the body exactly as transmitted, so no
 * normalisation (trimming, re-serialising, key sorting) may happen here.
 */
export async function readRequestBytes(request: FastifyRequest): Promise<Uint8Array> {
  const chunks: Buffer[] = [];
  await new Promise<void>((resolve, reject) => {
    request.raw.on('data', (chunk: Buffer) => {
      chunks.push(chunk);
    });
    request.raw.on('end', () => {
      resolve();
    });
    request.raw.on('error', (err: unknown) => {
      reject(err instanceof Error ? err : new Error(String(err)));
    });
  });
  return Buffer.concat(chunks);
}

/**
 * Serialise a response body the way `serde_json` does.
 *
 * A `JsonFloat` renders with Rust's float form (`6.0`, not `6`); everything else
 * follows the standard JSON rules. Returning a string means the body is sent
 * pre-rendered, so a wrapped float is never quoted.
 */
export function jsonSerialize(body: unknown): string {
  return renderJson(body, new WeakSet<object>());
}

function renderJson(value: unknown, seen: WeakSet<object>): string {
  if (value instanceof JsonFloat) return value.rendered;
  if (value === null) return 'null';
  if (typeof value === 'number') return Number.isFinite(value) ? String(value) : 'null';
  if (typeof value === 'boolean') return value ? 'true' : 'false';
  if (typeof value === 'string') return JSON.stringify(value);
  if (typeof value === 'bigint') return value.toString();
  if (value instanceof Date) return JSON.stringify(value.toISOString());
  if (typeof value !== 'object') return 'null';
  if (seen.has(value)) throw new Error('circular structure in response body');
  seen.add(value);
  if (Array.isArray(value)) {
    const parts = value.map((entry: unknown) => renderJson(entry, seen));
    seen.delete(value);
    return `[${parts.join(',')}]`;
  }
  const source = value as Record<string, unknown>;
  const parts: string[] = [];
  for (const [key, entry] of Object.entries(source)) {
    if (entry === undefined) continue;
    parts.push(`${JSON.stringify(key)}:${renderJson(entry, seen)}`);
  }
  seen.delete(value);
  return `{${parts.join(',')}}`;
}

/** Write a bound `HttpResponse` onto a Fastify reply. */
export function applyResponse(reply: FastifyReply, response: HttpResponse): void {
  for (const [name, value] of Object.entries(response.headers)) {
    void reply.header(name, value);
  }
  if (response.headers['cache-control'] === undefined) {
    void reply.header('cache-control', 'no-store');
  }
  void reply.status(response.status);
  void reply.type(response.contentType);
  if (response.body === undefined) {
    void reply.send();
    return;
  }
  // Pre-render so a `JsonFloat` field keeps Rust's float form unquoted.
  void reply.send(jsonSerialize(response.body));
}

/**
 * Escape a value into HTML text content, for the two `text/html` fallback
 * pages. The replacements are built from character codes so the entities stay
 * readable and cannot be mangled by an editor or a code formatter.
 */
function escapeHtml(value: string): string {
  const amp = `${String.fromCharCode(38)}amp;`;
  const lt = `${String.fromCharCode(38)}lt;`;
  const gt = `${String.fromCharCode(38)}gt;`;
  const quot = `${String.fromCharCode(38)}#39;`;
  const apos = `${String.fromCharCode(38)}quot;`;
  return value
    .replace(/&/g, amp)
    .replace(/</g, lt)
    .replace(/>/g, gt)
    .replace(/"/g, apos)
    .replace(/'/g, quot);
}

/** True when a thrown value is a handler `AppError` the error mapper can render. */
export function isHandlerError(value: unknown): value is AppError {
  return isAppError(value);
}