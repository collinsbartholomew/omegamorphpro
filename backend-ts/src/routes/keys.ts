/**
 * Unified license-key routes — Secondary product only.
 *
 * Port of `backend/src/routes/keys.rs` (907 lines). Registration order matters:
 * ownership/device checks run BEFORE any mutation, so a wrong-account claim can
 * never partially re-bind a key. Keys are stored hashed at rest; the plaintext
 * is only ever reconstructed deterministically for the authenticated owner.
 */

import {
  type AppContext,
  type HandlerRequest,
  type HttpResponse,
  type RouteModule,
  jsonOk,
  requestClientIp,
} from '../lib/http.js';
import { authenticateRequest, requireUser } from '../auth/middleware.js';
import {
  badRequest,
  conflict,
  forbidden,
  internal,
  notFound,
  rateLimited,
  type AppError,
} from '../lib/errors.js';
import { checkRateLimit } from '../lib/ratelimit.js';
import { productFromHeadersQuery, productAsStr, type ProductId } from '../lib/product.js';
import { hashToken, newId, constantTimeEqual } from '../lib/crypto.js';
import { createAccessKey, accessKeyToDocument } from '../models/access-key.js';
import { readString, readNumber, readBool, readDate, upd, type DocumentRow } from '../lib/document.js';
import { isProductionConfig } from '../lib/config.js';
import { activationPlan } from '../services/plans.js';
import { synchronizeUserToLicense, recoverActivationSecretForKey } from '../services/billing.js';
import { warn } from '../lib/logger.js';
import type { Db } from '../lib/db.js';

export type KeyReplacementInterleaveHook = (keyId: string, userId: string) => void;
let keyReplacementInterleaveHook: KeyReplacementInterleaveHook | null = null;
export function setKeyReplacementInterleaveHook(hook: KeyReplacementInterleaveHook | null): void {
  keyReplacementInterleaveHook = hook;
}
function keyReplacementInterleave(keyId: string, userId: string): void {
  if (keyReplacementInterleaveHook !== null) keyReplacementInterleaveHook(keyId, userId);
}

let keyReplacementReadInterleaveHook: KeyReplacementInterleaveHook | null = null;
export function setKeyReplacementReadInterleaveHook(hook: KeyReplacementInterleaveHook | null): void {
  keyReplacementReadInterleaveHook = hook;
}
function keyReplacementReadInterleave(keyId: string, userId: string): void {
  if (keyReplacementReadInterleaveHook !== null) keyReplacementReadInterleaveHook(keyId, userId);
}



function akColl(db: Db) {
  return db.dbSecondary.collection<DocumentRow>('access_keys');
}

function usersColl(db: Db) {
  return db.dbSecondary.collection<DocumentRow>('users');
}

function ledgerColl(db: Db) {
  return db.dbSecondary.collection<DocumentRow>('credit_ledger');
}

function requireSecondary(product: ProductId): void {
  if (product !== 'secondary') {
    throw badRequest('license keys are only supported for the secondary product');
  }
}

function resolveLicenseKey(body: Record<string, unknown>): string {
  const raw = typeof body['key'] === 'string' ? body['key'] : (typeof body['access_key'] === 'string' ? body['access_key'] : '');
  return raw.trim().toUpperCase();
}

function resolveDeviceId(request: HandlerRequest, bodyDevice: unknown): string {
  if (typeof bodyDevice === 'string') {
    const trimmed = bodyDevice.trim();
    if (trimmed !== '') return charsTake(trimmed, 128);
  }
  for (const header of ['x-device-id', 'X-Device-Id']) {
    const value = request.headers.get(header);
    if (value !== null && value !== undefined) {
      const trimmed = value.trim();
      if (trimmed !== '') return charsTake(trimmed, 128);
    }
  }
  return '';
}

function charsTake(value: string, count: number): string {
  return Array.from(value).slice(0, count).join('');
}

function expiresAtString(expiry: Date | null): string | null {
  return expiry === null ? null : expiry.toISOString();
}

function rowTotal(row: DocumentRow): number {
  return (readNumber(row, 'credit_balance') ?? 0) + (readNumber(row, 'bonus_balance') ?? 0);
}

function isDuplicate(error: unknown): boolean {
  const message = error instanceof Error ? error.message : String(error);
  return message.includes('E11000') || message.includes('duplicate key');
}

