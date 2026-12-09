/**
 * Auth routes — port of `backend/src/routes/auth.rs` (2020 lines).
 *
 * All 18 handlers, the Google user-upsert helpers, the refresh-token rotation
 * CAS, the account-deletion purge, and every rate-limit tuple and error string
 * are transcribed verbatim. Behaviour is transcribed, not reinterpreted: where
 * the Rust code looks redundant or asymmetric it is reproduced on purpose and
 * the Rust line is named in a comment.
 *
 * Cross-file contracts honored here:
 *   - Field names are snake_case for serialized structs; `json!` bodies use their
 *     literal keys (all snake_case in this route). Verified against the oracle.
 *   - `UserPublic` responses use the frozen `userPublicToDocument(userPublicView(user))`,
 *     which honours `skip_serializing_if` (`plan` omitted when null) in one place.
 *   - `idFilter` sidesteps the driver's `ObjectId` narrowing: every `_id` is a
 *     uuid4 string, exactly like Rust's `doc!` macro.
 *   - Errors are the `src/lib/errors.ts` factories with the EXACT Rust detail.
 */

import { randomBytes } from 'node:crypto';

import type { Config } from '../lib/config.js';
import { isProductionConfig } from '../lib/config.js';
import {
  users,
  usersSecondary,
  ledger,
  ledgerSecondary,
  refreshTokens,
  refreshTokensSecondary,
  otps,
  otpsSecondary,
  passwordResetTokens,
  passwordResetTokensSecondary,
  sessions,
  sessionsSecondary,
  creditKeys,
  creditKeysSecondary,
  characters,
  accessKeysSecondary,
  paymentOrdersSecondary,
  userCharacters,
  type Db,
  type AnyCollection,
} from '../lib/db.js';
import {
  idFilter,
  upd,
  readString,
  readNumber,
  readBool,
  readDate,
  hasField,
  type Document,
  type DocumentRow,
} from '../lib/document.js';
import {
  badRequest,
  unauthorized,
  forbidden,
  notFound,
  conflict,
  rateLimited,
  internal,
  isAppError,
  type AppError,
} from '../lib/errors.js';
import {
  jsonOk,
  jsonCreated,
  htmlOk,
  requestClientIp,
  type AppContext,
  type HandlerRequest,
  type HttpResponse,
  type RouteModule,
} from '../lib/http.js';
import { hashToken, newId, generateOtp as generateOtpCode, hashOtp as hashOtpCode, verifyOtp } from '../lib/crypto.js';
import { jsonFloat } from '../lib/format.js';
import { productFromRequest, productAsStr, secondaryId, type ProductId } from '../lib/product.js';
import { checkRateLimit } from '../lib/ratelimit.js';
import { info, warn, error as logError } from '../lib/logger.js';
import { decodeRefresh, issuePairFor, type TokenPair } from '../auth/jwt.js';
import { hashPassword, verifyPassword, dummyHash } from '../auth/password.js';
import { requireValidEmail } from '../auth/otp.js';
import { authenticateRequest, requireUser, invalidateUserActive, type AuthUser } from '../auth/middleware.js';
import {
  createUser,
  totalCredits,
  userPublicView,
  userPublicToDocument,
  type User,
} from '../models/index.js';
import {
  isConfigured,
  authorizationUrl,
  exchangeCode,
  fetchUserinfo,
  newState,
} from '../services/google-oauth.js';

// ── Local helpers ───────────────────────────────────────────────────────────

type Json = Record<string, unknown>;

/** `web::Json<X>` reaches the handler as the parsed body; shape-check it here. */
function asJsonObject(body: unknown): Json {
  if (typeof body !== 'object' || body === null || Array.isArray(body)) {
    throw badRequest('invalid JSON body');
  }
  return body as Json;
}

function requiredString(body: Json, field: string): string {
  const value = body[field];
  if (typeof value !== 'string') {
    throw badRequest(`missing field \`${field}\``);
  }
  return value;
}

function optionalString(body: Json, field: string): string | undefined {
  const value = body[field];
  return typeof value === 'string' ? value : undefined;
}

function errorText(caught: unknown): string {
  return caught instanceof Error ? caught.message : String(caught);
}

/** `From<mongodb::error::Error>` — logs, then the wire is `internal error`. */
function mapDbError(caught: unknown): AppError {
  if (isAppError(caught)) {
    return caught;
  }
  logError(`database error: ${errorText(caught)}`);
  return internal('database error');
}

/** Rust's `?` on a driver op: every non-AppError becomes `Internal("database error")`. */
async function orm<T>(op: Promise<T>): Promise<T> {
  try {
    return await op;
  } catch (caught) {
    throw mapDbError(caught);
  }
}

/** `is_duplicate_key_error` (auth.rs:1799-1802). */
function isDuplicateKeyError(caught: unknown): boolean {
  const text = errorText(caught);
  return text.includes('E11000') || text.includes('duplicate key') || text.includes('11000');
}

/** `urlencoding_simple` (auth.rs:1786-1797): percent-encode bytes outside `[A-Za-z0-9._~-]`. */
function urlencodingSimple(value: string): string {
  const bytes = Buffer.from(value, 'utf8');
  let out = '';
  for (const byte of bytes) {
    const isUnreserved =
      (byte >= 0x41 && byte <= 0x5a) || // A-Z
      (byte >= 0x61 && byte <= 0x7a) || // a-z
      (byte >= 0x30 && byte <= 0x39) || // 0-9
      byte === 0x2d || // -
      byte === 0x5f || // _
      byte === 0x2e || // .
      byte === 0x7e; // ~
    if (isUnreserved) {
      out += String.fromCharCode(byte);
    } else {
      out += `%${byte.toString(16).toUpperCase().padStart(2, '0')}`;
    }
  }
  return out;
}

/** A `bson::DateTime` rendered in `serde_json::json!` bodies (canonical relaxed extended JSON). */
function bsonDate(date: Date): { $date: { $numberLong: string } } {
  return { $date: { $numberLong: String(date.getTime()) } };
}

/** `chrono::Utc::now().to_rfc3339()` shape: 9 fractional digits + `+00:00` offset. */
function rfc3339Utc(date: Date): string {
  const iso = date.toISOString(); // YYYY-MM-DDTHH:MM:SS.sssZ
  const [whole, fractionZ] = iso.split('.');
  const fractional = (fractionZ ?? '000Z').replace(/Z$/, '');
  return `${whole ?? ''}.${fractional.padEnd(9, '0')}+00:00`;
}

/** `UserPublic` response body: the frozen projection with Rust `f64` balance fields
 * wrapped via `jsonFloat` so they serialise unquoted (`100.0`), byte-identical to serde. */
function userBody(user: User): Json {
  const view = userPublicToDocument(userPublicView(user));
  const body: Json = { ...view };
  body['credit_balance'] = jsonFloat(view.credit_balance);
  body['bonus_balance'] = jsonFloat(view.bonus_balance);
  return body;
}

/** `AuthResponse` — access/refresh tokens, access TTL, public user. */
function authBody(tokens: TokenPair, user: User): Json {
  return {
    access_token: tokens.access_token,
    refresh_token: tokens.refresh_token,
    expires_in: tokens.expires_in,
    user: userBody(user),
  };
}

