/**
 * Credit balance, admin mutation, key mint/redemption, ledger, adjust and burn.
 *
 * Port of `backend/src/routes/credits.rs` (1000 lines). Every mutation is a
 * single atomic aggregation-pipeline update anchored on the user document; the
 * ledger insert is best-effort (duplicate swallowed) and never fails a committed
 * balance change. Field names are snake_case; response shapes are `json!` bodies.
 */

import { createHash } from 'node:crypto';
import {
  type AppContext,
  type HandlerRequest,
  type HttpResponse,
  type RouteModule,
  jsonOk,
  jsonCreated,
  requestClientIp,
} from '../lib/http.js';
import { authenticateRequest, requireUser } from '../auth/middleware.js';
import {
  badRequest,
  conflict,
  forbidden,
  insufficientCredits,
  internal,
  notFound,
  rateLimited,
} from '../lib/errors.js';
import { checkRateLimit } from '../lib/ratelimit.js';
import { productFromHeadersQuery, parseProduct, productAsStr, type ProductId } from '../lib/product.js';
import { hashToken, creditKey, newId, constantTimeEqual } from '../lib/crypto.js';
import { readString, readNumber, readBool, upd, type DocumentRow } from '../lib/document.js';
import { isProductionConfig } from '../lib/config.js';
import { warn } from '../lib/logger.js';




function usersColl(app: AppContext, product: ProductId) {
  const dbHandle = product === 'secondary' ? app.db.dbSecondary : app.db.db;
  return dbHandle.collection<DocumentRow>('users');
}

function ledgerColl(app: AppContext, product: ProductId) {
  const dbHandle = product === 'secondary' ? app.db.dbSecondary : app.db.db;
  return dbHandle.collection<DocumentRow>('credit_ledger');
}

function creditKeysColl(app: AppContext, product: ProductId) {
  const dbHandle = product === 'secondary' ? app.db.dbSecondary : app.db.db;
  return dbHandle.collection<DocumentRow>('credit_keys');
}

function bodyObject(request: HandlerRequest): Record<string, unknown> {
  return request.body !== null && typeof request.body === 'object'
    ? (request.body as Record<string, unknown>)
    : {};
}

function rowTotal(row: DocumentRow): number {
  return (readNumber(row, 'credit_balance') ?? 0) + (readNumber(row, 'bonus_balance') ?? 0);
}

function publicView(row: DocumentRow): Record<string, unknown> {
  return {
    id: readString(row, '_id') ?? '',
    email: readString(row, 'email') ?? '',
    display_name: readString(row, 'display_name') ?? '',
    credit_balance: readNumber(row, 'credit_balance') ?? 0,
    bonus_balance: readNumber(row, 'bonus_balance') ?? 0,
    tier: readString(row, 'tier') ?? '',
    product: readString(row, 'product') ?? '',
    plan: readString(row, 'plan'),
  };
}

/** `record_committed_audit` — a committed balance mutation is authoritative; a
 *  failed audit (non-duplicate) is logged and reported false, never thrown. */
export async function recordCommittedAudit(_operation: string, write: () => Promise<unknown>): Promise<boolean> {
  try {
    await write();
    return true;
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    if (message.includes('E11000') || message.includes('duplicate key')) return true;
    warn(`committed balance mutation is missing its audit row: ${message}`);
    return false;
  }
}

function finishMutation(product: ProductId, row: DocumentRow): HttpResponse {
  return jsonOk({
    ok: true,
    credit_balance: readNumber(row, 'credit_balance') ?? 0,
    bonus_balance: readNumber(row, 'bonus_balance') ?? 0,
    total: rowTotal(row),
    balance: publicView(row),
    product: productAsStr(product),
  });
}

// ── GET /credits/balance ─────────────────────────────────────────────────────

async function balance(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const user = await usersColl(app, product).findOne({ _id: auth.user_id });
  if (user === null) throw notFound('user');
  return jsonOk({
    credit_balance: readNumber(user, 'credit_balance') ?? 0,
    bonus_balance: readNumber(user, 'bonus_balance') ?? 0,
    total: rowTotal(user),
    credits: rowTotal(user),
    product: productAsStr(product),
    plan: readString(user, 'plan'),
  });
}

// ── POST /credits/add ────────────────────────────────────────────────────────