function queryParam(rawQuery: string, name: string): string | null {
  return new URLSearchParams(rawQuery).get(name);
}

/** Atomically bind a paid/zero-grant key to its first account + device. */
export async function claimZeroGrantBinding(
  db: Db,
  keyId: string,
  userId: string,
  deviceId: string,
  activatedAt: Date,
): Promise<void> {
  const claimed = await akColl(db).updateOne(
    {
      _id: keyId,
      active: true,
      $and: [
        { $or: [{ user_id: { $exists: false } }, { user_id: '' }, { user_id: userId }] },
        { $or: [{ device_id: { $exists: false } }, { device_id: null }, { device_id: '' }] },
      ],
    },
    upd({ $set: { device_id: deviceId, user_id: userId, activated_at: activatedAt } }),
  );
  if (claimed.matchedCount > 0) return;
  const latest = await akColl(db).findOne({ _id: keyId, active: true });
  if (latest === null) throw notFound('invalid or inactive license key');
  if ((readString(latest, 'user_id') ?? '') !== userId) {
    throw conflict('license key was activated concurrently by another request');
  }
  if ((readString(latest, 'device_id') ?? '') !== deviceId) {
    throw forbidden('this license is activated on another device — sign in on the original device or contact support to transfer');
  }
}

async function restorePriorLicensesAfterFailedClaim(
  db: Db,
  userId: string,
  replacementKeyId: string,
  retiredPriorLicenseIds: readonly string[],
  originalError: AppError,
): Promise<AppError> {
  if (retiredPriorLicenseIds.length === 0) return originalError;
  let activeCount: number;
  try {
    activeCount = await akColl(db).countDocuments({ user_id: userId, active: true });
  } catch {
    return internal('license replacement failed and prior-license recovery could not be verified; retry');
  }
  if (activeCount > 0) return originalError;
  try {
    await akColl(db).updateMany(
      { _id: { $in: [...retiredPriorLicenseIds] }, user_id: userId, active: false, deactivated_reason: 'replaced_by_key', replaced_by_key_id: replacementKeyId },
      upd({ $set: { active: true, updated_at: new Date() }, $unset: { deactivated_reason: '', replaced_by_key_id: '' } }),
    );
  } catch (error) {
    if (isDuplicate(error)) {
      try {
        const again = await akColl(db).countDocuments({ user_id: userId, active: true });
        if (again > 0) return originalError;
      } catch {
        // fall through to the internal error below
      }
    }
    return internal('license replacement failed and prior-license restoration also failed; retry');
  }
  return originalError;
}

