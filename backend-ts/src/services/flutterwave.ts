/**
 * Flutterwave card payments (server-side collect + verify).
 *
 * Port of `backend/src/services/flutterwave.rs` (235 lines).
 *
 * Mirrors the Secondary Electron reference which used the Flutterwave
 * inline/hosted checkout. We use the hosted standard flow so the desktop client
 * can open a system browser the same way it does for Paystack:
 *
 *   1. `initializePayment` → POST /v3/payments returns a hosted checkout `link`
 *      (surfaced as `authorization_url`).
 *   2. The user pays; Flutterwave redirects back to `redirect_url`.
 *   3. `verifyTransaction` → GET /v3/transactions/verify_by_reference?tx_ref=…
 *      confirms "successful" + amount + currency before we provision credits.
 *
 * There is NO Flutterwave webhook: settlement depends entirely on the client
 * polling or the sweeper (`routes/payments.rs:2323-2326`).
 */

import type { Config } from '../lib/config.js';
import { badRequest, internal } from '../lib/errors.js';
import { error, warn } from '../lib/logger.js';

/** `API_BASE` — `flutterwave.rs:18`. */
const API_BASE = 'https://api.flutterwave.com/v3';

/** `services/http_client.rs`: one pool, 30 s timeout, never follow redirects. */
const REQUEST_TIMEOUT_MS = 30_000;

/**
 * `InitBody`.
 *
 * `customer`, `meta` and `payment_options` all carry `skip_serializing_if`, so
 * an absent one is omitted from the wire body rather than sent null.
 */
interface InitBody {
  readonly tx_ref: string;
  /** Flutterwave expects MAJOR units (e.g. 20.0 for $20); we store minor. */
  readonly amount: number;
  readonly currency: string;
  readonly redirect_url: string;
  readonly customer?: { readonly email: string };
  readonly meta?: {
    readonly order_id: string;
    readonly package_key: string;
    readonly platform: string;
  };
  readonly payment_options?: string;
}

/** `FlutterwaveInitData`. */
export interface FlutterwaveInitData {
  readonly link: string | null;
  readonly tx_ref: string | null;
}

/** `FlutterwaveVerifyData`. */
export interface FlutterwaveVerifyData {
  readonly id: number | null;
  readonly tx_ref: string | null;
  /** Amount in the currency's MAJOR unit (e.g. 20.0 for $20 / NGN 20). */
  readonly amount: number | null;
  readonly currency: string | null;
  readonly status: string | null;
}

/** `FlutterwaveInitRequest`. */
export interface FlutterwaveInitRequest {
  readonly email: string;
  readonly amount_subunit: number;
  readonly currency: string;
  /** Unique transaction reference (also the Flutterwave tx_ref). */
  readonly tx_ref: string;
  readonly order_id: string;
  readonly package_key: string;
  readonly platform: string;
  readonly redirect_url: string;
}

type JsonObject = Readonly<Record<string, unknown>>;

