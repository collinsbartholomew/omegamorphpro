/**
 * Unified creator / payout routes — product aware, auth enforced.
 *
 * Port of `backend/src/routes/creator.rs` (253 lines). The `PayoutDetails`
 * response is a serialized struct: snake_case fields, `_id`, and `routing_number`
 * / `country` serialized as JSON `null` when absent (no `skip_serializing_if`).
 */

import {
  type AppContext,
  type HandlerRequest,
  type HttpResponse,
  type RouteModule,
  jsonOk,
} from '../lib/http.js';
import { authenticateRequest, requireUser } from '../auth/middleware.js';
import { badRequest, internal } from '../lib/errors.js';
import { productFromHeadersQuery, productAsStr, type ProductId } from '../lib/product.js';
import { newId } from '../lib/crypto.js';
import { readString, readDate, upd, type DocumentRow } from '../lib/document.js';



function payoutsColl(app: AppContext, product: ProductId) {
  const dbHandle = product === 'secondary' ? app.db.dbSecondary : app.db.db;
  return dbHandle.collection<DocumentRow>('creator_payouts');
}

function charCount(value: string): number {
  return Array.from(value).length;
}

function requiredField(value: unknown, name: string, max: number): string {
  const trimmed = typeof value === 'string' ? value.trim() : '';
  if (trimmed === '') {
    throw badRequest(`${name} required`);
  }
  if (charCount(trimmed) > max) {
    throw badRequest(`${name} too long (max ${max} chars)`);
  }
  return trimmed;
}

function optionalField(value: unknown, name: string, max: number): string | null {
  const trimmed = typeof value === 'string' ? value.trim() : '';
  if (trimmed === '') return null;
  if (charCount(trimmed) > max) {
    throw badRequest(`${name} too long (max ${max} chars)`);
  }
  return trimmed;
}

/** Serialize a raw stored row into the `PayoutDetails` response shape. */
function payoutDetails(row: DocumentRow): Record<string, unknown> {
  return {
    _id: readString(row, '_id') ?? '',
    user_id: readString(row, 'user_id') ?? '',
    account_name: readString(row, 'account_name') ?? '',
    bank_name: readString(row, 'bank_name') ?? '',
    account_number: readString(row, 'account_number') ?? '',
    routing_number: readString(row, 'routing_number'),
    country: readString(row, 'country'),
    product: readString(row, 'product') ?? '',
    updated_at: readDate(row, 'updated_at'),
  };
}

async function payoutGet(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const coll = payoutsColl(app, product);
  const details = await coll.findOne({ user_id: auth.user_id });
  return jsonOk({ details: details === null ? null : payoutDetails(details), product: productAsStr(product) });
}

async function payoutPost(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const body =
    request.body !== null && typeof request.body === 'object'
      ? (request.body as Record<string, unknown>)
      : {};
  const accountName = requiredField(body['account_name'], 'account_name', 120);
  const bankName = requiredField(body['bank_name'], 'bank_name', 120);
  const accountNumber = requiredField(body['account_number'], 'account_number', 34);
  const routingNumber = optionalField(body['routing_number'], 'routing_number', 20);
  const country = optionalField(body['country'], 'country', 64);

  const coll = payoutsColl(app, product);
  const setDoc = {
    account_name: accountName,
    bank_name: bankName,
    account_number: accountNumber,
    routing_number: routingNumber,
    country,
    product: productAsStr(product),
    updated_at: new Date(),
  };
  const updated = await coll.findOneAndUpdate(
    { user_id: auth.user_id },
    upd({ $set: setDoc, $setOnInsert: { _id: newId(), user_id: auth.user_id } }),
    { upsert: true, returnDocument: 'after' },
  );
  if (updated === null) {
    throw internal('payout upsert failed');
  }
  return jsonOk({ ok: true, details: payoutDetails(updated), product: productAsStr(product) });
}

const routes: RouteModule = {
  routes: [
    { method: 'GET', path: '/creator/payout-details', handler: payoutGet },
    { method: 'POST', path: '/creator/payout-details', handler: payoutPost, parseBody: 'json' },
  ],
};

export { routes };
export default routes;