async function validateLicenseKey(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  requireSecondary(product);
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'sec_key_validate', 10, 60)) {
    throw rateLimited('too many validation attempts — try again in 60 seconds');
  }
  const body = bodyObject(request);
  const key = resolveLicenseKey(body);
  if (key === '') {
    throw badRequest('license key required (send `key` or `access_key`)');
  }
  const keyHash = hashToken(key);
  const deviceId = resolveDeviceId(request, body['device_id']);
  if (deviceId === '') {
    throw badRequest('device_id required for activation — client must send a stable machine id');
  }
  const claimedUserId = typeof body['user_id'] === 'string' ? body['user_id'] : '';
  if (claimedUserId !== '' && claimedUserId !== auth.user_id) {
    throw forbidden('user_id does not match authenticated session');
  }
  const now = new Date();
  const ak = await akColl(app.db).findOne({ key_hash: keyHash, active: true });
  if (ak === null) throw notFound('invalid or inactive license key');
  const expiry = readDate(ak, 'expires_at');
  if (expiry !== null && expiry.getTime() < now.getTime()) {
    throw forbidden('license key has expired — please renew');
  }
  const akUserId = readString(ak, 'user_id') ?? '';
  if (akUserId !== '' && akUserId !== auth.user_id) {
    throw forbidden('this license key is already bound to another account');
  }
  const boundDevice = readString(ak, 'device_id');
  if (boundDevice !== null && boundDevice !== '' && boundDevice !== deviceId) {
    throw forbidden('this license is activated on another device — sign in on the original device or contact support to transfer');
  }

  let grant = 0;
  const retired: string[] = [];
  const creditsGranted = readNumber(ak, 'credits_granted') ?? 0;
  if (creditsGranted > 0.0 && akUserId === '') {
    const previous = await akColl(app.db).findOne({ user_id: auth.user_id, active: true, _id: { $ne: readString(ak, '_id') ?? '' } });
    if (previous !== null) keyReplacementReadInterleave(readString(ak, '_id') ?? '', auth.user_id);
    if (previous !== null) {
      const previousId = readString(previous, '_id');
      if (previousId === null) throw internal('active license has no id');
      const version = (field: string): unknown => {
        const value = previous[field];
        return value === undefined ? null : value;
      };
      const retiredResult = await akColl(app.db).updateOne(
        {
          _id: previousId,
          user_id: auth.user_id,
          active: true,
          key_hash: version('key_hash'),
          plan: version('plan'),
          device_id: version('device_id'),
          activated_at: version('activated_at'),
          updated_at: version('updated_at'),
          credits_granted: version('credits_granted'),
          credits_consumed: version('credits_consumed'),
          license_order_id: version('license_order_id'),
          license_order_sort: version('license_order_sort'),
        },
        upd({ $set: { active: false, deactivated_reason: 'replaced_by_key', replaced_by_key_id: readString(ak, '_id') ?? '', updated_at: now } }),
      );
      if (retiredResult.matchedCount === 0) {
        throw conflict('active license changed during replacement; retry activation');
      }
      retired.push(previousId);
      keyReplacementInterleave(readString(ak, '_id') ?? '', auth.user_id);
    }
  }

  if (creditsGranted > 0.0) {
    let claimed: DocumentRow | null;
    try {
      claimed = await akColl(app.db).findOneAndUpdate(
        { key_hash: keyHash, active: true, credits_granted: { $gt: 0.0 } },
        upd({ $set: { user_id: auth.user_id, device_id: deviceId, activated_at: now, credits_granted: 0.0, credits_consumed: creditsGranted } }),
      );
    } catch (error) {
      throw await restorePriorLicensesAfterFailedClaim(app.db, auth.user_id, readString(ak, '_id') ?? '', retired, fromError(error));
    }
    if (claimed !== null) {
      grant = creditsGranted;
    } else {
      let latest: DocumentRow | null;
      try {
        latest = await akColl(app.db).findOne({ key_hash: keyHash, active: true });
      } catch (error) {
        throw await restorePriorLicensesAfterFailedClaim(app.db, auth.user_id, readString(ak, '_id') ?? '', retired, fromError(error));
      }
      if (latest === null) {
        throw await restorePriorLicensesAfterFailedClaim(app.db, auth.user_id, readString(ak, '_id') ?? '', retired, notFound('invalid or inactive license key'));
      }
      const latestGranted = readNumber(latest, 'credits_granted') ?? 0;
      const latestUser = readString(latest, 'user_id') ?? '';
      if (latestGranted > 0.0 || (latestUser !== '' && latestUser !== auth.user_id)) {
        throw await restorePriorLicensesAfterFailedClaim(app.db, auth.user_id, readString(ak, '_id') ?? '', retired, conflict('license key was activated concurrently by another request'));
      }
      const latestDevice = readString(latest, 'device_id');
      if (latestDevice !== null && latestDevice !== '' && latestDevice !== deviceId) {
        throw await restorePriorLicensesAfterFailedClaim(app.db, auth.user_id, readString(ak, '_id') ?? '', retired, forbidden('this license is activated on another device — sign in on the original device or contact support to transfer'));
      }
      grant = 0.0;
    }
  } else {
    await claimZeroGrantBinding(app.db, readString(ak, '_id') ?? '', auth.user_id, deviceId, now);
    const consumed = readNumber(ak, 'credits_consumed') ?? 0;
    if (consumed > 0.0 && akUserId === auth.user_id) {
      const already = (await usersColl(app.db).countDocuments({ _id: auth.user_id, redeemed_access_keys: readString(ak, '_id') ?? '' })) > 0;
      if (!already) grant = consumed;
    }
  }

  const user = await usersColl(app.db).findOne({ _id: auth.user_id });
  if (user === null) throw notFound('user');
  if (grant > 0.0) {
    const credited = await usersColl(app.db).findOneAndUpdate(
      { _id: auth.user_id, redeemed_access_keys: { $ne: readString(ak, '_id') ?? '' } },
      upd({ $inc: { credit_balance: grant }, $push: { redeemed_access_keys: readString(ak, '_id') ?? '' }, $set: { product: productAsStr('secondary'), device_id: deviceId, updated_at: now } }),
      { returnDocument: 'after' },
    );
    if (credited !== null) {
      try {
        await ledgerColl(app.db).insertOne({
          _id: newId(),
          user_id: auth.user_id,
          delta: grant,
          balance_after: rowTotal(credited),
          kind: 'access_key',
          ref_id: readString(ak, '_id') ?? '',
          note: `plan=${readString(ak, 'plan') ?? ''}`,
          created_at: now,
        });
      } catch (error) {
        if (!isDuplicate(error)) warn(`access-key ledger insert failed: ${error instanceof Error ? error.message : String(error)}`);
      }
    }
  } else {
    await usersColl(app.db).updateOne(
      { _id: auth.user_id },
      upd({ $set: { product: productAsStr('secondary'), device_id: deviceId, updated_at: now } }),
    );
  }

  const akFinal = (await akColl(app.db).findOne({ _id: readString(ak, '_id') ?? '' })) ?? ak;
  await synchronizeUserToLicense(app.db, auth.user_id, readString(akFinal, '_id') ?? '');
  const refreshedUser = (await usersColl(app.db).findOne({ _id: auth.user_id })) ?? user;
  const boundOut = readString(akFinal, 'device_id');
  const boundDeviceOut = boundOut !== null && boundOut !== '' ? boundOut : deviceId;
  const total = rowTotal(refreshedUser);

  return jsonOk({
    ok: true,
    valid: true,
    access_key: key,
    key,
    plan: readString(akFinal, 'plan') ?? '',
    device_id: boundDeviceOut,
    expires_at: expiresAtString(readDate(akFinal, 'expires_at')),
    credits: {
      total,
      used: 0.0,
      remaining: total,
      credit_balance: readNumber(refreshedUser, 'credit_balance') ?? 0,
      bonus_balance: readNumber(refreshedUser, 'bonus_balance') ?? 0,
      plan: readString(akFinal, 'plan') ?? '',
    },
    product: productAsStr('secondary'),
  });
}

