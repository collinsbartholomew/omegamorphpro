/**
 * NOWPayments (crypto / USDT) integration.
 *
 * Port of `backend/src/services/nowpayments.rs` (291 lines).
 *
 * Flow mirrors the original Electron BuyCredits crypto path:
 *   1. `createInvoice`    — POST {API_BASE}/payment
 *   2. client shows pay_address + pay_amount + tracks status
 *   3. `getPaymentStatus` — GET  {API_BASE}/payment/{payment_id}
 *   4. on `finished` → provision credits (same ledger path as Paystack)
 *
 * Two details are load-bearing and easy to get wrong:
 *
 *   - `payment_id` canonicalisation (the custom visitor) strips leading zeros
 *     from strings and rejects negatives, so invoice creation, status checks
 *     and `provider_ref` all agree on one decimal form.
 *   - `amount_covers` compares `actually_paid` against the quoted `pay_amount`
 *     in the SAME pay currency. `outcome_amount` is denominated in the outcome
 *     coin (BTC/ETH) and must never be compared to `amount_subunit / 100`.
 */

import { createHmac } from 'node:crypto';

import { constantTimeEqual } from '../lib/crypto.js';
import type { Config } from '../lib/config.js';
import { badRequest, internal } from '../lib/errors.js';
import { error } from '../lib/logger.js';

/** `API_BASE` — `nowpayments.rs:14`. */
const API_BASE = 'https://api.nowpayments.io/v1';

/** `services/http_client.rs`: one pool, 30 s timeout, never follow redirects. */
const REQUEST_TIMEOUT_MS = 30_000;

/**
 * `CryptoInvoice`.
 *
 * Every field is `Option` in Rust, so an absent key is `null` here and never a
 * decode failure — with the single exception of `payment_id`, which is required
 * and canonicalised by `canonicalPaymentId`.
 */
export interface CryptoInvoice {
  readonly payment_id: string;
  readonly payment_status: string;
  readonly pay_address: string | null;
  readonly pay_amount: number | null;
  readonly pay_currency: string | null;
  readonly actually_paid: number | null;
  readonly price_amount: number | null;
  readonly price_currency: string | null;
  readonly order_id: string | null;
  readonly purchase_id: string | null;
  readonly outcome_amount: number | null;
  readonly outcome_currency: string | null;
  readonly network: string | null;
  readonly expiration_estimate_date: string | null;
}

/**
 * `CreatePaymentBody`. `success_url`/`cancel_url` carry `skip_serializing_if`,
 * so when they are absent the keys are omitted entirely rather than sent null.
 */
interface CreatePaymentBody {
  readonly price_amount: number;
  readonly price_currency: string;
  readonly pay_currency: string;
  readonly order_id: string;
  readonly order_description: string;
  readonly ipn_callback_url: string | null;
  readonly success_url?: string;
  readonly cancel_url?: string;
}

/**
 * `deserialize_payment_id`.
 *
 * NOWPayments documents `payment_id` as an integer but sometimes returns it as
 * a string, so accept either representation and store one canonical decimal
 * form. Returns `null` for anything the visitor would reject (empty, non-digit,
 * negative, or fractional — serde_json would route a float to an unimplemented
 * `visit_f64` and fail the whole decode).
 */
export function canonicalPaymentId(value: unknown): string | null {
  if (typeof value === 'string') {
    if (value.length === 0) return null;
    for (const char of value) {
      if (!/[0-9]/.test(char)) return null;
    }
    const trimmed = value.replace(/^0+/, '');
    return trimmed.length === 0 ? '0' : trimmed;
  }
  if (typeof value === 'number') {
    if (!Number.isSafeInteger(value) || value < 0) return null;
    return String(value);
  }
  return null;
}

function apiKey(cfg: Config): string {
  const key = cfg.nowpaymentsApiKey;
  if (key === null || key.length === 0) {
    throw internal('NOWPAYMENTS_API_KEY not configured');
  }
  return key;
}

interface ProviderReply {
  readonly httpStatus: number;
  readonly text: string;
}

/** A transport-layer failure (connect/timeout/aborted), never a status code. */
class TransportFailure extends Error {}

