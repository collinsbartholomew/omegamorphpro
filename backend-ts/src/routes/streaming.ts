/**
 * Unified streaming routes — product aware via headers.
 *
 * Port of `backend/src/routes/streaming.rs` (1,320 lines), plus the parts of
 * `realtime/proxy.rs` that live on the streaming side of the module graph
 * (`note_upstream_generation`, `mark_session_ended`, the slot release, the
 * billing watermark plan and the exactly-once wallet charge).
 *
 * ## The two-row session model
 * One logical session is up to two Mongo documents in the **same product
 * collection** (`morph_sessions` for LiveMorph, `sessions` for Secondary):
 *
 *   - `I` — the REST intent row created by `POST /streaming/session-start`
 *     (`status: "live"`, carries `handshake_token_hash`). It never owns a slot.
 *   - `W` — the WebSocket row created by the realtime proxy on a valid upgrade
 *     (`status: "connecting"` -> `"generating"` -> `"ended"`), linked back to
 *     `I` by `intent_id`. Only `W` rows that own a Decart stream count toward
 *     `MAX_CONCURRENT_SESSIONS`.
 *
 * `touch_linked_session_activity` writes `W` first and only touches `I` when
 * that write matched, so a heartbeat can never resurrect an ended or reused
 * intent row.
 *
 * ## The state machine
 *   claim      `claimSessionSlot`          — one conditional `$inc` on the user
 *                                            doc, gated on
 *                                            `active_sessions < max` AND
 *                                            `stopping_session_ids` being empty
 *   commit     `commitConnectingSlot`      — `slot_claimed: true`, only while the
 *                                            row is still `connecting`
 *   release    `endSessionRowAndRelease` / `markSessionEnded` — flips the row to
 *                                            `ended` with a `stop_pending`
 *                                            barrier, decrements the counter and
 *                                            adds the id to
 *                                            `stopping_session_ids`
 *   ack        `finishPendingSessionStop`  — clears `stop_pending`, then pulls the
 *                                            id from `stopping_session_ids`
 *   heal       `reconcileSessionSlotClaim` — per-user
 *                                            `(active_sessions,
 *                                            session_claim_epoch)` CAS
 *
 * Every step is transcribed from Rust with the source line cited so a later
 * reader can diff intent against implementation.
 */

import { Double } from 'mongodb';

import type { AuthUser } from '../auth/middleware.js';
import { authenticateRequest, requireUser } from '../auth/middleware.js';
import type { Config } from '../lib/config.js';
import { isProductionConfig, resolveModel } from '../lib/config.js';
import { hashToken, instanceId, newId } from '../lib/crypto.js';
import type { AnyCollection, Db } from '../lib/db.js';
import { ledger, ledgerSecondary, sessions, sessionsSecondary, users, usersSecondary } from '../lib/db.js';
import type { Document, DocumentRow } from '../lib/document.js';
import { idFilter, readBool, readNumber, readString, upd } from '../lib/document.js';
import {
  AppError,
  badRequest,
  conflict,
  forbidden,
  fromMongoError,
  insufficientCredits,
  notFound,
  rateLimited,
} from '../lib/errors.js';
import { productAsStr, productFromRequest } from '../lib/product.js';
import type { ProductId } from '../lib/product.js';
import { checkRateLimit } from '../lib/ratelimit.js';
import { error, warn } from '../lib/logger.js';
import { streamingDisabledByOperator } from '../services/streaming.js';
import type { AppContext, HandlerRequest, HttpResponse } from '../lib/http.js';
import { jsonOk, requestClientIp } from '../lib/http.js';
import type { RouteDefinition, RouteModule } from '../lib/http.js';

// ── handler plumbing ─────────────────────────────────────────────────────

/**
 * The narrow slice of the realtime registry this module uses.
 *
 * `realtime/proxy.rs`'s `ProxyTasks` satisfies it structurally, and this module
 * imports NOTHING from the realtime surface: holding the instance here instead
 * of importing it from `./realtime.js` (which pulls in `realtime/proxy.ts`,
 * which pulls in this module for the state machine) is what keeps the module
 * graph acyclic.
 */
export interface SessionCloser {
  closeSession(sessionId: string): Promise<void>;
}

/**
 * The installed proxy registry, or `null` when the upgrade layer has not been
 * loaded. Rust reaches the same `Option` through `req.app_data::<ProxyTasks>()`,
 * which is `None` in the apps that mount the routes without a socket
 * (`main.rs:300`, `main.rs:547` for the real installation).
 */
let sessionCloser: SessionCloser | null = null;

/**
 * `web::Data::new(ProxyTasks)` — install the process-wide registry.
 *
 * `./realtime.js` calls this at load, and `src/app.ts` / `src/server.ts` may call
 * it as an explicit boot step instead. The point of the holder is that the state
 * machine takes no static realtime import: without it, `realtime/proxy.ts`'s
 * static import of this module closes a 3-way cycle that dies with
 * `Cannot access 'ProxyTasks' before initialization` whenever the realtime
 * module is evaluated first.
 */
export function setSessionCloser(closer: SessionCloser | null): void {
  sessionCloser = closer;
}

/** `ProductId::from_request` — headers first, then the raw query string. */
function productOf(request: HandlerRequest): ProductId {
  return productFromRequest(request.headers, request.rawQuery);
}

/**
 * `JwtAuth` middleware + `require_user`.
 *
 * The Rust middleware is optional auth: a token that decodes but fails any
 * check is dropped and the request continues as anonymous, so a handler that
 * needs identity calls `require_user` and gets the exact Rust message
 * (`unauthorized: not authenticated`).
 */
async function authenticatedUser(request: HandlerRequest, app: AppContext): Promise<AuthUser> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  return requireUser(outcome);
}

/**
 * The operator kill switch body (`streaming.rs:992-995`) — a hand-rolled JSON
 * body, **not** the `AppError` envelope.
 */
const STREAMING_UNAVAILABLE_BODY = {
  error: 'streaming_unavailable',
  message: 'streaming is temporarily unavailable',
} as const;

// ── product-scoped collection selection ───────────────────────────────────

/**
 * `session_coll` (`proxy.rs:1122-1127` / `streaming.rs:1148-1151`).
 * LiveMorph `morph_sessions` | Secondary `sessions`.
 */
export function sessionsCollection(handle: Db, product: ProductId): AnyCollection {
  return product === 'secondary' ? sessionsSecondary(handle) : sessions(handle);
}

/** `users_coll` (`streaming.rs:27-32`). */
function usersCollection(handle: Db, product: ProductId): AnyCollection {
  return product === 'secondary' ? usersSecondary(handle) : users(handle);
}

/** `db.ledger()` for LiveMorph, `db.ledger_secondary()` otherwise. */
function ledgerCollection(handle: Db, product: ProductId): AnyCollection {
  return product === 'secondary' ? ledgerSecondary(handle) : ledger(handle);
}

/** `db.db` vs `db.db_secondary` — the raw database handle behind a collection. */
function databaseFor(handle: Db, product: ProductId): Db['db'] {
  return product === 'secondary' ? handle.dbSecondary : handle.db;
}

// ── admission threshold ───────────────────────────────────────────────────

/**
 * `required_credits_to_start` (`streaming.rs:37-40`).
 *
 * Admission must fund the first complete billing tick, not merely satisfy the
 * operator's lower minimum-balance floor. Shared by REST and WS so an HD
 * intent cannot pass one gate and fail only after generation.
 */
export function requiredCreditsToStart(cfg: Config, tier: string): number {
  const multiplier = tier === 'hd' ? cfg.hdCreditMultiplier : 1.0;
  return Math.max(cfg.minCreditsToStart, cfg.creditsPerSecond * multiplier);
}

/** `admission_credits_sufficient` (`streaming.rs:42-44`). */
export function admissionCreditsSufficient(balance: number, cfg: Config, tier: string): boolean {
  return balance >= requiredCreditsToStart(cfg, tier);
}

// ── staleness predicates ──────────────────────────────────────────────────

/** The `$or` body of `activity_stale_filter` (`streaming.rs:46-53`). */
function activityStaleOr(cutoff: Date): Document[] {
  return [
    { last_activity_at: { $lt: cutoff } },
    { last_activity_at: { $exists: false }, started_at: { $lt: cutoff } },
  ];
}

/** `activity_stale_filter` (`streaming.rs:46-53`). */
export function activityStaleFilter(cutoff: Date): Document {
  return { $or: activityStaleOr(cutoff) };
}

/**
 * `stale_session_filter` (`streaming.rs:55-60`).
 *
 * Includes `"live"`: the periodic reaper also expires abandoned REST intents.
 * Startup cleanup is stricter and uses its own predicate — the two must not be
 * unified (spec §13.4).
 */
export function staleSessionFilter(cutoff: Date): Document {
  return {
    status: { $in: ['connecting', 'generating', 'live'] },
    $or: activityStaleOr(cutoff),
  };
}

/**
 * `startup_orphan_session_filter` (`streaming.rs:67-110`).
 *
 * Startup has two different kinds of lifecycle evidence. WS rows can be
 * declared orphaned after the heartbeat-aware inactivity cutoff (90 s), while an
 * unconnected REST intent remains usable until its 300-second credential (or
 * the legacy intent-timeout fallback) expires. A consumed intent is reaped by
 * activity, not by its already-consumed credential's expiry.
 *
 * Rows without an instance id are judged by the same heartbeat evidence as
 * every other replica: `activity_stale_filter` falls back to `started_at` only
 * when `last_activity_at` is absent, so legacy rows still expire without
 * allowing an old-but-heartbeating WS to be killed.
 */
