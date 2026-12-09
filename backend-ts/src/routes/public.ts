/**
 * Public endpoints shared by both products — product-aware via headers.
 *
 * Port of `backend/src/routes/public.rs` (274 lines). storage-reset / logout
 * tokens are one-shot admin directives in a per-product `admin_directives`
 * collection, acknowledged per-user (never globally consumed).
 */

import {
  type AppContext,
  type HandlerRequest,
  type HttpResponse,
  type RouteModule,
  requestClientIp,
  jsonOk,
} from '../lib/http.js';
import { authenticateRequest, requireUser } from '../auth/middleware.js';
import { forbidden, rateLimited } from '../lib/errors.js';
import { checkRateLimit } from '../lib/ratelimit.js';
import { productFromHeadersQuery, productAsStr } from '../lib/product.js';
import { newId, constantTimeEqual } from '../lib/crypto.js';
import { readString, upd, type DocumentRow } from '../lib/document.js';



function directivesColl(app: AppContext, product: 'livemorph' | 'secondary') {
  const dbHandle = product === 'secondary' ? app.db.dbSecondary : app.db.db;
  return dbHandle.collection<DocumentRow>('admin_directives');
}

function optString(value: unknown): string | null {
  return typeof value === 'string' ? value : null;
}

function featureFlags(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const crypto = app.config.nowpaymentsApiKey !== null && app.config.nowpaymentsApiKey !== '';
  const flags =
    product === 'secondary'
      ? {
          enable_starter_pack: true,
          enable_activation: true,
          enable_crypto: crypto,
          enable_creator_payout: true,
          free_credits_enabled: true,
          free_credits_amount: app.config.signupBonusCredits,
          referral_enabled: true,
        }
      : {
          enable_starter_pack: false,
          enable_activation: false,
          enable_crypto: crypto,
          enable_creator_payout: false,
          free_credits_enabled: true,
          free_credits_amount: app.config.signupBonusCredits,
          referral_enabled: false,
        };
  return Promise.resolve(jsonOk({ flags, product: productAsStr(product) }));
}

async function pollToken(
  request: HandlerRequest,
  app: AppContext,
  kind: string,
): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'directive-poll', 10, 60)) {
    throw rateLimited('too many polls');
  }
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const coll = directivesColl(app, product);
  const now = new Date();
  const doc = await coll.findOne(
    {
      kind,
      product: productAsStr(product),
      consumed: false,
      acked_by: { $ne: auth.user_id },
      expires_at: { $gt: now },
    },
    { sort: { created_at: -1 } },
  );
  const token = doc === null ? '' : readString(doc, 'token') ?? '';
  return jsonOk({ token });
}

async function storageResetToken(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return pollToken(request, app, 'storage_reset');
}

async function logoutToken(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return pollToken(request, app, 'force_logout');
}

async function issueToken(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'directive-issue', 5, 60)) {
    throw rateLimited('too many requests');
  }
  const body =
    request.body !== null && typeof request.body === 'object'
      ? (request.body as Record<string, unknown>)
      : {};
  const expected = app.config.adminSecret ?? '';
  const provided = optString(body['admin_secret']) ?? '';
  if (expected === '' || !constantTimeEqual(expected, provided)) {
    throw forbidden('admin secret required');
  }
  const kind = optString(body['kind']) ?? 'storage_reset';
  const coll = directivesColl(app, product);
  const token = `${productAsStr(product)}:${newId().replace(/-/g, '')}`;
  const now = new Date();
  const expiresAt = new Date(now.getTime() + 15 * 60 * 1000);
  await coll.insertOne({
    _id: newId(),
    kind,
    product: productAsStr(product),
    token,
    consumed: false,
    created_at: now,
    expires_at: expiresAt,
  });
  return jsonOk({ token, ok: true });
}

async function consumeDirective(
  request: HandlerRequest,
  app: AppContext,
  kind: string,
): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'directive-consume', 10, 60)) {
    throw rateLimited('too many requests');
  }
  const body =
    request.body !== null && typeof request.body === 'object'
      ? (request.body as Record<string, unknown>)
      : {};
  const token = optString(body['token']);
  const coll = directivesColl(app, product);
  if (token !== null) {
    const trimmed = token.trim();
    if (trimmed !== '') {
      await coll.updateOne(
        { token: trimmed, kind, product: productAsStr(product) },
        upd({ $addToSet: { acked_by: auth.user_id }, $set: { last_ack_at: new Date() } }),
      );
    }
  }
  return jsonOk({ ok: true });
}

async function storageReset(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return consumeDirective(request, app, 'storage_reset');
}

async function publicLogout(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return consumeDirective(request, app, 'force_logout');
}

const routes: RouteModule = {
  routes: [
    { method: 'GET', path: '/public/feature-flags', handler: featureFlags },
    { method: 'GET', path: '/public/storage-reset-token', handler: storageResetToken },
    { method: 'POST', path: '/public/storage-reset-token', handler: issueToken, parseBody: 'json' },
    { method: 'GET', path: '/public/logout-token', handler: logoutToken },
    { method: 'POST', path: '/public/storage-reset', handler: storageReset, parseBody: 'json' },
    { method: 'POST', path: '/public/logout', handler: publicLogout, parseBody: 'json' },
  ],
};

export { routes };
export default routes;