function causeMessage(cause: unknown): string {
  if (cause instanceof Error) {
    let text = cause.message;
    let source: unknown = cause.cause;
    while (source instanceof Error) {
      text = `${text}: ${source.message}`;
      source = source.cause;
    }
    return text;
  }
  return String(cause);
}

/**
 * Decode a `CryptoInvoice` from the response bytes.
 *
 * The Rust equivalent is `serde_json::from_str::<CryptoInvoice>(&text)`, whose
 * custom visitor receives the `u64` directly — so a `payment_id` of
 * `18446744073709551615` must survive exactly. `JSON.parse` would round that to
 * `18446744073709552000`, so the decode runs over the literal-preserving reader
 * instead of the driver's parsed object.
 *
 * Returns `null` when the required `payment_id` is absent or not canonicalisable
 * — the Rust equivalent is a `serde` error from the custom visitor.
 */
export function decodeCryptoInvoice(body: Uint8Array): CryptoInvoice | null {
  const raw = parseJsonRaw(body);
  return raw === null ? null : decodeCryptoInvoiceRaw(raw);
}

function decodeCryptoInvoiceRaw(body: RawJson): CryptoInvoice | null {
  const paymentId = canonicalPaymentIdFromRaw(rawPath(body, ['payment_id']));
  if (paymentId === null) return null;
  return {
    payment_id: paymentId,
    payment_status: rawPathString(body, ['payment_status']) ?? '',
    pay_address: rawPathString(body, ['pay_address']),
    pay_amount: rawPathNumber(body, ['pay_amount']),
    pay_currency: rawPathString(body, ['pay_currency']),
    actually_paid: rawPathNumber(body, ['actually_paid']),
    price_amount: rawPathNumber(body, ['price_amount']),
    price_currency: rawPathString(body, ['price_currency']),
    order_id: rawPathString(body, ['order_id']),
    purchase_id: rawPathString(body, ['purchase_id']),
    outcome_amount: rawPathNumber(body, ['outcome_amount']),
    outcome_currency: rawPathString(body, ['outcome_currency']),
    network: rawPathString(body, ['network']),
    expiration_estimate_date: rawPathString(body, ['expiration_estimate_date']),
  };
}

/** A value at an object path, or `null` when any segment is absent. */
function rawPath(body: RawJson, path: readonly string[]): RawJson | null {
  let cursor: RawJson | null = body;
  for (const segment of path) {
    if (cursor?.kind !== 'object') return null;
    const entry: RawJsonEntry | undefined = cursor.entries.find(
      (candidate) => candidate.key === segment,
    );
    cursor = entry === undefined ? null : entry.value;
  }
  return cursor;
}

function rawPathString(body: RawJson, path: readonly string[]): string | null {
  const node = rawPath(body, path);
  return node !== null && node.kind === 'string' ? node.value : null;
}

function rawPathNumber(body: RawJson, path: readonly string[]): number | null {
  const text = rawPathNumberText(body, path);
  if (text === null) return null;
  const parsed = Number(text);
  return Number.isFinite(parsed) ? parsed : null;
}

function rawPathNumberText(body: RawJson, path: readonly string[]): string | null {
  const node = rawPath(body, path);
  return node !== null && node.kind === 'number' ? node.literal : null;
}

/**
 * `deserialize_payment_id` over a parsed-but-unrounded value.
 *
 * A JSON number literal has to be an integer for Rust's `visit_u64`/`visit_i64`
 * to be reached; a literal carrying `.`/`e`/`E` routes to the unimplemented
 * `visit_f64` and fails the whole decode, which is exactly what the offline
 * `nowpayments_provider.rs` regression asserts.
 */
function canonicalPaymentIdFromRaw(node: RawJson | null): string | null {
  if (node === null) return null;
  if (node.kind === 'string') return canonicalPaymentId(node.value);
  if (node.kind !== 'number') return null;
  if (!/^-?[0-9]+$/.test(node.literal)) return null;
  return canonicalPaymentId(node.literal);
}

/**
 * `create_invoice`. `pay_currency` e.g. "usdttrc20" or "usdterc20".
 *
 * The IPN callback falls back from `NOWPAYMENTS_IPN_CALLBACK_URL` to
 * `PAYSTACK_CALLBACK_URL` (`nowpayments.rs:118-121`); `success_url` and
 * `cancel_url` are never sent.
 */