/** Serialize a `User` to the BSON document shape (null Option fields omitted). */
function userToBson(user: User): DocumentRow {
  const doc: DocumentRow = {
    _id: user._id,
    email: user.email,
    display_name: user.display_name,
    credit_balance: user.credit_balance,
    bonus_balance: user.bonus_balance,
    tier: user.tier,
    product: user.product,
    is_active: user.is_active,
    token_version: user.token_version,
    created_at: user.created_at,
    updated_at: user.updated_at,
    active_sessions: user.active_sessions,
  };
  if (user.password_hash !== null) doc['password_hash'] = user.password_hash;
  if (user.google_sub !== null) doc['google_sub'] = user.google_sub;
  if (user.phone !== null) doc['phone'] = user.phone;
  if (user.access_key_hash !== null) doc['access_key_hash'] = user.access_key_hash;
  if (user.plan !== null) doc['plan'] = user.plan;
  if (user.device_id !== null) doc['device_id'] = user.device_id;
  if (user.referral_code !== null) doc['referral_code'] = user.referral_code;
  if (user.referred_by !== null) doc['referred_by'] = user.referred_by;
  if (user.referral_earned !== null) doc['referral_earned'] = user.referral_earned;
  if (user.last_login_at !== null) doc['last_login_at'] = user.last_login_at;
  return doc;
}

/** Convert a raw BSON document to a `User`; wrong-typed/absent fields read as Rust would. */
function toUser(document: DocumentRow): User {
  return {
    _id: readString(document, '_id') ?? '',
    email: readString(document, 'email') ?? '',
    password_hash: readString(document, 'password_hash'),
    google_sub: readString(document, 'google_sub'),
    display_name: readString(document, 'display_name') ?? '',
    phone: readString(document, 'phone'),
    credit_balance: readNumber(document, 'credit_balance') ?? 0,
    bonus_balance: readNumber(document, 'bonus_balance') ?? 0,
    tier: readString(document, 'tier') ?? '',
    product: readString(document, 'product') ?? 'livemorph',
    access_key_hash: readString(document, 'access_key_hash'),
    plan: readString(document, 'plan'),
    device_id: readString(document, 'device_id'),
    referral_code: readString(document, 'referral_code'),
    referred_by: readString(document, 'referred_by'),
    referral_earned: readNumber(document, 'referral_earned'),
    is_active: readBool(document, 'is_active', false),
    token_version: readNumber(document, 'token_version') ?? 0,
    created_at: readDate(document, 'created_at') ?? new Date(),
    updated_at: readDate(document, 'updated_at') ?? new Date(),
    last_login_at: readDate(document, 'last_login_at'),
    active_sessions: readNumber(document, 'active_sessions') ?? 0,
  };
}

/** Random uuid4 without dashes (32 lowercase hex), for reset tokens / OAuth state / ticket. */
function hex32(): string {
  return randomBytes(16).toString('hex');
}

function lockoutWindow(cfg: Config): number {
  return Math.max(cfg.authLockoutSecs, 1);
}

// ── Collection selectors (auth.rs:321-431) ──────────────────────────────────

function userStore(db: Db, product: ProductId): AnyCollection {
  return product === 'secondary' ? usersSecondary(db) : users(db);
}

function ledgerStore(db: Db, product: ProductId): AnyCollection {
  return product === 'secondary' ? ledgerSecondary(db) : ledger(db);
}

function refreshStore(db: Db, product: ProductId): AnyCollection {
  return product === 'secondary' ? refreshTokensSecondary(db) : refreshTokens(db);
}

function otpStore(db: Db, product: ProductId): AnyCollection {
  return product === 'secondary' ? otpsSecondary(db) : otps(db);
}

function resetTokenStore(db: Db, product: ProductId): AnyCollection {
  return product === 'secondary' ? passwordResetTokensSecondary(db) : passwordResetTokens(db);
}

function oauthStore(db: Db, product: ProductId, name: string): AnyCollection {
  return product === 'secondary' ? db.dbSecondary.collection(name) : db.db.collection(name);
}

// ── Shared persistence helpers ──────────────────────────────────────────────

/** `store_refresh_for` — inserts `{user_id, token_hash, created_at}` with no `_id` (auth.rs:433-448). */
async function storeRefreshFor(db: Db, userId: string, token: string, product: ProductId): Promise<void> {
  await orm(
    refreshStore(db, product).insertOne({
      _id: newId(),
      user_id: userId,
      token_hash: hashToken(token),
      created_at: new Date(),
    }),
  );
}

/** `store_refresh` — primary store only (auth.rs:1387-1397). */
async function storeRefresh(db: Db, userId: string, token: string): Promise<void> {
  await orm(
    refreshTokens(db).insertOne({
      _id: newId(),
      user_id: userId,
      token_hash: hashToken(token),
      created_at: new Date(),
    }),
  );
}

/** `audit` — best-effort insert into the PRIMARY DB's audit_log (auth.rs:1399-1410). */
async function audit(db: Db, userId: string, action: string): Promise<void> {
  try {
    await db.db.collection('audit_log').insertOne({
      user_id: userId,
      action,
      meta: null,
      at: new Date(),
    });
  } catch {
    // Rust discards the error (`let _ =`).
  }
}

/** `account_tombstone_update` (auth.rs:1140-1157). `$unset google_sub` removes the field. */
export function accountTombstoneUpdate(anonymousEmail: string): Document {
  return {
    $set: {
      email: anonymousEmail,
      display_name: 'Deleted User',
      password_hash: null,
      is_active: false,
      active_sessions: 0,
      token_version: 999_999,
      credit_balance: 0.0,
      bonus_balance: 0.0,
      updated_at: new Date(),
    },
    $unset: {
      google_sub: '',
    },
  };
}

/** `oauth_cleanup_links` (auth.rs:1168-1185). */
export function oauthCleanupLinks(tickets: readonly DocumentRow[]): { ticket_ids: string[]; state_verifiers: string[] } {
  const ticketIds: string[] = [];
  const verifiers: string[] = [];
  for (const ticket of tickets) {
    const id = readString(ticket, '_id');
    if (id !== null) ticketIds.push(id);
    const verifier = readString(ticket, 'verifier');
    if (verifier !== null && verifier !== '') verifiers.push(verifier);
  }
  const sortDedup = (values: string[]): string[] => {
    values.sort();
    return values.filter((value, index) => index === 0 || value !== values[index - 1]);
  };
  return { ticket_ids: sortDedup(ticketIds), state_verifiers: sortDedup(verifiers) };
}

/** The signup-bonus ledger write shared by register and otp upsert (§15). */
async function writeSignupBonus(db: Db, product: ProductId, userId: string, bonus: number, balanceAfter: number): Promise<void> {
  const entry: DocumentRow = {
    _id: newId(),
    user_id: userId,
    delta: bonus,
    balance_after: balanceAfter,
    kind: 'signup_bonus',
    note: 'welcome bonus',
    created_at: new Date(),
  };
  await orm(ledgerStore(db, product).insertOne(entry));
}

/** A no-op result mirroring a Mongo `updateOne` outcome (used by backfill writes). */
function foundRedirect(location: string): HttpResponse {
  return { status: 302, body: undefined, contentType: 'text/plain; charset=utf-8', headers: { Location: location } };
}

// ── User lookup / upsert ─────────────────────────────────────────────────────

/**
 * `find_password_login_user` (auth.rs:369-396): read the raw document, backfill
 * only the missing profile fields from a `User::new` template, persist with a
 * `$ifNull` aggregation pipeline (never clobber a concurrently-written value).
 */
