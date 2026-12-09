/**
 * Unit tests for the Decart realtime proxy and the balance push socket.
 *
 * Ports the pure-logic halves of `backend/src/realtime/proxy.rs`'s two
 * `#[cfg(test)] mod` blocks and the handshake gates the realtime integration
 * tests pin down:
 *
 *   - `byte_budget_rejects_overfill_and_recovers_after_receive` (`:2493`)
 *   - `byte_budget_never_accepts_an_oversized_single_frame` (`:2505`)
 *   - the `generation_charge_plan` arithmetic behind
 *     `tick_telemetry_failure_replays_seconds_instead_of_cumulative_overcharge`
 *     (`:2647`), `generation_ended_replays_orphaned_tick_and_final_charges_exactly_once`
 *     (`:2681`), `reconnect_recovers_watermark_without_changing_charge_or_ledger_identity`
 *     (`:2715`) and `fractional_ticks_do_not_create_overlapping_retry_ranges` (`:2754`)
 *   - `livekit_subprotocol_carries_credential_without_negotiating_the_secret` (`:2945`)
 *   - the ping/pong/silence ladder invariants (`:3141`, `:3175`, `:3218`)
 *   - the `decart_033_*` validation-ack and correlator tests (`:3235`, `:3267`)
 *   - `balance_ws.rs`'s silence/rejection boundaries
 *
 * The mongo-backed tests (`tests/auth_realtime_remediations.rs`,
 * `tests/rtc_proxy_defects.rs`, …) need a live server and are covered by the
 * integration suite; what is asserted here is every pure decision the relay
 * makes, with no network and no Mongo.
 */

import { beforeEach, describe, expect, test } from 'bun:test';
import { sign } from 'jsonwebtoken';

import type { Document } from 'bson';
import { Double } from 'mongodb';
import type { Db } from '../src/lib/db.js';
import type { DocumentRow } from '../src/lib/document.js';

import { issuePairFor } from '../src/auth/jwt.js';
import {
  charCount,
  nonfatalValidationEvent,
  parseLivekitProtocols,
  PromptAckCorrelator,
  ProxyTasks,
  SignalingChannel,
  byteLength,
  realtimeWs,
  StopChannel,
  truncateCloseReason,
  type ClientFrame,
  type RealtimeDeps,
  type UpstreamMessage,
  type UpstreamSocket,
  type RealtimeHandshakeRequest,
  type RealtimeSocket,
} from '../src/realtime/proxy.js';
import { balanceWs, resetBalanceSlotsForTests } from '../src/realtime/balance-ws.js';
import { generationChargePlan } from '../src/routes/streaming.js';
import { configRevision } from '../src/lib/config.js';
import { defaultConfig, type Config } from '../src/lib/config.js';
import { resetRateLimiterForTests } from '../src/lib/ratelimit.js';
import { headerReader } from '../src/lib/net.js';
import { resetProductForTests } from '../src/lib/product.js';

function testConfig(overrides: Partial<Config> = {}): Config {
  return defaultConfig(overrides);
}

// The limiter and the product slot are process-wide, so every test starts clean.
beforeEach(() => {
  resetRateLimiterForTests();
  resetProductForTests();
  resetBalanceSlotsForTests();
});

// ── ByteBudget (`proxy.rs:2493`, `:2505`) ──────────────────────────────────

describe('fn ByteBudget', () => {
  test('rejects overfill and recovers after receive', async () => {
    const channel = new SignalingChannel(8, 10);
    expect(channel.trySend('12345')).toBe(true);
    expect(channel.trySend('67890')).toBe(true);
    expect(channel.trySend('x')).toBe(false);
    expect(await channel.recv()).toBe('12345');
    expect(await channel.recv()).toBe('67890');
    expect(channel.trySend('ok')).toBe(true);
  });

  test('never accepts an oversized single frame', () => {
    const channel = new SignalingChannel(8, 4);
    expect(channel.trySend('12345')).toBe(false);
  });

  test('a send that waits for room commits once the receiver drains', async () => {
    const channel = new SignalingChannel(1, 8);
    expect(await channel.send('1234')).toBe(true);
    // The reservation is held while the sender waits for queue room.
    const pending = channel.send('5678');
    expect(channel.budget.usedBytes).toBe(8);
    expect(await channel.recv()).toBe('1234');
    expect(await pending).toBe(true);
    expect(channel.budget.usedBytes).toBe(4);
    expect(await channel.recv()).toBe('5678');
    expect(channel.budget.usedBytes).toBe(0);
  });

  test('a send that cannot reserve refunds its bytes immediately', async () => {
    const channel = new SignalingChannel(4, 4);
    expect(await channel.send('1234')).toBe(true);
    expect(channel.budget.usedBytes).toBe(4);
    expect(await channel.send('5678')).toBe(false);
    expect(channel.budget.usedBytes).toBe(4);
  });

  test('a disposed channel releases every waiter', async () => {
    const channel = new SignalingChannel(2, 64);
    const pending = channel.recv();
    channel.dispose();
    expect(await pending).toBeNull();
    expect(channel.trySend('x')).toBe(false);
  });
});

// ── nonfatal_validation_event (`proxy.rs:244-264`) ─────────────────────────

describe('fn nonfatal_validation_event', () => {
  test('answers on the ack channel the pinned SDK understands', () => {
    expect(nonfatalValidationEvent(null, null, 'invalid_json')).toEqual({
      type: 'validation_ack',
      success: false,
      error: 'invalid_json',
    });
    expect(nonfatalValidationEvent('prompt', 'a cat', 'prompt_too_long')).toEqual({
      type: 'prompt_ack',
      success: false,
      error: 'prompt_too_long',
      prompt: 'a cat',
    });
    expect(nonfatalValidationEvent('set_image', null, 'frame_too_large')).toEqual({
      type: 'set_image_ack',
      success: false,
      error: 'frame_too_large',
    });
  });

  test('an unknown type is a nonfatal validation_ack, never a type:error', () => {
    // `answer` is deliberately NOT in the allowlist (`proxy.rs:1444-1457`).
    expect(nonfatalValidationEvent('answer', null, 'unknown_message_type')).toEqual({
      type: 'validation_ack',
      success: false,
      error: 'unknown_message_type',
    });
  });

  test('a set_image validation error never carries the prompt', () => {
    expect(Object.keys(nonfatalValidationEvent('set_image', 'ignored', 'x'))).toEqual([
      'type',
      'success',
      'error',
    ]);
  });
});

// ── PromptAckCorrelator (`proxy.rs:190-242`, `:3267`) ──────────────────────

describe('fn PromptAckCorrelator', () => {
  test('injects the prompt the SDK is waiting for', () => {
    const correlator = new PromptAckCorrelator();
    expect(correlator.track('a cat')).toBe(true);
    const ack: Record<string, unknown> = { type: 'prompt_ack', success: true };
    expect(correlator.correlate(ack)).toBe(true);
    expect(ack).toEqual({ type: 'prompt_ack', success: true, prompt: 'a cat' });
    expect(correlator.pendingCount).toBe(0);
  });

  test('a supplied prompt consumes the correlated entry', () => {
    const correlator = new PromptAckCorrelator();
    correlator.track('first');
    correlator.track('second');
    const ack: Record<string, unknown> = { type: 'prompt_ack', success: true, prompt: 'first' };
    expect(correlator.correlate(ack)).toBe(false);
    expect(correlator.pendingCount).toBe(1);
    const next: Record<string, unknown> = { type: 'prompt_ack', success: true };
    expect(correlator.correlate(next)).toBe(true);
    expect(next['prompt']).toBe('second');
  });

  test('only prompt_ack events are rewritten', () => {
    const correlator = new PromptAckCorrelator();
    correlator.track('a cat');
    const other: Record<string, unknown> = { type: 'set_image_ack', success: true };
    expect(correlator.correlate(other)).toBe(false);
    expect(correlator.pendingCount).toBe(1);
  });

  test('the deque is bounded at 256 pending prompts', () => {
    const correlator = new PromptAckCorrelator();
    for (let index = 0; index < 256; index += 1) {
      expect(correlator.track(`prompt-${index}`)).toBe(true);
    }
    expect(correlator.track('one too many')).toBe(false);
  });

  test('an uncorrelated empty ack is left alone', () => {
    const correlator = new PromptAckCorrelator();
    const ack: Record<string, unknown> = { type: 'prompt_ack', success: true };
    expect(correlator.correlate(ack)).toBe(false);
    expect(ack['prompt']).toBeUndefined();
  });
});

// ── generation_charge_plan (`proxy.rs:1860-1895`, `:2647`, `:2754`) ───────