async function creditsAdd(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  if (!checkRateLimit(requestClientIp(request), 'credits-add', 10, 60)) {
    throw rateLimited('too many credit redemption attempts — try again in 60 seconds');
  }
  const body = bodyObject(request);

  // Manual credit-key redemption (no admin secret — the key is the credential).
  if (typeof body['credit_key'] === 'string') {
    const key = body['credit_key'].trim().toUpperCase();
    if (key === '') throw badRequest('credit_key is empty');
    const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
    const auth = requireUser(outcome);
    const users = usersColl(app, product);
    const ledger = ledgerColl(app, product);
    const user = await users.findOne({ _id: auth.user_id });
    if (user === null) throw notFound('user');
    const keyHash = hashToken(key);
    const keys = creditKeysColl(app, product);
    const kd = await keys.findOne({ key_hash: keyHash, product: productAsStr(product) });
    if (kd === null) throw conflict('credit key is invalid or has already been used');
    const used = readBool(kd, 'used', false);
    const owner = readString(kd, 'user_id');
    if (used && owner !== (readString(user, '_id') ?? '')) {
      throw conflict('credit key is invalid or has already been used');
    }
    if (!used) {
      const claimed = await keys.findOneAndUpdate(
        { key_hash: keyHash, product: productAsStr(product), used: false },
        upd({ $set: { used: true, user_id: readString(user, '_id') ?? '', redeemed_at: new Date() } }),
      );
      if (claimed === null) throw conflict('credit key is invalid or has already been used');
    }
    const credits = readNumber(kd, 'credits');
    if (credits === null || credits <= 0.0) {
      throw internal('credit key has no balance');
    }
    const updated = await users.findOneAndUpdate(
      { _id: readString(user, '_id') ?? '', redeemed_credit_keys: { $ne: keyHash } },
      upd({ $inc: { credit_balance: credits }, $push: { redeemed_credit_keys: keyHash }, $set: { updated_at: new Date() } }),
      { returnDocument: 'after' },
    );
    if (updated === null) throw conflict('credit key is invalid or has already been used');
    try {
      await ledger.insertOne({
        _id: newId(),
        user_id: readString(user, '_id') ?? '',
        delta: credits,
        balance_after: rowTotal(updated),
        kind: 'credit_key',
        ref_id: keyHash,
        note: 'manual credit key redemption',
        created_at: new Date(),
      });
    } catch (error) {
      if (!isDuplicate(error)) warn(`credit-key ledger insert failed: ${errorMessage(error)}`);
    }
    return jsonOk({
      ok: true,
      already: false,
      credits_added: credits,
      credit_balance: readNumber(updated, 'credit_balance') ?? 0,
      bonus_balance: readNumber(updated, 'bonus_balance') ?? 0,
      total: rowTotal(updated),
      balance: publicView(updated),
      product: productAsStr(product),
    });
  }

  // Admin branch.
  if (isProductionConfig(app.config)) {
    throw forbidden('admin credit mutations are disabled in production');
  }
  if (!checkRateLimit(requestClientIp(request), 'admin-secret', 5, 60)) {
    throw rateLimited('too many admin attempts — try again in 60 seconds');
  }
  const expected = app.config.adminSecret ?? '';
  const provided = typeof body['admin_secret'] === 'string' ? body['admin_secret'] : '';
  if (expected === '' || !constantTimeEqual(expected, provided)) {
    throw forbidden('admin secret required for credit mutations');
  }
  const users = usersColl(app, product);
  const ledger = ledgerColl(app, product);
  let target: DocumentRow | null;
  if (typeof body['user_email'] === 'string') {
    target = await users.findOne({ email: body['user_email'] });
    if (target === null) throw notFound('user');
  } else {
    const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
    const auth = requireUser(outcome);
    target = await users.findOne({ _id: auth.user_id });
    if (target === null) throw notFound('user');
  }
  const hasSetTotal = typeof body['set_total'] === 'number';
  if (hasSetTotal) {
    const total = body['set_total'] as number;
    if (!Number.isFinite(total) || total < 0.0) {
      throw badRequest('set_total must be a finite value >= 0');
    }
  }
  for (const value of [body['amount'], body['set_total']]) {
    if (typeof value === 'number' && (!Number.isFinite(value) || Math.abs(value) > 1_000_000.0)) {
      throw badRequest('amount/set_total must be finite and within ±1000000');
    }
  }
  const totalId = readString(target, '_id') ?? '';
  let delta: number;
  let label: string;
  let ledgerDelta: number;
  let fresh: DocumentRow;
  if (hasSetTotal) {
    const total = body['set_total'] as number;
    delta = total - rowTotal(target);
    label = 'admin_set_total';
    ledgerDelta = delta;
    const before = await users.findOneAndUpdate(
      { _id: totalId },
      [
        {
          $set: {
            bonus_balance: { $min: [{ $ifNull: ['$bonus_balance', 0] }, total] },
            credit_balance: { $max: [{ $subtract: [total, { $ifNull: ['$bonus_balance', 0] }] }, 0.0] },
            updated_at: new Date(),
          },
        },
      ],
      { returnDocument: 'before' },
    );
    if (before === null) throw notFound('user');
    ledgerDelta = total - rowTotal(before);
    const beforeBonus = readNumber(before, 'bonus_balance') ?? 0;
    fresh = { _id: totalId };
    const bonus = Math.min(beforeBonus, total);
    const credit = Math.max(total - beforeBonus, 0.0);
    fresh['bonus_balance'] = bonus;
    fresh['credit_balance'] = credit;
  } else if (typeof body['amount'] === 'number') {
    delta = body['amount'];
    label = 'admin_add';
    ledgerDelta = delta;
    if (delta > 0.0) {
      const after = await users.findOneAndUpdate(
        { _id: totalId },
        upd({ $inc: { credit_balance: delta }, $set: { updated_at: new Date() } }),
        { returnDocument: 'after' },
      );
      if (after === null) throw notFound('user');
      fresh = after;
    } else if (delta < 0.0) {
      const need = -delta;
      const after = await users.findOneAndUpdate(
        { _id: totalId, $expr: { $gte: [{ $add: [{ $ifNull: ['$credit_balance', 0] }, { $ifNull: ['$bonus_balance', 0] }] }, need] } },
        [
          {
            $set: {
              bonus_balance: { $max: [{ $subtract: [{ $ifNull: ['$bonus_balance', 0] }, need] }, 0.0] },
              credit_balance: {
                $max: [
                  {
                    $subtract: [
                      { $ifNull: ['$credit_balance', 0] },
                      { $subtract: [need, { $min: [{ $ifNull: ['$bonus_balance', 0] }, need] }] },
                    ],
                  },
                  0.0,
                ],
              },
              updated_at: new Date(),
            },
          },
        ],
        { returnDocument: 'after' },
      );
      if (after === null) throw insufficientCredits();
      fresh = after;
    } else {
      throw badRequest('send `amount` or `set_total`');
    }
  } else {
    throw badRequest('send `amount` or `set_total`');
  }
  await recordCommittedAudit('admin credit mutation', () =>
    ledger.insertOne({
      _id: newId(),
      user_id: totalId,
      delta: ledgerDelta,
      balance_after: rowTotal(fresh),
      kind: label,
      ref_id: null,
      note: 'admin operation',
      created_at: new Date(),
    }),
  );
  return finishMutation(product, fresh);
}

