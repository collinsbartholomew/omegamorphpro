/**
 * Paystack Initialize + Verify (server-side only).
 *
 * Port of `backend/src/services/paystack.rs` (223 lines). Money settles in the
 * merchant's Paystack account; this module only ever *observes* the provider.
 *
 * Three public surfaces, each transcribed line-for-line:
 *   1. `initializeTransaction`  — POST /transaction/initialize
 *   2. `verifyTransaction`      — GET  /transaction/verify/{reference}
 *   3. `verifyWebhookSignature` — HMAC-SHA512 over the RAW body bytes
 *
 * The request bodies are the `#[derive(Serialize)]` structs, so their keys are
 * the literal Rust identifiers (`amount`, `currency`, `callback_url`,
 * `metadata`). serde applies no rename pass, and PARITY-SPEC §2 rule 2b makes
 * those keys part of the frozen contract.
 */

import { createHmac } from 'node:crypto';

import { constantTimeEqual } from '../lib/crypto.js';
import type { Config } from '../lib/config.js';
import { badRequest, internal } from '../lib/errors.js';
import { error, warn } from '../lib/logger.js';

/** `services/http_client.rs`: one pool, 30 s timeout, never follow redirects. */
const REQUEST_TIMEOUT_MS = 30_000;

/** `PaystackInitRequest` — the initialize call's inputs. */
export interface PaystackInitRequest {
  readonly email: string;
  readonly amount_subunit: number;
  readonly currency: string;
  /** Unique transaction reference (also echoed in webhook lookups). */
  readonly reference: string;
  /** Internal order id stored in Paystack metadata. */
  readonly order_id: string;
  /** Package / plan key stored in Paystack metadata. */
  readonly package_key: string;
  /** Product identity ("livemorph" | "secondary") stored in metadata. */
  readonly platform: string;
}

/** `PaystackInitData` — the subset of the response we consume. */
export interface PaystackInitData {
  readonly authorization_url: string;
  readonly access_code: string;
  readonly reference: string;
}

/** `PaystackVerifyData`. */
export interface PaystackVerifyData {
  readonly status: string;
  readonly reference: string;
  /** Minor units (kobo/cents). Rust types this `i64`; a JS number is exact below 2^53. */
  readonly amount: number;
  readonly currency: string;
}

/**
 * `InitBody` serialised by reqwest's `.json(&body)`.
 *
 * `callback_url` is NOT `skip_serializing_if`: an unset callback serialises as
 * an explicit `null`, exactly like the Rust `Option<&str>`.
 */
interface InitBody {
  readonly email: string;
  readonly amount: number;
  readonly currency: string;
  readonly reference: string;
  readonly callback_url: string | null;
  readonly metadata: {
    readonly order_id: string;
    readonly package_key: string;
    readonly platform: string;
  };
}

/** Raw JSON object, narrowed by the readers below. */
type JsonObject = Readonly<Record<string, unknown>>;

/** What the transport hands back before any decoding: status + raw text. */
interface ProviderReply {
  readonly httpStatus: number;
  readonly text: string;
}

/** A transport-layer failure (connect/timeout/aborted), never a status code. */
class TransportFailure extends Error {}