describe('fn generation_charge_plan', () => {
  test('a tick bills whole seconds only', () => {
    const plan = generationChargePlan('epoch-1', 0, 10.5, false);
    expect(plan.watermark).toBe(10);
    expect(plan.charges).toHaveLength(10);
    expect(plan.charges[9]?.charge_id).toBe('epoch-1:second:10');
  });

  test('generation_ended bills the exact fractional tail', () => {
    const plan = generationChargePlan('epoch-1', 10, 10.5, true);
    expect(plan.watermark).toBe(10.5);
    expect(plan.charges).toEqual([{ charge_id: 'epoch-1:second:10.5', delta_secs: 0.5 }]);
  });

  test('a repeated generation_ended reproduces the same charge id', () => {
    const first = generationChargePlan('epoch-1', 10, 10.5, true);
    const replay = generationChargePlan('epoch-1', 10, 10.5, true);
    expect(replay.charges).toEqual(first.charges);
  });

  test('tick and final share the full-second ids', () => {
    const tick = generationChargePlan('epoch-1', 0, 3, false);
    const final = generationChargePlan('epoch-1', 0, 3, true);
    expect(final.charges.map((charge) => charge.charge_id)).toEqual(
      tick.charges.map((charge) => charge.charge_id),
    );
  });

  test('a fractional tick does not replace the attempted tail', () => {
    // Charging 10.5 then 11 must not replace the already-attempted [10, 10.5].
    const first = generationChargePlan('epoch-1', 10, 10.5, false);
    expect(first.charges).toEqual([]);
    // A later tick to 11 re-bills [10, 11) once, never [10, 10.5) twice.
    const second = generationChargePlan('epoch-1', 10, 11, false);
    expect(second.charges).toEqual([{ charge_id: 'epoch-1:second:11', delta_secs: 1 }]);
  });

  test('non-finite inputs produce no charges and echo the watermark', () => {
    expect(generationChargePlan('epoch-1', Number.NaN, 5, true).charges).toEqual([]);
    expect(generationChargePlan('epoch-1', 2, Number.POSITIVE_INFINITY, true)).toEqual({
      watermark: 2,
      charges: [],
    });
    expect(generationChargePlan('epoch-1', Number.NEGATIVE_INFINITY, Number.NaN, false).watermark).toBe(
      Number.NEGATIVE_INFINITY,
    );
  });

  test('a negative watermark is clamped to zero', () => {
    expect(generationChargePlan('epoch-1', -5, 0, false)).toEqual({ watermark: 0, charges: [] });
    expect(generationChargePlan('epoch-1', -5, 2, false).charges).toHaveLength(2);
  });

  test('a non-advancing tick bills nothing', () => {
    expect(generationChargePlan('epoch-1', 4, 4, true).charges).toEqual([]);
  });
});

// ── parse_livekit_protocols (`proxy.rs:415-459`, `:2945`) ─────────────────

describe('fn parse_livekit_protocols', () => {
  test('the credential is carried, the marker is negotiated', () => {
    const parsed = parseLivekitProtocols('livekit, livemorph-auth.secret-token');
    expect(parsed.ok).toBe(true);
    if (!parsed.ok) return;
    expect(parsed.value.credential).toBe('secret-token');
    expect(parsed.value.negotiate).toBe('livekit');
  });

  test('api_key. and bearer. forms are the SDK compatibility paths', () => {
    for (const header of ['api_key.secret-token', 'bearer.secret-token']) {
      const parsed = parseLivekitProtocols(header);
      expect(parsed.ok).toBe(true);
      if (!parsed.ok) return;
      expect(parsed.value.credential).toBe('secret-token');
    }
  });

  test('livemorph.realtime marks without a credential', () => {
    const parsed = parseLivekitProtocols('livemorph.realtime');
    expect(parsed.ok).toBe(true);
    if (!parsed.ok) return;
    expect(parsed.value.credential).toBeNull();
    expect(parsed.value.negotiate).toBe('livemorph.realtime');
  });

  test('a raw credential with no marker is still accepted', () => {
    const parsed = parseLivekitProtocols('plain-credential');
    expect(parsed.ok).toBe(true);
    if (!parsed.ok) return;
    expect(parsed.value.credential).toBe('plain-credential');
  });

  test('an empty, oversized or non-printable credential is rejected', () => {
    expect(parseLivekitProtocols('livemorph-auth.').ok).toBe(false);
    expect(parseLivekitProtocols(`livemorph-auth.${'x'.repeat(513)}`).ok).toBe(false);
    expect(parseLivekitProtocols('livemorph-auth.€').ok).toBe(false);
    expect(parseLivekitProtocols(Array.from({ length: 512 }, () => 'x').join('')).ok).toBe(true);
  });

  test('two different credentials are ambiguous', () => {
    const parsed = parseLivekitProtocols('livemorph-auth.one, api_key.two');
    expect(parsed.ok).toBe(false);
    if (parsed.ok) return;
    expect(parsed.failure.status).toBe(400);
    expect(parsed.failure.message).toBe('ambiguous realtime subprotocol credentials');
  });

  test('the same credential twice is not ambiguous', () => {
    expect(parseLivekitProtocols('livemorph-auth.one, api_key.one').ok).toBe(true);
  });

  test('no header at all carries neither credential nor marker', () => {
    const parsed = parseLivekitProtocols(null);
    expect(parsed.ok).toBe(true);
    if (!parsed.ok) return;
    expect(parsed.value).toEqual({ credential: null, negotiate: null });
  });

  test('the negotiated marker is never the credential', () => {
    const parsed = parseLivekitProtocols('livekit, livemorph-auth.super-secret');
    expect(parsed.ok).toBe(true);
    if (!parsed.ok) return;
    expect(parsed.value.negotiate).toBe('livekit');
    expect(JSON.stringify(parsed.value.negotiate)).not.toContain('super-secret');
  });
});

// ── §14.11 length traps ───────────────────────────────────────────────────

describe('fn char_count / byte_length', () => {
  test('a prompt cap counts characters while a frame cap counts bytes', () => {
    const emoji = '\u{1F600}';
    expect(emoji.length).toBe(2);
    expect(charCount(emoji)).toBe(1);
    expect(byteLength(emoji)).toBe(4);
  });

  test('a 4000-char prompt is at the cap and a 4001-char prompt is over it', () => {
    expect(charCount('x'.repeat(4000))).toBe(4000);
    expect(charCount('x'.repeat(4001))).toBe(4001);
    expect(charCount('\u{1F600}'.repeat(4000))).toBe(4000);
    expect(byteLength('\u{1F600}'.repeat(4000))).toBe(16000);
  });
});

// ── §14.2 close-reason truncation ─────────────────────────────────────────

describe('fn truncate_close_reason', () => {
  test('a short reason is untouched', () => {
    expect(truncateCloseReason('session ended')).toBe('session ended');
  });

  test('a long reason is truncated to 123 UTF-8 bytes on a boundary', () => {
    const truncated = truncateCloseReason('x'.repeat(200));
    expect(byteLength(truncated)).toBe(123);
  });

  test('truncation never splits a multi-byte code point', () => {
    // 61 emoji = 244 bytes; the 123-byte cut must land between code points.
    const truncated = truncateCloseReason('\u{1F600}'.repeat(61));
    expect(byteLength(truncated)).toBe(120);
    expect(charCount(truncated)).toBe(30);
  });
});

// ── StopChannel (`tokio::sync::watch<bool>`) ──────────────────────────────

describe('type StopChannel', () => {
  test('an already-signalled channel resolves immediately', async () => {
    const stop = new StopChannel();
    stop.signal();
    await stop.wait();
    expect(stop.isStopped).toBe(true);
  });

  test('a dropped sender fails closed', async () => {
    const stop = new StopChannel();
    stop.releaseSender();
    stop.releaseSender();
    expect(stop.isStopped).toBe(true);
    await stop.wait();
  });

  test('one released sender keeps the channel open', () => {
    const stop = new StopChannel();
    stop.releaseSender();
    expect(stop.isStopped).toBe(false);
  });
});

// ── ProxyTasks (`proxy.rs:1019-1119`) ─────────────────────────────────────

describe('type ProxyTasks', () => {
  test('the registry is bounded at 1024 sessions', () => {
    const tasks = new ProxyTasks();
    for (let index = 0; index < 1024; index += 1) {
      expect(tasks.register(`s-${index}`, new FakeSocket(), new StopChannel())).toBe(true);
    }
    expect(tasks.register('one-too-many', new FakeSocket(), new StopChannel())).toBe(false);
    expect(tasks.size).toBe(1024);
  });

  test('unregister releases the stop sender without signalling', () => {
    const tasks = new ProxyTasks();
    const stop = new StopChannel();
    expect(tasks.register('s-1', new FakeSocket(), stop)).toBe(true);
    tasks.unregister('s-1');
    expect(tasks.isRegistered('s-1')).toBe(false);
    // The task's own sender keeps the channel open (`proxy.rs:959`): the
    // registry dropping its clone must never be read as a stop request.
    expect(stop.isStopped).toBe(false);
    stop.releaseSender();
    expect(stop.isStopped).toBe(true);
  });

  test('register_stop_only registers the cancellation half', async () => {
    const tasks = new ProxyTasks();
    const stop = new StopChannel();
    tasks.registerStopOnly('loopback', stop);
    expect(tasks.isRegistered('loopback')).toBe(true);
    await tasks.closeSession('loopback');
    expect(stop.isStopped).toBe(true);
    expect(tasks.isRegistered('loopback')).toBe(false);
  });
});

// ── Minimal Mongo emulator for the handshake path ──────────────────────────
//
// Only the operators the *handshake and relay* use are modelled: `$ne`, `$in`,
// `$exists`, `$gte`, `$lt`, `$expr` (with `$and`/`$lt`/`$eq`/`$gte`/`$size`/
// `$ifNull`/`$add`) for filters and `$set`/`$inc`/`$unset` plus
// `$max`/`$min`/`$subtract`/`$add`/`$concatArrays`/`$slice` for updates. The
// billing pipelines live in `routes/streaming.ts` and are tested there; this
// file drives everything up to and through the upstream dial.

interface FakeUpdateResult {
  matchedCount: number;
  modifiedCount: number;
  upsertedCount: number;
}