export function startupOrphanSessionFilter(now: Date, instanceId: string, singleInstance: boolean): Document {
  const wsInactive = new Date(now.getTime() - 90_000);
  const intentStale = new Date(now.getTime() - 300_000);
  const wsOrphans: Document[] = [{ instance_id: instanceId }, activityStaleFilter(wsInactive)];
  if (singleInstance) {
    wsOrphans.push({ started_at: { $lt: now } });
  }
  const wsFilter: Document = {
    status: { $in: ['connecting', 'generating'] },
    $or: wsOrphans,
  };
  // The activity guard also protects a legacy JWT-linked intent whose
  // credential was never consumed: its quiet native WS refreshes this row on
  // every pong, so startup cannot confuse it with an unconnected intent.
  const expiredUnconnected: Document = {
    status: 'live',
    handshake_consumed_at: { $exists: false },
    handshake_expires_at: { $lte: now },
    $or: activityStaleOr(wsInactive),
  };
  const legacyUnconnected: Document = {
    status: 'live',
    handshake_consumed_at: { $exists: false },
    handshake_expires_at: { $exists: false },
    $or: activityStaleOr(intentStale),
  };
  const inactiveConnected: Document = {
    status: 'live',
    handshake_consumed_at: { $exists: true },
    $or: activityStaleOr(intentStale),
  };
  return { $or: [wsFilter, expiredUnconnected, legacyUnconnected, inactiveConnected] };
}

// ── heartbeat: touch both rows ────────────────────────────────────────────

/**
 * `touch_linked_session_activity` (`streaming.rs:115-148`).
 *
 * Touch both rows of the REST-intent/WS topology, scoped to their owner and
 * current live states. Upstream-only traffic therefore keeps the parent intent
 * alive too, and an ended/reused intent id can never be resurrected: the `W`
 * write goes first and, when it matches zero rows, the function returns
 * immediately **without** touching `I` (`streaming.rs:137-139`).
 */
export async function touchLinkedSessionActivity(
  handle: Db,
  product: ProductId,
  userId: string,
  wsSessionId: string,
  intentId: string | null,
  now: Date,
): Promise<void> {
  const sessions = sessionsCollection(handle, product);
  const touchedWs = await sessions.updateOne(idFilter({
      _id: wsSessionId,
      user_id: userId,
      status: { $in: ['connecting', 'generating'] },
    }),
    { $set: { last_activity_at: now } },
  );
  if (touchedWs.matchedCount === 0) return;
  if (intentId !== null) {
    await sessions.updateOne(idFilter({ _id: intentId, user_id: userId, status: 'live' }),
      { $set: { last_activity_at: now } },
    );
  }
}

// ── slot admission ────────────────────────────────────────────────────────

/**
 * `claim_session_slot` (`streaming.rs:151-168`) — one conditional `$inc`.
 *
 * Two conditions, both required:
 *   1. `active_sessions < max_concurrent` (`$ifNull` default `0`);
 *   2. the stopping-session gate — `stopping_session_ids` must be **empty**.
 *
 * Any acknowledged-pending stop blocks every new admission for that user,
 * regardless of the counter (spec §11.2). `session_claim_epoch` is incremented
 * on every claim and exists purely as an ABA guard for the slot healer.
 *
 * Returns the matched count: `0` means the claim lost.
 */
export async function claimSessionSlot(
  usersCollection_: AnyCollection,
  userId: string,
  maxConcurrent: number,
): Promise<number> {
  const result = await usersCollection_.updateOne(idFilter({
      _id: userId,
      $expr: {
        $and: [
          { $lt: [{ $ifNull: ['$active_sessions', 0] }, maxConcurrent] },
          { $eq: [{ $size: { $ifNull: ['$stopping_session_ids', []] } }, 0] },
        ],
      },
    }),
    upd({ $inc: { active_sessions: 1, session_claim_epoch: 1 } }),
  );
  return result.matchedCount;
}

/**
 * `commit_connecting_slot` (`streaming.rs:173-185`).
 *
 * Commit ownership only while the row is still connecting. A REST end that
 * wins before this write makes it match zero rows; callers must roll back the
 * corresponding user counter increment instead of running an ended session.
 */
export async function commitConnectingSlot(
  sessions: AnyCollection,
  userId: string,
  wsSessionId: string,
): Promise<boolean> {
  const result = await sessions.updateOne(idFilter({ _id: wsSessionId, user_id: userId, status: 'connecting' }),
    { $set: { slot_claimed: true } },
  );
  return result.matchedCount > 0;
}

/**
 * `registration_is_live` (`streaming.rs:190-218`).
 *
 * Rechecked AFTER registry insertion. If a REST end raced the pre-registration
 * window, either this check fails or the registered stop channel is already
 * signalled before `run_proxy` can dial upstream.
 */
export async function registrationIsLive(
  sessions: AnyCollection,
  userId: string,
  wsSessionId: string,
  intentId: string | null,
): Promise<boolean> {
  const wsLive = await sessions.countDocuments(idFilter({
    _id: wsSessionId,
    user_id: userId,
    status: 'connecting',
  }));
  if (wsLive === 0) return false;
  if (intentId !== null) {
    const intentLive = await sessions.countDocuments(idFilter({
      _id: intentId,
      user_id: userId,
      status: 'live',
    }));
    return intentLive > 0;
  }
  return true;
}

// ── revocation ────────────────────────────────────────────────────────────

/** `SessionRevocation` (`streaming.rs:220-224`). */
export type SessionRevocation = 'continue' | { readonly end: string };

const REVOCATION_LOOKUP_ATTEMPTS = 3;
const REVOCATION_LOOKUP_TIMEOUT_MS = 750;

/**
 * `revocation_lookup_with_retry` (`streaming.rs:232-253`).
 *
 * A failed Mongo lookup is not evidence of revocation. Retry a small, bounded
 * budget (3 attempts, 750 ms per attempt, `50ms * (attempt + 1)` backoff) and
 * return the error to the caller, which keeps the healthy proxy alive and
 * tries again on its next scheduled check. Every failure mode — error or
 * timeout — is accumulated; there is no partial-success shortcut.
 */
async function revocationLookupWithRetry<T>(
  label: string,
  operation: () => Promise<T>,
): Promise<{ ok: true; value: T } | { ok: false; error: string }> {
  let lastError = 'lookup did not run';
  for (let attempt = 0; attempt < REVOCATION_LOOKUP_ATTEMPTS; attempt += 1) {
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
      const timeout = new Promise<never>((_resolve, reject) => {
        timer = setTimeout(() => {
          reject(new Error(`${label} timed out`));
        }, REVOCATION_LOOKUP_TIMEOUT_MS);
      });
      const value = await Promise.race([operation(), timeout]);
      return { ok: true, value };
    } catch (err: unknown) {
      lastError = err instanceof Error ? err.message : String(err);
    } finally {
      if (timer !== undefined) clearTimeout(timer);
    }
    if (attempt + 1 < REVOCATION_LOOKUP_ATTEMPTS) {
      await sleep(50 * (attempt + 1));
    }
  }
  return { ok: false, error: lastError };
}

/** Bounded sleep — never awaited unbounded inside a request handler. */
function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => {
    setTimeout(resolve, ms);
  });
}

/**
 * `check_live_intent_revocation` (`streaming.rs:255-283`).
 * `Ok(0)` rows → `End("intent_ended")`; any error → `Continue`.
 */
export async function checkLiveIntentRevocation(
  handle: Db,
  product: ProductId,
  userId: string,
  intentId: string,
): Promise<SessionRevocation> {
  const sessions = sessionsCollection(handle, product);
  const intentLive = await revocationLookupWithRetry('realtime intent count', () =>
    sessions.countDocuments(idFilter({ _id: intentId, user_id: userId, status: 'live' })),
  );
  if (!intentLive.ok) {
    warn(`intent revocation lookup failed; keeping session alive: ${intentLive.error}`);
    return 'continue';
  }
  return intentLive.value === 0 ? { end: 'intent_ended' } : 'continue';
}

/**
 * `check_session_revocation` (`streaming.rs:288-344`).
 *
 * Check every revocation source explicitly. Only a successful zero-row count
 * or a successfully loaded inactive/version-mismatched/missing user can end a
 * session. Storage failures are retryable and always produce `Continue`
 * (`streaming.rs:285-287`).
 */
export async function checkSessionRevocation(
  handle: Db,
  product: ProductId,
  userId: string,
  wsSessionId: string,
  intentId: string | null,
  tokenVersion: number,
  checkIdentity: boolean,
): Promise<SessionRevocation> {
  const sessions = sessionsCollection(handle, product);
  const wsLive = await revocationLookupWithRetry('realtime WS row count', () =>
    sessions.countDocuments(idFilter({
      _id: wsSessionId,
      user_id: userId,
      status: { $in: ['connecting', 'generating'] },
    })),
  );
  if (!wsLive.ok) {
    warn(`WS liveness lookup failed; keeping session alive: ${wsLive.error}`);
    return 'continue';
  }
  if (wsLive.value === 0) return { end: 'session_ended' };
  if (!checkIdentity) return 'continue';

  const users = usersCollection(handle, product);
  const user = await revocationLookupWithRetry('realtime user lookup', () =>
    users.findOne(idFilter({ _id: userId })),
  );
  if (!user.ok) {
    warn(`user revocation lookup failed; keeping session alive: ${user.error}`);
    return 'continue';
  }
  if (user.value === null) return { end: 'session_revoked' };
  const active = readBool(user.value, 'is_active', false);
  const version = readNumber(user.value, 'token_version');
  if (!active || version !== tokenVersion) return { end: 'session_revoked' };

  if (intentId !== null) {
    return checkLiveIntentRevocation(handle, product, userId, intentId);
  }
  return 'continue';
}

// ── the end / release / ack state machine ─────────────────────────────────

/**
 * Array-form (pipeline) updates must go through the raw `update` command, not
 * `updateOne` with a `$set` document: under driver 7 an array second argument
 * means "pipeline", and the two forms are distinguished by shape alone — a
 * mistyped stage becomes a document update that errors at runtime, not at
 * type-check time (spec §14 hazard 7).
 */
async function pipelineUpdate(
  handle: Db,
  product: ProductId,
  collection: AnyCollection,
  filter: Document,
  update: readonly Document[],
): Promise<number> {
  const result = await databaseFor(handle, product).command({
    update: collection.collectionName,
    updates: [{ q: filter, u: [...update] }],
  });
  return readNumber(result, 'n') ?? 0;
}

