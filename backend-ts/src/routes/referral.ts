/**
 * Unified referral routes — product aware via headers.
 *
 * Port of `backend/src/routes/referral.rs` (392 lines). Auth enforced; codes +
 * earnings persist on the product user document. `referrals_enabled` is a
 * Secondary-only gate enforced by the API, not just the UI.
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
import { badRequest, forbidden, internal, notFound, rateLimited } from '../lib/errors.js';
import { checkRateLimit } from '../lib/ratelimit.js';
import { productFromHeadersQuery, productAsStr, type ProductId } from '../lib/product.js';
import { codeForEmail, newId } from '../lib/crypto.js';
import { readString, readNumber, readBool, upd, type DocumentRow } from '../lib/document.js';
import { warn } from '../lib/logger.js';

export { codeForEmail };

/** `referrals_enabled(product)` — a Secondary-slot feature, enforced server-side. */
export function referralsEnabled(product: ProductId): boolean {
  return product === 'secondary';
}



function usersColl(app: AppContext, product: ProductId) {
  const dbHandle = product === 'secondary' ? app.db.dbSecondary : app.db.db;
  return dbHandle.collection<DocumentRow>('users');
}

function ledgerColl(app: AppContext, product: ProductId) {
  const dbHandle = product === 'secondary' ? app.db.dbSecondary : app.db.db;
  return dbHandle.collection<DocumentRow>('credit_ledger');
}

function optString(value: unknown): string | null {
  return typeof value === 'string' ? value : null;
}

async function myCode(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  if (!referralsEnabled(product)) {
    throw forbidden('referrals are not enabled for this product');
  }
  const users = usersColl(app, product);
  const user = await users.findOne({ _id: auth.user_id });
  if (user === null) throw notFound('user');
  let code = readString(user, 'referral_code');
  const email = readString(user, 'email') ?? '';
  if (code === null) {
    for (let attempt = 0; attempt < 5; attempt += 1) {
      const generated = codeForEmail(email);
      try {
        await users.updateOne(
          { _id: auth.user_id, referral_code: { $exists: false } },
          upd({ $set: { referral_code: generated } }),
        );
      } catch (error) {
        if (error instanceof Error && (error.message.includes('E11000') || error.message.includes('duplicate key'))) {
          continue;
        }
        throw internal('database error');
      }
      const persisted = await users.findOne({ _id: auth.user_id });
      const persistedCode = persisted === null ? null : readString(persisted, 'referral_code');
      if (persistedCode !== null) {
        code = persistedCode;
        break;
      }
    }
  }
  if (code === null) {
    throw internal('could not allocate a referral code — please retry');
  }
  const earned = readNumber(user, 'referral_earned') ?? 0.0;
  return jsonOk({ code, earned, credits_earned: earned, product: productAsStr(product) });
}

function asciiAlnum(value: string): boolean {
  return Array.from(value).every((c) => {
    const code = c.codePointAt(0) ?? -1;
    return (code >= 0x30 && code <= 0x39) || (code >= 0x41 && code <= 0x5a) || (code >= 0x61 && code <= 0x7a);
  });
}

async function attach(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'referral-attach', 5, 60)) {
    throw rateLimited('too many referral attempts');
  }
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  if (!referralsEnabled(product)) {
    throw forbidden('referrals are not enabled for this product');
  }
  const body =
    request.body !== null && typeof request.body === 'object'
      ? (request.body as Record<string, unknown>)
      : {};
  const rawCode = optString(body['referral_code']) ?? optString(body['code']) ?? '';
  const code = rawCode.trim().toUpperCase();
  if (code === '') {
    throw badRequest('referral code required');
  }
  if (code.length > 32 || !asciiAlnum(code)) {
    throw badRequest('invalid referral code');
  }
  const users = usersColl(app, product);
  const user = await users.findOne({ _id: auth.user_id });
  if (user === null) throw notFound('user');
  if (readString(user, 'referral_code') === code) {
    throw badRequest('you cannot use your own referral code');
  }
  const referrer = await users.findOne({ referral_code: code });
  if (referrer === null) {
    throw notFound('referral code');
  }
  if (!readBool(referrer, 'is_active', false)) {
    throw badRequest('referral code is not active');
  }
  if (readString(referrer, '_id') === auth.user_id) {
    throw badRequest('you cannot use your own referral code');
  }
  const ownCode = readString(user, 'referral_code');
  if (ownCode !== null && readString(referrer, 'referred_by') === ownCode) {
    throw badRequest('referral cycle not allowed');
  }
  const bound = await users.updateOne(
    { _id: auth.user_id, referred_by: { $exists: false } },
    upd({ $set: { referred_by: code, updated_at: new Date() } }),
  );
  if (bound.matchedCount === 0) {
    return jsonOk({ ok: true, already: true, product: productAsStr(product) });
  }
  return jsonOk({
    ok: true,
    referrer_credited: 0.0,
    reward: 'pending_first_purchase',
    product: productAsStr(product),
  });
}