export async function createInvoice(
  cfg: Config,
  priceUsd: number,
  orderId: string,
  description: string,
  payCurrency: string,
): Promise<CryptoInvoice> {
  const key = apiKey(cfg);
  const callback = cfg.nowpaymentsIpnCallbackUrl ?? cfg.paystackCallbackUrl;

  const body: CreatePaymentBody = {
    price_amount: priceUsd,
    price_currency: 'usd',
    pay_currency: payCurrency,
    order_id: orderId,
    order_description: description,
    ipn_callback_url: callback,
  };

  let reply: ProviderReply;
  try {
    reply = await postJson(`${API_BASE}/payment`, key, body);
  } catch (cause) {
    throw internal(`nowpayments request: ${causeMessage(cause)}`);
  }

  if (reply.httpStatus < 200 || reply.httpStatus >= 300) {
    error(`NOWPayments create failed status=${reply.httpStatus} body=${reply.text}`);
    throw badRequest('payment provider rejected the request');
  }
  const invoice = decodeCryptoInvoice(new TextEncoder().encode(reply.text));
  if (invoice === null) {
    throw internal(`nowpayments parse: ${reply.text.slice(0, 256)}`);
  }
  return invoice;
}

/**
 * `get_payment_status` — poll by NOWPayments `payment_id`.
 *
 * `payment_id` arrives here from a URL path segment (actix percent-decodes it),
 * so reject anything that could inject path/query structure upstream.
 */
export async function getPaymentStatus(cfg: Config, paymentId: string): Promise<CryptoInvoice> {
  const key = apiKey(cfg);
  if (paymentId.length === 0 || !isPaymentIdSegment(paymentId)) {
    throw badRequest('invalid payment_id');
  }

  let reply: ProviderReply;
  try {
    reply = await getJson(`${API_BASE}/payment/${paymentId}`, key);
  } catch (cause) {
    throw internal(`nowpayments status: ${causeMessage(cause)}`);
  }

  if (reply.httpStatus < 200 || reply.httpStatus >= 300) {
    error(`NOWPayments status check failed status=${reply.httpStatus} body=${reply.text}`);
    throw badRequest('payment status check failed');
  }
  const invoice = decodeCryptoInvoice(new TextEncoder().encode(reply.text));
  if (invoice === null) {
    throw internal(`nowpayments status parse: ${reply.text.slice(0, 256)}`);
  }
  return invoice;
}

/** `c.is_ascii_alphanumeric() || c == '-' || c == '_'`. */
function isPaymentIdSegment(value: string): boolean {
  for (const char of value) {
    if (!/[A-Za-z0-9_-]/.test(char)) return false;
  }
  return true;
}

/**
 * `is_paid` — only `finished` counts as paid. `confirmed` means the chain
 * accepted the payment but funds are still being sent, so treating it as paid
 * could provision credits for a payment that later fails (`nowpayments.rs:196-203`).
 */
export function isPaid(status: string): boolean {
  return status.toLowerCase() === 'finished';
}

/** `is_terminal_failure` — failed / expired / refunded. */
export function isTerminalFailure(status: string): boolean {
  const lowered = status.toLowerCase();
  return lowered === 'failed' || lowered === 'expired' || lowered === 'refunded';
}

/** `is_in_flight` — waiting / confirming / confirmed / sending / partially_paid. */
export function isInFlight(status: string): boolean {
  const lowered = status.toLowerCase();
  return (
    lowered === 'waiting' ||
    lowered === 'confirming' ||
    lowered === 'confirmed' ||
    lowered === 'sending' ||
    lowered === 'partially_paid'
  );
}

/**
 * `amount_covers` — true when the reported payment actually covers the quote.
 *
 * Rule order, exactly as Rust (`nowpayments.rs:224-242`):
 *   1. both `quoted_amount` and `actually_paid` present → `paid + 1e-9 >= quoted`
 *   2. else `quoted_amount` + `outcome_amount` present AND both currencies
 *      present and equal case-insensitively → `outcome + 1e-9 >= quoted`
 *   3. else `false` — fails closed.
 */