/** Clamped slot release (`streaming.rs:490-492`, `proxy.rs:2469-2470`). */
function releaseSlotPipeline(): Document[] {
  return [
    {
      $set: {
        active_sessions: {
          $max: [{ $subtract: [{ $ifNull: ['$active_sessions', 0] }, 1] }, 0],
        },
      },
    },
  ];
}

/** `SessionEndOutcome` (`streaming.rs:346-350`). */
export interface SessionEndOutcome {
  readonly transitioned: boolean;
  readonly slot_released: boolean;
}

const NO_TRANSITION: SessionEndOutcome = { transitioned: false, slot_released: false };

/**
 * `rest_end_status_filter` (`streaming.rs:356-364`).
 *
 * REST may have read `connecting` immediately before another replica's first
 * provider event changed the row to `generating`. Both states represent the
 * same owned upstream, so a direct WS end must accept either one rather than
 * turning that snapshot race into a successful no-op. All other statuses are
 * compared as a plain string.
 */
function restEndStatusFilter(expectedStatus: string): string | Document {
  if (expectedStatus === 'connecting' || expectedStatus === 'generating') {
    return { $in: ['connecting', 'generating'] };
  }
  return expectedStatus;
}

/**
 * `end_session_row_and_release` (`streaming.rs:366-385`).
 *
 * The single atomic primitive used by REST end, the reaper and startup cleanup.
 * `transition_filter` re-applies the candidate predicate (`matching`) inside
 * the atomic update, so a heartbeat or fresh claim between cursor read and
 * update cannot end a row from stale cleanup evidence (spec §11.34).
 */
export async function endSessionRowAndRelease(
  handle: Db,
  product: ProductId,
  userId: string,
  sessionId: string,
  expectedStatus: string,
  reason: string,
): Promise<SessionEndOutcome> {
  return endSessionRowAndReleaseInner(handle, product, userId, sessionId, restEndStatusFilter(expectedStatus), reason, null);
}

/** `end_session_row_and_release_matching` (`streaming.rs:390-410`). */
export async function endSessionRowAndReleaseMatching(
  handle: Db,
  product: ProductId,
  userId: string,
  sessionId: string,
  expectedStatus: string,
  reason: string,
  matching: Document,
): Promise<SessionEndOutcome> {
  return endSessionRowAndReleaseInner(handle, product, userId, sessionId, expectedStatus, reason, matching);
}

/** `end_session_row_and_release_inner` (`streaming.rs:437-516`). */
async function endSessionRowAndReleaseInner(
  handle: Db,
  product: ProductId,
  userId: string,
  sessionId: string,
  expectedStatus: string | Document,
  reason: string,
  matching: Document | null,
): Promise<SessionEndOutcome> {
  const now = new Date();
  const ownsSlot: Document = {
    $and: [
      { $in: ['$status', ['connecting', 'generating']] },
      { $ne: ['$slot_claimed', false] },
    ],
  };
  const baseFilter: Document = { _id: sessionId, user_id: userId, status: expectedStatus };
  const transitionFilter: Document = matching === null ? baseFilter : { $and: [baseFilter, matching] };
  const sessions = sessionsCollection(handle, product);
  const userCollection = usersCollection(handle, product);
  const transitioned = await sessions.findOneAndUpdate(
    idFilter(transitionFilter),
    [
      {
        $set: {
          status: 'ended',
          ended_at: now,
          end_reason: reason,
          stop_pending: { $cond: [ownsSlot, true, false] },
          stop_pending_at: { $cond: [ownsSlot, now, null] },
        },
      },
    ],
    { returnDocument: 'after' },
  );
  if (transitioned === null) {
    return NO_TRANSITION;
  }
  // Read back from the post-image: the barrier this write installed is what
  // decides whether a slot was actually released.
  const slotReleased = readBool(transitioned, 'stop_pending', false);
  if (slotReleased) {
    await pipelineUpdate(
      handle,
      product,
      userCollection,
      idFilter({ _id: userId }),
      [
        {
          $set: {
            active_sessions: {
              $max: [{ $subtract: [{ $ifNull: ['$active_sessions', 0] }, 1] }, 0],
            },
            stopping_session_ids: {
              $setUnion: [{ $ifNull: ['$stopping_session_ids', []] }, [sessionId]],
            },
          },
        },
      ],
    );
    // Acknowledgement may have completed before the add-to-set above. In that
    // order the proxy already proved teardown, so remove this late id
    // immediately. If ack is still pending it will pull the id instead
    // (`streaming.rs:500-510`).
    const acknowledgedRow = await sessions.findOne(idFilter({ _id: sessionId, user_id: userId }));
    const acknowledged = acknowledgedRow !== null && !readBool(acknowledgedRow, 'stop_pending', false);
    if (acknowledged) {
      await finishPendingSessionStop(handle, product, userId, sessionId);
    }
  }
  return { transitioned: true, slot_released: slotReleased };
}

/**
 * `finish_pending_session_stop` (`streaming.rs:623-691`).
 *
 * Record the teardown acknowledgement **before** pulling the admission
 * barrier. This orders the two valid races with the REST late-add:
 *   * add before the pull -> this acknowledgement removes it;
 *   * add after the pull -> the adder observes stop_pending = false and pulls.
 * The inverse order had a third interleaving (pull, add/observe-pending, clear)
 * which stranded an acknowledged id until the next reconciler pass.
 *
 * Note this is a **document** update, not a pipeline, and it does not touch
 * `active_sessions` (spec §11.45).
 */
export async function finishPendingSessionStop(
  handle: Db,
  product: ProductId,
  userId: string,
  sessionId: string,
): Promise<boolean> {
  const sessions = sessionsCollection(handle, product);
  const userCollection = usersCollection(handle, product);
  const cleared = await sessions.findOneAndUpdate(
    idFilter({ _id: sessionId, user_id: userId, status: 'ended', stop_pending: true }),
    {
      $set: { stop_pending: false, stopped_at: new Date() },
      $unset: { stop_pending_at: true },
    },
  );
  // Assigned to a `Document` first: the driver's `PullOperator` demands a filter
  // document, while the Rust `doc!` sends the scalar equality form verbatim.
  const pullBarrier: Document = { $pull: { stopping_session_ids: sessionId } };
  const pulled = await userCollection.updateOne(idFilter({ _id: userId }), pullBarrier);
  return pulled.modifiedCount > 0 || cleared !== null;
}

/**
 * `stop_matching_sessions` (`streaming.rs:518-584`).
 *
 * Candidate scan with projection `{_id, user_id, status}`, then per row. On a
 * transition error for a WS row the proxy is still closed first — fail-closed:
 * an ended-but-unacknowledged upstream must be interrupted (spec §11.33).
 * On a successful transition `close_session` runs **after** the durable barrier
 * exists.
 */
async function stopMatchingSessions(
  handle: Db,
  product: ProductId,
  tasks: SessionCloser | null,
  candidateFilter: Document,
  matching: Document,
  reason: string,
): Promise<number> {
  const sessions = sessionsCollection(handle, product);
  const cursor = sessions.find(idFilter(candidateFilter), { projection: { _id: 1, user_id: 1, status: 1 } });
  let transitionedCount = 0;
  for await (const row of cursor) {
    const sessionId = readString(row, '_id');
    const userId = readString(row, 'user_id');
    const status = readString(row, 'status');
    if (sessionId === null || userId === null || status === null) continue;
    const isWs = status === 'connecting' || status === 'generating';
    let outcome: SessionEndOutcome;
    try {
      outcome = await endSessionRowAndReleaseMatching(handle, product, userId, sessionId, status, reason, matching);
    } catch (err: unknown) {
      if (isWs && tasks !== null) {
        await tasks.closeSession(sessionId);
      }
      throw err instanceof Error ? err : new Error(String(err));
    }
    if (outcome.transitioned) {
      transitionedCount += 1;
      if (isWs && tasks !== null) {
        await tasks.closeSession(sessionId);
      }
    }
  }
  return transitionedCount;
}

/**
 * `reap_stale_sessions` (`streaming.rs:586-601`).
 * candidates `stale_session_filter`, matching `activity_stale_filter`,
 * reason `"reaper_timeout"`.
 */
export async function reapStaleSessions(
  handle: Db,
  product: ProductId,
  tasks: SessionCloser | null,
  cutoff: Date,
): Promise<number> {
  return stopMatchingSessions(
    handle,
    product,
    tasks,
    staleSessionFilter(cutoff),
    activityStaleFilter(cutoff),
    'reaper_timeout',
  );
}

/**
 * `cleanup_startup_orphans` (`streaming.rs:603-621`).
 * candidates and matching both `startup_orphan_session_filter(...)`, reason
 * `"server_restart"`. Every row uses the same durable stop/ack transition as
 * REST and the periodic reaper; a bulk status write must never release a
 * replacement slot before upstream teardown.
 */
export async function cleanupStartupOrphans(
  handle: Db,
  product: ProductId,
  tasks: SessionCloser | null,
  now: Date,
  instanceIdValue: string,
  singleInstance: boolean,
): Promise<number> {
  const filter = startupOrphanSessionFilter(now, instanceIdValue, singleInstance);
  return stopMatchingSessions(handle, product, tasks, filter, filter, 'server_restart');
}

/**
 * `acknowledge_single_instance_startup_stops` (`streaming.rs:693-714`).
 *
 * Scans `{status:"ended", stop_pending: true}` and calls
 * `finish_pending_session_stop` on each. Only invoked when `SINGLE_INSTANCE` is
 * truthy, because in a multi-replica deployment a pending stop may belong to a
 * live peer (spec §11.44).
 */
export async function acknowledgeSingleInstanceStartupStops(
  handle: Db,
  product: ProductId,
): Promise<number> {
  const sessions = sessionsCollection(handle, product);
  const cursor = sessions.find(idFilter({ status: 'ended', stop_pending: true }), {
    projection: { _id: 1, user_id: 1 },
  });
  let acknowledged = 0;
  for await (const row of cursor) {
    const sessionId = readString(row, '_id');
    const userId = readString(row, 'user_id');
    if (sessionId === null || userId === null) continue;
    if (await finishPendingSessionStop(handle, product, userId, sessionId)) {
      acknowledged += 1;
    }
  }
  return acknowledged;
}