// ── POST /credits/keys/issue ─────────────────────────────────────────────────

async function creditsKeysIssue(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const body = bodyObject(request);
  const product = parseProduct(typeof body['product'] === 'string' ? body['product'] : '')
    ?? productFromHeadersQuery(request.headers, request.rawQuery);
  if (!checkRateLimit(requestClientIp(request), 'admin-secret', 5, 60)) {
    throw rateLimited('too many admin attempts');
  }
  const expected = app.config.adminSecret ?? '';
  const provided = typeof body['admin_secret'] === 'string' ? body['admin_secret'] : '';
  if (expected === '' || !constantTimeEqual(expected, provided)) {
    throw forbidden('admin secret required');
  }
  const rawCredits = typeof body['credits'] === 'number' ? body['credits'] : 1000.0;
  if (!Number.isFinite(rawCredits)) {
    throw badRequest('credits must be finite');
  }
  const credits = Math.min(Math.max(rawCredits, 10.0), 500_000.0);
  const rawCount = typeof body['count'] === 'number' ? body['count'] : 1;
  const count = Math.min(Math.max(Math.trunc(rawCount), 1), 100);
  const coll = creditKeysColl(app, product);
  const keys: string[] = [];
  const docs: DocumentRow[] = [];
  for (let index = 0; index < count; index += 1) {
    const full = creditKey();
    docs.push({ _id: newId(), key_hash: hashToken(full), credits, product: productAsStr(product), used: false, created_at: new Date() });
    keys.push(full);
  }
  await coll.insertMany(docs);
  return jsonCreated({ ok: true, keys, credits, product: productAsStr(product) });
}