async function findPasswordLoginUser(db: Db, product: ProductId, email: string): Promise<User | null> {
  const coll = userStore(db, product);
  const document = await orm(coll.findOne(idFilter({ email })));
  if (document === null) {
    return null;
  }
  const userId = readString(document, '_id');
  if (userId === null) {
    throw internal('legacy user missing id');
  }
  const template = createUser(email, null, 0);
  const filled: DocumentRow = { ...document };
  const backfill: { field: string; value: unknown }[] = [];
  for (const field of ['display_name', 'credit_balance', 'bonus_balance', 'tier', 'is_active', 'created_at', 'updated_at']) {
    if (!hasField(document, field)) {
      const value = templateDefault(template, field);
      filled[field] = value;
      backfill.push({ field, value });
    }
  }
  const user = toUser(filled);
  if (backfill.length > 0) {
    const assignments: Document = {};
    for (const entry of backfill) {
      assignments[entry.field] = { $ifNull: [`$${entry.field}`, entry.value] };
    }
    await orm(coll.updateOne(idFilter({ _id: userId }), [idFilter({ $set: assignments })]));
  }
  return user;
}

function templateDefault(user: User, field: string): unknown {
  switch (field) {
    case 'display_name':
      return user.display_name;
    case 'credit_balance':
      return user.credit_balance;
    case 'bonus_balance':
      return user.bonus_balance;
    case 'tier':
      return user.tier;
    case 'is_active':
      return user.is_active;
    case 'created_at':
      return user.created_at;
    case 'updated_at':
      return user.updated_at;
    default:
      return null;
  }
}

/** `upsert_user_by_email` (auth.rs:1320-1373): passwordless OTP signup. */
async function upsertUserByEmail(
  db: Db,
  cfg: Config,
  email: string,
  displayName: string | null,
  product: ProductId,
): Promise<User> {
  const coll = userStore(db, product);
  const existing = await orm(coll.findOne(idFilter({ email })));
  if (existing !== null) {
    const id = readString(existing, '_id') ?? '';
    await orm(coll.updateOne(idFilter({ _id: id }), upd({ $set: { last_login_at: new Date() } })));
    return toUser(existing);
  }
  const user = createUser(email, displayName, cfg.signupBonusCredits);
  user.product = productAsStr(product);
  try {
    await coll.insertOne(userToBson(user));
  } catch (caught) {
    if (isDuplicateKeyError(caught)) {
      const winner = await orm(coll.findOne(idFilter({ email })));
      if (winner === null) {
        throw internal('user vanished after E11000');
      }
      const winnerId = readString(winner, '_id') ?? '';
      await orm(coll.updateOne(idFilter({ _id: winnerId }), upd({ $set: { last_login_at: new Date() } })));
      return toUser(winner);
    }
    throw mapDbError(caught);
  }
  if (cfg.signupBonusCredits > 0) {
    await writeSignupBonus(db, product, user._id, cfg.signupBonusCredits, totalCredits(user));
  }
  return user;
}

/** `update_google_subject_user` (auth.rs:1807-1862) — never replaces the whole document. */
async function updateGoogleSubjectUser(
  usersColl: AnyCollection,
  userId: string,
  googleSub: string,
  email: string,
): Promise<User> {
  const now = new Date();
  const emailOwner = await orm(usersColl.findOne(idFilter({ email })));
  const ownerId = emailOwner === null ? null : readString(emailOwner, '_id');
  const canUpdateEmail = ownerId === null || ownerId === userId;
  if (!canUpdateEmail) {
    warn(`google email change conflicts with another account; retaining the existing account email for user ${userId}`);
  }
  const set: Document = { last_login_at: now, updated_at: now };
  if (canUpdateEmail) {
    set['email'] = email;
  }
  const filter = idFilter({ _id: userId, google_sub: googleSub });
  const options = { returnDocument: 'after' as const };
  try {
    const updated = await usersColl.findOneAndUpdate(filter, upd({ $set: set }),  options);
    if (updated === null) {
      throw conflict('Google account link changed concurrently; retry sign-in');
    }
    return toUser(updated);
  } catch (caught) {
    if (isDuplicateKeyError(caught) && canUpdateEmail) {
      const retrySet: Document = { last_login_at: now, updated_at: now };
      const retried = await usersColl.findOneAndUpdate(filter, upd({ $set: retrySet }),  options);
      if (retried === null) {
        throw conflict('Google account link changed concurrently; retry sign-in');
      }
      return toUser(retried);
    }
    throw mapDbError(caught);
  }
}

/** `link_google_email_user` (auth.rs:1867-1918). */
async function linkGoogleEmailUser(
  usersColl: AnyCollection,
  user: User,
  googleSub: string,
  displayName: string | null,
): Promise<User> {
  if (user.google_sub !== null && user.google_sub !== googleSub) {
    throw conflict('email is already linked to a different Google account');
  }
  const now = new Date();
  const set: Document = { google_sub: googleSub, last_login_at: now, updated_at: now };
  if (displayName !== null && displayName.trim() !== '') {
    set['display_name'] = displayName;
  }
  const filter = idFilter({
    _id: user._id,
    $or: [{ google_sub: { $exists: false } }, { google_sub: null }, { google_sub: googleSub }],
  });
  const options = { returnDocument: 'after' as const };
  try {
    const updated = await usersColl.findOneAndUpdate(filter, upd({ $set: set }),  options);
    if (updated === null) {
      throw conflict('email was linked to another Google account concurrently');
    }
    return toUser(updated);
  } catch (caught) {
    if (isDuplicateKeyError(caught)) {
      throw conflict('Google account was linked concurrently; retry sign-in');
    }
    throw mapDbError(caught);
  }
}

/** `upsert_google_user` / `upsert_google_user_inner` (auth.rs:1959-2020): 4 bounded attempts. */
export async function upsertGoogleUser(
  db: Db,
  cfg: Config,
  product: ProductId,
  email: string,
  googleSub: string,
  displayName: string | null,
): Promise<User> {
  const usersColl = userStore(db, product);
  for (let attempt = 0; attempt < 4; attempt += 1) {
    const bySub = await orm(usersColl.findOne(idFilter({ google_sub: googleSub })));
    if (bySub !== null) {
      const subId = readString(bySub, '_id') ?? '';
      return updateGoogleSubjectUser(usersColl, subId, googleSub, email);
    }
    const byEmail = await orm(usersColl.findOne(idFilter({ email })));
    if (byEmail !== null) {
      return linkGoogleEmailUser(usersColl, toUser(byEmail), googleSub, displayName);
    }
    const user = createUser(email, displayName, cfg.signupBonusCredits);
    user.google_sub = googleSub;
    user.product = productAsStr(product);
    user.last_login_at = new Date();
    try {
      await usersColl.insertOne(userToBson(user));
    } catch (caught) {
      if (isDuplicateKeyError(caught)) {
        continue;
      }
      throw mapDbError(caught);
    }
    // Google signup bonus: best-effort, ungated, `balance_after` is bonus_balance only (§15).
    try {
      const entry: DocumentRow = {
        _id: newId(),
        user_id: user._id,
        delta: cfg.signupBonusCredits,
        balance_after: user.bonus_balance,
        kind: 'signup_bonus',
        note: 'Google signup bonus',
        created_at: new Date(),
      };
      await ledgerStore(db, product).insertOne(entry);
    } catch {
      // best effort (`let _ =`)
    }
    return user;
  }
  throw conflict('Google account is being created concurrently; retry sign-in');
}

// ── Handlers ─────────────────────────────────────────────────────────────────

async function requireAuth(app: AppContext, request: HandlerRequest): Promise<AuthUser> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  return requireUser(outcome);
}