// ── reconciliation ────────────────────────────────────────────────────────

/**
 * `reconcile_stopping_session_ids` (`streaming.rs:724-730`).
 * The same pass with `tasks = None`.
 */
export async function reconcileStoppingSessionIds(
  handle: Db,
  product: ProductId,
  staleBefore: Date,
): Promise<number> {
  return reconcileStoppingSessionIdsInner(handle, product, null, staleBefore);
}

/**
 * `reconcile_stopping_session_ids_with_tasks` (`streaming.rs:734-741`).
 * The reaper uses this variant to re-signal any locally registered proxy while
 * it reconstructs missing durable barriers from ended session rows.
 */
export async function reconcileStoppingSessionIdsWithTasks(
  handle: Db,
  product: ProductId,
  tasks: SessionCloser | null,
  staleBefore: Date,
): Promise<number> {
  return reconcileStoppingSessionIdsInner(handle, product, tasks, staleBefore);
}

/**
 * `reconcile_stopping_session_ids_inner` (`streaming.rs:743-830`).
 *
 * Reconcile durable per-session stop ids after crashes or either REST/proxy
 * ordering. Already-acknowledged ids are removable immediately. A true pending
 * stop is NEVER acknowledged merely because it is old: registry loss is not
 * evidence that a remote Decart upstream has closed.
 *
 * `staleBefore` is accepted and **deliberately ignored** (`streaming.rs:747`,
 * spec §11.3). Candidate discovery is dual-sided: users with a non-empty
 * `stopping_session_ids.0` set, plus ended `stop_pending` rows — otherwise a
 * crash between the two writes leaves an ended pending row invisible forever.
 */
async function reconcileStoppingSessionIdsInner(
  handle: Db,
  product: ProductId,
  tasks: SessionCloser | null,
  // Accepted for rolling compatibility and deliberately ignored: only the
  // proxy's post-teardown acknowledgement can clear `stop_pending`
  // (`streaming.rs:721-723`, spec §11.3).
  _staleBefore: Date,
): Promise<number> {
  const sessions = sessionsCollection(handle, product);
  const userCollection = usersCollection(handle, product);
  const candidates = new Set<string>();
  const rawUsers = userCollection.find(idFilter({ stopping_session_ids: { $exists: true } }));
  for await (const user of rawUsers) {
    const userId = readString(user, '_id');
    if (userId === null) continue;
    const ids: unknown = user['stopping_session_ids'];
    if (!Array.isArray(ids)) continue;
    for (const id of ids) {
      if (typeof id === 'string') candidates.add(`${userId}\u0000${id}`);
    }
  }
  const pendingRows = sessions.find(idFilter({ status: 'ended', stop_pending: true }), {
    projection: { _id: 1, user_id: 1 },
  });
  for await (const row of pendingRows) {
    const sessionId = readString(row, '_id');
    const userId = readString(row, 'user_id');
    if (sessionId === null || userId === null) continue;
    candidates.add(`${userId}\u0000${sessionId}`);
  }

  let repaired = 0;
  for (const candidate of candidates) {
    const separator = candidate.indexOf('\u0000');
    const userId = candidate.slice(0, separator);
    const sessionId = candidate.slice(separator + 1);
    const row = await sessions.findOne(idFilter({ _id: sessionId, user_id: userId }));
    // Missing ownership evidence fails closed; an operator can inspect the id
    // rather than allowing an unknown upstream.
    if (row === null) continue;
    if (readString(row, 'status') !== 'ended') continue;
    if (readBool(row, 'stop_pending', false)) {
      // Restore only the missing barrier. Do not decrement the counter a
      // second time: the interrupted original update may or may not have
      // landed, and ownership release remains tied to the transition
      // (`streaming.rs:796-798`).
      const added = await userCollection.updateOne(
        idFilter({ _id: userId }),
        upd({ $addToSet: { stopping_session_ids: sessionId } }),
      );
      if (added.modifiedCount > 0) {
        repaired += 1;
      }
      // Close the add/ack race in the same order as the REST late-add. If ACK
      // landed before our add, remove the id now; if it lands after this read,
      // its subsequent pull sees the id we just installed.
      const current = await sessions.findOne(idFilter({ _id: sessionId, user_id: userId }));
      const acknowledged =
        current !== null &&
        readString(current, 'status') === 'ended' &&
        !readBool(current, 'stop_pending', false);
      if (acknowledged) {
        await finishPendingSessionStop(handle, product, userId, sessionId);
      } else if (tasks !== null) {
        await tasks.closeSession(sessionId);
      }
    } else if (await finishPendingSessionStop(handle, product, userId, sessionId)) {
      repaired += 1;
    }
  }
  return repaired;
}

/**
 * `slot_claim_cas_filter` (`streaming.rs:833-845`).
 *
 * The optimistic compare-and-swap guard: `active_sessions` must still equal the
 * value observed before the aggregation **and** `session_claim_epoch` must be
 * unchanged, which closes the counter ABA case (claim → release restoring the
 * old count).
 */
export function slotClaimCasFilter(userId: string, observed: number, observedEpoch: number): Document {
  return {
    _id: userId,
    $expr: {
      $and: [
        { $eq: [{ $ifNull: ['$active_sessions', 0] }, observed] },
        { $eq: [{ $ifNull: ['$session_claim_epoch', 0] }, observedEpoch] },
      ],
    },
  };
}

/** `integer()` inside `reconcile_session_slot_claim` (`streaming.rs:864-870`). */
function bsonInteger(value: unknown): number {
  if (typeof value === 'number' && Number.isFinite(value)) return Math.trunc(value);
  return 0;
}

/** `count()` inside `reconcile_session_slot_claim` (`streaming.rs:910-917`). */
function bsonCount(value: unknown): number {
  if (typeof value === 'number' && Number.isFinite(value)) return Math.trunc(value);
  return 0;
}

/**
 * `reconcile_session_slot_claim` (`streaming.rs:855-938`).
 *
 * Reconcile one user's counter with a consistent session-row observation. The
 * counter is read BEFORE the row aggregation and used as an optimistic
 * compare-and-swap guard. Every new claim also increments
 * `session_claim_epoch`, closing the counter ABA case. Fresh rows whose slot
 * increment has landed but whose `slot_claimed` marker is still pending
 * suppress healing entirely: treating them as absent was the other way the old
 * healer erased new claims.
 *
 * Bails (returns `false`) while any `pending` claim or `unacknowledged_stops`
 * exists, or when `claimed === observed` — never "heal" the last slot to zero
 * while an ended row still awaits teardown acknowledgement (spec §11.31).
 */
export async function reconcileSessionSlotClaim(
  handle: Db,
  product: ProductId,
  userId: string,
): Promise<boolean> {
  const sessions = sessionsCollection(handle, product);
  const userCollection = usersCollection(handle, product);
  const user = await userCollection.findOne(idFilter({ _id: userId }));
  if (user === null) return false;
  const observed = bsonInteger(user['active_sessions']);
  const observedEpoch = bsonInteger(user['session_claim_epoch']);
  const active = ['connecting', 'generating'];
  const rows = await sessions
    .aggregate([
      {
        $match: {
          user_id: userId,
          $or: [{ status: { $in: active } }, { status: 'ended', stop_pending: true }],
        },
      },
      {
        $group: {
          _id: null,
          claimed: {
            $sum: {
              $cond: [
                { $and: [{ $in: ['$status', active] }, { $ne: ['$slot_claimed', false] }] },
                1,
                0,
              ],
            },
          },
          pending: {
            $sum: {
              $cond: [
                { $and: [{ $in: ['$status', active] }, { $eq: ['$slot_claimed', false] }] },
                1,
                0,
              ],
            },
          },
          unacknowledged_stops: {
            $sum: {
              $cond: [{ $and: [{ $eq: ['$status', 'ended'] }, { $eq: ['$stop_pending', true] }] }, 1, 0],
            },
          },
        },
      },
    ])
    .toArray();
  const observation = rows[0];
  const claimed = bsonCount(observation?.['claimed']);
  const pending = bsonCount(observation?.['pending']);
  const unacknowledgedStops = bsonCount(observation?.['unacknowledged_stops']);
  if (pending > 0 || unacknowledgedStops > 0 || claimed === observed) {
    // In particular, never "heal" the last slot to zero while an ended row
    // still awaits teardown acknowledgement but its user-side stopping id was
    // lost to a transient write failure.
    return false;
  }
  const updated = await userCollection.updateOne(idFilter(slotClaimCasFilter(userId, observed, observedEpoch)), {
    $set: { active_sessions: claimed },
  });
  return updated.matchedCount > 0;
}

/**
 * `reconcile_session_slot_claims` (`streaming.rs:943-970`).
 *
 * Heal every candidate without blanket `$set: 0` / `$set: n` writes. Candidate
 * discovery may be stale because each actual write repeats the safe per-user
 * observation and compare-and-swap above.
 */
export async function reconcileSessionSlotClaims(
  handle: Db,
  product: ProductId,
): Promise<number> {
  const sessions = sessionsCollection(handle, product);
  const userCollection = usersCollection(handle, product);
  const candidates = new Set<string>();
  for (const filter of [
    { status: { $in: ['connecting', 'generating'] } },
    { status: 'ended', stop_pending: true },
  ]) {
    const result = await databaseFor(handle, product).command({
      distinct: sessions.collectionName,
      key: 'user_id',
      query: filter,
    });
    const values: unknown = result['values'];
    if (!Array.isArray(values)) continue;
    for (const value of values) {
      if (typeof value === 'string') candidates.add(value);
    }
  }
  const counters = userCollection.find(idFilter({ active_sessions: { $gt: 0 } }));
  for await (const user of counters) {
    const userId = readString(user, '_id');
    if (userId !== null) candidates.add(userId);
  }
  let healed = 0;
  for (const userId of candidates) {
    if (await reconcileSessionSlotClaim(handle, product, userId)) {
      healed += 1;
    }
  }
  return healed;
}

// ── the W row's status promotion and release (proxy.rs side) ──────────────