async function keysLookup(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  requireSecondary(product);
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'sec_key_lookup', 10, 60)) {
    throw rateLimited('too many lookup attempts — try again in 60 seconds');
  }
  const body = bodyObject(request);
  const raw = typeof body['key'] === 'string' ? body['key'] : (typeof body['access_key'] === 'string' ? body['access_key'] : '');
  const key = raw.trim().toUpperCase();
  let ak = key === '' ? null : await akColl(app.db).findOne({ key_hash: hashToken(key), active: true });
  ak ??= await akColl(app.db).findOne({ user_id: auth.user_id, active: true });
  if (ak === null) {
    return jsonOk({ found: false, active: false, expired: false });
  }
  const expired = isExpired(ak);
  const own = (readString(ak, 'user_id') ?? '') !== '' && (readString(ak, 'user_id') ?? '') === auth.user_id;
  if (key !== '' && !own) {
    return jsonOk({ found: false });
  }
  const recovered = await recoverActivationSecretForKey(app.db, app.config, auth.user_id, readString(ak, '_id') ?? '');
  const keyOut = recovered ?? (key !== '' ? key : '');
  return jsonOk({
    found: true,
    active: readBool(ak, 'active', true),
    expired,
    key: keyOut,
    access_key: keyOut,
    plan: readString(ak, 'plan') ?? '',
    device_id: own ? readString(ak, 'device_id') : null,
    user_id: own ? (readString(ak, 'user_id') ?? '') : null,
    expires_at: expiresAtString(readDate(ak, 'expires_at')),
  });
}

async function keysStatusGet(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return keysStatusImpl(request, app, queryParam(request.rawQuery, 'key'), queryParam(request.rawQuery, 'device_id'));
}

async function keysStatusPost(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const body = bodyObject(request);
  const key = typeof body['key'] === 'string' ? body['key'] : (typeof body['access_key'] === 'string' ? body['access_key'] : null);
  const device = typeof body['device_id'] === 'string' ? body['device_id'] : null;
  return keysStatusImpl(request, app, key, device);
}