// ── GET /credits/ledger ──────────────────────────────────────────────────────

async function ledgerRoute(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const rows = await ledgerColl(app, product)
    .find({ user_id: auth.user_id })
    .sort({ created_at: -1 })
    .limit(50)
    .toArray();
  return jsonOk(rows.map((row) => ({
    _id: readString(row, '_id') ?? '',
    user_id: readString(row, 'user_id') ?? '',
    delta: readNumber(row, 'delta') ?? 0,
    balance_after: readNumber(row, 'balance_after') ?? 0,
    kind: readString(row, 'kind') ?? '',
    ref_id: readString(row, 'ref_id'),
    note: readString(row, 'note'),
    created_at: readDateLocal(row),
  })));
}

// ── POST /credits/adjust ─────────────────────────────────────────────────────

async function adjustDemo(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  if (!app.config.allowCreditsAdjust || isProductionConfig(app.config)) {
    throw forbidden('credits adjust disabled in this environment');
  }
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const body = bodyObject(request);
  const amount = typeof body['amount'] === 'number' ? body['amount'] : NaN;
  if (amount === 0.0) throw badRequest('amount must be non-zero');
  if (!Number.isFinite(amount)) throw badRequest('amount must be finite');
  const users = usersColl(app, product);
  const ledger = ledgerColl(app, product);
  const user = await users.findOne({ _id: auth.user_id });
  if (user === null) throw notFound('user');
  let fresh: DocumentRow;
  if (amount > 0.0) {
    const after = await users.findOneAndUpdate(
      { _id: auth.user_id },
      upd({ $inc: { credit_balance: amount }, $set: { updated_at: new Date() } }),
      { returnDocument: 'after' },
    );
    if (after === null) throw notFound('user');
    fresh = after;
  } else {
    const need = -amount;
    const after = await users.findOneAndUpdate(
      { _id: auth.user_id, $expr: { $gte: [{ $add: [{ $ifNull: ['$credit_balance', 0] }, { $ifNull: ['$bonus_balance', 0] }] }, need] } },
      [
        {
          $set: {
            bonus_balance: { $max: [{ $subtract: [{ $ifNull: ['$bonus_balance', 0] }, need] }, 0.0] },
            credit_balance: {
              $max: [
                {
                  $subtract: [
                    { $ifNull: ['$credit_balance', 0] },
                    { $subtract: [need, { $min: [{ $ifNull: ['$bonus_balance', 0] }, need] }] },
                  ],
                },
                0.0,
              ],
            },
            updated_at: new Date(),
          },
        },
      ],
      { returnDocument: 'after' },
    );
    if (after === null) throw insufficientCredits();
    fresh = after;
  }
  const balanceAfter = rowTotal(fresh);
  await recordCommittedAudit('credit adjustment', () =>
    ledger.insertOne({
      _id: newId(),
      user_id: auth.user_id,
      delta: amount,
      balance_after: balanceAfter,
      kind: amount > 0.0 ? 'purchase' : 'adjustment',
      ref_id: null,
      note: typeof body['note'] === 'string' ? body['note'] : null,
      created_at: new Date(),
    }),
  );
  return jsonOk({
    credit_balance: readNumber(fresh, 'credit_balance') ?? 0,
    bonus_balance: readNumber(fresh, 'bonus_balance') ?? 0,
    total: balanceAfter,
  });
}

// ── POST /credits/burn ───────────────────────────────────────────────────────

function burnRequestHash(amount: number, reason: string | null): string {
  const hash = createHash('sha256');
  hash.update('livemorph-credit-burn-v1\u0000');
  const bits = Buffer.allocUnsafe(8);
  bits.writeDoubleBE(amount);
  hash.update(bits);
  if (reason !== null) {
    hash.update(Buffer.from([1]));
    const length = Buffer.allocUnsafe(8);
    length.writeBigUInt64BE(BigInt(Buffer.byteLength(reason, 'utf8')));
    hash.update(length);
    hash.update(Buffer.from(reason, 'utf8'));
  } else {
    hash.update(Buffer.from([0]));
  }
  return hash.digest('hex');
}

