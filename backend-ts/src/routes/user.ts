/**
 * User-scoped backend surface the decart bundle needs: watermark removal,
 * auto top-up, billing details, refunds and programmatic API keys.
 *
 * Mirror of `backend/src/routes/user.rs`. All endpoints live under `/api/v1` and
 * are product-scoped (LiveMorph users in the primary DB, Secondary in secondary).
 */

import type { HandlerRequest, AppContext, HttpResponse } from '../lib/http.js';
import { jsonOk, jsonCreated } from '../lib/http.js';
import { authenticateRequest, requireUser } from '../auth/middleware.js';
import { productFromHeadersQuery, productAsStr, type ProductId } from '../lib/product.js';
import { newId } from '../lib/crypto.js';
import { idFilter } from '../lib/document.js';
import { badRequest, conflict, notFound } from '../lib/errors.js';
import type { AnyCollection } from '../lib/db.js';

function users(app: AppContext, product: ProductId): AnyCollection {
  return product === 'secondary' ? app.db.dbSecondary.collection('users') : app.db.db.collection('users');
}

function coll(app: AppContext, product: ProductId, name: string): AnyCollection {
  return product === 'secondary' ? app.db.dbSecondary.collection(name) : app.db.db.collection(name);
}

interface WatermarkBody {
  enabled?: boolean;
}

/** `POST /api/v1/user/watermark-removal` — persist the caller's watermark choice. */
export async function watermarkRemoval(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const body = (request.body ?? {}) as WatermarkBody;
  const enabled = body.enabled ?? false;
  await users(app, product).updateOne(
    idFilter({ _id: auth.user_id }),
    { $set: { watermark_removal: enabled, updated_at: new Date() } },
  );
  return jsonOk({ enabled, product: productAsStr(product) });
}

interface AutoTopUpBody {
  enabled?: boolean;
  threshold?: number;
  amount?: number;
}

/** `GET /api/v1/user/auto-top-up` — the caller's auto top-up settings. */
export async function autoTopUpGet(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const user = await users(app, product).findOne(idFilter({ _id: auth.user_id }));
  if (user === null) throw notFound('user');
  return jsonOk({
    enabled: user['auto_top_up_enabled'] === true,
    threshold: typeof user['auto_top_up_threshold'] === 'number' ? user['auto_top_up_threshold'] : 0.0,
    amount: typeof user['auto_top_up_amount'] === 'number' ? user['auto_top_up_amount'] : 0.0,
    product: productAsStr(product),
  });
}

/** `POST /api/v1/user/auto-top-up` — enable, disable or retune auto top-up. */
export async function autoTopUpSet(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const body = (request.body ?? {}) as AutoTopUpBody;
  const enabled = body.enabled ?? false;
  const threshold = Math.max(body.threshold ?? 50.0, 0.0);
  const amount = Math.max(body.amount ?? 0.0, 0.0);
  await users(app, product).updateOne(
    idFilter({ _id: auth.user_id }),
    {
      $set: {
        auto_top_up_enabled: enabled,
        auto_top_up_threshold: threshold,
        auto_top_up_amount: amount,
        updated_at: new Date(),
      },
    },
  );
  return jsonOk({ enabled, threshold, amount, product: productAsStr(product) });
}

/** `GET /api/v1/user/billing` — the caller's billing/subscription view. */
export async function billing(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const user = await users(app, product).findOne(idFilter({ _id: auth.user_id }));
  if (user === null) throw notFound('user');
  const orders = await coll(app, product, 'payment_orders').countDocuments({
    user_id: auth.user_id,
    status: 'provisioned',
  });
  const credit = typeof user['credit_balance'] === 'number' ? user['credit_balance'] : 0.0;
  const bonus = typeof user['bonus_balance'] === 'number' ? user['bonus_balance'] : 0.0;
  return jsonOk({
    plan: typeof user['plan'] === 'string' ? user['plan'] : null,
    tier: typeof user['tier'] === 'string' ? user['tier'] : 'free',
    credit_balance: credit,
    bonus_balance: bonus,
    total: credit + bonus,
    provisioned_orders: orders,
    product: productAsStr(product),
  });
}

interface RefundBody {
  order_id?: string;
  reason?: string;
}

/** `POST /api/v1/user/refund` — record a refund request for an order. */
export async function refund(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const body = (request.body ?? {}) as RefundBody;
  const orderId = (body.order_id ?? '').trim();
  if (orderId === '') throw badRequest('order_id is required');
  const reason = (body.reason ?? '').trim();
  const order = await coll(app, product, 'payment_orders').findOne(
    idFilter({ _id: orderId, user_id: auth.user_id }),
  );
  if (order === null) throw notFound('order not found');
  if (order['status'] !== 'provisioned') {
    throw conflict('only provisioned orders can be refunded');
  }
  const id = newId();
  await coll(app, product, 'refund_requests').insertOne({
    _id: id,
    order_id: orderId,
    user_id: auth.user_id,
    product: productAsStr(product),
    reason,
    status: 'pending',
    created_at: new Date(),
  });
  return jsonCreated({ id, status: 'pending', product: productAsStr(product) });
}

/** `GET /api/v1/user/api-keys/list` — the caller's own API keys (hashes only). */
export async function apiKeysList(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const coll =
    product === 'secondary'
      ? app.db.dbSecondary.collection('access_keys')
      : app.db.db.collection('access_keys');
  const items = await coll.find(idFilter({ user_id: auth.user_id })).toArray();
  const safe = items.map((k) => ({
    id: k['_id'],
    plan: k['plan'] ?? null,
    device_id: k['device_id'] ?? null,
    active: k['active'] === true,
    credits_granted: k['credits_granted'] ?? 0.0,
    credits_consumed: k['credits_consumed'] ?? 0.0,
    created_at: k['created_at'] instanceof Date ? k['created_at'].toISOString() : null,
    activated_at: k['activated_at'] instanceof Date ? k['activated_at'].toISOString() : null,
    expires_at: k['expires_at'] instanceof Date ? k['expires_at'].toISOString() : null,
  }));
  return jsonOk({ keys: safe, product: productAsStr(product) });
}

import type { RouteDefinition } from '../lib/http.js';

export const userRoutes: readonly RouteDefinition[] = [
  { method: 'POST', path: '/user/watermark-removal', handler: watermarkRemoval, parseBody: 'json' },
  { method: 'GET', path: '/user/auto-top-up', handler: autoTopUpGet },
  { method: 'POST', path: '/user/auto-top-up', handler: autoTopUpSet, parseBody: 'json' },
  { method: 'GET', path: '/user/billing', handler: billing },
  { method: 'POST', path: '/user/refund', handler: refund, parseBody: 'json' },
  { method: 'GET', path: '/user/api-keys/list', handler: apiKeysList },
];

export default { routes: userRoutes };