export function amountCovers(
  quotedAmount: number | null,
  quotedCurrency: string | null,
  actuallyPaid: number | null,
  outcomeAmount: number | null,
  outcomeCurrency: string | null,
): boolean {
  if (quotedAmount !== null && actuallyPaid !== null) {
    return actuallyPaid + 1e-9 >= quotedAmount;
  }
  if (quotedAmount !== null && outcomeAmount !== null) {
    if (quotedCurrency !== null && outcomeCurrency !== null) {
      if (quotedCurrency.toLowerCase() === outcomeCurrency.toLowerCase()) {
        return outcomeAmount + 1e-9 >= quotedAmount;
      }
    }
  }
  return false;
}

// ── IPN signature: key-sorted re-serialisation, not the raw bytes ────────────

/**
 * A JSON value that keeps every number's ORIGINAL source literal.
 *
 * `JSON.parse` erases the distinction between `1` and `1.0`: both become the
 * same double, and re-serialising gives `1` either way. `serde_json` does not
 * lose it — its `Value::Number` stores the parsed `u64`/`i64`/`f64`, and an
 * integral `f64` re-serialises with a trailing `.0`. Because the IPN MAC is
 * taken over the re-serialisation, losing that digit changes the signature and
 * every valid IPN would 403 (PARITY-SPEC §16.9 item 3).
 */
export type RawJson =
  | { readonly kind: 'object'; readonly entries: readonly RawJsonEntry[] }
  | { readonly kind: 'array'; readonly items: readonly RawJson[] }
  | { readonly kind: 'string'; readonly value: string }
  | { readonly kind: 'number'; readonly literal: string }
  | { readonly kind: 'bool'; readonly literal: 'true' | 'false' }
  | { readonly kind: 'null' };

export interface RawJsonEntry {
  readonly key: string;
  readonly value: RawJson;
}

/** Parse the raw IPN bytes, preserving number literals. */
export function parseJsonRaw(body: Uint8Array): RawJson | null {
  const reader = new JsonReader(Buffer.from(body).toString('utf8'));
  const value = reader.readValue();
  if (value === null) return null;
  reader.skipWhitespace();
  if (!reader.atEnd()) return null;
  return value;
}

/** A top-level string field, or `null` when absent or of another type. */
export function rawFieldString(body: RawJson, field: string): string | null {
  if (body.kind !== 'object') return null;
  const entry = body.entries.find((candidate) => candidate.key === field);
  if (entry?.value.kind !== 'string') return null;
  return entry.value.value;
}

/**
 * The exact text of a top-level number field. Rust's IPN handler does
 * `serde_json::Value::Number(n) => n.to_string()`, which for a `u64` is the
 * plain decimal digits — the source literal, reproduced verbatim (valid JSON
 * input cannot carry leading zeros).
 */
export function rawFieldNumberText(body: RawJson, field: string): string | null {
  if (body.kind !== 'object') return null;
  const entry = body.entries.find((candidate) => candidate.key === field);
  if (entry?.value.kind !== 'number') return null;
  return entry.value.literal;
}

/** Minimal recursive-descent JSON reader over the raw IPN bytes. */
class JsonReader {
  private readonly text: string;
  private pos = 0;

  constructor(text: string) {
    this.text = text;
  }

  atEnd(): boolean {
    return this.pos >= this.text.length;
  }

  skipWhitespace(): void {
    while (!this.atEnd()) {
      const char = this.text[this.pos];
      if (char === ' ' || char === '\t' || char === '\n' || char === '\r') {
        this.pos += 1;
      } else {
        return;
      }
    }
  }

  readValue(): RawJson | null {
    this.skipWhitespace();
    if (this.atEnd()) return null;
    const char = this.text[this.pos];
    if (char === '{') return this.readObject();
    if (char === '[') return this.readArray();
    if (char === '"') return this.readJsonString();
    if (char === 't' || char === 'f') return this.readBool();
    if (char === 'n') return this.readNull();
    return this.readNumber();
  }