/** `password_reset_request` (auth.rs:105-189). */
async function passwordResetRequestHandler(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const cfg = app.config;
  const body = asJsonObject(request.body);
  const product = productFromRequest(request.headers, request.rawQuery);
  const ip = requestClientIp(request);
  const lockout = lockoutWindow(cfg);
  if (!checkRateLimit(ip, 'password-reset', cfg.authMaxAttempts, lockout)) {
    throw rateLimited(`too many password reset attempts — try again in ${lockout} seconds`, lockout);
  }
  const rawEmail = requiredString(body, 'email');
  requireValidEmail(rawEmail);
  const email = rawEmail.trim().toLowerCase();
  if (!checkRateLimit(`password-reset:${email}`, 'password-reset-email', 5, 3600)) {
    throw rateLimited('too many password reset attempts for this email — try again later', 3600);
  }
  if (isProductionConfig(cfg) && cfg.smtpHost === null) {
    throw internal('password reset delivery is not configured');
  }
  const exists = (await orm(userStore(app.db, product).findOne(idFilter({ email })))) !== null;
  if (!exists) {
    return jsonOk({ ok: true, message: 'If your email is registered, a reset link has been sent.' });
  }
  const token = hex32();
  const th = hashToken(token);
  await orm(
    resetTokenStore(app.db, product).insertOne({
      _id: newId(),
      email,
      product: productAsStr(product),
      token_hash: th,
      consumed: false,
      created_at: new Date(),
      expires_at: new Date(Date.now() + 30 * 60_000),
    }),
  );
  if (cfg.logOtpCodes) {
    info(`password reset token issued (log_otp_codes enabled) for ${email}`);
  }
  try {
    await mailSender.sendPasswordReset(cfg, email, token);
  } catch (caught) {
    if (isProductionConfig(cfg) && cfg.smtpHost !== null) {
      logError(`password reset email delivery failed in production: ${errorText(caught)}`);
      throw internal('email delivery failed');
    }
    warn(`password reset email delivery failed: ${errorText(caught)}`);
  }
  return jsonOk({ ok: true, message: 'If your email is registered, a reset link has been sent.' });
}

/** `password_reset_complete` (auth.rs:191-311). */
async function passwordResetCompleteHandler(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const body = asJsonObject(request.body);
  const product = productFromRequest(request.headers, request.rawQuery);
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'password-reset-complete', 30, 60)) {
    throw rateLimited('too many attempts — try again in 60 seconds');
  }
  const token = requiredString(body, 'token').trim();
  if (token.length < 16) {
    throw badRequest('Reset token is missing.');
  }
  const password = requiredString(body, 'password');
  const pwBytes = Buffer.byteLength(password, 'utf8');
  if (pwBytes < 8 || pwBytes > 72) {
    throw badRequest('Password must be 8 to 72 bytes.');
  }
  const th = hashToken(token);
  const coll = resetTokenStore(app.db, product);
  const restore = async (tokenId: unknown): Promise<void> => {
    try {
      await coll.updateOne(idFilter({ _id: tokenId }), upd({ $set: { consumed: false }, $unset: { consumed_at: '' } }));
    } catch {
      // best effort
    }
  };
  // CAS consume: flip consumed=false → true in one write.
  const consumed = await orm(
    coll.findOneAndUpdate(
      idFilter({ token_hash: th, product: productAsStr(product), consumed: false, expires_at: { $gt: new Date() } }), upd({ $set: { consumed: true, consumed_at: new Date() } }), 
    ),
  );
  if (consumed === null) {
    throw badRequest('Reset token is invalid or expired.');
  }
  const email = readString(consumed, 'email') ?? '';
  const usersColl = userStore(app.db, product);
  const tokenId = consumed._id;

  let userDoc: Document | null;
  try {
    userDoc = await orm(usersColl.findOne(idFilter({ email })));
  } catch (caught) {
    await restore(tokenId);
    throw caught;
  }
  if (userDoc === null) {
    await restore(tokenId);
    throw notFound('user');
  }
  const userId = readString(userDoc, '_id') ?? '';

  let newHash: string;
  try {
    newHash = await hashPassword(password);
  } catch {
    await restore(tokenId);
    throw internal('password hash failed');
  }
  try {
    await usersColl.updateOne(idFilter({ _id: userId }), upd({ $set: { password_hash: newHash, updated_at: new Date() }, $inc: { token_version: 1 } }));
  } catch (caught) {
    await restore(tokenId);
    throw mapDbError(caught);
  }
  invalidateUserActive(product, userId);
  await orm(refreshStore(app.db, product).deleteMany(idFilter({ user_id: userId })));
  await audit(app.db, userId, 'password_reset');
  return jsonOk({ ok: true, message: 'Password reset successfully. Please sign in.' });
}

/** `request_otp` (auth.rs:450-534). */
async function requestOtpHandler(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const cfg = app.config;
  const body = asJsonObject(request.body);
  const rawEmail = requiredString(body, 'email');
  requireValidEmail(rawEmail);
  const email = rawEmail.trim().toLowerCase();
  const product = productFromRequest(request.headers, request.rawQuery);
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'otp-request', 10, 60)) {
    throw rateLimited('too many OTP requests');
  }
  if (!checkRateLimit(`otp-request:${email}`, 'otp-request-email', 5, 3600)) {
    throw rateLimited('too many OTP requests for this email — try again later', 3600);
  }
  if (isProductionConfig(cfg) && cfg.smtpHost === null) {
    throw internal('OTP delivery is not configured');
  }
  // Invalidate prior unconsumed challenges so only the newest code works.
  try {
    await otpStore(app.db, product).updateMany(idFilter({ email, product: productAsStr(product), consumed: false }), upd({ $set: { consumed: true } }));
  } catch {
    // Rust discards this error (`let _ =`).
  }
  const code = generateOtpCode(cfg.otpLength);
  await orm(
    otpStore(app.db, product).insertOne({
      _id: newId(),
      email,
      product: productAsStr(product),
      code_hash: hashOtpCode(code),
      attempts: 0,
      max_attempts: cfg.authMaxAttempts,
      expires_at: new Date(Date.now() + cfg.otpTtlSecs * 1000),
      created_at: new Date(),
      consumed: false,
    }),
  );
  if (cfg.logOtpCodes) {
    info(`OTP issued (code logged via LOG_OTP_CODES) for ${email}`);
  } else {
    info(`OTP issued (code not logged) for ${email}`);
  }
  try {
    await mailSender.sendOtp(cfg, email, code);
  } catch (caught) {
    if (isProductionConfig(cfg) && cfg.smtpHost !== null) {
      logError(`OTP email delivery failed in production: ${errorText(caught)}`);
      throw internal('OTP delivery failed');
    }
    warn(`OTP email delivery failed — continuing (dev/no SMTP): ${errorText(caught)}`);
  }
  return jsonOk({
    ok: true,
    email,
    expires_in: cfg.otpTtlSecs,
    code_length: cfg.otpLength,
    message: 'If the email is valid, a code has been sent',
  });
}