interface FakeCollection {
  readonly name: string;
  readonly collectionName: string;
  readonly docs: DocumentRow[];
  readonly reads: string[];
  findOne(filter: DocumentRow, options?: { sort?: DocumentRow }): Promise<DocumentRow | null>;
  findOneAndUpdate(
    filter: DocumentRow,
    update: DocumentRow | DocumentRow[],
    options?: { returnDocument?: 'before' | 'after' },
  ): Promise<DocumentRow | null>;
  updateOne(filter: DocumentRow, update: DocumentRow | DocumentRow[]): Promise<FakeUpdateResult>;
  countDocuments(filter: DocumentRow): Promise<number>;
  insertOne(doc: DocumentRow): Promise<{ insertedId: unknown }>;
  onInsert?: (doc: DocumentRow) => void;
}

const OPERATORS = new Set(['$ne', '$in', '$exists', '$gte', '$gt', '$lte', '$lt']);

function isOperatorNode(value: unknown): boolean {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return false;
  return Object.keys(value).some((key) => OPERATORS.has(key));
}

function isExpressionNode(value: unknown): boolean {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) return false;
  return Object.keys(value).some((key) => key.startsWith('$'));
}

function pathValue(doc: DocumentRow, path: string): unknown {
  return doc[path.startsWith('$') ? path.slice(1) : path];
}

function evalOperand(doc: DocumentRow, operand: unknown): unknown {
  if (typeof operand === 'string' && operand.startsWith('$')) return pathValue(doc, operand);
  // A nested expression (`{ $ifNull: [...] }` inside `$lt`) is evaluated, not
  // compared as a literal document.
  if (isExpressionNode(operand)) return evalExpr(doc, operand as DocumentRow);
  return operand;
}

function evalExpr(doc: DocumentRow, expr: DocumentRow): unknown {
  const and = expr['$and'];
  if (Array.isArray(and)) return and.every((part) => Boolean(evalExpr(doc, part as DocumentRow)));
  const or = expr['$or'];
  if (Array.isArray(or)) return or.some((part) => Boolean(evalExpr(doc, part as DocumentRow)));
  const eq = expr['$eq'];
  if (Array.isArray(eq)) return evalOperand(doc, eq[0]) === evalOperand(doc, eq[1]);
  const lt = expr['$lt'];
  if (Array.isArray(lt)) {
    return (evalOperand(doc, lt[0]) as number) < (evalOperand(doc, lt[1]) as number);
  }
  const gte = expr['$gte'];
  if (Array.isArray(gte)) {
    return (evalOperand(doc, gte[0]) as number) >= (evalOperand(doc, gte[1]) as number);
  }
  const size = expr['$size'];
  if (size !== undefined) {
    const value = evalOperand(doc, size);
    return Array.isArray(value) ? value.length : 0;
  }
  const ifNull = expr['$ifNull'];
  if (Array.isArray(ifNull)) {
    const value = evalOperand(doc, ifNull[0]);
    return value ?? ifNull[1];
  }
  // Any other aggregation operator ($add, $subtract, $concatArrays, …) evaluates
  // the same way an update operand does.
  return evalUpdateValue(doc, expr);
}

function matches(doc: DocumentRow, filter: DocumentRow): boolean {
  for (const [key, expected] of Object.entries(filter)) {
    if (key === '$expr') {
      if (!Boolean(evalExpr(doc, expected as DocumentRow))) return false;
      continue;
    }
    if (key === '$and') {
      if (!(expected as DocumentRow[]).every((part) => matches(doc, part))) return false;
      continue;
    }
    if (key === '$or') {
      if (!(expected as DocumentRow[]).some((part) => matches(doc, part))) return false;
      continue;
    }
    const actual = doc[key];
    if (isOperatorNode(expected)) {
      for (const [op, value] of Object.entries(expected as Record<string, unknown>)) {
        switch (op) {
          case '$ne':
            if (actual === value) return false;
            break;
          case '$in':
            if (!(value as unknown[]).includes(actual)) return false;
            break;
          case '$exists':
            if (Object.prototype.hasOwnProperty.call(doc, key) !== value) return false;
            break;
          case '$gte':
            if (!(actual instanceof Date) || actual < (value as Date)) return false;
            break;
          case '$gt':
            if (!(actual instanceof Date) || !(actual > (value as Date))) return false;
            break;
          case '$lt':
            if (typeof actual !== 'number' || !(actual < (value as number))) return false;
            break;
          default:
            return false;
        }
      }
      continue;
    }
    if (actual !== expected) return false;
  }
  return true;
}

function evalUpdateValue(doc: DocumentRow, value: unknown): unknown {
  if (Array.isArray(value)) return value.map((item) => evalUpdateValue(doc, item));
  if (typeof value === 'string' && value.startsWith('$')) return pathValue(doc, value);
  if (typeof value !== 'object' || value === null) return value;
  const expr = value as Record<string, unknown>;
  const ifNull = expr['$ifNull'];
  if (Array.isArray(ifNull)) {
    const resolved = evalUpdateValue(doc, ifNull[0]);
    return resolved ?? evalUpdateValue(doc, ifNull[1]);
  }
  const max = expr['$max'];
  if (Array.isArray(max)) {
    return Math.max(...max.map((item) => evalUpdateValue(doc, item) as number));
  }
  const min = expr['$min'];
  if (Array.isArray(min)) {
    return Math.min(...min.map((item) => evalUpdateValue(doc, item) as number));
  }
  const subtract = expr['$subtract'];
  if (Array.isArray(subtract)) {
    return (evalUpdateValue(doc, subtract[0]) as number) - (evalUpdateValue(doc, subtract[1]) as number);
  }
  const add = expr['$add'];
  if (Array.isArray(add)) {
    return add.reduce<number>((sum, item) => sum + (evalUpdateValue(doc, item) as number), 0);
  }
  const concat = expr['$concatArrays'];
  if (Array.isArray(concat)) {
    const flattened: unknown[] = [];
    for (const item of concat) {
      const resolved: unknown = evalUpdateValue(doc, item);
      if (Array.isArray(resolved)) {
        for (const item of resolved) flattened.push(item);
      } else {
        flattened.push(resolved);
      }
    }
    return flattened;
  }
  const slice = expr['$slice'];
  if (Array.isArray(slice)) {
    const listed = evalUpdateValue(doc, slice[0]);
    const count = evalUpdateValue(doc, slice[1]) as number;
    const source = Array.isArray(listed) ? listed : [listed];
    return count < 0 ? source.slice(count) : source.slice(0, count);
  }
  return expr;
}

function applyUpdate(doc: DocumentRow, update: DocumentRow | DocumentRow[]): void {
  if (Array.isArray(update)) {
    for (const stage of update) applyUpdate(doc, stage);
    return;
  }
  for (const [op, operands] of Object.entries(update)) {
    const body = operands as Record<string, unknown>;
    if (op === '$set') {
      for (const [key, value] of Object.entries(body)) doc[key] = evalUpdateValue(doc, value);
    } else if (op === '$inc') {
      for (const [key, value] of Object.entries(body)) {
        doc[key] = (doc[key] as number) + (evalUpdateValue(doc, value) as number);
      }
    } else if (op === '$unset') {
      for (const key of Object.keys(body)) Reflect.deleteProperty(doc, key);
    }
  }
}

function fakeCollection(name: string, seed: readonly DocumentRow[] = []): FakeCollection {
  const docs: DocumentRow[] = seed.map((doc) => ({ ...doc }));
  const reads: string[] = [];
  const collection: FakeCollection = {
    name,
    collectionName: name,
    docs,
    reads,
    findOne(filter, options) {
      reads.push(`${name}.findOne`);
      const found = docs.filter((doc) => matches(doc, filter));
      const sortEntry = Object.entries(options?.sort ?? {})[0];
      const key = sortEntry === undefined ? undefined : sortEntry[0];
      const direction = sortEntry === undefined ? 1 : sortEntry[1];
      if (key !== undefined) {
        found.sort((left, right) => {
          const a = left[key];
          const b = right[key];
          if (a instanceof Date && b instanceof Date) return a.getTime() - b.getTime();
          return 0;
        });
        if (direction === -1) found.reverse();
      }
      const first = found[0];
      return Promise.resolve(first === undefined ? null : { ...first });
    },
    findOneAndUpdate(filter, update, options) {
      reads.push(`${name}.findOneAndUpdate`);
      const index = docs.findIndex((doc) => matches(doc, filter));
      if (index === -1) return Promise.resolve(null);
      const row = docs[index];
      if (row === undefined) return Promise.resolve(null);
      const before = { ...row };
      applyUpdate(row, update);
      const after = { ...row };
      return Promise.resolve(options?.returnDocument === 'before' ? before : after);
    },
    updateOne(filter, update) {
      reads.push(`${name}.updateOne`);
      const index = docs.findIndex((doc) => matches(doc, filter));
      if (index === -1) return Promise.resolve({ matchedCount: 0, modifiedCount: 0, upsertedCount: 0 });
      const row = docs[index];
      if (row === undefined) return Promise.resolve({ matchedCount: 0, modifiedCount: 0, upsertedCount: 0 });
      const before = { ...row };
      applyUpdate(row, update);
      return Promise.resolve({
        matchedCount: 1,
        modifiedCount: JSON.stringify(before) === JSON.stringify(row) ? 0 : 1,
        upsertedCount: 0,
      });
    },
    countDocuments(filter) {
      reads.push(`${name}.countDocuments`);
      return Promise.resolve(docs.filter((doc) => matches(doc, filter)).length);
    },
    insertOne(doc) {
      reads.push(`${name}.insertOne`);
      docs.push({ ...doc });
      collection.onInsert?.(doc);
      return Promise.resolve({ insertedId: doc._id });
    },
  };
  return collection;
}

/**
 * `db.command({ update, updates: [{ q, u }] })` — the form the streaming spec
 * prescribes for array-form pipeline updates (§14.7), used by the shared slot
 * release and rollback writes.
 */