/**
 * `note_upstream_generation` (`proxy.rs:1134-1154`).
 *
 * Provider events may race a REST end on another replica. Promote only a row
 * that is still active; otherwise the late event would resurrect `ended` back to
 * `generating` and the periodic revocation check would wrongly continue. A
 * `false` result is a terminal signal to the upstream forwarding loop.
 */
export async function noteUpstreamGeneration(
  handle: Db,
  product: ProductId,
  sessionId: string,
  decartSessionId: string | null,
): Promise<boolean> {
  const set: Document = { status: 'generating' };
  if (decartSessionId !== null) {
    set['decart_session_id'] = decartSessionId;
  }
  const updated = await sessionsCollection(handle, product).updateOne(
    idFilter({ _id: sessionId, status: { $in: ['connecting', 'generating'] } }),
    { $set: set },
  );
  return updated.matchedCount > 0;
}

/**
 * `mark_session_ended` (`proxy.rs:2406-2486`).
 *
 * The **only** normal release path. `run_proxy` must not end the row itself:
 * duplicating the transition makes this call a no-op and leaks the slot on
 * every disconnect (proxy.rs:1826-1830, spec §11.7).
 *
 * - `Ok(Some(row))` with `slot_claimed` absent-or-true → release. An explicit
 *   `false` returns without decrementing: new unclaimed rows (claim failed /
 *   rolled back) must never release another session's slot.
 * - `Ok(None)` (someone already ended it) → pay the acknowledgement this proxy
 *   owes, then return.
 * - `Err` → log and return; **the slot is not released**.
 */
export async function markSessionEnded(
  handle: Db,
  product: ProductId,
  userId: string,
  sessionId: string,
  reason: string,
): Promise<void> {
  const sessions = sessionsCollection(handle, product);
  let ended;
  try {
    ended = await sessions.findOneAndUpdate(
      idFilter({ _id: sessionId, status: { $in: ['connecting', 'generating'] } }),
      {
        $set: {
          status: 'ended',
          ended_at: new Date(),
          end_reason: reason,
        },
      },
    );
  } catch (err: unknown) {
    // Transition error: the slot is NOT released. Log loudly — a transient Mongo
    // blip here would otherwise leak the claim until the next restart (the
    // startup reset is the only other self-heal).
    error(`mark_session_ended: transition failed, slot NOT released: ${errorText(err)}`);
    return;
  }
  if (ended === null) {
    // Already ended by another writer. If REST marked stop_pending, this proxy
    // still owes its one-time acknowledgement so new claims remain blocked
    // until upstream teardown actually completed.
    try {
      await finishPendingSessionStop(handle, product, userId, sessionId);
    } catch (err: unknown) {
      warn(`pending session stop acknowledgement failed: ${errorText(err)}`);
    }
    return;
  }
  // Legacy rows predate the marker and are presumed claimed.
  if (!readBool(ended, 'slot_claimed', true)) return;

  // Release the atomic session slot (clamped at 0 so double-release cannot
  // drive the counter negative). Retry a bounded number of times: this is the
  // only release path besides a restart, so a transient failure must not leak
  // the claim permanently.
  const userCollection = usersCollection(handle, product);
  for (let attempt = 0; attempt < 3; attempt += 1) {
    try {
      await pipelineUpdate(handle, product, userCollection, idFilter({ _id: userId }), releaseSlotPipeline());
      return;
    } catch (err: unknown) {
      error(`active_sessions slot release failed (attempt ${attempt}): ${errorText(err)}`);
      if (attempt === 2) return;
      await sleep(100 * 2 ** attempt);
    }
  }
}