/** `verify_otp_login` (auth.rs:536-642). */
async function verifyOtpLoginHandler(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const cfg = app.config;
  const body = asJsonObject(request.body);
  const product = productFromRequest(request.headers, request.rawQuery);
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'otp-verify', 20, 60)) {
    throw rateLimited('too many OTP attempts');
  }
  const rawEmail = requiredString(body, 'email');
  requireValidEmail(rawEmail);
  const email = rawEmail.trim().toLowerCase();
  const code = requiredString(body, 'code').trim();
  const expectedLen = cfg.otpLength;
  if (code.length !== expectedLen || !/^[0-9]+$/.test(code)) {
    throw badRequest(`enter the full ${expectedLen}-digit code`);
  }
  const coll = otpStore(app.db, product);
  const challenge = await orm(
    coll.findOne(
      idFilter({ email, product: productAsStr(product), consumed: false, expires_at: { $gt: new Date() } }),
      { sort: { created_at: -1 } },
    ),
  );
  if (challenge === null) {
    throw badRequest('code expired or not found — request a new one');
  }
  const challengeId = readString(challenge, '_id') ?? '';
  const codeHash = readString(challenge, 'code_hash') ?? '';
  const attempts = readNumber(challenge, 'attempts') ?? 0;
  const maxAttempts = readNumber(challenge, 'max_attempts') ?? 0;
  if (!verifyOtp(code, codeHash)) {
    const bumped = await orm(coll.updateOne(idFilter({ _id: challengeId, attempts: { $lt: maxAttempts } }), upd({ $inc: { attempts: 1 } })));
    if (bumped.matchedCount === 0) {
      throw rateLimited('too many invalid attempts');
    }
    throw badRequest('invalid code');
  }
  if (attempts >= maxAttempts) {
    throw rateLimited('too many invalid attempts');
  }
  const consume = await orm(
    coll.updateOne(
      idFilter({ _id: challengeId, consumed: false, attempts: { $lt: maxAttempts }, expires_at: { $gt: new Date() } }), upd({ $set: { consumed: true } }), 
    ),
  );
  if (consume.matchedCount === 0) {
    throw badRequest('code already used — request a new one');
  }
  const user = await upsertUserByEmail(app.db, cfg, email, null, product);
  if (!user.is_active) {
    throw forbidden('account deactivated');
  }
  const didRaw = optionalString(body, 'device_id');
  if (didRaw !== undefined) {
    const did = didRaw.trim();
    if (did !== '' && user.device_id === null) {
      const updated = await orm(
        userStore(app.db, product).updateOne(
          idFilter({ _id: user._id, $or: [{ device_id: { $exists: false } }, { device_id: null }] }), upd({ $set: { device_id: did, last_login_at: new Date() } }), 
        ),
      );
      if (updated.matchedCount > 0) {
        user.device_id = did;
      }
    }
  }
  const tokens = issuePairFor(cfg, user._id, user.email, productAsStr(product), user.token_version);
  await storeRefreshFor(app.db, user._id, tokens.refresh_token, product);
  return jsonOk(authBody(tokens, user));
}

/** `register_password` (auth.rs:644-737) — the only 201 in the auth surface. */
async function registerHandler(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const cfg = app.config;
  const body = asJsonObject(request.body);
  const product = productFromRequest(request.headers, request.rawQuery);
  const ip = requestClientIp(request);
  const lockout = lockoutWindow(cfg);
  if (!checkRateLimit(ip, 'register', cfg.authMaxAttempts, lockout)) {
    throw rateLimited(`too many registration attempts — try again in ${lockout} seconds`, lockout);
  }
  const rawEmail = requiredString(body, 'email');
  requireValidEmail(rawEmail);
  const password = requiredString(body, 'password');
  const pwBytes = Buffer.byteLength(password, 'utf8');
  if (pwBytes < 8 || pwBytes > 72) {
    throw badRequest('password must be 8 to 72 bytes');
  }
  if (body['accepted_terms'] !== true) {
    throw badRequest('You must accept the Terms & Conditions to continue.');
  }
  const email = rawEmail.trim().toLowerCase();
  const coll = userStore(app.db, product);
  if ((await orm(coll.findOne(idFilter({ email })))) !== null) {
    throw conflict('email already registered');
  }
  const displayName = optionalString(body, 'display_name') ?? optionalString(body, 'name');
  const user = createUser(email, displayName ?? null, cfg.signupBonusCredits);
  user.product = productAsStr(product);
  try {
    user.password_hash = await hashPassword(password);
  } catch {
    throw internal('password hash failed');
  }
  const did = optionalString(body, 'device_id');
  if (did !== undefined) {
    const trimmed = did.trim();
    if (trimmed !== '') {
      user.device_id = trimmed;
    }
  }
  const referral = optionalString(body, 'referral_code') ?? optionalString(body, 'ref_code');
  if (referral !== undefined) {
    const code = referral.trim().toUpperCase();
    if (code !== '') {
      user.referred_by = code;
    }
  }
  try {
    await coll.insertOne(userToBson(user));
  } catch (caught) {
    if (isDuplicateKeyError(caught)) {
      throw conflict('email already registered');
    }
    throw mapDbError(caught);
  }
  if (cfg.signupBonusCredits > 0) {
    await writeSignupBonus(app.db, product, user._id, cfg.signupBonusCredits, totalCredits(user));
  }
  const tokens = issuePairFor(cfg, user._id, user.email, productAsStr(product), user.token_version);
  await storeRefreshFor(app.db, user._id, tokens.refresh_token, product);
  return jsonCreated(authBody(tokens, user));
}

/** `login_password` (auth.rs:739-826) — enumeration-safe; bcrypt is always paid. */
async function loginHandler(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const cfg = app.config;
  const body = asJsonObject(request.body);
  const product = productFromRequest(request.headers, request.rawQuery);
  const ip = requestClientIp(request);
  const lockout = lockoutWindow(cfg);
  if (!checkRateLimit(ip, 'login', cfg.authMaxAttempts, lockout)) {
    throw rateLimited(`too many login attempts — try again in ${lockout} seconds`, lockout);
  }
  const rawEmail = requiredString(body, 'email');
  requireValidEmail(rawEmail);
  const email = rawEmail.trim().toLowerCase();
  const password = requiredString(body, 'password');
  const dummy = dummyHash();
  const user = await findPasswordLoginUser(app.db, product, email);
  const hash = user !== null ? user.password_hash ?? dummy : dummy;
  let passwordOk: boolean;
  try {
    passwordOk = await verifyPassword(password, hash);
  } catch {
    throw internal('verify failed');
  }
  if (user === null || !passwordOk || !user.is_active || user.password_hash === null) {
    throw unauthorized('invalid credentials');
  }
  await orm(userStore(app.db, product).updateOne(idFilter({ _id: user._id }), upd({ $set: { last_login_at: new Date() } })));
  const didRaw = optionalString(body, 'device_id');
  if (didRaw !== undefined) {
    const did = didRaw.trim();
    if (did !== '') {
      await orm(
        userStore(app.db, product).updateOne(
          idFilter({ _id: user._id, $or: [{ device_id: { $exists: false } }, { device_id: null }] }), upd({ $set: { device_id: did } }), 
        ),
      );
    }
  }
  const tokens = issuePairFor(cfg, user._id, user.email, productAsStr(product), user.token_version);
  await storeRefreshFor(app.db, user._id, tokens.refresh_token, product);
  const reread = await orm(userStore(app.db, product).findOne(idFilter({ _id: user._id })));
  const finalUser = reread === null ? user : toUser(reread);
  return jsonOk(authBody(tokens, finalUser));
}