function fakeCommand(
  collections: Record<string, FakeCollection>,
  command: DocumentRow,
): Promise<Record<string, unknown>> {
  const updates = command['updates'];
  if (command['update'] === undefined || !Array.isArray(updates)) {
    return Promise.resolve({ ok: new Double(1) });
  }
  const updateName = command['update'];
  const target = typeof updateName === 'string' ? collections[updateName] : undefined;
  if (target === undefined) return Promise.resolve({ ok: new Double(1) });
  let matched = 0;
  for (const entry of updates as DocumentRow[]) {
    const index = target.docs.findIndex((doc) => matches(doc, entry['q'] as DocumentRow));
    if (index === -1) continue;
    matched += 1;
    const row = target.docs[index];
    if (row !== undefined) applyUpdate(row, entry['u'] as DocumentRow | DocumentRow[]);
  }
  return Promise.resolve({
    ok: new Double(1),
    n: new Double(matched),
    nModified: new Double(matched),
  });
}

function fakeDb(collections: Record<string, FakeCollection>): { db: unknown; handle: Db } {
  const pick = (name: string): FakeCollection => collections[name] ?? fakeCollection(name);
  const database = {
    collection: (name: string) => pick(name),
    command: (command: DocumentRow) => fakeCommand(collections, command),
  };
  const handle = { client: {}, db: database, dbSecondary: database } as unknown as Db;
  return { db: database, handle };
}

// ── A scripted client socket ───────────────────────────────────────────────

class FakeSocket implements RealtimeSocket {
  readonly sent: string[] = [];
  readonly pings: Uint8Array[] = [];
  readonly pongs: Uint8Array[] = [];
  readonly closed: { code: number; reason: string }[] = [];
  disposed = false;

  private readonly queue: ClientFrame[] = [];
  private readonly waiters: ((frame: ClientFrame | null) => void)[] = [];

  sendText(text: string): Promise<boolean> {
    this.sent.push(text);
    return Promise.resolve(true);
  }

  ping(payload: Uint8Array): Promise<boolean> {
    this.pings.push(payload);
    return Promise.resolve(true);
  }

  pong(payload: Uint8Array): Promise<boolean> {
    this.pongs.push(payload);
    return Promise.resolve(true);
  }

  closeFrame(code: number, reason: string): Promise<void> {
    this.closed.push({ code, reason });
    return Promise.resolve();
  }

  nextFrame(): Promise<ClientFrame | null> {
    const frame = this.queue.shift();
    if (frame !== undefined) return Promise.resolve(frame);
    return new Promise((resolve) => {
      this.waiters.push(resolve);
    });
  }

  requeueFrame(frame: ClientFrame): void {
    // The production `FrameQueue.requeueFrame` hands the frame straight to a
    // waiting receiver, so the double has to do the same or a losing branch
    // starves the one that parked next.
    const waiter = this.waiters.shift();
    if (waiter !== undefined) {
      waiter(frame);
      return;
    }
    this.queue.unshift(frame);
  }

  dispose(): void {
    this.disposed = true;
    for (const waiter of this.waiters) waiter(null);
    this.waiters.length = 0;
  }

  push(frame: ClientFrame): void {
    const waiter = this.waiters.shift();
    if (waiter !== undefined) {
      waiter(frame);
      return;
    }
    this.queue.push(frame);
  }
}

// ── Handshake fixtures ─────────────────────────────────────────────────────

const USER_ID = '11111111-1111-4111-8111-111111111111';
const INTENT_ID = '22222222-2222-4222-8222-222222222222';

function accessToken(cfg: Config, aud: string | null, ver = 0): string {
  const pair = issuePairFor(cfg, USER_ID, 'player@example.com', aud ?? '', ver);
  if (aud === null) {
    // An aud-less token must be hand-built: `issuePairFor` always binds one.
    const claims: Record<string, unknown> = {
      sub: USER_ID,
      email: 'player@example.com',
      typ: 'access',
      iss: cfg.jwtIssuer,
      exp: Math.floor(Date.now() / 1000) + 900,
      iat: Math.floor(Date.now() / 1000),
      jti: 'no-aud',
      ver,
    };
    return sign(claims, cfg.jwtSecret, { algorithm: 'HS256', noTimestamp: true });
  }
  return pair.access_token;
}

function handshakeRequest(
  overrides: {
    headers?: Record<string, string>;
    query?: string;
    path?: string;
    peerAddress?: string;
  } = {},
): RealtimeHandshakeRequest {
  return {
    headers: headerReader(overrides.headers ?? {}),
    query: overrides.query ?? '',
    path: overrides.path ?? '/api/v1/realtime',
    peerAddress: overrides.peerAddress ?? '203.0.113.9',
  };
}

interface HandshakeFixture {
  readonly cfg: Config;
  readonly db: Db;
  readonly socket: FakeSocket;
  readonly tasks: ProxyTasks;
  readonly users: FakeCollection;
  readonly sessions: FakeCollection;
}

function fixture(options: {
  cfg?: Partial<Config>;
  user?: Partial<Document>;
  intents?: readonly DocumentRow[];
  /** Point the upstream at an invalid URL so the dial fails immediately. */
  deadUpstream?: boolean;
} = {}): HandshakeFixture {
  const cfg = testConfig({
    // A 32-byte secret; `jwtIssuer` matches the token issuer above.
    jwtSecret: 'test-secret-test-secret-test-secret-32',
    decartSignalingUrl: 'not-a-valid-url',
    ...options.cfg,
  });
  const users = fakeCollection('users', [
    {
      _id: USER_ID,
      email: 'player@example.com',
      tier: 'free',
      plan: null,
      credit_balance: 100,
      bonus_balance: 0,
      is_active: true,
      token_version: 0,
      product: 'livemorph',
      active_sessions: 0,
      ...options.user,
    },
  ]);
  const sessions = fakeCollection('morph_sessions', options.intents ?? []);
  const { handle } = fakeDb({
    users,
    'morph_sessions': sessions,
    sessions: fakeCollection('sessions'),
  });
  return {
    cfg,
    db: handle,
    socket: new FakeSocket(),
    tasks: new ProxyTasks(),
    users,
    sessions,
  };
}

function deps(fixture: HandshakeFixture): RealtimeDeps {
  return {
    cfg: fixture.cfg,
    db: fixture.db,
    tasks: fixture.tasks,
    upgrade: { accept: () => fixture.socket },
  };
}

function handshake(
  fixture: HandshakeFixture,
  request: RealtimeHandshakeRequest,
): Promise<Awaited<ReturnType<typeof realtimeWs>>> {
  return realtimeWs(request, deps(fixture));
}

// ── realtime_ws handshake gates (`proxy.rs:462-1003`) ─────────────────────

describe('fn realtime_ws — request-level gates', () => {
  test('a malformed query is a 400 bad query', async () => {
    const f = fixture();
    const result = await handshake(f, handshakeRequest({ query: 'model' }));
    expect(result).toEqual({ kind: 'rejected', status: 400, message: 'bad query' });
    // Nothing was written: no upgrade, no Mongo touch.
    expect(f.socket.disposed).toBe(false);
    expect(f.sessions.reads).toEqual([]);
  });

  test('an unknown model is a 400 carrying the resolver message', async () => {
    const f = fixture();
    const result = await handshake(f, handshakeRequest({ query: 'model=lucy-9.9' }));
    expect(result).toEqual({
      kind: 'rejected',
      status: 400,
      message: "model 'lucy-9.9' is not allowed",
    });
  });

  test('lucy-latest resolves to lucy-2.6 through the frozen resolver', async () => {
    const f = fixture();
    const result = await handshake(
      f,
      handshakeRequest({
        query: 'model=lucy-latest',
        headers: { Authorization: `Bearer ${accessToken(f.cfg, 'livemorph')}` },
      }),
    );
    expect(result.kind).toBe('handled');
    const inserted = f.sessions.docs[0];
    expect(inserted?.['model']).toBe('lucy-2.6');
  });

  test('a cross-origin upgrade is a 403', async () => {
    const f = fixture();
    const result = await handshake(
      f,
      handshakeRequest({ headers: { Origin: 'https://evil.example' } }),
    );
    expect(result).toEqual({
      kind: 'rejected',
      status: 403,
      message: 'cross-origin websocket rejected',
    });
  });

  test('a same-origin upgrade is allowed and the Host header is never trusted', async () => {
    const allowed = fixture();
    // Same scheme + host + PORT as `public_base_url`; the Host header says
    // something else entirely and is still ignored.
    const ok = await handshake(
      allowed,
      handshakeRequest({
        headers: {
          Origin: 'http://127.0.0.1:3874',
          Host: 'attacker.example',
          Authorization: `Bearer ${accessToken(allowed.cfg, 'livemorph')}`,
        },
      }),
    );
    expect(ok.kind).toBe('handled');

    const wrongPort = fixture();
    const bad = await handshake(
      wrongPort,
      handshakeRequest({
        headers: { Origin: 'http://127.0.0.1:9999', Host: '127.0.0.1:5173' },
      }),
    );
    expect(bad).toEqual({
      kind: 'rejected',
      status: 403,
      message: 'cross-origin websocket rejected',
    });
  });

  test('no Origin header is allowed through (the desktop client case)', async () => {
    const f = fixture();
    const result = await handshake(
      f,
      handshakeRequest({ headers: { Authorization: `Bearer ${accessToken(f.cfg, 'livemorph')}` } }),
    );
    expect(result.kind).toBe('handled');
  });

  test('the operator kill switch is a 503 and runs after the origin gate', async () => {
    process.env['STREAMING_UNAVAILABLE'] = '1';
    try {
      const f = fixture();
      expect(await handshake(f, handshakeRequest({}))).toEqual({
        kind: 'rejected',
        status: 503,
        message: 'streaming is temporarily unavailable',
      });
      // Origin is checked first, so a cross-origin request still sees 403.
      const cross = fixture();
      expect(
        await handshake(cross, handshakeRequest({ headers: { Origin: 'https://evil.example' } })),
      ).toEqual({ kind: 'rejected', status: 403, message: 'cross-origin websocket rejected' });
    } finally {
      delete process.env['STREAMING_UNAVAILABLE'];
    }
  });

  test('the IP rate limit is a 429 that never touches Mongo', async () => {
    const f = fixture();
    // The first 40 pass the IP gate and fail later, on the missing token.
    for (let index = 0; index < 40; index += 1) {
      expect(await handshake(f, handshakeRequest({}))).toEqual({
        kind: 'rejected',
        status: 401,
        message: 'missing token',
      });
    }
    expect(await handshake(f, handshakeRequest({}))).toEqual({
      kind: 'rejected',
      status: 429,
      message: 'too many realtime connections',
    });
    // The IP gate runs before any Mongo touch and before the upgrade.
    expect(f.users.reads).toEqual([]);
    expect(f.socket.disposed).toBe(false);
  });
});