function errorText(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

/**
 * `previous_billing_watermark` (`proxy.rs:1156-1184`).
 *
 * A Decart room identifier is not a user identity. Without the owner predicate,
 * another user's watermark could suppress this user's charges
 * (proxy.rs:1163-1164, spec §11.19).
 */
export async function previousBillingWatermark(
  handle: Db,
  product: ProductId,
  userId: string,
  currentSessionId: string,
  decartSessionId: string,
): Promise<number | null> {
  const previous = await sessionsCollection(handle, product).findOne(
    idFilter({
      decart_session_id: decartSessionId,
      user_id: userId,
      _id: { $ne: currentSessionId },
    }),
    { sort: { started_at: -1 } },
  );
  if (previous === null) return null;
  const watermark = readNumber(previous, 'billed_watermark') ?? readNumber(previous, 'generation_seconds');
  if (watermark === null || !Number.isFinite(watermark)) return null;
  return watermark;
}

// ── billing during a live session ─────────────────────────────────────────

/** `SecondCharge` (`proxy.rs:1835-1839`). */
export interface SecondCharge {
  readonly charge_id: string;
  readonly delta_secs: number;
}

/** `GenerationChargePlan` (`proxy.rs:1841-1845`). */
export interface GenerationChargePlan {
  readonly watermark: number;
  readonly charges: readonly SecondCharge[];
}

/** `CompletedGenerationCharge` (`proxy.rs:1847-1851`). */
export interface CompletedGenerationCharge {
  readonly watermark: number;
  readonly charge: number;
}

/**
 * `generation_charge_plan` (`proxy.rs:1860-1895`).
 *
 * Split an unrecorded range into canonical, replay-safe per-second charges.
 *
 * Non-terminal ticks bill complete seconds only. This matters for fractional
 * telemetry: charging 10.5 and later 11 must not replace the already-attempted
 * `[10, 10.5]` tail with a new `[10, 11]` charge. `generation_ended` is the
 * terminal event that bills the exact fractional tail; repeating that event
 * uses the same endpoint id. Full-second ids are shared by ticks and finals
 * (spec §11.20).
 *
 * Non-finite inputs produce an empty plan with the input watermark echoed.
 */
export function generationChargePlan(
  billingEpoch: string,
  recordedWatermark: number,
  reportedSeconds: number,
  terminal: boolean,
): GenerationChargePlan {
  if (!Number.isFinite(recordedWatermark) || !Number.isFinite(reportedSeconds)) {
    return { watermark: recordedWatermark, charges: [] };
  }
  const watermark = terminal ? Math.max(reportedSeconds, 0) : Math.floor(Math.max(reportedSeconds, 0));
  const charges: SecondCharge[] = [];
  let start = Math.max(recordedWatermark, 0);
  while (start < watermark) {
    // Align every full-second boundary independently of tick/final event kind.
    // Only generation_ended can end in a fractional boundary.
    const end = Math.min(watermark, Math.floor(start) + 1);
    const deltaSecs = end - start;
    if (!Number.isFinite(deltaSecs) || deltaSecs <= 0) break;
    charges.push({ charge_id: `${billingEpoch}:second:${end}`, delta_secs: deltaSecs });
    start = end;
  }
  return { watermark, charges };
}

/**
 * `charge_generation_seconds` (`proxy.rs:1898-1938`).
 *
 * `billing_epoch` — not the reconnect-specific WS row id — is the durable
 * operation/ledger namespace, so a reconnect with a new `W` row cannot re-bill
 * (spec §11.24).
 */
export async function chargeGenerationSeconds(
  handle: Db,
  cfg: Config,
  userId: string,
  billingEpoch: string,
  recordedWatermark: number,
  reportedSeconds: number,
  terminal: boolean,
  effectiveCps: number,
  product: ProductId,
): Promise<CompletedGenerationCharge> {
  const plan = generationChargePlan(billingEpoch, recordedWatermark, reportedSeconds, terminal);
  let charge = 0;
  for (const second of plan.charges) {
    const secondCharge = second.delta_secs * effectiveCps;
    await chargeUser(handle, cfg, userId, secondCharge, second.delta_secs, billingEpoch, second.charge_id, product);
    charge += secondCharge;
  }
  return { watermark: plan.watermark, charge };
}

/** `ChargeSplit` (`proxy.rs:1940-1962`). */
interface ChargeSplit {
  bonus: number;
  credit: number;
}

/** `ChargeSplit::bonus_first` (`proxy.rs:1946-1953`). */
function bonusFirstSplit(bonusBalance: number, amount: number): ChargeSplit {
  const bonus = Math.min(Math.max(bonusBalance, 0), amount);
  return { bonus, credit: amount - bonus };
}

/** `charge_operation_id` (`proxy.rs:1965-1967`). */
export function chargeOperationId(userId: string, sessionId: string, chargeId: string): string {
  return `${userId}:${sessionId}:${chargeId}`;
}

/** `charge_ledger_ref` (`proxy.rs:1969-1971`). */
export function chargeLedgerRef(sessionId: string, chargeId: string): string {
  return `${sessionId}:${chargeId}`;
}

/** `stored_charge_operation` (`proxy.rs:1973-1979`). */
function storedChargeOperation(user: Document, operationId: string): Document | null {
  const operations: unknown = user['charge_operations'];
  if (!Array.isArray(operations)) return null;
  for (const entry of operations) {
    if (typeof entry !== 'object' || entry === null) continue;
    const operation = entry as Document;
    if (readString(operation, '_id') === operationId) return operation;
  }
  return null;
}

/**
 * `stored_charge_split` (`proxy.rs:1981-1996`).
 *
 * The split must be read from `charge_operations`, never recomputed: a replay of
 * an already-billed second recovers the persisted `bonus_debit`/`credit_debit`
 * (spec §11.21).
 */
function storedChargeSplit(user: Document, operationId: string): ChargeSplit {
  const operation = storedChargeOperation(user, operationId);
  if (operation === null) {
    throw new Error(`missing durable charge operation ${operationId}`);
  }
  const bonus = readNumber(operation, 'bonus_debit');
  const credit = readNumber(operation, 'credit_debit');
  if (bonus === null || credit === null) {
    throw new Error(`invalid durable charge operation ${operationId}`);
  }
  if (!Number.isFinite(bonus) || !Number.isFinite(credit) || bonus < 0 || credit < 0) {
    throw new Error(`invalid durable charge operation ${operationId}`);
  }
  return { bonus, credit };
}

/** `document_total_credits` (`proxy.rs:1998-2000`). */
function documentTotalCredits(user: Document): number {
  return (readNumber(user, 'credit_balance') ?? 0) + (readNumber(user, 'bonus_balance') ?? 0);
}

/**
 * `debit_decart_budget` (`services/billing.rs:2113-2168`).
 *
 * The platform wallet is a SINGLE shared ledger in the primary DB, not
 * per-product: there is exactly one Decart API key (one shared upstream
 * account), so the budget it tracks is a single global resource
 * (`services/billing.rs:39-42`).
 *
 * `platform_budget_enforced` = production OR `!allow_credits_adjust`
 * (`billing.rs:2107-2109`).
 *
 * NOTE: this mirrors `impl-payments`' `src/services/billing.ts` slice. It is
 * transcribed here so the streaming billing path stays self-contained; when
 * that module lands both call sites must be unified.
 */
const PLATFORM_WALLET_ID = 'platform';

async function debitDecartBudget(handle: Db, cfg: Config, seconds: number, chargeId: string): Promise<void> {
  if (!isProductionConfig(cfg) && cfg.allowCreditsAdjust) return;
  if (seconds <= 0) return;
  const cost = seconds * cfg.decartUsdPerSecond;
  if (cost <= 0) return;
  const wallet = handle.db.collection('platform_wallet');
  const filter: Document = {
    _id: PLATFORM_WALLET_ID,
    billed_charges: { $ne: chargeId },
    decart_budget_usd: { $gte: cost },
  };
  const update: Document = {
    $inc: { decart_budget_usd: -cost },
    $push: { billed_charges: chargeId },
    $set: { updated_at: new Date() },
  };
  let result = await wallet.updateOne(idFilter(filter), update);
  if (result.matchedCount === 0) {
    // Two concurrent first-time settles must not race into a duplicate-key 500.
    const seed: Document = {
      _id: PLATFORM_WALLET_ID,
      decart_budget_usd: 0.0,
      revenue_usd: 0.0,
      updated_at: new Date(),
    };
    await wallet.updateOne(idFilter({ _id: PLATFORM_WALLET_ID }), { $setOnInsert: seed }, { upsert: true });
    // A duplicate charge is a successful no-op, not budget exhaustion.
    const alreadyBilled = await wallet.countDocuments(idFilter({ _id: PLATFORM_WALLET_ID, billed_charges: chargeId }));
    if (alreadyBilled > 0) return;
    result = await wallet.updateOne(idFilter(filter), update);
    const stillUnbilled = await wallet.countDocuments(
      idFilter({ _id: PLATFORM_WALLET_ID, billed_charges: chargeId }),
    );
    if (result.matchedCount === 0 && stillUnbilled === 0) {
      throw new AppError(
        'payment_required',
        'platform Decart budget exhausted — top up Decart account / wait for new purchases',
      );
    }
  }
}

/**
 * `refund_user_charge` (`proxy.rs:2065-2152`).
 *
 * The balance restoration, idempotency marker and durable refund receipt are
 * one atomic update. The receipt lets a retry recreate a missing audit row
 * without applying the bonus/credit restoration a second time.
 */
async function refundUserCharge(
  userCollection: AnyCollection,
  userId: string,
  operationId: string,
  chargeId: string,
  split: ChargeSplit,
): Promise<number> {
  const now = new Date();
  const updated = await userCollection.findOneAndUpdate(
    idFilter({
      _id: userId,
      refunded_charges: { $ne: chargeId },
      'charge_operations._id': operationId,
    }),
    [
      {
        $set: {
          bonus_balance: { $add: [{ $ifNull: ['$bonus_balance', 0.0] }, split.bonus] },
          credit_balance: { $add: [{ $ifNull: ['$credit_balance', 0.0] }, split.credit] },
          refunded_charges: {
            $slice: [{ $concatArrays: [{ $ifNull: ['$refunded_charges', []] }, [chargeId]] }, -10_000],
          },
          charge_operations: {
            $map: {
              input: { $ifNull: ['$charge_operations', []] },
              as: 'operation',
              in: {
                $cond: [
                  { $eq: ['$$operation._id', operationId] },
                  {
                    $mergeObjects: [
                      '$$operation',
                      {
                        status: 'refunded',
                        refunded_at: now,
                        refund_balance_after: {
                          $add: [
                            { $ifNull: ['$credit_balance', 0] },
                            split.credit,
                            { $ifNull: ['$bonus_balance', 0] },
                            split.bonus,
                          ],
                        },
                      },
                    ],
                  },
                  '$$operation',
                ],
              },
            },
          },
          updated_at: now,
        },
      },
    ],
    { returnDocument: 'after' },
  );
  if (updated !== null) {
    return documentTotalCredits(updated);
  }
  // Another attempt may have committed the same compensation. Accept only a
  // real refund marker; an absent operation must never turn into a credit-only
  // fallback that changes the user's bonus/paid composition.
  const user = await userCollection.findOne(idFilter({ _id: userId }));
  if (user === null) {
    throw new Error('user disappeared during refund');
  }
  const refunded: unknown = user['refunded_charges'];
  const hasMarker =
    Array.isArray(refunded) && refunded.some((id: unknown) => id === chargeId);
  if (!hasMarker) {
    throw new Error(`durable charge operation ${operationId} was not refunded`);
  }
  const operation = storedChargeOperation(user, operationId);
  const stored = operation === null ? null : readNumber(operation, 'refund_balance_after');
  return stored ?? documentTotalCredits(user);
}

/** `insert_refund_ledger` (`proxy.rs:2023-2043`) — duplicate keys are success. */
async function insertRefundLedger(
  handle: Db,
  product: ProductId,
  entry: DocumentRow,
): Promise<void> {
  const collection = ledgerCollection(handle, product);
  try {
    await collection.insertOne(entry);
  } catch (err: unknown) {
    const text = errorText(err);
    if (!text.includes('E11000') && !text.includes('11000') && !text.includes('duplicate key')) {
      throw err instanceof Error ? err : new Error(text);
    }
  }
}

/**
 * `charge_user` (`proxy.rs:2162-2404`).
 *
 * Exactly-once debit: the charge id, balance guard and original bonus/credit
 * split are committed in the SAME atomic update, and the operation's
 * deterministic key makes its split available after a crash or a lost MongoDB
 * response. The refund marker is checked at the top **and** again just before
 * the wallet burn (spec §11.22), and a wallet storage error is NOT treated as
 * confirmed budget exhaustion (spec §11.23).
 */
export async function chargeUser(
  handle: Db,
  cfg: Config,
  userId: string,
  amount: number,
  deltaSecs: number,
  sessionId: string,
  chargeId: string,
  product: ProductId,
): Promise<void> {
  if (amount <= 0) return;
  const usersColl = usersCollection(handle, product);
  const operationId = chargeOperationId(userId, sessionId, chargeId);
  const ledgerRef = chargeLedgerRef(sessionId, chargeId);

  const alreadyRefunded = await usersColl.countDocuments(idFilter({ _id: userId, refunded_charges: chargeId }));
  if (alreadyRefunded > 0) {
    // A crash can leave the committed refund without its audit row. Repair only
    // that row: never debit or burn budget for this operation again. The repair
    // is best effort — Rust logs a warning and bails regardless
    // (`proxy.rs:2190-2204`).
    await repairRefundLedgerQuietly(handle, usersColl, userId, operationId, ledgerRef, product);
    throw new Error('platform_budget_exhausted: charge was already refunded');
  }

  const alreadyBilled = await usersColl.countDocuments(idFilter({ _id: userId, billed_charges: chargeId }));
  let split: ChargeSplit | null = null;
  if (alreadyBilled === 0) {
    const now = new Date();
    const bonusDebit: Document = { $min: [{ $ifNull: ['$bonus_balance', 0.0] }, amount] };
    const creditDebit: Document = { $subtract: [amount, bonusDebit] };
    const pipeline: Document[] = [
      {
        $set: {
          bonus_balance: { $max: [{ $subtract: [{ $ifNull: ['$bonus_balance', 0.0] }, amount] }, 0.0] },
          credit_balance: {
            $max: [{ $subtract: [{ $ifNull: ['$credit_balance', 0.0] }, creditDebit] }, 0.0],
          },
          billed_charges: {
            $slice: [{ $concatArrays: [{ $ifNull: ['$billed_charges', []] }, [chargeId]] }, -10_000],
          },
          charge_operations: {
            $slice: [
              {
                $concatArrays: [
                  { $ifNull: ['$charge_operations', []] },
                  [
                    {
                      _id: operationId,
                      charge_id: chargeId,
                      session_id: sessionId,
                      status: 'debited',
                      amount,
                      bonus_debit: bonusDebit,
                      credit_debit: creditDebit,
                      created_at: now,
                    },
                  ],
                ],
              },
              -10_000,
            ],
          },
          updated_at: now,
        },
      },
    ];
    const before = await usersColl.findOneAndUpdate(
      idFilter({
        _id: userId,
        billed_charges: { $ne: chargeId },
        'charge_operations._id': { $ne: operationId },
        $expr: {
          $gte: [
            { $add: [{ $ifNull: ['$credit_balance', 0] }, { $ifNull: ['$bonus_balance', 0] }] },
            amount,
          ],
        },
      }),
      pipeline,
      { returnDocument: 'before' },
    );
    if (before !== null) {
      split = bonusFirstSplit(readNumber(before, 'bonus_balance') ?? 0, amount);
    } else {
      const marker = await usersColl.countDocuments(idFilter({ _id: userId, billed_charges: chargeId }));
      if (marker === 0) {
        throw new Error('insufficient_credits');
      }
    }
  }

  if (split === null) {
    const user = await usersColl.findOne(idFilter({ _id: userId }));
    if (user === null) {
      throw new Error('user disappeared before budget debit');
    }
    split = storedChargeSplit(user, operationId);
  }

  // Close the retry window between the initial marker check and wallet burn.
  const refundedAgain = await usersColl.countDocuments(idFilter({ _id: userId, refunded_charges: chargeId }));
  if (refundedAgain > 0) {
    await repairRefundLedgerQuietly(handle, usersColl, userId, operationId, ledgerRef, product);
    throw new Error('platform_budget_exhausted: charge was already refunded');
  }

  // The platform budget uses the SAME deterministic charge id, so a crash after
  // the user debit but before/after the wallet burn is replay-safe.
  try {
    await debitDecartBudget(handle, cfg, deltaSecs, chargeId);
  } catch (err: unknown) {
    if (!isConfirmedPlatformBudgetExhaustion(err)) {
      // Storage/IO outcomes are uncertain: keep the durable user debit so the
      // next tick can replay the SAME wallet charge id. Refunding here would
      // both mislabel the failure and make a successful wallet retry impossible.
      warn(`platform wallet storage failed; charge remains retryable: ${errorText(err)}`);
      throw new Error(`platform_budget_error: ${errorText(err)}`);
    }
    // Only a confirmed insufficient-wallet result is compensated as budget
    // exhaustion. Restore the exact bonus-first split persisted by the debit.
    let refundComplete = false;
    for (let attempt = 0; attempt < 3 && !refundComplete; attempt += 1) {
      try {
        const balanceAfter = await refundUserCharge(usersColl, userId, operationId, chargeId, split);
        await insertRefundLedger(handle, product, {
          _id: `${operationId}:refund`,
          user_id: userId,
          delta: split.bonus + split.credit,
          balance_after: balanceAfter,
          kind: 'refund',
          ref_id: ledgerRef,
          note: 'decart budget failure: original bonus/credit split restored',
          created_at: new Date(),
        });
        refundComplete = true;
      } catch (refundError: unknown) {
        warn(`billing refund attempt ${attempt} failed: ${errorText(refundError)}`);
      }
      if (!refundComplete && attempt < 2) {
        await sleep(50 * 2 ** attempt);
      }
    }
    if (!refundComplete) {
      error('billing refund/audit FAILED after retries — durable operation retained for retry');
    }
    throw new Error(`platform_budget_exhausted: ${errorText(err)}`);
  }

  const balanceAfter = documentTotalCredits(
    (await usersColl.findOne(idFilter({ _id: userId }))) ?? {},
  );
  const entry: DocumentRow = {
    _id: newId(),
    user_id: userId,
    delta: -amount,
    balance_after: balanceAfter,
    kind: 'usage',
    // Deterministic id: the unique (ref_id, kind) index deduplicates audit rows,
    // while billed_charges above is authoritative for the debit.
    ref_id: ledgerRef,
    note: 'decart generation_tick',
    created_at: new Date(),
  };
  try {
    await ledgerCollection(handle, product).insertOne(entry);
  } catch (err: unknown) {
    const text = errorText(err);
    if (!text.includes('E11000')) {
      error(`ledger insert failed after debit: ${text}`);
    }
  }
}

/**
 * `write_stored_refund_ledger` (`proxy.rs:2045-2063`).
 * Rebuilds a missing audit row from the durable operation without re-applying
 * the balance change.
 */
/**
 * `write_stored_refund_ledger` wrapped the way the Rust caller uses it: a failed
 * audit repair is a warning, never a reason to skip the bail
 * (`proxy.rs:2192-2204`, `:2303-2316`).
 */
async function repairRefundLedgerQuietly(
  handle: Db,
  usersColl: AnyCollection,
  userId: string,
  operationId: string,
  ledgerRef: string,
  product: ProductId,
): Promise<void> {
  try {
    await repairRefundLedger(handle, usersColl, userId, operationId, ledgerRef, product);
  } catch (err: unknown) {
    warn(`refund ledger repair failed: ${errorText(err)}`);
  }
}

async function repairRefundLedger(
  handle: Db,
  usersColl: AnyCollection,
  userId: string,
  operationId: string,
  ledgerRef: string,
  product: ProductId,
): Promise<void> {
  const user = await usersColl.findOne(idFilter({ _id: userId }));
  if (user === null) {
    warn('user disappeared before refund audit');
    return;
  }
  const split = storedChargeSplit(user, operationId);
  const operation = storedChargeOperation(user, operationId);
  const stored = operation === null ? null : readNumber(operation, 'refund_balance_after');
  const balanceAfter = stored ?? documentTotalCredits(user);
  await insertRefundLedger(handle, product, {
    _id: `${operationId}:refund`,
    user_id: userId,
    delta: split.bonus + split.credit,
    balance_after: balanceAfter,
    kind: 'refund',
    ref_id: ledgerRef,
    note: 'decart budget failure: original bonus/credit split restored',
    created_at: new Date(),
  });
}

/**
 * `is_confirmed_platform_budget_exhaustion` (`proxy.rs:2154-2159`).
 * `debit_decart_budget` uses PaymentRequired only after its atomic wallet
 * update and idempotency checks prove insufficient funds; Mongo/IO failures
 * remain retryable storage errors and must not inherit that terminal label.
 */
function isConfirmedPlatformBudgetExhaustion(err: unknown): boolean {
  return err instanceof AppError && err.code === 'payment_required';
}

// ── body helpers ──────────────────────────────────────────────────────────

/**
 * Every request body field on this surface is `Option<String>` in Rust, so an
 * absent field and a field of the wrong type both read as `None` here rather
 * than failing the whole body. `chars().take(n)` caps are UTF-16-safe via the
 * spread (`[...string].length` counts code points — spec §14 hazard 11).
 */
function optionalBodyString(body: unknown, key: string): string | null {
  if (typeof body !== 'object' || body === null) return null;
  const value = (body as Record<string, unknown>)[key];
  return typeof value === 'string' ? value : null;
}

/** `chars().take(n)` — code points, not UTF-16 code units (spec §14 hazard 11). */
function takeChars(value: string, limit: number): string {
  return Array.from(value).slice(0, limit).join('');
}

/** `User::hd_entitled` (`models/user.rs:97-105`). */
function hdEntitled(user: Document): boolean {
  const tier = readString(user, 'tier') ?? '';
  if (HD_TIERS.includes(tier)) return true;
  const plan = readString(user, 'plan');
  return plan !== null && HD_TIERS.includes(plan);
}

const HD_TIERS: readonly string[] = ['starter', 'pro', 'mid', 'creator', 'premium', 'elite'];

/** `User::total_credits` (`models/user.rs:90-92`). */
function totalCredits(user: Document): number {
  return (readNumber(user, 'credit_balance') ?? 0) + (readNumber(user, 'bonus_balance') ?? 0);
}

/**
 * `chrono::Utc::now().to_rfc3339()`.
 *
 * chrono emits the `+00:00` offset (not `Z`) with up to nine fractional
 * digits; JS only has millisecond precision, so the fraction is always three
 * digits here. The value is still a valid RFC3339 instant and parses
 * identically in every client.
 */
function rfc3339(date: Date): string {
  return date.toISOString().replace('Z', '+00:00');
}

// ── POST /streaming/session-start ─────────────────────────────────────────

/**
 * `session_start` (`streaming.rs:980-1107`).
 *
 * Handler order, with the exact failure each step can produce:
 *   1. product from headers/query             (`streaming.rs:987`)
 *   2. `require_user` → 401                   (`:988`)
 *   3. operator kill switch → 503 hand-rolled (`:991-996`)
 *   4. rate limit 10/60 per IP → 429          (`:999-1001`)
 *   5. user lookup → 404 "user"               (`:1003-1006`)
 *   6. credential mint + 300 s expiry          (`:1014-1017`)
 *   7. model validation → 400 "unknown model" (`:1020-1022`)
 *   8. HD entitlement → 403                    (`:1026-1030`)
 *   9. credit gate → 402 insufficient credits  (`:1031-1033`)
 *  10. insert `I` or re-key it                 (`:1034-1087`)
 *
 * No user-slot claim happens here: the REST row is an intent marker, and the
 * real concurrency slot is claimed by the realtime WS proxy on connect
 * (`streaming.rs:1007-1012`, spec §11.1).
 */
export async function sessionStart(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const product = productOf(request);
  const auth = await authenticatedUser(request, app);
  // Reject cheap request-level failures before issuing a credential or
  // creating/revalidating any session intent.
  if (streamingDisabledByOperator()) {
    return jsonOk(STREAMING_UNAVAILABLE_BODY, 503);
  }
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'session-start', 10, 60)) {
    throw rateLimited('too many session starts');
  }
  const user = await usersCollection(app.db, product).findOne(idFilter({ _id: auth.user_id }));
  if (user === null) throw notFound('user');

  const reconnectIntentRaw = optionalBodyString(request.body, 'session_id');
  const reconnectIntent = reconnectIntentRaw === null ? null : takeChars(reconnectIntentRaw, 128);
  const sid = reconnectIntent ?? newId();
  const handshakeToken = `${newId()}${newId()}`;
  const handshakeTokenHash = hashToken(handshakeToken);
  const handshakeExpiresAt = new Date(Date.now() + 300_000);

  const modelRaw = optionalBodyString(request.body, 'model') ?? app.config.decartDefaultModel;
  const model = takeChars(modelRaw.trim(), 64);
  if (model === '' || !resolveModel(app.config, model).ok) {
    throw badRequest('unknown model');
  }
  const characterIdRaw = optionalBodyString(request.body, 'character_id') ?? '';
  const characterId = takeChars(characterIdRaw, 64);
  let tier = optionalBodyString(request.body, 'tier') ?? 'standard';
  tier = tier === 'hd' || tier === 'standard' ? tier : 'standard';
  if (tier === 'hd' && !hdEntitled(user)) {
    throw forbidden('HD tier requires an eligible paid plan');
  }
  if (!admissionCreditsSufficient(totalCredits(user), app.config, tier)) {
    throw insufficientCredits();
  }

  const sessions = sessionsCollection(app.db, product);
  const sessionDoc: DocumentRow = {
    _id: sid,
    user_id: auth.user_id,
    model,
    character_id: characterId,
    tier,
    status: 'live',
    product: productAsStr(product),
    instance_id: instanceId,
    handshake_token_hash: handshakeTokenHash,
    handshake_expires_at: handshakeExpiresAt,
    started_at: new Date(),
    last_activity_at: new Date(),
    credits_burned: new Double(0),
  };
  if (reconnectIntent !== null) {
    const filter: Document = {
      _id: sid,
      user_id: auth.user_id,
      status: 'live',
      model,
      tier,
    };
    const update: Document = {
      $set: {
        handshake_token_hash: handshakeTokenHash,
        handshake_expires_at: handshakeExpiresAt,
        last_activity_at: new Date(),
      },
      $unset: { handshake_consumed_at: true },
    };
    const matched = await sessions.updateOne(idFilter(filter), update);
    if (matched.matchedCount === 0) {
      throw badRequest('unknown or mismatched session intent');
    }
  } else {
    await sessions.insertOne(sessionDoc);
  }

  const base = app.config.publicBaseUrl.replace(/\/+$/, '');
  const ws = base.startsWith('https://')
    ? base.replace('https://', 'wss://')
    : base.startsWith('http://')
      ? base.replace('http://', 'ws://')
      : `ws://${base}`;
  const total = totalCredits(user);
  return jsonOk({
    session_id: sid,
    model,
    realtime_url: `${ws}/api/v1/realtime`,
    realtime_base_url: `${ws}/api/v1/realtime`,
    api_key: handshakeToken,
    handshake_expires_at: rfc3339(handshakeExpiresAt),
    credits: { total, remaining: total },
    credits_per_second: app.config.creditsPerSecond,
    product: productAsStr(product),
  });
}