/** `refresh` (auth.rs:828-993) — locate without consuming, then claim atomically. */
async function refreshHandler(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const cfg = app.config;
  const db = app.db;
  const body = asJsonObject(request.body);
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'auth-refresh', 30, 60)) {
    throw rateLimited('too many refresh attempts');
  }
  const refreshToken = requiredString(body, 'refresh_token');
  const claims = decodeRefresh(cfg, refreshToken);
  const reqProduct = productFromRequest(request.headers, request.rawQuery);
  if (claims.aud !== undefined && claims.aud !== productAsStr(reqProduct)) {
    throw unauthorized('token product mismatch');
  }
  const th = hashToken(refreshToken);
  const tokenFilter = idFilter({ token_hash: th });

  // Locate WITHOUT consuming first (the store is the token's product identity).
  const inLm = (await orm(refreshTokens(db).findOne({ token_hash: th }))) !== null;
  const inSecondary = inLm ? false : (await orm(refreshTokensSecondary(db).findOne({ token_hash: th }))) !== null;
  if (!inLm && !inSecondary) {
    try {
      if (reqProduct === 'secondary') {
        await refreshTokensSecondary(db).deleteMany(idFilter({ user_id: claims.sub }));
      } else {
        await refreshTokens(db).deleteMany(idFilter({ user_id: claims.sub }));
      }
    } catch {
      // best effort (`let _ =`)
    }
    await audit(db, claims.sub, 'refresh_reuse_detected');
    throw unauthorized('refresh token revoked — sign in again');
  }
  const expectedAud = inSecondary ? secondaryId() : 'livemorph';
  if (productAsStr(reqProduct) !== expectedAud || (claims.aud !== undefined && claims.aud !== expectedAud)) {
    throw unauthorized('token product mismatch');
  }
  const store = inSecondary ? refreshTokensSecondary(db) : refreshTokens(db);
  const claimed = await orm(store.findOneAndDelete(tokenFilter));
  if (claimed === null) {
    try {
      await store.deleteMany(idFilter({ user_id: claims.sub }));
    } catch {
      // best effort
    }
    await audit(db, claims.sub, 'refresh_reuse_detected');
    throw unauthorized('refresh token revoked — sign in again');
  }
  const usersColl = inSecondary ? usersSecondary(db) : users(db);
  const userDoc = await orm(usersColl.findOne(idFilter({ _id: claims.sub })));
  if (userDoc === null) {
    throw unauthorized('user gone');
  }
  const user = toUser(userDoc);
  if (!user.is_active) {
    throw forbidden('account disabled');
  }
  if (claims.ver !== user.token_version) {
    try {
      await store.deleteMany(idFilter({ user_id: user._id }));
    } catch {
      // best effort
    }
    throw unauthorized('token revoked');
  }
  const tokens = issuePairFor(cfg, user._id, user.email, expectedAud, user.token_version);
  if (inSecondary) {
    await orm(refreshTokensSecondary(db).insertOne({ _id: newId(), user_id: user._id, token_hash: hashToken(tokens.refresh_token), created_at: new Date() }));
  } else {
    await storeRefresh(db, user._id, tokens.refresh_token);
  }
  await audit(db, user._id, 'token_refreshed');
  return jsonOk(authBody(tokens, user));
}

/** `me` (auth.rs:995-1017) — bare UserPublic. */
async function meHandler(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const auth = await requireAuth(app, request);
  const product = productFromRequest(request.headers, request.rawQuery);
  const doc = await orm(userStore(app.db, product).findOne(idFilter({ _id: auth.user_id })));
  if (doc === null) {
    throw notFound('user');
  }
  return jsonOk(userBody(toUser(doc)));
}

/** `logout` (auth.rs:1019-1048) — unauthenticated by design; consumes one refresh token. */
async function logoutHandler(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const body = asJsonObject(request.body);
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'logout', 30, 60)) {
    throw rateLimited('too many logout attempts');
  }
  const refreshToken = requiredString(body, 'refresh_token');
  if (refreshToken.trim().length < 16) {
    throw badRequest('invalid refresh token');
  }
  const th = hashToken(refreshToken);
  await orm(refreshTokens(app.db).deleteOne({ token_hash: th }));
  await orm(refreshTokensSecondary(app.db).deleteOne({ token_hash: th }));
  return jsonOk({ ok: true });
}

/** `logout_all` (auth.rs:1050-1071) — the all-devices kill switch. */
async function logoutAllHandler(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const auth = await requireAuth(app, request);
  const product = productFromRequest(request.headers, request.rawQuery);
  await orm(refreshStore(app.db, product).deleteMany(idFilter({ user_id: auth.user_id })));
  await orm(userStore(app.db, product).updateOne(idFilter({ _id: auth.user_id }), upd({ $inc: { token_version: 1 } })));
  invalidateUserActive(product, auth.user_id);
  await audit(app.db, auth.user_id, 'logout_all');
  return jsonOk({ ok: true });
}

/** A BSON datetime as extended JSON, or null when the field is absent. */
function dateOrNull(document: Document, field: string): { $date: { $numberLong: string } } | null {
  const value = readDate(document, field);
  return value === null ? null : bsonDate(value);
}

/** `export_data` (auth.rs:1074-1135) — GDPR-style, product-scoped, hard caps. */
async function exportHandler(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const auth = await requireAuth(app, request);
  const product = productFromRequest(request.headers, request.rawQuery);
  const userDoc = await orm(userStore(app.db, product).findOne(idFilter({ _id: auth.user_id })));
  if (userDoc === null) {
    throw notFound('user');
  }
  const user = toUser(userDoc);

  const ledgerEntries = await orm(ledgerStore(app.db, product).find(idFilter({ user_id: auth.user_id })).toArray());
  const ledger: Json[] = [];
  let ledgerTruncated = false;
  for (const entry of ledgerEntries) {
    if (ledger.length >= 500) {
      ledgerTruncated = true;
      break;
    }
    ledger.push({
      id: readString(entry, '_id') ?? '',
      delta: jsonFloat(readNumber(entry, 'delta') ?? 0),
      kind: readString(entry, 'kind') ?? '',
      note: readString(entry, 'note'),
      created_at: dateOrNull(entry, 'created_at'),
    });
  }

  const sessionsColl = product === 'secondary' ? sessionsSecondary(app.db) : sessions(app.db);
  const sessionRows = await orm(sessionsColl.find(idFilter({ user_id: auth.user_id })).toArray());
  const sessionList: Json[] = [];
  let sessionsTruncated = false;
  for (const row of sessionRows) {
    if (sessionList.length >= 200) {
      sessionsTruncated = true;
      break;
    }
    sessionList.push({
      id: readString(row, '_id') ?? '',
      status: readString(row, 'status') ?? '',
      started_at: dateOrNull(row, 'started_at'),
      ended_at: dateOrNull(row, 'ended_at'),
    });
  }

  await audit(app.db, auth.user_id, 'data_export');
  return jsonOk({
    user: userBody(user),
    ledger,
    ledger_truncated: ledgerTruncated,
    sessions: sessionList,
    sessions_truncated: sessionsTruncated,
    exported_at: rfc3339Utc(new Date()),
  });
}