describe('fn realtime_ws — token and product binding', () => {
  test('a missing token is a 401', async () => {
    const f = fixture();
    expect(await handshake(f, handshakeRequest({}))).toEqual({
      kind: 'rejected',
      status: 401,
      message: 'missing token',
    });
  });

  test('the query token form is refused in production', async () => {
    const f = fixture({ cfg: { rustEnv: 'production', publicBaseUrl: 'https://lm.example' } });
    const result = await handshake(f, handshakeRequest({ query: `token=${accessToken(f.cfg, 'livemorph')}` }));
    expect(result).toEqual({ kind: 'rejected', status: 401, message: 'missing token' });
  });

  test('the query token form is accepted outside production', async () => {
    // RUST_ENV defaults to production, so the gate has to be opted out of.
    const f = fixture({ cfg: { rustEnv: 'development' } });
    const result = await handshake(
      f,
      handshakeRequest({ query: `token=${accessToken(f.cfg, 'livemorph')}` }),
    );
    expect(result.kind).toBe('handled');
  });

  test('the query token form stays refused for the SDK path in production', async () => {
    const f = fixture();
    const result = await handshake(
      f,
      handshakeRequest({ query: `token=${accessToken(f.cfg, 'livemorph')}` }),
    );
    expect(result).toEqual({ kind: 'rejected', status: 401, message: 'missing token' });
  });

  test('an aud-less token is refused by the realtime WS', async () => {
    const f = fixture();
    const result = await handshake(
      f,
      handshakeRequest({ headers: { Authorization: `Bearer ${accessToken(f.cfg, null)}` } }),
    );
    expect(result).toEqual({
      kind: 'rejected',
      status: 401,
      message: 'token missing product binding',
    });
  });

  test('a cross-product token is a 401, not a silent switch', async () => {
    const f = fixture();
    const result = await handshake(
      f,
      handshakeRequest({
        headers: { Authorization: `Bearer ${accessToken(f.cfg, 'secondary')}` },
      }),
    );
    expect(result).toEqual({
      kind: 'rejected',
      status: 401,
      message: 'token bound to another product',
    });
    expect(f.sessions.docs).toEqual([]);
  });

  test('a revoked token is a 401', async () => {
    const f = fixture({ user: { token_version: 4 } });
    const result = await handshake(
      f,
      handshakeRequest({ headers: { Authorization: `Bearer ${accessToken(f.cfg, 'livemorph', 0)}` } }),
    );
    expect(result).toEqual({ kind: 'rejected', status: 401, message: 'token revoked' });
  });

  test('an unknown user is a 401', async () => {
    const f = fixture();
    const result = await realtimeWs(
      handshakeRequest({ headers: { Authorization: `Bearer ${accessToken(f.cfg, 'livemorph')}` } }),
      {
        cfg: f.cfg,
        db: fakeDb({
          users: fakeCollection('users', []),
          'morph_sessions': f.sessions,
          sessions: fakeCollection('sessions'),
        }).handle,
        tasks: f.tasks,
        upgrade: { accept: () => f.socket },
      },
    );
    expect(result).toEqual({ kind: 'rejected', status: 401, message: 'user not found' });
  });

  test('the per-user limit runs after the credential preview', async () => {
    // 20 authenticated handshakes are allowed per 60 s; each is rejected by the
    // credit gate, so no session row and no upstream dial is created.
    const f = fixture({ user: { credit_balance: 0, bonus_balance: 0 } });
    const request = {
      headers: { Authorization: `Bearer ${accessToken(f.cfg, 'livemorph')}` },
    };
    for (let index = 0; index < 20; index += 1) {
      const result = await handshake(f, handshakeRequest(request));
      expect(result).toEqual({
        kind: 'rejected',
        status: 402,
        message: 'insufficient credits for first billing tick',
      });
    }
    const throttled = await handshake(f, handshakeRequest(request));
    expect(throttled).toEqual({
      kind: 'rejected',
      status: 429,
      message: 'too many realtime connections',
    });
    // The throttled attempt was never admitted, so no row was written.
    expect(f.sessions.docs).toEqual([]);
  });
});

describe('fn realtime_ws — credit, tier and intent gates', () => {
  test('below the first-tick floor is a 402', async () => {
    const f = fixture({ user: { credit_balance: 5.99, bonus_balance: 0 } });
    const result = await handshake(
      f,
      handshakeRequest({ headers: { Authorization: `Bearer ${accessToken(f.cfg, 'livemorph')}` } }),
    );
    expect(result).toEqual({
      kind: 'rejected',
      status: 402,
      message: 'insufficient credits for first billing tick',
    });
    expect(f.sessions.docs).toEqual([]);
  });

  test('the threshold is max(min_credits, credits_per_second * multiplier)', async () => {
    // standard: max(5, 6 * 1.0) = 6
    const standard = fixture({ user: { credit_balance: 6, bonus_balance: 0 } });
    expect(
      (await handshake(
        standard,
        handshakeRequest({ headers: { Authorization: `Bearer ${accessToken(standard.cfg, 'livemorph')}` } }),
      )).kind,
    ).toBe('handled');

    // hd: max(5, 6 * 1.5) = 9
    const hd = fixture({ user: { tier: 'pro', credit_balance: 6, bonus_balance: 0 } });
    expect(
      await handshake(
        hd,
        handshakeRequest({
          query: 'tier=hd',
          headers: { Authorization: `Bearer ${accessToken(hd.cfg, 'livemorph')}` },
        }),
      ),
    ).toEqual({ kind: 'rejected', status: 402, message: 'insufficient credits for first billing tick' });
  });

  test('HD without an entitled plan is a 403', async () => {
    const f = fixture();
    const result = await handshake(
      f,
      handshakeRequest({
        query: 'tier=hd',
        headers: { Authorization: `Bearer ${accessToken(f.cfg, 'livemorph')}` },
      }),
    );
    expect(result).toEqual({
      kind: 'rejected',
      status: 403,
      message: 'HD tier requires an eligible paid plan',
    });
  });

  test('the intent row binds the billed tier over the query string', async () => {
    // The client asks for standard; the server-side intent says HD. Without an
    // entitled plan the request must be refused, not silently downgraded.
    const intents = [
      {
        _id: INTENT_ID,
        user_id: USER_ID,
        model: 'lucy-2.1',
        tier: 'hd',
        status: 'live',
        started_at: new Date(),
        handshake_token_hash: 'x',
        handshake_expires_at: new Date(Date.now() + 300_000),
      },
    ];
    const f = fixture({ intents });
    const result = await handshake(
      f,
      handshakeRequest({
        query: `session_id=${INTENT_ID}`,
        headers: { Authorization: `Bearer ${accessToken(f.cfg, 'livemorph')}` },
      }),
    );
    expect(result).toEqual({
      kind: 'rejected',
      status: 403,
      message: 'HD tier requires an eligible paid plan',
    });
  });

  test('an unknown session intent is a 400', async () => {
    const f = fixture();
    const result = await handshake(
      f,
      handshakeRequest({
        query: `session_id=${INTENT_ID}`,
        headers: { Authorization: `Bearer ${accessToken(f.cfg, 'livemorph')}` },
      }),
    );
    expect(result).toEqual({ kind: 'rejected', status: 400, message: 'unknown session intent' });
  });

  test('the SDK path needs a credential', async () => {
    const f = fixture();
    const result = await handshake(
      f,
      handshakeRequest({ path: '/api/v1/realtime/v1/stream' }),
    );
    expect(result).toEqual({
      kind: 'rejected',
      status: 401,
      message: 'missing realtime credential',
    });
  });

  test('an unusable SDK credential is a 401', async () => {
    const f = fixture();
    const result = await handshake(
      f,
      handshakeRequest({
        path: '/api/v1/realtime/v1/stream',
        query: 'api_key=never-issued',
      }),
    );
    expect(result).toEqual({
      kind: 'rejected',
      status: 401,
      message: 'invalid, expired, or already-used realtime credential',
    });
  });
});

/** Unwrap a BSON Double or a plain number (the emulator loses the wrapper). */
function bsonNumber(value: unknown): number | undefined {
  if (typeof value === 'number') return value;
  if (value instanceof Double) return value.value;
  return undefined;
}