function isObject(value: unknown): value is JsonObject {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function readStringField(source: JsonObject, field: string): string | null {
  const value: unknown = source[field];
  return typeof value === 'string' ? value : null;
}

function readBoolField(source: JsonObject, field: string): boolean | null {
  const value: unknown = source[field];
  return typeof value === 'boolean' ? value : null;
}

/**
 * `i64` in Rust. A JS `number` only represents every integer exactly below
 * 2^53, so a non-safe-integer amount is a decode failure rather than a silent
 * precision loss (PARITY-SPEC §16.1).
 */
function readIntField(source: JsonObject, field: string): number | null {
  const value: unknown = source[field];
  if (typeof value !== 'number' || !Number.isSafeInteger(value)) return null;
  return value;
}

/** Parse the provider's JSON, mapping any failure to the caller's own string. */
function parseJsonObject(text: string): JsonObject | null {
  let parsed: unknown;
  try {
    parsed = JSON.parse(text) as unknown;
  } catch {
    return null;
  }
  return isObject(parsed) ? parsed : null;
}

async function postJson(url: string, bearer: string, body: unknown): Promise<ProviderReply> {
  let response: Response;
  try {
    response = await fetch(url, {
      method: 'POST',
      redirect: 'manual',
      signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
      headers: {
        Authorization: `Bearer ${bearer}`,
        'Content-Type': 'application/json',
        Accept: 'application/json',
      },
      body: JSON.stringify(body),
    });
  } catch (cause) {
    throw new TransportFailure(causeMessage(cause));
  }
  return { httpStatus: response.status, text: await response.text() };
}

async function getJson(url: string, bearer: string): Promise<ProviderReply> {
  let response: Response;
  try {
    response = await fetch(url, {
      method: 'GET',
      redirect: 'manual',
      signal: AbortSignal.timeout(REQUEST_TIMEOUT_MS),
      headers: { Authorization: `Bearer ${bearer}`, Accept: 'application/json' },
    });
  } catch (cause) {
    throw new TransportFailure(causeMessage(cause));
  }
  return { httpStatus: response.status, text: await response.text() };
}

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
 * `initialize_transaction`.
 *
 * Failure mapping is a total function — see `docs/specs/payments.md` §4.1.
 * Note the order: the body is DECODED before the status is judged, so a 4xx
 * with an unreadable body reports a parse failure, not a declined request.
 */
export async function initializeTransaction(
  cfg: Config,
  req: PaystackInitRequest,
): Promise<PaystackInitData> {
  const secret = cfg.paystackSecretKey;
  if (secret === null) {
    throw internal('PAYSTACK_SECRET_KEY not configured');
  }

  const body: InitBody = {
    email: req.email,
    amount: req.amount_subunit,
    currency: req.currency,
    reference: req.reference,
    callback_url: cfg.paystackCallbackUrl,
    metadata: {
      order_id: req.order_id,
      package_key: req.package_key,
      platform: req.platform,
    },
  };

  let reply: ProviderReply;
  try {
    reply = await postJson('https://api.paystack.co/transaction/initialize', secret, body);
  } catch (cause) {
    throw internal(`paystack init network: ${causeMessage(cause)}`);
  }

  const parsed = parseJsonObject(reply.text);
  if (parsed === null) {
    throw internal(`paystack init parse: ${reply.text.slice(0, 256)}`);
  }
  const statusOk = readBoolField(parsed, 'status') === true;
  const message = readStringField(parsed, 'message') ?? '';
  if (reply.httpStatus < 200 || reply.httpStatus >= 300 || !statusOk) {
    warn(`paystack init failed msg=${message}`);
    throw badRequest('payment provider declined the request');
  }
  const data: unknown = parsed['data'];
  if (!isObject(data)) {
    throw internal('paystack init missing data');
  }
  return decodeInitData(data);
}

function decodeInitData(data: JsonObject): PaystackInitData {
  const authorizationUrl = readStringField(data, 'authorization_url');
  const accessCode = readStringField(data, 'access_code');
  const reference = readStringField(data, 'reference');
  // `#[derive(Deserialize)]` on `PaystackInitData` fails the same way: a
  // structurally incomplete payload never reaches the caller.
  if (authorizationUrl === null || accessCode === null || reference === null) {
    throw internal('paystack init missing data');
  }
  return { authorization_url: authorizationUrl, access_code: accessCode, reference };
}

function decodeVerifyData(data: JsonObject): PaystackVerifyData {
  const status = readStringField(data, 'status');
  const reference = readStringField(data, 'reference');
  const amount = readIntField(data, 'amount');
  const currency = readStringField(data, 'currency');
  if (status === null || reference === null || amount === null || currency === null) {
    throw internal('paystack verify missing data');
  }
  return { status, reference, amount, currency };
}

/** `c.is_ascii_alphanumeric() || c == '-' || c == '_' || c == '.'`. */
function isPaystackReference(value: string): boolean {
  for (const char of value) {
    if (!/[A-Za-z0-9._-]/.test(char)) return false;
  }
  return true;
}

/**
 * `verify_transaction`.
 *
 * The reference is validated BEFORE it is interpolated into the URL: today it
 * comes from an order row, but the same function backs the sweeper and the
 * refund poll path, so it must never be able to inject path/query structure.
 *
 * Unlike initialize, the STATUS is judged before the body is decoded, so a 5xx
 * with an HTML error page reports `paystack verify http error`.
 */
export async function verifyTransaction(cfg: Config, reference: string): Promise<PaystackVerifyData> {
  const secret = cfg.paystackSecretKey;
  if (secret === null) {
    throw internal('PAYSTACK_SECRET_KEY not configured');
  }

  if (reference.length === 0 || !isPaystackReference(reference)) {
    throw badRequest('invalid reference');
  }

  let reply: ProviderReply;
  try {
    reply = await getJson(
      `https://api.paystack.co/transaction/verify/${encodeURIComponent(reference)}`,
      secret,
    );
  } catch (cause) {
    throw internal(`paystack verify network: ${causeMessage(cause)}`);
  }

  if (reply.httpStatus < 200 || reply.httpStatus >= 300) {
    throw badRequest('paystack verify http error');
  }
  const parsed = parseJsonObject(reply.text);
  if (parsed === null) {
    throw internal(`paystack verify parse: ${reply.text.slice(0, 256)}`);
  }
  if (readBoolField(parsed, 'status') !== true) {
    const message = readStringField(parsed, 'message') ?? '';
    error(`Paystack verify failed message=${message}`);
    throw badRequest('payment verification failed');
  }
  const data: unknown = parsed['data'];
  if (!isObject(data)) {
    throw internal('paystack verify missing data');
  }
  const verified = decodeVerifyData(data);
  if (verified.status !== 'success') {
    error(`Paystack transaction not successful status=${verified.status}`);
    throw badRequest('payment was not successful');
  }
  return verified;
}

/**
 * `verify_webhook_signature` — HMAC-SHA512 over the RAW body bytes, hex-encoded
 * and compared to `x-paystack-signature`.
 *
 * The compare is length-checked then constant-time (PARITY-SPEC §4.4); the
 * frozen `constantTimeEqual` reproduces `subtle::ConstantTimeEq`, including the
 * dummy comparison it performs on a length mismatch so the failure timing does
 * not leak the hash length.
 *
 * The body must be the raw bytes exactly as received — parse-then-stringify
 * changes the MAC (PARITY-SPEC §16.9).
 */
export function verifyWebhookSignature(secret: string, body: Uint8Array, signatureHex: string): boolean {
  const mac = createHmac('sha512', secret);
  mac.update(Buffer.from(body));
  const expected = mac.digest('hex');
  return constantTimeEqual(expected, signatureHex);
}