// ── POST /streaming/end ───────────────────────────────────────────────────

/** `EndBody` (`streaming.rs:1109-1113`). */
interface EndBody {
  readonly session_id: string | null;
  readonly reason: string | null;
}

/**
 * `session_end` (`streaming.rs:1115-1196`).
 *
 * I is the REST intent id exposed to clients; W is the internal WS row. Ending
 * I must select every W linked to it (including reconnects), not merely send a
 * close to the nonexistent registry key I.
 *
 * Per matched row the transition is skipped entirely when the row is already
 * `ended` (an ended row is never re-released), and the proxy wake happens
 * **unconditionally** for WS rows or whenever a `session_id` was supplied —
 * including when the user-side barrier write failed (`streaming.rs:1184-1193`).
 */
export async function sessionEnd(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const product = productOf(request);
  const auth = await authenticatedUser(request, app);
  const body = readEndBody(request.body);
  const filter: Document =
    body.session_id === null
      ? // End BOTH the REST intent row ("live") and any WS-created rows
        // ("connecting"/"generating") — the full lifecycle must be closable.
        { user_id: auth.user_id, status: { $in: ['live', 'connecting', 'generating'] } }
      : { user_id: auth.user_id, $or: [{ _id: body.session_id }, { intent_id: body.session_id }] };
  const sessions = sessionsCollection(app.db, product);
  // The transition computes ownership from its actual pre-image, so a WS commit
  // between this cursor and the update cannot be missed.
  const cursor = sessions.find(idFilter(filter), { projection: { _id: 1, status: 1 } });
  for await (const row of cursor) {
    const id = readString(row, '_id');
    const status = readString(row, 'status');
    if (id === null || status === null) continue;
    const isWs = status === 'connecting' || status === 'generating';
    // Rust binds `outcome` and only propagates it after the wake; the value
    // itself is unused here, so the error is carried explicitly.
    let failure: unknown = null;
    if (status === 'ended') {
      // Never re-release a row that is already ended — only the first
      // transition winner owns the slot release. An ended direct-W request
      // still re-signals its registry entry to finish an earlier stop
      // (`streaming.rs:1168-1173`).
    } else {
      try {
        await endSessionRowAndRelease(app.db, product, auth.user_id, id, status, body.reason ?? 'client');
      } catch (err: unknown) {
        failure = err;
      }
    }
    // Once the durable transition has been attempted, always wake the proxy,
    // including when the user-side stop barrier write failed. The watch channel
    // interrupts a stalled upstream dial/read; returning an error without this
    // signal would strand the old upstream indefinitely.
    if (sessionCloser !== null && (isWs || body.session_id !== null)) {
      // Rust wakes the proxy BEFORE propagating the outcome
      // (`streaming.rs:1188-1193`), and its close is bounded at 250 ms, so the
      // await cannot hold the response open against a stalled peer.
      await sessionCloser.closeSession(id);
    }
    // `outcome?` is propagated only after the wake above (streaming.rs:1193).
    if (failure !== null) throw failure instanceof Error ? failure : new Error(errorText(failure));
  }
  return jsonOk({ ok: true });
}