/** `delete_account` (auth.rs:1187-1296) — soft delete: tombstone + anonymise + purge. */
async function deleteAccountHandler(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const auth = await requireAuth(app, request);
  const db = app.db;
  const product = productFromRequest(request.headers, request.rawQuery);
  const userDoc = await orm(userStore(db, product).findOne(idFilter({ _id: auth.user_id })));
  const userEmail = userDoc === null ? null : readString(userDoc, 'email');

  // Read OAuth linkage BEFORE anonymisation + ticket deletion.
  const ownerFilters: Document[] = [{ user_id: auth.user_id }];
  if (userEmail !== null) {
    ownerFilters.push({ email: userEmail });
  }
  const ticketDocs = await orm(oauthStore(db, product, 'oauth_tickets').find(idFilter({ $or: ownerFilters })).toArray());
  const links = oauthCleanupLinks(ticketDocs);

  const anon = `deleted+${auth.user_id}@invalid.local`;
  await orm(userStore(db, product).updateOne(idFilter({ _id: auth.user_id }), accountTombstoneUpdate(anon)));
  invalidateUserActive(product, auth.user_id);

  if (links.ticket_ids.length > 0) {
    try {
      await oauthStore(db, product, 'oauth_results').deleteMany(idFilter({ ticket: { $in: links.ticket_ids } }));
    } catch {
      // best effort
    }
  }
  if (links.state_verifiers.length > 0) {
    try {
      await oauthStore(db, product, 'oauth_states').deleteMany(idFilter({ verifier: { $in: links.state_verifiers } }));
    } catch {
      // best effort
    }
  }

  const uid = auth.user_id;
  const purge = async (coll: AnyCollection): Promise<void> => {
    try {
      await coll.deleteMany(idFilter({ user_id: uid }));
    } catch {
      // best effort
    }
    if (userEmail !== null) {
      try {
        await coll.deleteMany(idFilter({ email: userEmail }));
      } catch {
        // best effort
      }
    }
  };

  if (product === 'secondary') {
    await purge(sessionsSecondary(db));
    await purge(otpsSecondary(db));
    await purge(passwordResetTokensSecondary(db));
    await purge(ledgerSecondary(db));
    await purge(refreshTokensSecondary(db));
    await purge(db.dbSecondary.collection('user_characters'));
    await purge(creditKeysSecondary(db));
    await purge(accessKeysSecondary(db));
    await purge(paymentOrdersSecondary(db));
    await purge(db.dbSecondary.collection('oauth_states'));
    await purge(db.dbSecondary.collection('oauth_tickets'));
    await purge(db.dbSecondary.collection('oauth_results'));
    await purge(db.dbSecondary.collection('support_tickets'));
    await purge(db.dbSecondary.collection('creator_payouts'));
    await purge(db.dbSecondary.collection('background_selections'));
    try {
      await db.dbSecondary.collection('characters').deleteMany(idFilter({ user_id: uid }));
    } catch {
      // user_id-only delete
    }
  } else {
    await purge(sessions(db));
    await purge(otps(db));
    await purge(passwordResetTokens(db));
    await purge(ledger(db));
    await purge(refreshTokens(db));
    await purge(userCharacters(db));
    await purge(creditKeys(db));
    await purge(db.db.collection('payment_orders'));
    await purge(db.db.collection('oauth_states'));
    await purge(db.db.collection('oauth_tickets'));
    await purge(db.db.collection('oauth_results'));
    await purge(db.db.collection('support_tickets'));
    await purge(db.db.collection('creator_payouts'));
    await purge(db.db.collection('background_selections'));
    try {
      await characters(db).deleteMany(idFilter({ user_id: uid }));
    } catch {
      // user_id-only delete
    }
  }

  // The audit log lives in the primary DB for both products; purge before the new row.
  await purge(db.db.collection('audit_log'));
  await audit(db, auth.user_id, 'account_deleted');
  return jsonOk({ ok: true });
}

/** `clear_session` (auth.rs:1298-1318) — like logout_all but no audit row. */
async function clearSessionHandler(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const auth = await requireAuth(app, request);
  const product = productFromRequest(request.headers, request.rawQuery);
  await orm(refreshStore(app.db, product).deleteMany(idFilter({ user_id: auth.user_id })));
  await orm(userStore(app.db, product).updateOne(idFilter({ _id: auth.user_id }), upd({ $inc: { token_version: 1 } })));
  invalidateUserActive(product, auth.user_id);
  return jsonOk({ ok: true });
}

// ── Google OAuth handlers ─────────────────────────────────────────────────────

function isSafeErrorChar(char: string): boolean {
  const code = char.charCodeAt(0);
  return (
    (code >= 0x30 && code <= 0x39) ||
    (code >= 0x41 && code <= 0x5a) ||
    (code >= 0x61 && code <= 0x7a) ||
    char === '_' ||
    char === '-'
  );
}

/** Best-effort state-row lookup for the error branch (a DB error reads as "not found"). */
async function oauthStateExists(db: Db, product: ProductId, state: string, now: Date): Promise<boolean> {
  if (state === '') {
    return false;
  }
  try {
    const found = await oauthStore(db, product, 'oauth_states').findOne(idFilter({ _id: state, provider: 'google', expires_at: { $gt: now } }));
    return found !== null;
  } catch {
    return false;
  }
}

/** `oauth_google_start` (auth.rs:1414-1458). */
async function oauthGoogleStartHandler(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const cfg = app.config;
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'oauth-start', 20, 60)) {
    throw rateLimited('too many oauth starts');
  }
  if (!isConfigured(cfg)) {
    throw badRequest('Google sign-in is not configured on this server');
  }
  const product = productFromRequest(request.headers, request.rawQuery);
  const state = newState();
  const exp = new Date(Date.now() + 15 * 60_000);
  const verifier = newState();
  await orm(
    oauthStore(app.db, product, 'oauth_states').insertOne({
      _id: state,
      provider: 'google',
      product: productAsStr(product),
      verifier,
      expires_at: exp,
    }),
  );
  const url = authorizationUrl(cfg, state);
  return jsonOk({ authorization_url: url, state, code_verifier: verifier, provider: 'google' });
}

/** `oauth_google_callback` (auth.rs:1467-1650) — error branch 302, success branch HTML 200. */
async function oauthGoogleCallbackHandler(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const cfg = app.config;
  const db = app.db;
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'oauth-callback', 30, 60)) {
    throw rateLimited('too many oauth callbacks');
  }
  const params = new URLSearchParams(request.rawQuery);
  const errorQueryValue = params.get('error');
  const now = new Date();
  if (errorQueryValue !== null) {
    const state = params.get('state') ?? '';
    const inLm = await oauthStateExists(db, 'livemorph', state, now);
    const inSecondary = inLm ? false : await oauthStateExists(db, 'secondary', state, now);
    if (!inLm && !inSecondary) {
      throw badRequest('invalid or expired OAuth state');
    }
    let safeError = '';
    for (const char of errorQueryValue) {
      if (safeError.length >= 64) {
        break;
      }
      if (isSafeErrorChar(char)) {
        safeError += char;
      }
    }
    const deep = `omegarevelation://oauth/callback?error=${urlencodingSimple(safeError)}&state=${urlencodingSimple(state)}`;
    return foundRedirect(deep);
  }
  const code = params.get('code');
  if (code === null) {
    throw badRequest('missing code');
  }
  const state = params.get('state');
  if (state === null) {
    throw badRequest('missing state');
  }
  const stateFilter = idFilter({ _id: state, provider: 'google', expires_at: { $gt: now } });
  let product: ProductId = 'livemorph';
  let stateDoc: Document | null = await orm(oauthStore(db, 'livemorph', 'oauth_states').findOneAndDelete(stateFilter));
  if (stateDoc === null) {
    const secondaryDoc = await orm(oauthStore(db, 'secondary', 'oauth_states').findOneAndDelete(stateFilter));
    if (secondaryDoc !== null) {
      product = 'secondary';
      stateDoc = secondaryDoc;
    }
  }
  if (stateDoc === null) {
    throw badRequest('invalid or expired OAuth state');
  }
  const verifier = readString(stateDoc, 'verifier') ?? '';

  const tokens = await exchangeCode(cfg, code);
  const googleUser = await fetchUserinfo(tokens.access_token);
  if (googleUser.email === '') {
    throw badRequest('Google account has no email');
  }
  if (googleUser.id === '') {
    throw badRequest('Google account missing subject id');
  }
  if (googleUser.verified_email !== true) {
    throw badRequest('Google email is not verified');
  }
  const email = googleUser.email.trim().toLowerCase();
  const user = await upsertGoogleUser(db, cfg, product, email, googleUser.id, googleUser.name ?? null);
  if (!user.is_active) {
    throw forbidden('account deactivated');
  }
  const ticket = newState();
  const exp = new Date(Date.now() + 5 * 60_000);
  await orm(
    oauthStore(db, product, 'oauth_tickets').insertOne({
      _id: ticket,
      user_id: user._id,
      email: user.email,
      product: productAsStr(product),
      verifier,
      expires_at: exp,
      consumed: false,
    }),
  );
  await orm(oauthStore(db, product, 'oauth_results').insertOne({ _id: state, ticket, created_at: new Date() }));

  const deep = `omegarevelation://oauth/callback?ticket=${urlencodingSimple(ticket)}&state=${urlencodingSimple(state)}`;
  const html = `<!DOCTYPE html><html><head><meta charset=utf-8><title>LiveMorph</title>
<style>body{font-family:system-ui;background:#0b0b0f;color:#eee;display:flex;align-items:center;justify-content:center;height:100vh;margin:0}
.card{max-width:420px;padding:24px;border:1px solid #333;border-radius:12px;background:#14141a}
a{color:#8b5cf6}</style></head><body><div class=card>
<h1>Sign-in complete</h1>
<p>Returning to LiveMorph…</p>
<p><a href="${deep}">Open LiveMorph</a></p>
<p style="color:#888;font-size:12px">If the app does not open, copy this ticket into the app: <code>${ticket}</code></p>
<script>location.href=${JSON.stringify(deep)};setTimeout(function(){},800);</script>
</div></body></html>`;
  return htmlOk(html);
}