// ── Run-relay fixtures ─────────────────────────────────────────────────────

/** A loopback upstream that records what the proxy forwarded. */
class FakeUpstream implements UpstreamSocket {
  readonly received: string[] = [];
  disposed = false;

  private readonly queue: UpstreamMessage[] = [];
  private readonly waiters: ((message: UpstreamMessage | null) => void)[] = [];

  sendText(text: string): Promise<boolean> {
    this.received.push(text);
    return Promise.resolve(true);
  }

  nextMessage(): Promise<UpstreamMessage | null> {
    const message = this.queue.shift();
    if (message !== undefined) return Promise.resolve(message);
    return new Promise((resolve) => {
      this.waiters.push(resolve);
    });
  }

  push(message: UpstreamMessage): void {
    const waiter = this.waiters.shift();
    if (waiter !== undefined) {
      waiter(message);
      return;
    }
    this.queue.push(message);
  }

  dispose(): void {
    if (this.disposed) return;
    this.disposed = true;
    for (const waiter of this.waiters) waiter(null);
    this.waiters.length = 0;
  }
}

/** Let the spawned proxy task make progress. */
async function settle(ms = 40): Promise<void> {
  await new Promise((resolve) => setTimeout(resolve, ms));
}

interface RelayFixture extends HandshakeFixture {
  readonly upstream: FakeUpstream;
  readonly request: RealtimeHandshakeRequest;
}

function relayFixture(options: Parameters<typeof fixture>[0] = {}): RelayFixture {
  // `rustEnv`/`allowCreditsAdjust` switch the platform-wallet burn off so the
  // relay tests exercise the user debit without a wallet row.
  const base = fixture({
    ...options,
    cfg: { rustEnv: 'development', allowCreditsAdjust: true, ...options.cfg },
  });
  const upstream = new FakeUpstream();
  const request = handshakeRequest({
    headers: { Authorization: `Bearer ${accessToken(base.cfg, 'livemorph')}` },
  });
  return { ...base, upstream, request };
}

async function runRelay(fixture: RelayFixture): Promise<void> {
  const result = await realtimeWs(fixture.request, {
    cfg: fixture.cfg,
    db: fixture.db,
    tasks: fixture.tasks,
    upgrade: { accept: () => fixture.socket },
    dialUpstream: () => Promise.resolve(fixture.upstream),
  });
  expect(result.kind).toBe('handled');
  await settle();
}

/** Everything the client channel has produced so far, parsed. */
function clientFrames(socket: FakeSocket): Record<string, unknown>[] {
  return socket.sent.map((text) => JSON.parse(text) as Record<string, unknown>);
}

// ── The relay state machine (`proxy.rs:1301-1480`) ────────────────────────

describe('fn run_proxy — client → upstream message table', () => {
  test('the inbound allowlist forwards offer, ice-candidate, livekit_join and prompt', async () => {
    const f = relayFixture();
    await runRelay(f);
    for (const type of ['offer', 'ice-candidate', 'livekit_join']) {
      f.socket.push({ kind: 'text', data: JSON.stringify({ type, sdp: 'x' }) });
      await settle();
    }
    f.socket.push({ kind: 'text', data: JSON.stringify({ type: 'prompt', prompt: 'a cat' }) });
    await settle();
    expect(f.upstream.received).toEqual([
      JSON.stringify({ type: 'offer', sdp: 'x' }),
      JSON.stringify({ type: 'ice-candidate', sdp: 'x' }),
      JSON.stringify({ type: 'livekit_join', sdp: 'x' }),
      JSON.stringify({ type: 'prompt', prompt: 'a cat' }),
    ]);
  });

  test('answer is NOT in the allowlist and is never relayed', async () => {
    const f = relayFixture();
    await runRelay(f);
    f.socket.push({ kind: 'text', data: JSON.stringify({ type: 'answer', sdp: 'v=0' }) });
    await settle();
    expect(f.upstream.received).toEqual([]);
    expect(clientFrames(f.socket)).toEqual([
      { type: 'validation_ack', success: false, error: 'unknown_message_type' },
    ]);
  });

  test('an unknown type is a nonfatal validation_ack, not a type:error', async () => {
    const f = relayFixture();
    await runRelay(f);
    f.socket.push({ kind: 'text', data: JSON.stringify({ type: 'mystery' }) });
    await settle();
    expect(clientFrames(f.socket)).toEqual([
      { type: 'validation_ack', success: false, error: 'unknown_message_type' },
    ]);
    expect(f.upstream.received).toEqual([]);
  });

  test('ping is answered locally with pong and never forwarded', async () => {
    const f = relayFixture();
    await runRelay(f);
    f.socket.push({ kind: 'text', data: JSON.stringify({ type: 'ping' }) });
    await settle();
    expect(clientFrames(f.socket)).toEqual([{ type: 'pong' }]);
    expect(f.upstream.received).toEqual([]);
  });

  test('non-JSON text is rejected explicitly', async () => {
    const f = relayFixture();
    await runRelay(f);
    f.socket.push({ kind: 'text', data: 'not json at all' });
    await settle();
    expect(clientFrames(f.socket)).toEqual([
      { type: 'validation_ack', success: false, error: 'invalid_json' },
    ]);
    expect(f.upstream.received).toEqual([]);
  });

  test('an oversized frame is dropped but the session survives', async () => {
    const f = relayFixture({ cfg: { maxBodyBytes: 64 } });
    await runRelay(f);
    f.socket.push({ kind: 'text', data: JSON.stringify({ type: 'offer', sdp: 'x'.repeat(200) }) });
    await settle();
    expect(f.upstream.received).toEqual([]);
    expect(clientFrames(f.socket)).toEqual([
      { type: 'validation_ack', success: false, error: 'frame_too_large' },
    ]);
    // A following frame still lands upstream: one oversized image must not end
    // an otherwise healthy stream (`proxy.rs:1363-1365`).
    f.socket.push({ kind: 'text', data: JSON.stringify({ type: 'offer', sdp: 'ok' }) });
    await settle();
    expect(f.upstream.received).toEqual([JSON.stringify({ type: 'offer', sdp: 'ok' })]);
  });

  test('an oversized frame reports the type it parsed out of the JSON', async () => {
    // The ack echoes the prompt, so the frame cap has to stay large enough for
    // the byte budget (`max_body_bytes * 4`) to carry it.
    const f = relayFixture({ cfg: { maxBodyBytes: 512 } });
    await runRelay(f);
    f.socket.push({
      kind: 'text',
      data: JSON.stringify({ type: 'prompt', prompt: 'x'.repeat(600) }),
    });
    await settle();
    expect(clientFrames(f.socket)).toEqual([
      {
        type: 'prompt_ack',
        success: false,
        error: 'frame_too_large',
        prompt: 'x'.repeat(600),
      },
    ]);
  });

  test('a prompt over 4000 chars is rejected on the prompt_ack channel', async () => {
    const f = relayFixture();
    await runRelay(f);
    f.socket.push({ kind: 'text', data: JSON.stringify({ type: 'prompt', prompt: 'x'.repeat(4001) }) });
    await settle();
    expect(clientFrames(f.socket)).toEqual([
      { type: 'prompt_ack', success: false, error: 'prompt_too_long', prompt: 'x'.repeat(4001) },
    ]);
    // The 4000-char prompt is exactly at the cap and IS forwarded.
    f.socket.push({ kind: 'text', data: JSON.stringify({ type: 'prompt', prompt: 'y'.repeat(4000) }) });
    await settle();
    expect(f.upstream.received).toEqual([JSON.stringify({ type: 'prompt', prompt: 'y'.repeat(4000) })]);
  });

  test('an oversized set_image is rejected on the set_image_ack channel', async () => {
    const f = relayFixture({ cfg: { maxBodyBytes: 256 } });
    await runRelay(f);
    f.socket.push({
      kind: 'text',
      data: JSON.stringify({ type: 'set_image', image: 'z'.repeat(400) }),
    });
    await settle();
    expect(clientFrames(f.socket)).toEqual([
      { type: 'set_image_ack', success: false, error: 'frame_too_large' },
    ]);
  });

  test('a protocol ping is answered with a pong', async () => {
    const f = relayFixture();
    await runRelay(f);
    f.socket.push({ kind: 'ping', payload: new Uint8Array([1, 2, 3]) });
    await settle();
    expect(f.socket.pongs).toEqual([new Uint8Array([1, 2, 3])]);
    expect(f.upstream.received).toEqual([]);
  });

  test('a client close ends the relay and releases the slot', async () => {
    const f = relayFixture();
    await runRelay(f);
    f.socket.push({ kind: 'close', code: 1000, reason: 'bye' });
    await settle(80);
    expect(f.upstream.disposed).toBe(true);
    expect(f.socket.closed).toEqual([{ code: 1000, reason: 'client_or_upstream_closed' }]);
    const row = f.sessions.docs[0];
    expect(row?.['status']).toBe('ended');
    expect(row?.['end_reason']).toBe('client_or_upstream_closed');
    expect(f.users.docs[0]?.['active_sessions']).toBe(0);
  });
});

// ── Run-relay: upstream → client + billing commits ────────────────────────