function readEndBody(body: unknown): EndBody {
  const reason = optionalBodyString(body, 'reason');
  const sessionId = optionalBodyString(body, 'session_id');
  return {
    session_id: sessionId === null ? null : takeChars(sessionId, 128),
    reason: reason === null ? null : takeChars(reason, 256),
  };
}

// ── GET /streaming/background-presets ─────────────────────────────────────

/** `BACKGROUND_PRESETS` (`streaming.rs:1198-1205`). */
const BACKGROUND_PRESETS: readonly (readonly [string, string, string])[] = [
  ['none', 'None', ''],
  ['studio', 'Studio', 'clean studio backdrop'],
  ['cyber', 'Cyber City', 'neon cyberpunk city night'],
  ['forest', 'Forest', 'misty forest morning'],
  ['city', 'City', 'modern city skyline at dusk'],
  ['ocean', 'Ocean', 'calm ocean horizon with soft light'],
];

/**
 * `background_presets` (`streaming.rs:1207-1220`).
 *
 * **Unauthenticated by design** (`streaming.rs:1208`) — the pre-login dashboard
 * banner depends on it (spec §11.38). `premium` is always `false`; `product` is
 * echoed but has no effect on the payload.
 */
export function backgroundPresets(request: HandlerRequest): Promise<HttpResponse> {
  const product = productOf(request);
  const presets = BACKGROUND_PRESETS.map(([id, name, prompt]) => ({
    id,
    name,
    prompt,
    premium: false,
  }));
  return Promise.resolve(jsonOk({ presets, product: productAsStr(product) }));
}

// ── POST /streaming/background-select ─────────────────────────────────────

/**
 * `save_background_selection` (`streaming.rs:1228-1269`).
 *
 * Concurrent first selections can both miss the upsert lookup; the loser then
 * gets E11000 from the unique user_id index. Retry **without** upsert so it
 * updates the winner instead of surfacing a spurious 500 — the attempts
 * alternate `upsert` on even attempts (`attempt % 2 == 0`), exactly 4 tries
 * (spec §11.39).
 */
async function saveBackgroundSelection(
  handle: Db,
  product: ProductId,
  userId: string,
  presetId: string,
  prompt: string,
): Promise<void> {
  const collection = product === 'secondary' ? handle.dbSecondary.collection('background_selections') : handle.db.collection('background_selections');
  const filter: Document = { user_id: userId };
  const update: Document = {
    $set: {
      user_id: userId,
      preset_id: presetId,
      prompt,
      product: productAsStr(product),
      selected_at: new Date(),
    },
  };
  for (let attempt = 0; attempt < 4; attempt += 1) {
    const upsert = attempt % 2 === 0;
    let result;
    try {
      result = await collection.updateOne(idFilter(filter), update, { upsert });
    } catch (err: unknown) {
      const text = errorText(err);
      if (text.includes('E11000') || text.includes('duplicate key')) continue;
      throw fromMongoError(err, (detail) => {
        error(detail);
      });
    }
    if (!upsert && result.matchedCount === 0) continue;
    return;
  }
  throw conflict('background selection changed concurrently; retry');
}

/**
 * `background_select` (`streaming.rs:1271-1320`).
 *
 * Persist the active background on the session-less profile so the client can
 * reconcile after reconnect (and for audit). The unique user_id index is
 * authoritative; a lost upsert race is retried as a plain update.
 */
export async function backgroundSelect(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const product = productOf(request);
  const auth = await authenticatedUser(request, app);
  const presetId = (optionalBodyString(request.body, 'preset_id') ?? '').trim();
  if (takeChars(presetId, 64).length !== presetId.length || !BACKGROUND_PRESETS.some(([id]) => id === presetId)) {
    throw badRequest('unknown preset_id');
  }
  const promptRaw = optionalBodyString(request.body, 'prompt');
  const trimmedPrompt = promptRaw === null ? null : promptRaw.trim();
  const fallbackPrompt = BACKGROUND_PRESETS.find(([id]) => id === presetId)?.[2] ?? null;
  const prompt = trimmedPrompt !== null && trimmedPrompt !== '' ? trimmedPrompt : (fallbackPrompt ?? '');
  if (takeChars(prompt, 4000).length !== prompt.length) {
    throw badRequest('prompt too long (max 4000 chars)');
  }
  await saveBackgroundSelection(app.db, product, auth.user_id, presetId, prompt);
  return jsonOk({
    ok: true,
    preset_id: presetId,
    prompt,
    product: productAsStr(product),
  });
}

// ── Fastify adapters ──────────────────────────────────────────────────────

/**
 * `configure` (`streaming.rs:16-21`) — the module's routes, in the Rust
 * registration order.
 *
 * | Method | Path | Auth | Rate limit |
 * |---|---|---|---|
 * | POST | `/streaming/session-start` | user | `session-start` 10/60 per IP |
 * | POST | `/streaming/end` | user | none |
 * | GET  | `/streaming/background-presets` | **none** | none |
 * | POST | `/streaming/background-select` | user | none |
 *
 * `parseBody: 'json'` reproduces actix's `web::Json` extractor: a malformed body
 * is rejected before the handler runs, exactly like serde's message.
 */
/** The route list, in Rust registration order (the `RouteModule` shape). */
export const routes: readonly RouteDefinition[] = [
    { method: 'POST', path: '/streaming/session-start', handler: sessionStart, parseBody: 'json' },
    { method: 'POST', path: '/streaming/end', handler: sessionEnd, parseBody: 'json' },
    // Unauthenticated by design: the pre-login dashboard banner depends on it.
    { method: 'GET', path: '/streaming/background-presets', handler: backgroundPresets },
    { method: 'POST', path: '/streaming/background-select', handler: backgroundSelect, parseBody: 'json' },
];

/** `configure` as a `RouteModule`, the shape `src/app.ts`'s registry consumes. */
export const streamingRoutes: RouteModule = { routes };