  private readObject(): RawJson | null {
    this.pos += 1; // '{'
    const entries: RawJsonEntry[] = [];
    this.skipWhitespace();
    if (!this.atEnd() && this.text[this.pos] === '}') {
      this.pos += 1;
      return { kind: 'object', entries };
    }
    for (;;) {
      this.skipWhitespace();
      const key = this.readJsonString();
      if (key?.kind !== 'string') return null;
      this.skipWhitespace();
      if (this.atEnd() || this.text[this.pos] !== ':') return null;
      this.pos += 1;
      const value = this.readValue();
      if (value === null) return null;
      entries.push({ key: key.value, value });
      this.skipWhitespace();
      if (this.atEnd()) return null;
      const separator = this.text[this.pos];
      if (separator === ',') {
        this.pos += 1;
        continue;
      }
      if (separator === '}') {
        this.pos += 1;
        return { kind: 'object', entries };
      }
      return null;
    }
  }

  private readArray(): RawJson | null {
    this.pos += 1; // '['
    const items: RawJson[] = [];
    this.skipWhitespace();
    if (!this.atEnd() && this.text[this.pos] === ']') {
      this.pos += 1;
      return { kind: 'array', items };
    }
    for (;;) {
      const value = this.readValue();
      if (value === null) return null;
      items.push(value);
      this.skipWhitespace();
      if (this.atEnd()) return null;
      const separator = this.text[this.pos];
      if (separator === ',') {
        this.pos += 1;
        continue;
      }
      if (separator === ']') {
        this.pos += 1;
        return { kind: 'array', items };
      }
      return null;
    }
  }

  private readJsonString(): RawJson | null {
    this.pos += 1; // opening quote
    let out = '';
    while (!this.atEnd()) {
      const char = this.text[this.pos];
      if (char === undefined) return null;
      if (char === '"') {
        this.pos += 1;
        return { kind: 'string', value: out };
      }
      if (char === '\\') {
        this.pos += 1;
        if (this.atEnd()) return null;
        const escape = this.text[this.pos];
        this.pos += 1;
        switch (escape) {
          case '"':
            out += '"';
            break;
          case '\\':
            out += '\\';
            break;
          case '/':
            out += '/';
            break;
          case 'b':
            out += '\b';
            break;
          case 'f':
            out += '\f';
            break;
          case 'n':
            out += '\n';
            break;
          case 'r':
            out += '\r';
            break;
          case 't':
            out += '\t';
            break;
          case 'u': {
            const code = this.text.slice(this.pos, this.pos + 4);
            if (!/^[0-9a-fA-F]{4}$/.test(code)) return null;
            this.pos += 4;
            out += String.fromCharCode(Number.parseInt(code, 16));
            break;
          }
          default:
            return null;
        }
        continue;
      }
      out += char;
      this.pos += 1;
    }
    return null;
  }

  private readBool(): RawJson | null {
    if (this.text.startsWith('true', this.pos)) {
      this.pos += 4;
      return { kind: 'bool', literal: 'true' };
    }
    if (this.text.startsWith('false', this.pos)) {
      this.pos += 5;
      return { kind: 'bool', literal: 'false' };
    }
    return null;
  }

  private readNull(): RawJson | null {
    if (this.text.startsWith('null', this.pos)) {
      this.pos += 4;
      return { kind: 'null' };
    }
    return null;
  }

  private readNumber(): RawJson | null {
    const start = this.pos;
    if (this.text[this.pos] === '-') this.pos += 1;
    while (!this.atEnd() && isDigit(this.text[this.pos] ?? '')) this.pos += 1;
    if (!this.atEnd() && this.text[this.pos] === '.') {
      this.pos += 1;
      while (!this.atEnd() && isDigit(this.text[this.pos] ?? '')) this.pos += 1;
    }
    if (!this.atEnd() && (this.text[this.pos] === 'e' || this.text[this.pos] === 'E')) {
      this.pos += 1;
      if (!this.atEnd() && (this.text[this.pos] === '-' || this.text[this.pos] === '+')) this.pos += 1;
      while (!this.atEnd() && isDigit(this.text[this.pos] ?? '')) this.pos += 1;
    }
    const literal = this.text.slice(start, this.pos);
    if (literal.length === 0) return null;
    return { kind: 'number', literal };
  }
}

function isDigit(char: string): boolean {
  return char >= '0' && char <= '9';
}

