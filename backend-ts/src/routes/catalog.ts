/**
 * Character catalog.
 *
 * Port of `backend/src/routes/catalog.rs` (49 lines).
 *
 * **Anonymous endpoint** — throttled per IP so it cannot be used as a free
 * Mongo-read amplifier (`catalog.rs:17-18`). Per-product isolation: the secondary
 * slot serves its own catalog (`catalog.rs:26-29`).
 *
 * ## Field naming (`docs/PARITY-SPEC.md` §2a)
 * The rows are `CharacterPublic::from(&character)` — a derived `Serialize`
 * struct, so serde emits the exact Rust identifiers and renames `id` → `id`
 * (`models/catalog.rs`). Verified against the live oracle at
 * `GET /api/v1/catalog`: `is_premium`, `is_starter` in snake_case, `sort_order`
 * and `created_at` absent from the projection.
 *
 * Public, slowly-changing data: short shared caching, and `Vary` on every
 * header that can change the product being served (`catalog.rs:42-47`) — the
 * global `no-store` default is for sensitive responses.
 */

import { characterPublicView, type Character } from '../models/catalog.js';
import { characters, charactersSecondary, type AnyCollection, type Db } from '../lib/db.js';
import { rateLimited } from '../lib/errors.js';
import type { AppContext, HandlerRequest, HttpResponse, RouteDefinition, RouteModule } from '../lib/http.js';
import { jsonOk, requestClientIp } from '../lib/http.js';
import { productFromRequest } from '../lib/product.js';
import { checkRateLimit } from '../lib/ratelimit.js';

/** The catalog route tuples (`catalog.rs:19`), ported verbatim. */
const CATALOG_LIMIT = 500;
const CATALOG_RATE_MAX = 60;
const CATALOG_RATE_WINDOW = 60;

/** Per-product character collection (`catalog.rs:26-29`). */
function catalogCollection(handle: Db, product: 'livemorph' | 'secondary'): AnyCollection {
  return product === 'secondary' ? charactersSecondary(handle) : characters(handle);
}

/** `get_catalog` (`catalog.rs:14-49`). */
export async function getCatalog(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  // Anonymous endpoint: throttle per IP so it cannot be used as a free
  // Mongo-read amplifier.
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'catalog', CATALOG_RATE_MAX, CATALOG_RATE_WINDOW)) {
    throw rateLimited('too many catalog requests');
  }
  const product = productFromRequest(request.headers, request.rawQuery);
  const collection = catalogCollection(app.db, product);
  const cursor = collection.find({}, {
    sort: { sort_order: 1, name: 1 },
    limit: CATALOG_LIMIT,
  });
  const items: unknown[] = [];
  for await (const row of cursor) {
    // `CharacterPublic::from(&c)` — the projection drops `sort_order` and
    // `created_at`, and renames `_id` back to `id`.
    const character = row as unknown as Character;
    items.push(characterPublicView(character));
  }
  return jsonOk(items, 200, {
    'cache-control': 'public, max-age=60',
    vary: 'X-Frontend-Id, X-Client-Product, Accept-Encoding',
  });
}

/** `configure` (`catalog.rs:10-12`). */
/** The route list, in Rust registration order (the `RouteModule` shape). */
export const routes: readonly RouteDefinition[] = [{ method: 'GET', path: '/catalog', handler: getCatalog }];

/** `configure` as a `RouteModule`, the shape `src/app.ts`'s registry consumes. */
export const catalogRoutes: RouteModule = { routes };
