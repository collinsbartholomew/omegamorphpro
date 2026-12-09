/**
 * Frontend / product identity for unified routes.
 *
 * Port of `backend/src/product.rs`.
 *
 * Clients send one of:
 *   Header:  X-Frontend-Id: livemorph | secondary
 *            X-Client-Product: ... (alias)
 *   Query:   ?product=... or ?frontend_id=...
 *   JSON body field: "product" | "frontend_id" (when applicable)
 *
 * Default: livemorph (LiveMorph Qt is the primary desktop client on this stack).
 *
 * ## The second product slot
 *
 * `ProductId.Secondary` is an **unclaimed slot reserved for the next desktop
 * client**. Its wire id and its database are configurable, so a new frontend
 * can be onboarded without touching server code:
 *
 * ```text
 * SECONDARY_PRODUCT_ID=myclient     # what clients send in X-Frontend-Id
 * MONGODB_DB_SECONDARY=myclient_db  # its isolated database
 * ```
 *
 * With both unset the slot answers to `secondary` and uses the `secondary`
 * database. Every product-scoped behaviour (own user store, own ledger, own
 * order collection, own bootstrap payload, own plan catalogue, own license key
 * flow) is driven from this single slot.
 */

/** Wire id of the second product slot before `SECONDARY_PRODUCT_ID` is applied. */
export const DEFAULT_SECONDARY_ID = 'secondary';

/** Fixed aliases accepted for the primary client, before the configured id. */
const LIVEMORPH_ALIASES: readonly string[] = ['livemorph', 'lm', 'morph', 'live-morph'];

/** Fixed aliases accepted for the secondary slot, before the configured id. */
const SECONDARY_ALIASES: readonly string[] = ['secondary', 'sec', 'second', 'product2', 'p2'];

let configuredSecondaryId: string | null = null;

/**
 * Install the configured wire id for the second product slot.
 * Called once during startup; later calls are ignored.
 */
export function initSecondaryId(id: string): void {
  const trimmed = id.trim();
  if (trimmed === '') return;
  if (configuredSecondaryId !== null) return;
  configuredSecondaryId = trimmed;
}

/** The wire id currently bound to the second product slot. */
export function secondaryId(): string {
  return configuredSecondaryId ?? DEFAULT_SECONDARY_ID;
}

/** Test-only reset of the process-wide slot binding. */
export function resetProductForTests(): void {
  configuredSecondaryId = null;
}

export type ProductId = 'livemorph' | 'secondary';

export function productAsStr(product: ProductId): string {
  return product === 'livemorph' ? 'livemorph' : secondaryId();
}

/**
 * Parse a raw wire id. Returns `null` for unknown values, which callers must
 * treat as "fall through to the next source / the default".
 */
export function parseProduct(raw: string): ProductId | null {
  const trimmed = raw.trim();
  const lowered = trimmed.toLowerCase();
  if (LIVEMORPH_ALIASES.includes(lowered)) return 'livemorph';
  if (SECONDARY_ALIASES.includes(lowered)) return 'secondary';
  if (trimmed.toLowerCase() === secondaryId().toLowerCase()) return 'secondary';
  return null;
}

/**
 * Structural header reader. Both the web `Headers` and actix's case-insensitive
 * `HeaderMap` answer `get(name)` with `string | null`, so this covers every
 * caller without depending on a framework.
 */
interface HeaderReader {
  get(name: string): string | null | undefined;
}

/**
 * Resolve from headers + query string only (works for both HttpRequest and
 * ServiceRequest in middleware). Header order and aliasing are Rust-identical.
 */
export function productFromHeadersQuery(headers: HeaderReader, query: string): ProductId {
  for (const name of ['X-Frontend-Id', 'x-frontend-id', 'X-Client-Product', 'x-client-product']) {
    const raw = headers.get(name);
    if (raw === null || raw === undefined) continue;
    const parsed = parseProduct(raw);
    if (parsed !== null) return parsed;
  }
  for (const pair of query.split('&')) {
    const eq = pair.indexOf('=');
    const key = eq === -1 ? pair : pair.slice(0, eq);
    const value = eq === -1 ? '' : pair.slice(eq + 1);
    if (key === 'product' || key === 'frontend_id') {
      const parsed = parseProduct(value);
      if (parsed !== null) return parsed;
    }
  }
  return 'livemorph';
}

/**
 * Resolve from request headers + query (body is left to handlers). Mirrors
 * `ProductId::from_request`, which forwards the raw query string untouched.
 */
export function productFromRequest(headers: HeaderReader, query: string): ProductId {
  return productFromHeadersQuery(headers, query);
}