/** Rust's `String` ordering is UTF-8 byte ordering, not UTF-16 code units. */
function compareUtf8Keys(left: string, right: string): number {
  return Buffer.compare(Buffer.from(left, 'utf8'), Buffer.from(right, 'utf8'));
}

/**
 * `sort_json` — objects get recursively key-sorted, arrays keep their order and
 * are recursed into, everything else passes through (`nowpayments.rs:273-291`).
 */
function sortJsonRaw(value: RawJson): RawJson {
  if (value.kind === 'object') {
    const sorted = [...value.entries].sort((left, right) => compareUtf8Keys(left.key, right.key));
    return {
      kind: 'object',
      entries: sorted.map((entry) => ({ key: entry.key, value: sortJsonRaw(entry.value) })),
    };
  }
  if (value.kind === 'array') {
    return { kind: 'array', items: value.items.map((item) => sortJsonRaw(item)) };
  }
  return value;
}

/**
 * `serde_json::to_vec` of the recursively key-sorted value.
 *
 * Compact separators (no spaces), `null` for nulls, arrays in their original
 * order, numbers emitted as their source literal, and string escaping that
 * matches serde_json: only `"`, `\\` and the C0 controls are escaped, non-ASCII
 * stays raw UTF-8.
 */
function serializeJsonCanonical(value: RawJson): string {
  switch (value.kind) {
    case 'object': {
      const parts = value.entries.map(
        (entry) => `${escapeJsonString(entry.key)}:${serializeJsonCanonical(entry.value)}`,
      );
      return `{${parts.join(',')}}`;
    }
    case 'array':
      return `[${value.items.map((item) => serializeJsonCanonical(item)).join(',')}]`;
    case 'string':
      return escapeJsonString(value.value);
    case 'number':
    case 'bool':
      return value.literal;
    case 'null':
      return 'null';
  }
}

function escapeJsonString(value: string): string {
  let out = '"';
  for (const char of value) {
    switch (char) {
      case '"':
        out += '\\"';
        break;
      case '\\':
        out += '\\\\';
        break;
      case '\b':
        out += '\\b';
        break;
      case '\f':
        out += '\\f';
        break;
      case '\n':
        out += '\\n';
        break;
      case '\r':
        out += '\\r';
        break;
      case '\t':
        out += '\\t';
        break;
      default:
        if (char < ' ') {
          out += `\\u${char.charCodeAt(0).toString(16).padStart(4, '0')}`;
        } else {
          out += char;
        }
    }
  }
  return `${out}"`;
}

/**
 * `verify_ipn_signature`.
 *
 * The MAC input is the key-sorted re-serialisation — NOT the raw bytes (that is
 * Paystack's convention). A body that does not parse is rejected rather than
 * guessed at. The compare is length-checked then constant-time.
 */
export function verifyIpnSignature(secret: string, body: Uint8Array, signatureHex: string): boolean {
  const parsed = parseJsonRaw(body);
  if (parsed === null) return false;
  const payload = serializeJsonCanonical(sortJsonRaw(parsed));
  const mac = createHmac('sha512', secret);
  mac.update(payload, 'utf8');
  const expected = mac.digest('hex');
  return constantTimeEqual(expected, signatureHex);
}

// ── Transport (services/http_client.rs) ──────────────────────────────────────

async function postJson(url: string, key: string, body: unknown): Promise<ProviderReply> {
  let response: Response;
  try {
    response = await fetch(url, {
      method: 'POST',
      redirect: 'manual',
      signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
      headers: { 'x-api-key': key, 'Content-Type': 'application/json', Accept: 'application/json' },
      body: JSON.stringify(body),
    });
  } catch (cause) {
    throw new TransportFailure(causeMessage(cause));
  }
  return { httpStatus: response.status, text: await response.text() };
}

async function getJson(url: string, key: string): Promise<ProviderReply> {
  let response: Response;
  try {
    response = await fetch(url, {
      method: 'GET',
      redirect: 'manual',
      signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
      headers: { 'x-api-key': key, Accept: 'application/json' },
    });
  } catch (cause) {
    throw new TransportFailure(causeMessage(cause));
  }
  return { httpStatus: response.status, text: await response.text() };
}