/** The reversal pipeline: earnings reverse fully, spendable bonus floors at zero,
 *  count decrements. Only the losing duplicate grant runs this. */
function referralReversalPipeline(reward: number): Record<string, unknown>[] {
  return [
    {
      $set: {
        referral_earned: { $subtract: [{ $ifNull: ['$referral_earned', 0.0] }, reward] },
        bonus_balance: { $max: [{ $subtract: [{ $ifNull: ['$bonus_balance', 0.0] }, reward] }, 0.0] },
        referral_count: { $subtract: [{ $ifNull: ['$referral_count', 0] }, 1] },
        updated_at: new Date(),
      },
    },
  ];
}

/**
 * Grant the referral reward exactly once, after the attacher's first settled
 * paid order. Called from payment settlement. Idempotent via the ledger's unique
 * (ref_id, kind) partial index. Never throws — all failures are logged and skip.
 */
export async function grantReferralRewardAfterPurchase(
  app: AppContext,
  product: ProductId,
  attacherId: string,
): Promise<void> {
  if (!referralsEnabled(product)) return;
  const users = usersColl(app, product);
  const ledger = ledgerColl(app, product);
  const attacher = await users.findOne({ _id: attacherId });
  if (attacher === null) return;
  const code = readString(attacher, 'referred_by');
  if (code === null) return;
  try {
    const existing = await ledger.findOne({ kind: 'referral', ref_id: attacherId });
    if (existing !== null) return;
  } catch (error) {
    warn(`referral reward lookup failed — skipping: ${error instanceof Error ? error.message : String(error)}`);
    return;
  }
  const referrer = await users.findOne({ referral_code: code, is_active: true });
  if (referrer === null) return;
  if (readString(referrer, '_id') === attacherId) return;
  const attacherCode = readString(attacher, 'referral_code');
  if (attacherCode !== null && readString(referrer, 'referred_by') === attacherCode) return;
  const reward = app.config.referralCredits ?? 100.0;
  if (!Number.isFinite(reward) || reward <= 0.0) return;
  const MAX_REFERRALS = 50;
  const credited = await users.findOneAndUpdate(
    { _id: readString(referrer, '_id') ?? '', $expr: { $lt: [{ $ifNull: ['$referral_count', 0] }, MAX_REFERRALS] } },
    upd({ $inc: { referral_earned: reward, bonus_balance: reward, referral_count: 1 }, $set: { updated_at: new Date() } }),
    { returnDocument: 'after' },
  );
  if (credited === null) return;
  const balanceAfter = (readNumber(credited, 'credit_balance') ?? 0) + (readNumber(credited, 'bonus_balance') ?? 0);
  const entry = {
    _id: newId(),
    user_id: readString(referrer, '_id') ?? '',
    delta: reward,
    balance_after: balanceAfter,
    kind: 'referral',
    ref_id: attacherId,
    note: `referral bonus for attacher ${attacherId} first purchase`,
    created_at: new Date(),
  };
  try {
    await ledger.insertOne(entry);
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    if (message.includes('E11000') || message.includes('duplicate key')) {
      await users.updateOne({ _id: entry.user_id }, referralReversalPipeline(reward));
    } else {
      warn(`referral ledger insert failed after credit: ${message}`);
    }
  }
}

const routes: RouteModule = {
  routes: [
    { method: 'GET', path: '/referral/my-code', handler: myCode },
    { method: 'POST', path: '/referral/attach', handler: attach, parseBody: 'json' },
  ],
};

export { routes };
export default routes;