function burnLedgerRefId(userId: string, sessionId: string): string {
  return `burn:v1:${Buffer.byteLength(userId, 'utf8')}:${userId}:${sessionId}`;
}

type BurnReplay =
  | { kind: 'response'; response: unknown }
  | { kind: 'conflict'; message: string }
  | { kind: 'none' };

function findReceipt(user: DocumentRow, sessionId: string): DocumentRow | null {
  const receipts = user['burn_receipts'];
  if (!Array.isArray(receipts)) return null;
  for (const entry of receipts) {
    if (typeof entry === 'object' && entry !== null && (entry as DocumentRow)['session_id'] === sessionId) {
      return entry as DocumentRow;
    }
  }
  return null;
}

function burnReplayResponse(user: DocumentRow | null, sessionId: string, requestHash: string): BurnReplay {
  if (user === null) return { kind: 'none' };
  const receipt = findReceipt(user, sessionId);
  if (receipt !== null) {
    const storedHash = readString(receipt, 'request_hash');
    if (storedHash === null) throw internal('burn receipt has no request hash');
    if (storedHash !== requestHash) {
      return { kind: 'conflict', message: 'session_id was already used with a different burn request' };
    }
    return { kind: 'response', response: receipt['response'] };
  }
  const sessions = user['burn_sessions'];
  const legacyMarker = Array.isArray(sessions) && sessions.some((entry) => entry === sessionId);
  if (legacyMarker) {
    return { kind: 'conflict', message: 'session_id predates burn request binding; use a new session_id' };
  }
  return { kind: 'none' };
}

async function burnCredits(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  if (!checkRateLimit(auth.user_id, 'credits-burn', 30, 60)) {
    throw rateLimited('too many burn requests');
  }
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const body = bodyObject(request);
  const amount = typeof body['amount'] === 'number' ? body['amount'] : 0;
  if (!Number.isFinite(amount) || amount < 0.001) {
    throw badRequest('amount must be finite and >= 0.001 credits');
  }
  if (amount > 1_000_000.0) {
    throw badRequest('amount too large');
  }
  const reasonRaw = typeof body['reason'] === 'string' ? body['reason'] : (typeof body['product'] === 'string' ? body['product'] : null);
  const reason = reasonRaw === null ? null : charsTakeLocal(reasonRaw, 256);
  const sessionIn = typeof body['session_id'] === 'string' ? body['session_id'] : null;
  const sessionId = sessionIn === null ? null : charsTakeLocal(sessionIn.trim(), 128);
  const ledger = ledgerColl(app, product);
  const users = usersColl(app, product);
  const newBonus = { $max: [{ $subtract: ['$bonus_balance', amount] }, 0.0] };
  const newCredit = { $max: [{ $subtract: ['$credit_balance', { $subtract: [amount, { $min: ['$bonus_balance', amount] }] }] }, 0.0] };

  if (sessionId !== null && sessionId !== '') {
    const sid = sessionId;
    const ledgerRef = burnLedgerRefId(auth.user_id, sid);
    const requestHash = burnRequestHash(amount, reason);
    const receipt = {
      session_id: sid,
      request_hash: requestHash,
      response: {
        ok: true,
        credit_balance: newCredit,
        bonus_balance: newBonus,
        total: { $add: [newCredit, newBonus] },
        product: { $ifNull: ['$product', 'livemorph'] },
      },
      created_at: new Date(),
    };
    const fresh = await users.findOneAndUpdate(
      {
        _id: auth.user_id,
        $expr: { $gte: [{ $add: [{ $ifNull: ['$credit_balance', 0] }, { $ifNull: ['$bonus_balance', 0] }] }, amount] },
        burn_sessions: { $ne: sid },
        'burn_receipts.session_id': { $ne: sid },
      },
      [
        {
          $set: {
            bonus_balance: newBonus,
            credit_balance: newCredit,
            updated_at: new Date(),
            burn_sessions: { $concatArrays: [{ $ifNull: ['$burn_sessions', []] }, [sid]] },
            burn_receipts: { $concatArrays: [{ $ifNull: ['$burn_receipts', []] }, [receipt]] },
          },
        },
      ],
      { returnDocument: 'after' },
    );
    if (fresh === null) {
      const existing = await users.findOne({
        $or: [{ 'burn_receipts.session_id': sid }, { burn_sessions: sid }],
      });
      const replay = burnReplayResponse(existing, sid, requestHash);
      if (replay.kind === 'response') {
        await repairBurnAudit(users, ledger, auth.user_id, sid, ledgerRef, amount, reason, replay.response);
        return jsonOk(replay.response);
      }
      if (replay.kind === 'conflict') throw conflict(replay.message);
      throw insufficientCredits();
    }
    try {
      await ledger.insertOne({
        _id: newId(),
        user_id: auth.user_id,
        delta: -amount,
        balance_after: rowTotal(fresh),
        kind: 'burn',
        ref_id: ledgerRef,
        note: reason,
        created_at: new Date(),
      });
    } catch (error) {
      if (!isDuplicate(error)) warn(`burn ledger insert failed: ${errorMessage(error)}`);
    }
    return jsonOk({
      ok: true,
      credit_balance: readNumber(fresh, 'credit_balance') ?? 0,
      bonus_balance: readNumber(fresh, 'bonus_balance') ?? 0,
      total: rowTotal(fresh),
      product: readString(fresh, 'product') ?? 'livemorph',
    });
  }

  const fresh = await users.findOneAndUpdate(
    { _id: auth.user_id, $expr: { $gte: [{ $add: [{ $ifNull: ['$credit_balance', 0] }, { $ifNull: ['$bonus_balance', 0] }] }, amount] } },
    [
      { $set: { bonus_balance: newBonus, credit_balance: newCredit, updated_at: new Date() } },
    ],
    { returnDocument: 'after' },
  );
  if (fresh === null) throw insufficientCredits();
  await recordCommittedAudit('credit burn without session id', () =>
    ledger.insertOne({
      _id: newId(),
      user_id: auth.user_id,
      delta: -amount,
      balance_after: rowTotal(fresh),
      kind: 'burn',
      ref_id: null,
      note: reason,
      created_at: new Date(),
    }),
  );
  return jsonOk({
    ok: true,
    credit_balance: readNumber(fresh, 'credit_balance') ?? 0,
    bonus_balance: readNumber(fresh, 'bonus_balance') ?? 0,
    total: rowTotal(fresh),
    product: readString(fresh, 'product') ?? 'livemorph',
  });
}