describe('fn run_proxy — upstream → client message table', () => {
  test('generation_tick commits the watermark and credits together', async () => {
    const f = relayFixture();
    await runRelay(f);
    f.upstream.push({ kind: 'text', data: JSON.stringify({ type: 'generation_tick', seconds: 12 }) });
    await settle();
    // Forwarded verbatim (`proxy.rs:1728-1740`).
    expect(clientFrames(f.socket)).toEqual([{ type: 'generation_tick', seconds: 12 }]);
    const row = f.sessions.docs[0];
    // The commit is one write: reporting and watermark together.
    expect(bsonNumber(row?.['generation_seconds'])).toBe(12);
    expect(bsonNumber(row?.['billed_watermark'])).toBe(12);
    // §14.6: both fields are BSON Doubles, never Int32.
    expect(row?.['generation_seconds']).toBeInstanceOf(Double);
    expect(row?.['billed_watermark']).toBeInstanceOf(Double);
    expect(f.users.docs[0]?.['credit_balance']).toBe(100 - 12 * f.cfg.creditsPerSecond);
  });

  test('a replayed tick does not re-bill the same seconds', async () => {
    const f = relayFixture();
    await runRelay(f);
    const tick = JSON.stringify({ type: 'generation_tick', seconds: 5 });
    f.upstream.push({ kind: 'text', data: tick });
    await settle();
    f.upstream.push({ kind: 'text', data: tick });
    await settle();
    expect(f.users.docs[0]?.['credit_balance']).toBe(100 - 5 * f.cfg.creditsPerSecond);
    // Five whole-second charge ids, each billed exactly once.
    const billed = f.users.docs[0]?.['billed_charges'];
    expect(Array.isArray(billed)).toBe(true);
    expect(billed).toHaveLength(5);
    expect(String(Array.isArray(billed) ? billed[4] : '')).toMatch(/:second:5$/);
  });

  test('a fractional tick bills whole seconds and the tail only at the end', async () => {
    const f = relayFixture();
    await runRelay(f);
    f.upstream.push({ kind: 'text', data: JSON.stringify({ type: 'generation_tick', seconds: 10.5 }) });
    await settle();
    expect(f.users.docs[0]?.['credit_balance']).toBe(100 - 10 * f.cfg.creditsPerSecond);
    expect(bsonNumber(f.sessions.docs[0]?.['billed_watermark'])).toBe(10);
    f.upstream.push({ kind: 'text', data: JSON.stringify({ type: 'generation_ended', seconds: 10.5 }) });
    await settle();
    // The terminal event bills the remaining half second.
    expect(f.users.docs[0]?.['credit_balance']).toBe(
      100 - 10.5 * f.cfg.creditsPerSecond,
    );
    expect(bsonNumber(f.sessions.docs[0]?.['billed_watermark'])).toBe(10.5);
  });

  test('generation_ended with no seconds falls back to the local watermark', async () => {
    const f = relayFixture();
    await runRelay(f);
    f.upstream.push({ kind: 'text', data: JSON.stringify({ type: 'generation_tick', seconds: 4 }) });
    await settle();
    const after = f.users.docs[0]?.['credit_balance'];
    f.upstream.push({ kind: 'text', data: JSON.stringify({ type: 'generation_ended' }) });
    await settle();
    expect(f.users.docs[0]?.['credit_balance']).toBe(after);
    expect(bsonNumber(f.sessions.docs[0]?.['generation_seconds'])).toBe(4);
  });

  test('session_id adopts the Decart billing epoch', async () => {
    const f = relayFixture();
    await runRelay(f);
    f.upstream.push({
      kind: 'text',
      data: JSON.stringify({ type: 'session_id', session_id: 'decart-room-1' }),
    });
    await settle();
    expect(f.sessions.docs[0]?.['decart_session_id']).toBe('decart-room-1');
    expect(f.sessions.docs[0]?.['status']).toBe('generating');
    f.upstream.push({ kind: 'text', data: JSON.stringify({ type: 'generation_tick', seconds: 3 }) });
    await settle();
    // The charge id is namespaced by the Decart epoch, not the WS row id.
    const operations = f.users.docs[0]?.['charge_operations'];
    expect(Array.isArray(operations)).toBe(true);
    expect(JSON.stringify(operations)).toContain('decart-room-1:second:3');
  });

  test('livekit_room_info carries the same epoch', async () => {
    const f = relayFixture();
    await runRelay(f);
    f.upstream.push({
      kind: 'text',
      data: JSON.stringify({ type: 'livekit_room_info', room_name: 'room-9' }),
    });
    await settle();
    expect(f.sessions.docs[0]?.['decart_session_id']).toBe('room-9');
  });

  test('a provider prompt_ack without a prompt is correlated', async () => {
    const f = relayFixture();
    await runRelay(f);
    f.socket.push({ kind: 'text', data: JSON.stringify({ type: 'prompt', prompt: 'a dog' }) });
    await settle();
    f.upstream.push({ kind: 'text', data: JSON.stringify({ type: 'prompt_ack', success: true }) });
    await settle();
    expect(clientFrames(f.socket)).toEqual([
      { type: 'prompt_ack', success: true, prompt: 'a dog' },
    ]);
  });

  test('an unknown upstream frame is forwarded untouched', async () => {
    const f = relayFixture();
    await runRelay(f);
    f.upstream.push({ kind: 'text', data: JSON.stringify({ type: 'mystery', a: 1 }) });
    await settle();
    expect(clientFrames(f.socket)).toEqual([{ type: 'mystery', a: 1 }]);
  });

  test('an upstream close ends the relay', async () => {
    const f = relayFixture();
    await runRelay(f);
    f.upstream.push({ kind: 'close' });
    await settle(80);
    expect(f.socket.closed).toEqual([{ code: 1000, reason: 'client_or_upstream_closed' }]);
    expect(f.sessions.docs[0]?.['status']).toBe('ended');
  });

  test('insufficient credits ends the session with a terminal error frame', async () => {
    // The admission floor is 6, so a balance of exactly 6 passes the handshake
    // and the first 6-second tick then exceeds the wallet.
    const borderline = relayFixture({ user: { credit_balance: 6, bonus_balance: 0 } });
    await runRelay(borderline);
    borderline.upstream.push({ kind: 'text', data: JSON.stringify({ type: 'generation_tick', seconds: 6 }) });
    await settle();
    // The terminal error is queued and the loop breaks before the tick itself
    // is forwarded (`proxy.rs:1637-1652`).
    expect(clientFrames(borderline.socket)).toEqual([
      { type: 'error', error: 'insufficient_credits', code: 'insufficient_credits' },
    ]);
    expect(borderline.sessions.docs[0]?.['status']).toBe('ended');
  });
});

// ── balance_ws handshake gates (`balance_ws.rs:24-250`) ───────────────────