function isObject(value: unknown): value is JsonObject {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function readStringField(source: JsonObject, field: string): string | null {
  const value: unknown = source[field];
  return typeof value === 'string' ? value : null;
}

function readNumberField(source: JsonObject, field: string): number | null {
  const value: unknown = source[field];
  return typeof value === 'number' && Number.isFinite(value) ? value : null;
}

/** `Option<i64>` on `FlutterwaveVerifyData.id`; used by the refund path. */
function readOptionalIntField(source: JsonObject, field: string): number | null {
  const value: unknown = source[field];
  if (value === null || value === undefined) return null;
  if (typeof value !== 'number' || !Number.isSafeInteger(value)) return null;
  return value;
}

function secretKey(cfg: Config): string {
  const key = cfg.flutterwaveSecretKey;
  if (key === null || key.length === 0) {
    throw internal('FLUTTERWAVE_SECRET_KEY not configured');
  }
  return key;
}

interface ProviderReply {
  readonly httpStatus: number;
  readonly text: string;
}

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

/**
 * `initialize_payment`.
 *
 * `amount` is converted to MAJOR units (`amount_subunit / 100.0`) — the opposite
 * convention from Paystack, which charges minor units.
 */
export async function initializePayment(
  cfg: Config,
  req: FlutterwaveInitRequest,
): Promise<FlutterwaveInitData> {
  const key = secretKey(cfg);
  const body: InitBody = {
    tx_ref: req.tx_ref,
    amount: req.amount_subunit / 100.0,
    currency: req.currency,
    redirect_url: req.redirect_url,
    customer: { email: req.email },
    meta: {
      order_id: req.order_id,
      package_key: req.package_key,
      platform: req.platform,
    },
    payment_options: 'card',
  };

  let reply: ProviderReply;
  try {
    reply = await postJson(`${API_BASE}/payments`, key, body);
  } catch (cause) {
    throw internal(`flutterwave init network: ${causeMessage(cause)}`);
  }

  const parsed = parseJsonObject(reply.text);
  if (parsed === null) {
    throw internal(`flutterwave init parse: ${reply.text.slice(0, 256)}`);
  }
  const statusIsSuccess = (readStringField(parsed, 'status') ?? '').toLowerCase() === 'success';
  if (reply.httpStatus < 200 || reply.httpStatus >= 300 || !statusIsSuccess) {
    const message = readStringField(parsed, 'message') ?? '';
    warn(`flutterwave init failed msg=${message}`);
    throw badRequest('payment provider declined the request');
  }
  const data: unknown = parsed['data'];
  if (!isObject(data)) {
    throw internal('flutterwave init missing data');
  }
  return {
    link: readStringField(data, 'link'),
    tx_ref: readStringField(data, 'tx_ref'),
  };
}

/**
 * `select_successful_transaction` — select exactly ONE successful transaction
 * for the requested reference.
 *
 * Earlier failed or pending attempts must not hide a later successful charge,
 * and multiple successful charges are ambiguous and cannot be settled safely
 * (`flutterwave.rs:139-184`).
 */
export function selectSuccessfulTransaction(
  items: readonly FlutterwaveVerifyData[],
  txRef: string,
): FlutterwaveVerifyData {
  let sawReference = false;
  let successful: FlutterwaveVerifyData | null = null;

  for (const data of items) {
    if (data.tx_ref !== txRef) continue;
    sawReference = true;

    const isSuccessful = (data.status ?? '').toLowerCase() === 'successful';
    if (!isSuccessful) continue;
    if (successful !== null) {
      error(`flutterwave returned ambiguous successful transactions tx_ref=${txRef}`);
      throw badRequest('ambiguous successful transactions');
    }
    successful = data;
  }

  if (successful !== null) return successful;
  if (sawReference) {
    error(`flutterwave transaction not successful tx_ref=${txRef}`);
    throw badRequest('payment was not successful');
  }
  throw badRequest('transaction not found');
}

/** `verify_transaction` — verify by reference, returning the successful row. */
export async function verifyTransaction(
  cfg: Config,
  txRef: string,
): Promise<FlutterwaveVerifyData> {
  const key = secretKey(cfg);
  if (txRef.length === 0 || !isTxRef(txRef)) {
    throw badRequest('invalid tx_ref');
  }

  let reply: ProviderReply;
  try {
    reply = await getJson(`${API_BASE}/transactions/verify_by_reference?tx_ref=${txRef}`, key);
  } catch (cause) {
    throw internal(`flutterwave verify network: ${causeMessage(cause)}`);
  }

  if (reply.httpStatus < 200 || reply.httpStatus >= 300) {
    throw badRequest('flutterwave verify http error');
  }
  const parsed = parseJsonObject(reply.text);
  if (parsed === null) {
    throw internal(`flutterwave verify parse: ${reply.text.slice(0, 256)}`);
  }
  if ((readStringField(parsed, 'status') ?? '').toLowerCase() !== 'success') {
    const message = readStringField(parsed, 'message') ?? '';
    error(`flutterwave verify failed message=${message}`);
    throw badRequest('payment verification failed');
  }
  const data: unknown = parsed['data'];
  const items = Array.isArray(data)
    ? data.filter(isObject).map((entry) => decodeVerifyData(entry))
    : [];
  return selectSuccessfulTransaction(items, txRef);
}

function decodeVerifyData(entry: JsonObject): FlutterwaveVerifyData {
  return {
    id: readOptionalIntField(entry, 'id'),
    tx_ref: readStringField(entry, 'tx_ref'),
    amount: readNumberField(entry, 'amount'),
    currency: readStringField(entry, 'currency'),
    status: readStringField(entry, 'status'),
  };
}

/** `c.is_ascii_alphanumeric() || c == '-' || c == '_'`. */
function isTxRef(value: string): boolean {
  for (const char of value) {
    if (!/[A-Za-z0-9_-]/.test(char)) return false;
  }
  return true;
}

/**
 * `amount_matches` — Flutterwave returns major units; compare in minor units.
 *
 * FLOOR, never round: 9.995 against a 10.00 order must count as 999 subunits,
 * not 1000 — rounding here would accept a small underpayment
 * (`flutterwave.rs:230-232`). A missing or non-finite amount is a mismatch, and
 * underpayment never provisions.
 */
export function amountMatches(orderSubunit: number, paidAmount: number | null): boolean {
  if (paidAmount === null) return false;
  if (!Number.isFinite(paidAmount)) return false;
  const paidSubunit = Math.floor(paidAmount * 100.0);
  return paidSubunit >= orderSubunit;
}