async function keysStatusImpl(request: HandlerRequest, app: AppContext, keyRaw: string | null, deviceRaw: string | null): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  requireSecondary(product);
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'sec_key_status', 10, 60)) {
    throw rateLimited('too many status attempts — try again in 60 seconds');
  }
  let deviceCheck: string | null = null;
  if (deviceRaw !== null) {
    const trimmed = deviceRaw.trim();
    if (trimmed !== '') deviceCheck = trimmed;
  }
  const key = keyRaw === null ? null : keyRaw.trim().toUpperCase();
  const keySupplied = key !== null && key !== '';
  const keyHash = keySupplied ? hashToken(key) : null;
  const ak = keyHash !== null
    ? await akColl(app.db).findOne({ key_hash: keyHash, active: true })
    : await akColl(app.db).findOne({ user_id: auth.user_id, active: true });
  if (ak === null) {
    return jsonOk({ valid: false, found: false, expired: false, product: productAsStr('secondary') });
  }
  const expired = isExpired(ak);
  const akUser = readString(ak, 'user_id') ?? '';
  const own = akUser !== '' && akUser === auth.user_id;
  if (keySupplied && !own) {
    return jsonOk({ valid: false, found: false, expired: false, product: productAsStr('secondary') });
  }
  const deviceId = own ? readString(ak, 'device_id') : null;
  if (own) {
    const bound = readString(ak, 'device_id');
    if (bound !== null && bound !== '' && deviceCheck !== null && bound !== deviceCheck) {
      return jsonOk({ valid: false, found: true, reason: 'device_mismatch', expired, product: productAsStr('secondary') });
    }
  }
  const activatedAt = readDate(ak, 'activated_at');
  return jsonOk({
    valid: readBool(ak, 'active', true) && !expired && (akUser === '' || akUser === auth.user_id),
    found: true,
    expired,
    access_key: key ?? '',
    plan: readString(ak, 'plan') ?? '',
    device_id: deviceId,
    expires_at: expiresAtString(readDate(ak, 'expires_at')),
    activated_at: activatedAt === null ? null : activatedAt.toISOString(),
    product: productAsStr('secondary'),
  });
}

async function keysDevIssue(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  if (isProductionConfig(app.config)) {
    throw forbidden('dev-issue disabled in production');
  }
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'dev-issue', 5, 60)) {
    throw rateLimited('too many requests');
  }
  const body = bodyObject(request);
  const expected = app.config.adminSecret ?? '';
  const provided = typeof body['admin_secret'] === 'string' ? body['admin_secret'] : '';
  if (expected === '' || !constantTimeEqual(expected, provided)) {
    throw forbidden('admin secret required');
  }
  const plan = typeof body['plan'] === 'string' ? body['plan'] : 'starter';
  const activation = activationPlan(plan);
  const rawCredits = typeof body['credits'] === 'number' ? body['credits'] : (activation === null ? 1000.0 : activation.credits);
  const credits = Math.min(Math.max(rawCredits, 0.0), 50_000.0);
  const ak = createAccessKey(plan, credits);
  await akColl(app.db).insertOne(accessKeyToDocument(ak));
  return jsonOk({ ok: true, key: ak.key, plan: ak.plan, credits_granted: ak.credits_granted });
}

function isExpired(row: DocumentRow): boolean {
  const expiry = readDate(row, 'expires_at');
  return expiry !== null && expiry.getTime() < Date.now();
}

function bodyObject(request: HandlerRequest): Record<string, unknown> {
  return request.body !== null && typeof request.body === 'object'
    ? (request.body as Record<string, unknown>)
    : {};
}

function fromError(error: unknown): AppError {
  warn(`database error: ${error instanceof Error ? error.message : String(error)}`);
  return internal('database error');
}

const routes: RouteModule = {
  routes: [
    { method: 'POST', path: '/keys/validate', handler: validateLicenseKey, parseBody: 'json' },
    { method: 'POST', path: '/keys/lookup', handler: keysLookup, parseBody: 'json' },
    { method: 'GET', path: '/keys/status', handler: keysStatusGet },
    { method: 'POST', path: '/keys/status', handler: keysStatusPost, parseBody: 'json' },
    { method: 'POST', path: '/keys/dev-issue', handler: keysDevIssue, parseBody: 'json' },
  ],
};

export { routes };
export default routes;