describe('fn balance_ws — handshake gates', () => {
  test('a malformed query is a 400 bad query', async () => {
    const f = fixture();
    const result = await balanceWs(
      { headers: headerReader({}), query: 'product', peerAddress: '198.51.100.7' },
      { cfg: f.cfg, db: f.db, upgrade: { accept: () => f.socket } },
    );
    expect(result).toEqual({ kind: 'rejected', status: 400, message: 'bad query' });
    expect(f.users.reads).toEqual([]);
  });

  test('a missing token is a 401', async () => {
    const f = fixture();
    const result = await balanceWs(
      { headers: headerReader({}), query: '', peerAddress: '198.51.100.7' },
      { cfg: f.cfg, db: f.db, upgrade: { accept: () => f.socket } },
    );
    expect(result).toEqual({ kind: 'rejected', status: 401, message: 'missing token' });
  });

  test('the query token form is refused in production', async () => {
    const f = fixture();
    const result = await balanceWs(
      {
        headers: headerReader({}),
        query: `token=${accessToken(f.cfg, 'livemorph')}`,
        peerAddress: '198.51.100.7',
      },
      { cfg: f.cfg, db: f.db, upgrade: { accept: () => f.socket } },
    );
    expect(result).toEqual({ kind: 'rejected', status: 401, message: 'missing token' });
  });

  test('the query token form is accepted outside production', async () => {
    const f = fixture({ cfg: { rustEnv: 'development' } });
    const result = await balanceWs(
      {
        headers: headerReader({}),
        query: `token=${accessToken(f.cfg, 'livemorph')}`,
        peerAddress: '198.51.100.8',
      },
      { cfg: f.cfg, db: f.db, upgrade: { accept: () => f.socket } },
    );
    expect(result).toEqual({ kind: 'handled' });
    f.socket.dispose();
  });

  test('an aud-less token is refused', async () => {
    const f = fixture();
    const result = await balanceWs(
      {
        headers: headerReader({ Authorization: `Bearer ${accessToken(f.cfg, null)}` }),
        query: '',
        peerAddress: '198.51.100.9',
      },
      { cfg: f.cfg, db: f.db, upgrade: { accept: () => f.socket } },
    );
    expect(result).toEqual({
      kind: 'rejected',
      status: 401,
      message: 'token missing product binding',
    });
  });

  test('a cross-product token is a 401, not a silent switch', async () => {
    const f = fixture();
    const result = await balanceWs(
      {
        headers: headerReader({ Authorization: `Bearer ${accessToken(f.cfg, 'secondary')}` }),
        query: '',
        peerAddress: '198.51.100.10',
      },
      { cfg: f.cfg, db: f.db, upgrade: { accept: () => f.socket } },
    );
    expect(result).toEqual({
      kind: 'rejected',
      status: 401,
      message: 'token bound to another product',
    });
  });

  test('?product= binds the product the token has to match', async () => {
    // The token is bound to livemorph but the query says secondary.
    const f = fixture();
    const result = await balanceWs(
      {
        headers: headerReader({ Authorization: `Bearer ${accessToken(f.cfg, 'livemorph')}` }),
        query: 'product=secondary',
        peerAddress: '198.51.100.11',
      },
      { cfg: f.cfg, db: f.db, upgrade: { accept: () => f.socket } },
    );
    expect(result).toEqual({
      kind: 'rejected',
      status: 401,
      message: 'token bound to another product',
    });
  });

  test('an inactive or revoked user is a 401', async () => {
    const inactive = fixture({ user: { is_active: false } });
    expect(
      await balanceWs(
        {
          headers: headerReader({ Authorization: `Bearer ${accessToken(inactive.cfg, 'livemorph')}` }),
          query: '',
          peerAddress: '198.51.100.12',
        },
        { cfg: inactive.cfg, db: inactive.db, upgrade: { accept: () => inactive.socket } },
      ),
    ).toEqual({ kind: 'rejected', status: 401, message: 'user not found for product' });

    const bumped = fixture({ user: { token_version: 9 } });
    expect(
      await balanceWs(
        {
          headers: headerReader({ Authorization: `Bearer ${accessToken(bumped.cfg, 'livemorph', 0)}` }),
          query: '',
          peerAddress: '198.51.100.13',
        },
        { cfg: bumped.cfg, db: bumped.db, upgrade: { accept: () => bumped.socket } },
      ),
    ).toEqual({ kind: 'rejected', status: 401, message: 'user not found for product' });
  });

  test('a cross-origin upgrade is a 403', async () => {
    const f = fixture();
    const result = await balanceWs(
      {
        headers: headerReader({
          Authorization: `Bearer ${accessToken(f.cfg, 'livemorph')}`,
          Origin: 'https://evil.example',
        }),
        query: '',
        peerAddress: '198.51.100.14',
      },
      { cfg: f.cfg, db: f.db, upgrade: { accept: () => f.socket } },
    );
    expect(result).toEqual({
      kind: 'rejected',
      status: 403,
      message: 'cross-origin websocket rejected',
    });
  });

  test('the handshake rate limits run before any DB write', async () => {
    const f = fixture();
    const request = {
      headers: headerReader({ Authorization: `Bearer ${accessToken(f.cfg, 'livemorph')}` }),
      query: '',
      peerAddress: '198.51.100.15',
    };
    const deps = { cfg: f.cfg, db: f.db, upgrade: { accept: () => f.socket } };
    // 10 per 60 s per (user, ip); each admitted attempt is then disposed.
    for (let index = 0; index < 10; index += 1) {
      expect(await balanceWs(request, deps)).toEqual({ kind: 'handled' });
      f.socket.dispose();
    }
    const readsBeforeRejection = f.users.reads.length;
    expect(await balanceWs(request, deps)).toEqual({
      kind: 'rejected',
      status: 429,
      message: 'too many balance connections',
    });
    // The throttled attempt performs no further DB work.
    expect(f.users.reads.length).toBe(readsBeforeRejection);
  });

  test('the global socket bound is 1024', async () => {
    resetBalanceSlotsForTests();
    const f = fixture({ cfg: { rustEnv: 'development' } });
    const deps = { cfg: f.cfg, db: f.db, upgrade: { accept: () => f.socket } };
    // A distinct peer address per attempt keeps the per-IP limiter (30/60) out
    // of the way, so the 429 comes from the socket semaphore.
    // The tasks stay parked (no disposal) so their permits are really held.
    for (let index = 0; index < 1024; index += 1) {
      const request = {
        headers: headerReader({ Authorization: `Bearer ${accessToken(f.cfg, 'livemorph')}` }),
        query: '',
        peerAddress: `203.0.113.${(index % 250) + 1}`,
      };
      expect(await balanceWs(request, deps)).toEqual({ kind: 'handled' });
    }
    expect(
      await balanceWs(
        {
          headers: headerReader({ Authorization: `Bearer ${accessToken(f.cfg, 'livemorph')}` }),
          query: '',
          peerAddress: '203.0.113.251',
        },
        deps,
      ),
    ).toEqual({ kind: 'rejected', status: 429, message: 'too many balance sockets' });
    resetBalanceSlotsForTests();
  });
});

// ── balance_ws push loop (`balance_ws.rs:121-247`) ────────────────────────

describe('fn balance_ws — push loop', () => {
  test('the hello frame carries the product and the config revision', async () => {
    const f = fixture({ cfg: { rustEnv: 'development' } });
    const result = await balanceWs(
      {
        headers: headerReader({ Authorization: `Bearer ${accessToken(f.cfg, 'livemorph')}` }),
        query: '',
        peerAddress: '198.51.100.17',
      },
      { cfg: f.cfg, db: f.db, upgrade: { accept: () => f.socket } },
    );
    expect(result).toEqual({ kind: 'handled' });
    await settle();
    const frames = clientFrames(f.socket);
    expect(frames[0]?.['type']).toBe('hello');
    expect(frames[0]?.['product']).toBe('livemorph');
    expect(frames[0]?.['user_id']).toBe(USER_ID);
    expect(frames[0]?.['config_revision']).toBe(configRevision());
    expect(frames[0]?.['hint']).toBe('poll GET /api/v1/bootstrap when config_revision changes');
    expect(frames[0]?.['public_base_url']).toBe(f.cfg.publicBaseUrl);
    f.socket.dispose();
  });

  test('the first tick pushes a balance_update immediately', async () => {
    // `tokio::time::interval` completes its first tick at once, so the client
    // learns its balance without waiting 10 s (`balance_ws.rs:141`).
    const f = fixture({ cfg: { rustEnv: 'development' } });
    await balanceWs(
      {
        headers: headerReader({ Authorization: `Bearer ${accessToken(f.cfg, 'livemorph')}` }),
        query: '',
        peerAddress: '198.51.100.18',
      },
      { cfg: f.cfg, db: f.db, upgrade: { accept: () => f.socket } },
    );
    await settle();
    const frames = clientFrames(f.socket);
    expect(frames[1]).toEqual({
      type: 'balance_update',
      product: 'livemorph',
      user_id: USER_ID,
      credit_balance: 100,
      bonus_balance: 0,
      total: 100,
      credits: 100,
      plan: null,
    });
    f.socket.dispose();
  });

  test('a low balance force-disconnects with code 1000', async () => {
    const f = fixture({ cfg: { rustEnv: 'development' }, user: { credit_balance: 4.99, bonus_balance: 0 } });
    await balanceWs(
      {
        headers: headerReader({ Authorization: `Bearer ${accessToken(f.cfg, 'livemorph')}` }),
        query: '',
        peerAddress: '198.51.100.19',
      },
      { cfg: f.cfg, db: f.db, upgrade: { accept: () => f.socket } },
    );
    await settle(80);
    expect(clientFrames(f.socket).at(-1)).toEqual({
      type: 'force_disconnect',
      product: 'livemorph',
      user_id: USER_ID,
      reason: 'credits_depleted',
    });
    expect(f.socket.closed).toEqual([{ code: 1000, reason: 'credits_depleted' }]);
  });

  test('a revoked user is closed with code 1008', async () => {
    const f = fixture({ cfg: { rustEnv: 'development' }, user: { token_version: 0 } });
    await balanceWs(
      {
        headers: headerReader({ Authorization: `Bearer ${accessToken(f.cfg, 'livemorph')}` }),
        query: '',
        peerAddress: '198.51.100.20',
      },
      { cfg: f.cfg, db: f.db, upgrade: { accept: () => f.socket } },
    );
    // Bump the version after the handshake: the next tick sees the drift.
    const doc = f.users.docs[0];
    if (doc !== undefined) doc['token_version'] = 7;
    await settle(120);
    expect(f.socket.closed).toEqual([{ code: 1008, reason: 'session revoked' }]);
  });

  test('a text frame containing "ping" is answered with a pong', async () => {
    const f = fixture({ cfg: { rustEnv: 'development' } });
    await balanceWs(
      {
        headers: headerReader({ Authorization: `Bearer ${accessToken(f.cfg, 'livemorph')}` }),
        query: '',
        peerAddress: '198.51.100.21',
      },
      { cfg: f.cfg, db: f.db, upgrade: { accept: () => f.socket } },
    );
    await settle();
    const before = f.socket.sent.length;
    f.socket.push({ kind: 'text', data: '{"type":"ping"}' });
    await settle();
    const pong = clientFrames(f.socket).filter((frame) => frame['type'] === 'pong');
    expect(pong).toEqual([{ type: 'pong', product: 'livemorph', user_id: USER_ID }]);
    // The 10 s tick is not due yet, so nothing else was appended.
    expect(f.socket.sent.length).toBe(before + 1);
    f.socket.dispose();
  });

  test('a text frame without "ping" is ignored', async () => {
    const f = fixture({ cfg: { rustEnv: 'development' } });
    await balanceWs(
      {
        headers: headerReader({ Authorization: `Bearer ${accessToken(f.cfg, 'livemorph')}` }),
        query: '',
        peerAddress: '198.51.100.22',
      },
      { cfg: f.cfg, db: f.db, upgrade: { accept: () => f.socket } },
    );
    await settle();
    const before = f.socket.sent.length;
    f.socket.push({ kind: 'text', data: '{"type":"balance_update"}' });
    await settle();
    expect(f.socket.sent.length).toBe(before);
    f.socket.dispose();
  });

  test('a close frame ends the loop without a close code', async () => {
    const f = fixture({ cfg: { rustEnv: 'development' } });
    await balanceWs(
      {
        headers: headerReader({ Authorization: `Bearer ${accessToken(f.cfg, 'livemorph')}` }),
        query: '',
        peerAddress: '198.51.100.23',
      },
      { cfg: f.cfg, db: f.db, upgrade: { accept: () => f.socket } },
    );
    await settle();
    f.socket.push({ kind: 'close', code: 1000, reason: 'bye' });
    await settle(80);
    expect(f.socket.closed).toEqual([]);
  });
});