/** Best-effort repair of a missing burn audit row during replay. */
async function repairBurnAudit(
  _users: ReturnType<typeof usersColl>,
  ledger: ReturnType<typeof ledgerColl>,
  userId: string,
  sid: string,
  ledgerRef: string,
  amount: number,
  reason: string | null,
  response: unknown,
): Promise<void> {
  const total =
    typeof response === 'object' && response !== null && typeof (response as DocumentRow)['total'] === 'number'
      ? ((response as DocumentRow)['total'] as number)
      : null;
  if (total === null) return;
  const existing = await ledger.findOne({ user_id: userId, kind: 'burn', ref_id: { $in: [ledgerRef, sid] } });
  if (existing !== null) return;
  await recordCommittedAudit('burn replay audit repair', () =>
    ledger.insertOne({
      _id: newId(),
      user_id: userId,
      delta: -amount,
      balance_after: total,
      kind: 'burn',
      ref_id: ledgerRef,
      note: reason,
      created_at: new Date(),
    }),
  );
}

function charsTakeLocal(value: string, count: number): string {
  return Array.from(value).slice(0, count).join('');
}

function readDateLocal(row: DocumentRow): Date | null {
  const value = row['created_at'];
  return value instanceof Date ? value : null;
}

function isDuplicate(error: unknown): boolean {
  const message = error instanceof Error ? error.message : String(error);
  return message.includes('E11000') || message.includes('duplicate key');
}

function errorMessage(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}


const routes: RouteModule = {
  routes: [
    { method: 'GET', path: '/credits/balance', handler: balance },
    { method: 'POST', path: '/credits/add', handler: creditsAdd, parseBody: 'json' },
    { method: 'POST', path: '/credits/keys/issue', handler: creditsKeysIssue, parseBody: 'json' },
    { method: 'GET', path: '/credits/ledger', handler: ledgerRoute },
    { method: 'POST', path: '/credits/adjust', handler: adjustDemo, parseBody: 'json' },
    { method: 'POST', path: '/credits/burn', handler: burnCredits, parseBody: 'json' },
  ],
};

export { routes };
export default routes;