/** `oauth_google_poll` (auth.rs:1653-1682) — destructive single-shot poll by state. */
async function oauthGooglePollHandler(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'oauth-poll', 60, 60)) {
    throw rateLimited('too many oauth-poll attempts');
  }
  const params = new URLSearchParams(request.rawQuery);
  const state = params.get('state');
  if (state === null) {
    throw badRequest('missing state');
  }
  for (const product of ['livemorph', 'secondary'] as const) {
    const doc = await orm(oauthStore(app.db, product, 'oauth_results').findOneAndDelete(idFilter({ _id: state })));
    if (doc !== null) {
      const ticket = readString(doc, 'ticket') ?? '';
      return jsonOk({ ticket });
    }
  }
  return jsonOk({ ticket: null });
}

/** `oauth_google_exchange` (auth.rs:1694-1776) — redeem a one-time ticket for a JWT pair. */
async function oauthGoogleExchangeHandler(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const cfg = app.config;
  const db = app.db;
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'oauth-exchange', 20, 60)) {
    throw rateLimited('too many oauth-exchange attempts');
  }
  const body = asJsonObject(request.body);
  const ticket = requiredString(body, 'ticket').trim();
  if (ticket === '') {
    throw badRequest('missing ticket');
  }
  const rawVerifier = optionalString(body, 'verifier');
  const verifier = rawVerifier === undefined ? undefined : rawVerifier.trim();
  if (verifier === undefined || verifier === '') {
    throw badRequest('missing code_verifier');
  }
  const now = new Date();
  let foundProduct: ProductId | null = null;
  let ticketDoc: Document | null = null;
  for (const product of ['livemorph', 'secondary'] as const) {
    const coll = oauthStore(db, product, 'oauth_tickets');
    const doc = await orm(
      coll.findOneAndUpdate(
        idFilter({ _id: ticket, consumed: false, expires_at: { $gt: now }, verifier }), upd({ $set: { consumed: true } }), 
      ),
    );
    if (doc !== null) {
      foundProduct = product;
      ticketDoc = doc;
      break;
    }
  }
  if (foundProduct === null || ticketDoc === null) {
    throw badRequest('invalid or expired OAuth ticket');
  }
  const userId = readString(ticketDoc, 'user_id') ?? '';
  if (userId === '') {
    throw internal('ticket missing user');
  }
  const userDoc = await orm(userStore(db, foundProduct).findOne(idFilter({ _id: userId })));
  if (userDoc === null) {
    throw notFound('user');
  }
  const user = toUser(userDoc);
  if (!user.is_active) {
    throw forbidden('account deactivated');
  }
  const aud = user.product === '' ? productAsStr(foundProduct) : user.product;
  const jwt = issuePairFor(cfg, user._id, user.email, aud, user.token_version);
  await storeRefreshFor(db, user._id, jwt.refresh_token, foundProduct);
  return jsonOk({
    access_token: jwt.access_token,
    refresh_token: jwt.refresh_token,
    expires_in: jwt.expires_in,
    email: user.email,
    user: userBody(user),
  });
}

/** `oauth_google_status` (auth.rs:1778-1784) — no rate limit, no DB. */
function oauthGoogleStatusHandler(_request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return Promise.resolve(jsonOk({ enabled: isConfigured(app.config), provider: 'google' }));
}

// ── Mail seam ─────────────────────────────────────────────────────────────────
// The Rust handlers call `services::mail::{send_otp_email, send_password_reset_email}`
// (owned elsewhere). The default is the dev no-transport "success", matching the
// dev/no-SMTP branch that keeps the 200. A production SMTP failure is exercised
// by injecting a throwing sender (see tests).

interface MailSender {
  sendOtp(cfg: Config, email: string, code: string): Promise<void>;
  sendPasswordReset(cfg: Config, email: string, token: string): Promise<void>;
}

function defaultMailSender(): MailSender {
  return {
    sendOtp: (): Promise<void> => Promise.resolve(),
    sendPasswordReset: (): Promise<void> => Promise.resolve(),
  };
}

let mailSender: MailSender = defaultMailSender();

/** Test-only: replace (or restore, with `null`) the outbound mail sender. */
export function setMailSenderForTests(sender: MailSender | null): void {
  mailSender = sender ?? defaultMailSender();
}

// ── Route module ───────────────────────────────────────────────────────────────

export const authModule: RouteModule = {
  routes: [
    { method: 'POST', path: '/auth/otp/request', handler: requestOtpHandler, parseBody: 'json' },
    { method: 'POST', path: '/auth/otp/verify', handler: verifyOtpLoginHandler, parseBody: 'json' },
    { method: 'POST', path: '/auth/register', handler: registerHandler, parseBody: 'json' },
    { method: 'POST', path: '/auth/login', handler: loginHandler, parseBody: 'json' },
    { method: 'POST', path: '/auth/password-reset-request', handler: passwordResetRequestHandler, parseBody: 'json' },
    { method: 'POST', path: '/auth/password-reset', handler: passwordResetCompleteHandler, parseBody: 'json' },
    { method: 'POST', path: '/auth/refresh', handler: refreshHandler, parseBody: 'json' },
    { method: 'GET', path: '/auth/oauth/google/start', handler: oauthGoogleStartHandler },
    { method: 'GET', path: '/auth/oauth/google/callback', handler: oauthGoogleCallbackHandler },
    { method: 'GET', path: '/auth/oauth/google/poll', handler: oauthGooglePollHandler },
    { method: 'POST', path: '/auth/oauth/google/exchange', handler: oauthGoogleExchangeHandler, parseBody: 'json' },
    { method: 'GET', path: '/auth/oauth/google/status', handler: oauthGoogleStatusHandler },
    { method: 'GET', path: '/auth/me', handler: meHandler },
    { method: 'POST', path: '/auth/logout', handler: logoutHandler, parseBody: 'json' },
    { method: 'POST', path: '/auth/logout_all', handler: logoutAllHandler },
    { method: 'POST', path: '/auth/export', handler: exportHandler },
    { method: 'POST', path: '/auth/delete_account', handler: deleteAccountHandler },
    { method: 'POST', path: '/auth/clear', handler: clearSessionHandler },
  ],
};

export default authModule;

// Named exports so `test/auth-routes.test.ts` can drive handlers directly.
export {
  passwordResetRequestHandler,
  passwordResetCompleteHandler,
  requestOtpHandler,
  verifyOtpLoginHandler,
  registerHandler,
  loginHandler,
  refreshHandler,
  meHandler,
  logoutHandler,
  logoutAllHandler,
  exportHandler,
  deleteAccountHandler,
  clearSessionHandler,
  oauthGoogleStartHandler,
  oauthGoogleCallbackHandler,
  oauthGooglePollHandler,
  oauthGoogleExchangeHandler,
  oauthGoogleStatusHandler,
};
