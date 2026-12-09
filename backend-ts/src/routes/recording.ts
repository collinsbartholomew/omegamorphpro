/**
 * Recording intent endpoints.
 *
 * Port of `backend/src/routes/recording.rs` (81 lines).
 *
 * Nothing persists; every field is echoed. `output_dir`, `extension` and
 * `character` are sent by the desktop client and echoed back for telemetry only
 * (`recording.rs:21`).
 *
 * **Route asymmetry, shipped as-is:** the mutating routes are singular
 * (`/recording/start`, `/recording/stop`, `/recording/finalize`) while the read
 * route is `/recordings/directory` — plural (`recording.rs:69`, spec §11.40).
 */

import type { AuthUser } from '../auth/middleware.js';
import { authenticateRequest, requireUser } from '../auth/middleware.js';
import type { AppContext, HandlerRequest, HttpResponse } from '../lib/http.js';
import { jsonOk } from '../lib/http.js';
import type { RouteDefinition, RouteModule } from '../lib/http.js';
import { productAsStr, productFromRequest } from '../lib/product.js';

/** `JwtAuth` + `require_user`. */
async function authenticatedUser(request: HandlerRequest, app: AppContext): Promise<AuthUser> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  return requireUser(outcome);
}

/** `StartBody` (`recording.rs:15-28`) — five optional strings, all `#[serde(default)]`. */
interface StartBody {
  readonly path: string | null;
  readonly source: string | null;
  readonly output_dir: string | null;
  readonly extension: string | null;
  readonly character: string | null;
}

function readStartBody(body: unknown): StartBody {
  const record = bodyObject(body);
  return {
    path: stringField(record, 'path'),
    source: stringField(record, 'source'),
    output_dir: stringField(record, 'output_dir'),
    extension: stringField(record, 'extension'),
    character: stringField(record, 'character'),
  };
}

/** `StopBody` (`recording.rs:44-50`). */
interface StopBody {
  readonly reason: string | null;
  readonly path: string | null;
}

function readStopBody(body: unknown): StopBody {
  const record = bodyObject(body);
  return { reason: stringField(record, 'reason'), path: stringField(record, 'path') };
}

function bodyObject(body: unknown): Record<string, unknown> {
  if (typeof body !== 'object' || body === null) return {};
  return body as Record<string, unknown>;
}

function stringField(record: Record<string, unknown>, field: string): string | null {
  const value = record[field];
  return typeof value === 'string' ? value : null;
}

/** `start` (`recording.rs:30-42`); the `local_camera` default is at `:37`. */
export async function start(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  await authenticatedUser(request, app);
  const body = readStartBody(request.body);
  return jsonOk({
    ok: true,
    status: 'recording',
    path: body.path,
    source: body.source ?? 'local_camera',
    output_dir: body.output_dir,
    extension: body.extension,
    character: body.character,
  });
}

/** `stop` (`recording.rs:52-61`). */
export async function stop(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  await authenticatedUser(request, app);
  const body = readStopBody(request.body);
  return jsonOk({
    ok: true,
    status: 'stopped',
    path: body.path,
    reason: body.reason,
  });
}

/** `finalize` (`recording.rs:63-67`). */
export async function finalize(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  await authenticatedUser(request, app);
  return jsonOk({ ok: true });
}

/**
 * `directory` (`recording.rs:69-81`).
 *
 * App-relative folder name only — never the server's absolute home path.
 * `LiveMorph` for the primary product, the configured wire id for Secondary
 * (`recording.rs:74-77`), rendered through `productAsStr` (§2c).
 */
export async function directory(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  await authenticatedUser(request, app);
  const product = productFromRequest(request.headers, request.rawQuery);
  const appName = product === 'secondary' ? productAsStr(product) : 'LiveMorph';
  return jsonOk({ directory: `Videos/${appName}` });
}

/** `configure` (`recording.rs:8-13`), in the Rust registration order. */
/** The route list, in Rust registration order (the `RouteModule` shape). */
export const routes: readonly RouteDefinition[] = [
    { method: 'POST', path: '/recording/start', handler: start, parseBody: 'json' },
    { method: 'POST', path: '/recording/stop', handler: stop, parseBody: 'json' },
    { method: 'POST', path: '/recording/finalize', handler: finalize },
    // The read route is plural while its siblings are singular — shipped contract.
    { method: 'GET', path: '/recordings/directory', handler: directory },
];

/** `configure` as a `RouteModule`, the shape `src/app.ts`'s registry consumes. */
export const recordingRoutes: RouteModule = { routes };
