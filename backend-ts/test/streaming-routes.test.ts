/**
 * Streaming surface tests.
 *
 * Ports the observable assertions of:
 *   - `backend/src/routes/streaming.rs` (in-file state machine)
 *   - `backend/src/realtime/proxy.rs::mod tests` (`proxy.rs:2489-3292`), the
 *     parts that do not need a live upstream socket
 *   - `backend/src/routes/{stream,recording,webrtc,catalog,health,bootstrap}.rs`
 *     echo/route contracts
 *
 * The Rust suite drives these behaviours through a live Mongo + a WS peer. The
 * in-memory engine below implements the exact subset of Mongo semantics the port
 * relies on ($expr, pipeline updates, aggregation, $pull/$addToSet/$setUnion and
 * the clamped `$max` release), so the same assertions can run under `bun test`
 * without a database.
 */

import { describe, expect, test } from 'bun:test';

import { Double } from 'mongodb';
import type { Document } from 'bson';

import { defaultConfig, type Config } from '../src/lib/config.js';
import { resetRateLimiterForTests, checkRateLimit } from '../src/lib/ratelimit.js';
import { issuePairFor } from '../src/auth/jwt.js';
import type { AnyCollection, Db } from '../src/lib/db.js';
import {
  admissionCreditsSufficient,
  chargeLedgerRef,
  chargeOperationId,
  chargeUser,
  claimSessionSlot,
  cleanupStartupOrphans,
  commitConnectingSlot,
  endSessionRowAndRelease,
  finishPendingSessionStop,
  generationChargePlan,
  markSessionEnded,
  noteUpstreamGeneration,
  previousBillingWatermark,
  reapStaleSessions,
  reconcileSessionSlotClaim,
  reconcileStoppingSessionIds,
  registrationIsLive,
  requiredCreditsToStart,
  slotClaimCasFilter,
  staleSessionFilter,
  startupOrphanSessionFilter,
  touchLinkedSessionActivity,
} from '../src/routes/streaming.js';
// The wire-frame primitives live in the realtime slice now: `routes/realtime.ts`
// is the thin upgrade router, and `realtime/proxy.ts` owns `proxy.rs`.
import {
  ByteBudget,
  PromptAckCorrelator,
  SignalingChannel,
  nonfatalValidationEvent,
  parseLivekitProtocols,
} from '../src/realtime/proxy.js';
import {
  backgroundPresets,
  backgroundSelect,
  sessionEnd,
  sessionStart,
} from '../src/routes/streaming.js';
import { iceServers } from '../src/routes/webrtc.js';
import { directory } from '../src/routes/recording.js';
import { healthLive } from '../src/routes/health.js';
import { bootstrapHandler } from '../src/routes/bootstrap.js';
import { getCatalog } from '../src/routes/catalog.js';
import { start as streamStart, frame, status, vcStatus } from '../src/routes/stream.js';
import type { HandlerRequest } from '../src/lib/http.js';

// ── the in-memory Mongo subset ────────────────────────────────────────────

/** A document read as raw fields; every value is `unknown` until narrowed. */
type Raw = Readonly<Record<string, unknown>>;

/** Read one field of a document-shaped value. */
function rawGet(value: unknown, key: string): unknown {
  if (typeof value !== 'object' || value === null) return undefined;
  return (value as Raw)[key];
}

/** Read one field of a document, or `undefined` when the key is absent. */
function fieldValue(document: Document, path: string): unknown {
  if (!path.includes('.')) return rawGet(document, path);
  const segments = path.split('.');
  let current: unknown = document;
  for (const segment of segments) {
    if (Array.isArray(current)) {
      const values = current.map((entry) => rawGet(entry, segment));
      return values.length === 1 ? values[0] : values;
    }
    if (typeof current !== 'object' || current === null) return undefined;
    current = rawGet(current, segment);
  }
  return current;
}

/** Numeric coercion that also understands BSON `Double`. */
function numberOr(value: unknown, fallback: number): number {
  if (typeof value === 'number') return value;
  if (value instanceof Double) return value.valueOf();
  return fallback;
}

/** Equality that treats a `Double` as its number, like the driver's values. */
function looseEquals(left: unknown, right: unknown): boolean {
  if (left instanceof Double || right instanceof Double) {
    return numberOr(left, Number.NaN) === numberOr(right, Number.NaN);
  }
  if (left === undefined || right === undefined) return left === right;
  return left === right;
}

/** Ordering used by `$lt`/`$gt`/sort, dates included. */
function compare(left: unknown, right: unknown): number {
  if (left instanceof Date && right instanceof Date) return left.getTime() - right.getTime();
  const a = numberOr(left, Number.NaN);
  const b = numberOr(right, Number.NaN);
  if (Number.isNaN(a) || Number.isNaN(b)) return Number.NaN;
  return a - b;
}

function isOperatorObject(value: object): boolean {
  const keys = Object.keys(value);
  return keys.length > 0 && keys.every((key) => key.startsWith('$'));
}

/** Evaluate one `$expr` / pipeline expression against a root document. */
function evaluate(expression: unknown, root: Document): unknown {
  if (expression === null) return null;
  if (typeof expression === 'string') {
    if (expression.startsWith('$$')) return rawGet(root, expression.slice(2));
    if (expression.startsWith('$')) return fieldValue(root, expression.slice(1));
    return expression;
  }
  if (Array.isArray(expression)) return expression.map((item) => evaluate(item, root));
  if (typeof expression !== 'object') return expression;
  const object = expression as Record<string, unknown>;
  const keys = Object.keys(object);
  if (keys.length === 1) {
    const operator = keys[0] ?? '';
    const operand = object[operator];
    return evaluateOperator(operator, operand, root);
  }
  return evaluateComputed(object, root);
}

function evaluateOperator(operator: string, operand: unknown, root: Document): unknown {
  switch (operator) {
    case '$literal':
      return operand;
    case '$ifNull':
      return evaluateOperandArray(operand, root).find((value) => value !== null && value !== undefined);
    case '$cond':
      return evaluateCond(operand, root);
    case '$in': {
      const [needle, haystack] = evaluateOperandArray(operand, root);
      return Array.isArray(haystack) && haystack.some((entry) => looseEquals(entry, needle));
    }
    case '$ne': {
      const [left, right] = evaluateOperandArray(operand, root);
      return !looseEquals(left, right);
    }
    case '$eq': {
      const [left, right] = evaluateOperandArray(operand, root);
      return looseEquals(left, right);
    }
    case '$and':
      return evaluateOperandArray(operand, root).every(Boolean);
    case '$or':
      return evaluateOperandArray(operand, root).some(Boolean);
    case '$lt': {
      const [left, right] = evaluateOperandArray(operand, root);
      return compare(left, right) < 0;
    }
    case '$lte': {
      const [left, right] = evaluateOperandArray(operand, root);
      return compare(left, right) <= 0;
    }
    case '$gt': {
      const [left, right] = evaluateOperandArray(operand, root);
      return compare(left, right) > 0;
    }
    case '$gte': {
      const [left, right] = evaluateOperandArray(operand, root);
      return compare(left, right) >= 0;
    }
    case '$size': {
      const value = evaluate(operand, root);
      return Array.isArray(value) ? value.length : 0;
    }
    case '$subtract': {
      const [left, right] = evaluateOperandArray(operand, root);
      return numberOr(left, 0) - numberOr(right, 0);
    }
    case '$add':
      return evaluateOperandArray(operand, root).reduce<number>((sum, value) => sum + numberOr(value, 0), 0);
    case '$max':
      return Math.max(...evaluateOperandArray(operand, root).map((value) => numberOr(value, 0)));
    case '$min':
      return Math.min(...evaluateOperandArray(operand, root).map((value) => numberOr(value, 0)));
    case '$setUnion': {
      const [left, right] = evaluateOperandArray(operand, root);
      const union: unknown[] = Array.isArray(left) ? Array.from(left) : [];
      if (Array.isArray(right)) {
        for (const item of right) {
          if (!union.some((existing) => looseEquals(existing, item))) union.push(item);
        }
      }
      return union;
    }
    case '$concatArrays':
      return evaluateOperandArray(operand, root).reduce<unknown[]>((all, value) => {
        return all.concat(Array.isArray(value) ? value : []);
      }, []);
    case '$slice': {
      const [input, count] = evaluateOperandArray(operand, root);
      if (!Array.isArray(input)) return [];
      const limit = numberOr(count, 0);
      return limit < 0 ? input.slice(limit) : input.slice(0, limit);
    }
    case '$sum':
      return evaluateOperandArray(operand, root).reduce<number>((sum, value) => sum + numberOr(value, 0), 0);
    case '$map': {
      const spec = rawGet(operand, 'input');
      const list = evaluate(spec, root);
      if (!Array.isArray(list)) return [];
      const alias = rawGet(operand, 'as');
      const transform = rawGet(operand, 'in');
      return list.map((entry) => {
        const aliasKey = typeof alias === 'string' ? alias : 'this';
        const scoped: Document = { ...root };
        const assignment: Record<string, unknown> = { [aliasKey]: entry as unknown };
        Object.assign(scoped, assignment);
        return evaluate(transform, scoped);
      });
    }
    case '$mergeObjects':
      return evaluateOperandArray(operand, root).reduce<Record<string, unknown>>((merged, value) => {
        if (typeof value === 'object' && value !== null && !Array.isArray(value)) {
          return { ...merged, ...(value as Record<string, unknown>) };
        }
        return merged;
      }, {});
    default:
      throw new Error(`unsupported expression operator: ${operator}`);
  }
}

function evaluateOperandArray(operand: unknown, root: Document): unknown[] {
  if (Array.isArray(operand)) return operand.map((item) => evaluate(item, root));
  return [evaluate(operand, root)];
}

function evaluateCond(operand: unknown, root: Document): unknown {
  if (!Array.isArray(operand)) throw new Error('$cond expects an array');
  const ifValue: unknown = operand[0];
  const thenValue: unknown = operand[1];
  const elseValue: unknown = operand[2];
  const first = ifValue === undefined ? undefined : evaluate(ifValue, root);
  const condition =
    typeof first === 'object' && first !== null && isOperatorObject(first)
      ? evaluate(first, root)
      : first;
  if (condition === true) return thenValue === undefined ? null : evaluate(thenValue, root);
  if (operand.length >= 3) return evaluate(elseValue, root);
  return null;
}

/**
 * An assignment value: a computed expression (`{$min: …}`) evaluates against the
 * pre-image, while a document with non-operator keys has its leaves evaluated.
 */
function evaluateComputed(value: unknown, root: Document): unknown {
  if (value instanceof Date) return value;
  if (value !== null && typeof value === 'object' && !Array.isArray(value)) {
    const keys = Object.keys(value);
    if (keys.length > 0 && keys.every((key) => key.startsWith('$'))) {
      return evaluate(value, root);
    }
    const out: Record<string, unknown> = {};
    for (const [key, entry] of Object.entries(value as Record<string, unknown>)) {
      out[key] = evaluateComputed(entry, root);
    }
    return out;
  }
  return evaluate(value, root);
}

/** Does a document satisfy one filter document? */
function matchesFilter(document: Document, filter: Document): boolean {
  for (const key of Object.keys(filter)) {
    const condition = rawGet(filter, key);
    if (key === '$and') {
      if (Array.isArray(condition)) {
        for (const clause of condition) {
          if (typeof clause !== 'object' || clause === null) continue;
          if (!matchesFilter(document, clause as Document)) return false;
        }
      }
      continue;
    }
    if (key === '$or') {
      if (Array.isArray(condition)) {
        const any = condition.some((clause) => {
          if (typeof clause !== 'object' || clause === null) return false;
          return matchesFilter(document, clause as Document);
        });
        if (!any) return false;
      }
      continue;
    }
    if (key === '$expr') {
      if (evaluate(condition, document) !== true) return false;
      continue;
    }
    if (!matchesCondition(document, key, condition)) return false;
  }
  return true;
}

function matchesCondition(document: Document, path: string, condition: unknown): boolean {
  const value = fieldValue(document, path);
  if (condition !== null && typeof condition === 'object' && !Array.isArray(condition) && !(condition instanceof Date)) {
    const object = condition as Record<string, unknown>;
    const operators = Object.keys(object);
    if (operators.length > 0 && operators.every((key) => key.startsWith('$'))) {
      const present = Object.prototype.hasOwnProperty.call(document, path.split('.')[0] ?? path);
      for (const operator of operators) {
        const operand = rawGet(object, operator);
        switch (operator) {
          case '$eq':
            if (!looseEquals(value, operand)) return false;
            break;
          case '$ne':
            if (looseEquals(value, operand)) return false;
            break;
          case '$lt':
            if (!(compare(value, operand) < 0)) return false;
            break;
          case '$lte':
            if (!(compare(value, operand) <= 0)) return false;
            break;
          case '$gt':
            if (!(compare(value, operand) > 0)) return false;
            break;
          case '$gte':
            if (!(compare(value, operand) >= 0)) return false;
            break;
          case '$in': {
            const list = Array.isArray(operand) ? operand : [];
            if (!list.some((entry) => looseEquals(value, entry))) return false;
            break;
          }
          case '$nin': {
            const list = Array.isArray(operand) ? operand : [];
            if (list.some((entry) => looseEquals(value, entry))) return false;
            break;
          }
          case '$exists':
            if (operand !== present) return false;
            break;
          case '$size': {
            const size = Array.isArray(value) ? value.length : -1;
            if (size !== numberOr(operand, -1)) return false;
            break;
          }
          default:
            throw new Error(`unsupported filter operator: ${operator}`);
        }
      }
      return true;
    }
  }
  if (value instanceof Date && condition instanceof Date) return value.getTime() === condition.getTime();
  // Mongo matches a scalar predicate against an array field by containment.
  if (Array.isArray(value)) return value.some((entry) => looseEquals(entry, condition));
  return looseEquals(value, condition);
}

/** Write one (possibly dotted) path. */
function assignPath(document: Document, path: string, value: unknown): void {
  if (!path.includes('.')) {
    document[path] = value;
    return;
  }
  const segments = path.split('.');
  let current: Document = document;
  for (let index = 0; index < segments.length - 1; index += 1) {
    const segment = segments[index] ?? '';
    const next: unknown = current[segment];
    if (typeof next !== 'object' || next === null) current[segment] = {};
    const child: unknown = current[segment];
    if (typeof child !== 'object' || child === null) return;
    current = child;
  }
  const leaf = segments[segments.length - 1] ?? '';
  const target = current as Record<string, unknown>;
  target[leaf] = value;
}

/** Remove one field, whatever its path shape. */
function removePath(document: Document, path: string): void {
  if (!path.includes('.')) {
    Reflect.deleteProperty(document, path);
    return;
  }
  let current: Document = document;
  const segments = path.split('.');
  for (let index = 0; index < segments.length - 1; index += 1) {
    const segment = segments[index] ?? '';
    const child: unknown = current[segment];
    if (typeof child !== 'object' || child === null) return;
    current = child;
  }
  const leaf = segments[segments.length - 1] ?? '';
  const target = current as Record<string, unknown>;
  Reflect.deleteProperty(target, leaf);
}

/** Apply one update, either document operators or a pipeline of stages. */
function applyUpdate(document: Document, update: unknown): void {
  if (Array.isArray(update)) {
    for (const stage of update) {
      if (typeof stage === 'object' && stage !== null) applyPipelineStage(document, stage as Document);
    }
    return;
  }
  if (typeof update !== 'object' || update === null) return;
  for (const operator of Object.keys(update)) {
    const operand = rawGet(update, operator);
    applyUpdateOperator(document, operator, operand);
  }
}

function applyUpdateOperator(document: Document, operator: string, operand: unknown): void {
  switch (operator) {
    case '$set':
      for (const [path, value] of Object.entries(operand as Record<string, unknown>)) {
        assignPath(document, path, evaluateComputed(value, document));
      }
      break;
    case '$unset':
      for (const path of Object.keys(operand as Record<string, unknown>)) {
        removePath(document, path);
      }
      break;
    case '$inc':
      for (const [path, value] of Object.entries(operand as Record<string, unknown>)) {
        document[path] = numberOr(fieldValue(document, path), 0) + numberOr(value, 0);
      }
      break;
    case '$push':
      for (const [path, value] of Object.entries(operand as Record<string, unknown>)) {
        const list = fieldValue(document, path);
        const array = Array.isArray(list) ? list : [];
        array.push(value);
        document[path] = array;
      }
      break;
    case '$addToSet':
      for (const [path, value] of Object.entries(operand as Record<string, unknown>)) {
        const list = fieldValue(document, path);
        const array = Array.isArray(list) ? list : [];
        if (!array.some((entry) => looseEquals(entry, value))) array.push(value);
        document[path] = array;
      }
      break;
    case '$pull':
      for (const [path, value] of Object.entries(operand as Record<string, unknown>)) {
        const list = fieldValue(document, path);
        if (!Array.isArray(list)) continue;
        document[path] = list.filter((entry) => !looseEquals(entry, value));
      }
      break;
    case '$min':
    case '$max':
      for (const [path, value] of Object.entries(operand as Record<string, unknown>)) {
        const current = numberOr(fieldValue(document, path), 0);
        const candidate = numberOr(value, 0);
        document[path] = operator === '$min' ? Math.min(current, candidate) : Math.max(current, candidate);
      }
      break;
    default:
      throw new Error(`unsupported update operator: ${operator}`);
  }
}

function applyPipelineStage(document: Document, stage: Document): void {
  const keys = Object.keys(stage);
  if (keys.length !== 1) throw new Error('pipeline stage must have one operator');
  const operator = keys[0] ?? '';
  const operand = rawGet(stage, operator);
  if (operator === '$set') {
    const assignments = operand as Record<string, unknown>;
    // Mongo evaluates every assignment against the PRE-image; a snapshot keeps
    // `stop_pending: {$cond:[owns_slot, …]}` from seeing the status this same
    // stage already wrote.
    const preImage = clone(document);
    const computed: [string, unknown][] = [];
    for (const [path, value] of Object.entries(assignments)) {
      computed.push([path, evaluateComputed(value, preImage)]);
    }
    for (const [path, value] of computed) assignPath(document, path, value);
    return;
  }
  if (operator === '$unset') {
    for (const path of Object.keys(operand as Record<string, unknown>)) removePath(document, path);
    return;
  }
  throw new Error(`unsupported pipeline stage: ${operator}`);
}

/** One in-memory collection. */
class FakeCollection {
  readonly documents: Document[] = [];

  constructor(readonly collectionName: string) {}

  insertOne(document: Document): Promise<void> {
    this.documents.push(clone(document));
    return Promise.resolve();
  }

  findOne(filter: Document, options: { readonly sort?: Document } = {}): Promise<Document | null> {
    const found = this.select(filter, options);
    const first = found[0];
    return Promise.resolve(first === undefined ? null : clone(first));
  }

  find(
    filter: Document = {},
    options: { readonly sort?: Document; readonly limit?: number; readonly projection?: Document } = {},
  ): { [Symbol.asyncIterator](): AsyncIterator<Document> } {
    const rows = this.select(filter, options).map((row) => project(row, options.projection));
    return {
      [Symbol.asyncIterator]: async function* (): AsyncGenerator<Document> {
        for (const row of rows) {
          await Promise.resolve();
          yield clone(row);
        }
      },
    };
  }

  countDocuments(filter: Document = {}): Promise<number> {
    return Promise.resolve(this.select(filter).length);
  }

  updateOne(
    filter: Document,
    update: Document | readonly Document[],
    options: { readonly upsert?: boolean } = {},
  ): Promise<{ matchedCount: number; modifiedCount: number }> {
    const rows = this.select(filter);
    const row = rows[0];
    if (row === undefined) {
      if (options.upsert === true) {
        const created: Document = {};
        applyUpdate(created, update);
        this.documents.push(created);
      }
      return Promise.resolve({ matchedCount: 0, modifiedCount: 0 });
    }
    const before = JSON.stringify(row);
    applyUpdate(row, update);
    return Promise.resolve({ matchedCount: 1, modifiedCount: JSON.stringify(row) === before ? 0 : 1 });
  }

  findOneAndUpdate(
    filter: Document,
    update: Document | readonly Document[],
    options: { readonly returnDocument?: 'before' | 'after'; readonly sort?: Document } = {},
  ): Promise<Document | null> {
    const sort = options.sort === undefined ? {} : { sort: options.sort };
    const rows = this.select(filter, sort);
    const row = rows[0];
    if (row === undefined) return Promise.resolve(null);
    const before = clone(row);
    applyUpdate(row, update);
    return Promise.resolve(options.returnDocument === 'after' ? clone(row) : before);
  }

  aggregate(pipeline: readonly Document[]): { toArray(): Promise<Document[]> } {
    let rows = this.documents.map((row) => clone(row));
    for (const stage of pipeline) {
      const keys = Object.keys(stage);
      const operator = keys[0] ?? '';
      const operand = rawGet(stage, operator);
      if (operator === '$match') {
        rows = rows.filter((row) => matchesFilter(row, operand as Document));
        continue;
      }
      if (operator === '$group') {
        const spec = operand as Record<string, unknown>;
        const id = evaluate(rawGet(spec, '_id'), {});
        const grouped: Document = { _id: id };
        for (const [field, expression] of Object.entries(spec)) {
          if (field === '_id') continue;
          let total = 0;
          for (const row of rows) {
            total += numberOr(evaluate({ $sum: expression }, row), 0);
          }
          grouped[field] = total;
        }
        rows = [grouped];
        continue;
      }
      throw new Error(`unsupported aggregation stage: ${operator}`);
    }
    return { toArray: (): Promise<Document[]> => Promise.resolve(rows) };
  }

  async command(command: Document): Promise<Document> {
    const updateName = rawGet(command, 'update');
    const distinctName = rawGet(command, 'distinct');
    if (typeof updateName === 'string' && updateName === this.collectionName) {
      const updates = rawGet(command, 'updates');
      if (!Array.isArray(updates) || updates.length === 0) return { n: 0, nModified: 0, ok: 1 };
      let n = 0;
      let nModified = 0;
      for (const entry of updates) {
        const q = rawGet(entry, 'q');
        const u = rawGet(entry, 'u');
        const result = await this.updateOne(q as Document, u as Document);
        n += result.matchedCount;
        nModified += result.modifiedCount;
      }
      return { n, nModified, ok: 1 };
    }
    if (typeof distinctName === 'string' && distinctName === this.collectionName) {
      const key = rawGet(command, 'key');
      const query = rawGet(command, 'query');
      const values: unknown[] = [];
      const queryFilter = typeof query === 'object' && query !== null ? query : {};
      for (const row of this.select(queryFilter)) {
        const value = fieldValue(row, typeof key === 'string' ? key : '');
        if (value !== undefined && !values.some((existing) => looseEquals(existing, value))) values.push(value);
      }
      return { values, ok: 1 };
    }
    throw new Error(`unsupported command: ${JSON.stringify(command)}`);
  }

  private select(filter: Document, options: { readonly sort?: Document } = {}): Document[] {
    let rows = this.documents.filter((row) => matchesFilter(row, filter));
    const sort = options.sort;
    if (sort !== undefined) {
      const sortEntries: [string, unknown][] = Object.entries(sort).map(([field, direction]) => [
        field,
        direction,
      ]);
      const entry = sortEntries[0];
      if (entry !== undefined) {
        const [field, direction] = entry;
        const factor = direction === -1 ? -1 : 1;
        rows = [...rows].sort((left, right) => factor * compare(fieldValue(left, field), fieldValue(right, field)));
      }
    }
    return rows;
  }
}

/**
 * Deep clone that preserves non-plain values (`Date`, BSON `Double`, `Buffer`):
 * `structuredClone` would strip their prototypes and change the stored type.
 */
function clone<T>(value: T): T {
  if (value === null || typeof value !== 'object') return value;
  if (value instanceof Date || value instanceof Buffer) return value;
  if (Array.isArray(value)) return (value as unknown[]).map((entry) => clone(entry)) as unknown as T;
  const prototype: unknown = Object.getPrototypeOf(value);
  if (prototype !== null && prototype !== Object.prototype) return value;
  const out: Record<string, unknown> = {};
  for (const [key, entry] of Object.entries(value as Record<string, unknown>)) {
    out[key] = clone(entry);
  }
  return out as T;
}

function project(row: Document, projection: Document | undefined): Document {
  if (projection === undefined) return row;
  const keys = Object.keys(projection);
  const out: Document = {};
  for (const field of keys) {
    const flag = rawGet(projection, field);
    if (flag === 1 || flag === true) {
      const assignment: Record<string, unknown> = { [field]: row[field] as unknown };
      Object.assign(out, assignment);
    } else if (flag === 0 || flag === false) {
      Reflect.deleteProperty(out, field);
    }
  }
  return out;
}

/** One in-memory database. */
class FakeDatabase {
  readonly collections = new Map<string, FakeCollection>();

  collection(name: string): FakeCollection {
    const existing = this.collections.get(name);
    if (existing !== undefined) return existing;
    const created = new FakeCollection(name);
    this.collections.set(name, created);
    return created;
  }

  async command(command: Document): Promise<Document> {
    const updateName = rawGet(command, 'update');
    const distinctName = rawGet(command, 'distinct');
    const target = typeof updateName === 'string' ? updateName : typeof distinctName === 'string' ? distinctName : '';
    return this.collection(target).command(command);
  }
}

/** A `Db`-shaped fake over two in-memory databases. */
interface FakeDb {
  readonly db: FakeDatabase;
  readonly dbSecondary: FakeDatabase;
  readonly client: unknown;
}

function fakeDb(): FakeDb {
  return { db: new FakeDatabase(), dbSecondary: new FakeDatabase(), client: null };
}

function asDb(fake: FakeDb): Db {
  return fake as unknown as Db;
}

/**
 * Present a fake collection to the ported functions, which type the driver's
 * `Collection<Document>` as `AnyCollection`.
 */
function coll(collection: FakeCollection): AnyCollection {
  return collection as unknown as AnyCollection;
}

// ── helpers for the state-machine tests ───────────────────────────────────

const PRODUCT = 'livemorph' as const;

interface UserRow {
  _id?: string;
  is_active?: boolean;
  token_version?: number;
  credit_balance?: number;
  bonus_balance?: number;
  tier?: string;
  plan?: string | null;
  /** The admission counter the slot machine reconciles. */
  active_sessions?: number;
  /** ABA guard bumped by every claim. */
  session_claim_epoch?: number;
  /** Durable per-session stop ids. */
  stopping_session_ids?: string[];
  billed_charges?: string[];
  refunded_charges?: string[];
}

function userRow(overrides: Partial<UserRow> = {}): Document {
  const base: Record<string, unknown> = {
    _id: 'user-1',
    is_active: true,
    token_version: 0,
    credit_balance: 100,
    bonus_balance: 0,
    tier: 'free',
    plan: null,
    ...overrides,
  };
  return base;
}

/**
 * Merge overrides, then REMOVE the keys the caller set to `undefined`: an absent
 * field is not the same as `null` (`docs/PARITY-SPEC.md` §2).
 */
function mergeOverrides(base: Document, overrides: Record<string, unknown>): Document {
  const merged: Document = { ...base };
  for (const [key, value] of Object.entries(overrides)) {
    if (value === undefined) {
      Reflect.deleteProperty(merged, key);
      continue;
    }
    merged[key] = value;
  }
  return merged;
}

function wsRow(overrides: Record<string, unknown> = {}): Document {
  return mergeOverrides(
    {
      _id: 'ws-1',
    user_id: 'user-1',
    model: 'lucy-2.1',
    intent_id: 'intent-1',
    decart_session_id: null,
    status: 'connecting',
    slot_claimed: true,
    started_at: new Date(Date.now() - 1_000),
    last_activity_at: new Date(),
      generation_seconds: new Double(0),
      credits_charged: new Double(0),
    },
    overrides,
  );
}

function intentRow(overrides: Record<string, unknown> = {}): Document {
  return mergeOverrides(
    {
      _id: 'intent-1',
    user_id: 'user-1',
    model: 'lucy-2.1',
    tier: 'standard',
      status: 'live',
      started_at: new Date(),
      last_activity_at: new Date(),
    },
    overrides,
  );
}

function cfg(overrides: Partial<Config> = {}): Config {
  return defaultConfig(overrides);
}

/** The config the responses are built against (https base, non-production). */
function appConfig(): Config {
  return cfg({ publicBaseUrl: 'https://example.test', rustEnv: 'development', allowCreditsAdjust: true });
}

// ── admission threshold (streaming.rs:37-44) ──────────────────────────────

describe('admission threshold — max(MIN_CREDITS_TO_START, first tick)', () => {
  test('standard tier floors at the operator minimum', () => {
    const config = cfg({ minCreditsToStart: 5, creditsPerSecond: 6, hdCreditMultiplier: 1.5 });
    expect(requiredCreditsToStart(config, 'standard')).toBe(6);
    expect(admissionCreditsSufficient(6, config, 'standard')).toBe(true);
    expect(admissionCreditsSufficient(5.999, config, 'standard')).toBe(false);
  });

  test('HD multiplies the first tick, and the floor still applies', () => {
    // 2 * 1.5 = 3, but the operator floor of 5 wins.
    const config = cfg({ minCreditsToStart: 5, creditsPerSecond: 2, hdCreditMultiplier: 1.5 });
    expect(requiredCreditsToStart(config, 'hd')).toBe(5);
    expect(admissionCreditsSufficient(5, config, 'hd')).toBe(true);
    expect(admissionCreditsSufficient(4.99, config, 'hd')).toBe(false);
    // With a smaller floor the multiplied first tick is what admits.
    const noFloor = cfg({ minCreditsToStart: 1, creditsPerSecond: 2, hdCreditMultiplier: 1.5 });
    expect(requiredCreditsToStart(noFloor, 'hd')).toBe(3);
    expect(admissionCreditsSufficient(3, noFloor, 'hd')).toBe(true);
    expect(admissionCreditsSufficient(2.99, noFloor, 'hd')).toBe(false);
    // The default 6 credits/second makes the HD first tick 9, above the floor.
    const higher = cfg();
    expect(requiredCreditsToStart(higher, 'hd')).toBe(9);
    expect(admissionCreditsSufficient(8.99, higher, 'hd')).toBe(false);
  });

  test('a larger operator minimum wins over the first tick', () => {
    const config = cfg({ minCreditsToStart: 500, creditsPerSecond: 2, hdCreditMultiplier: 1.5 });
    expect(requiredCreditsToStart(config, 'standard')).toBe(500);
  });
});

// ── staleness predicates (streaming.rs:46-110) ────────────────────────────

describe('staleness predicates', () => {
  const cutoff = new Date('2026-01-01T00:10:00Z');

  test('the periodic reaper also expires abandoned REST intents', () => {
    const filter = staleSessionFilter(cutoff);
    expect(filter['status']).toEqual({ $in: ['connecting', 'generating', 'live'] });
  });

  test('activity staleness accepts last_activity_at or the started_at fallback', () => {
    const stale = new Date('2026-01-01T00:09:00Z');
    const fresh = new Date('2026-01-01T00:11:00Z');
    const byActivity = wsRow({ last_activity_at: stale });
    const byStartedAt = wsRow({ last_activity_at: undefined, started_at: stale });
    const freshRow = wsRow({ last_activity_at: fresh });
    const noStartedAt = wsRow({ last_activity_at: undefined, started_at: fresh });
    expect(matchesFilter(byActivity, staleSessionFilter(cutoff))).toBe(true);
    expect(matchesFilter(byStartedAt, staleSessionFilter(cutoff))).toBe(true);
    expect(matchesFilter(freshRow, staleSessionFilter(cutoff))).toBe(false);
    expect(matchesFilter(noStartedAt, staleSessionFilter(cutoff))).toBe(false);
  });

  test('startup uses two horizons and marks this instance rows', () => {
    const now = new Date('2026-01-01T01:00:00Z');
    const filter = startupOrphanSessionFilter(now, 'instance-a', false);
    const or = rawGet(filter, '$or');
    const wsFilter: Document = Array.isArray(or) ? (or[0] as Document) : {};
    expect(wsFilter['status']).toEqual({ $in: ['connecting', 'generating'] });
    // 90 s heartbeat horizon for the WS row, 300 s for the intent row.
    expect(JSON.stringify(filter)).toContain(new Date(now.getTime() - 90_000).toISOString());
    expect(JSON.stringify(filter)).toContain(new Date(now.getTime() - 300_000).toISOString());
  });

  test('single_instance also matches every started row', () => {
    const now = new Date('2026-01-01T01:00:00Z');
    const filter = startupOrphanSessionFilter(now, 'instance-a', true);
    const or = rawGet(filter, '$or');
    const wsFilter: Document = Array.isArray(or) ? (or[0] as Document) : {};
    expect(JSON.stringify(wsFilter)).toContain('$lt');
  });
});

// ── slot claim CAS and the stop barrier (streaming.rs:151-185, :623-691) ──

describe('slot claim — one conditional $inc, gated on an empty stopping set', () => {
  test('claims while below the limit and bumps the claim epoch', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 0, session_claim_epoch: 0 }));
    const users = db.db.collection('users');
    expect(await claimSessionSlot(coll(users), 'user-1', 1)).toBe(1);
    const row = users.documents[0] as unknown as UserRow & { active_sessions: number; session_claim_epoch: number };
    expect(row.active_sessions).toBe(1);
    expect(row.session_claim_epoch).toBe(1);
  });

  test('rejects when the limit is already reached', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 1, session_claim_epoch: 0 }));
    expect(await claimSessionSlot(coll(db.db.collection('users')), 'user-1', 1)).toBe(0);
  });

  test('an acknowledged pending stop blocks every new admission', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(
      userRow({ active_sessions: 0, stopping_session_ids: ['ws-other'] }),
    );
    expect(await claimSessionSlot(coll(db.db.collection('users')), 'user-1', 4)).toBe(0);
  });

  test('commit only lands while the row is still connecting', async () => {
    const db = fakeDb();
    const sessions = db.db.collection('morph_sessions');
    sessions.documents.push(wsRow({ status: 'connecting', slot_claimed: false }));
    expect(await commitConnectingSlot(coll(sessions), 'user-1', 'ws-1')).toBe(true);
    expect((sessions.documents[0] as unknown as { slot_claimed: boolean }).slot_claimed).toBe(true);

    sessions.documents.push(wsRow({ _id: 'ws-2', status: 'generating' }));
    expect(await commitConnectingSlot(coll(sessions), 'user-1', 'ws-2')).toBe(false);
  });
});

describe('end / release / ack — the durable stop barrier', () => {
  test('ends the row, releases the slot and installs the stopping id', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 1 }));
    db.db.collection('morph_sessions').documents.push(wsRow({ status: 'connecting' }));
    const outcome = await endSessionRowAndRelease(asDb(db), PRODUCT, 'user-1', 'ws-1', 'connecting', 'client');
    expect(outcome).toEqual({ transitioned: true, slot_released: true });
    const row = db.db.collection('morph_sessions').documents[0] as unknown as {
      status: string;
      end_reason: string;
      stop_pending: boolean;
    };
    expect(row.status).toBe('ended');
    expect(row.end_reason).toBe('client');
    expect(row.stop_pending).toBe(true);
    const user = db.db.collection('users').documents[0] as unknown as {
      active_sessions: number;
      stopping_session_ids: string[];
    };
    expect(user.active_sessions).toBe(0);
    expect(user.stopping_session_ids).toEqual(['ws-1']);
  });

  test('rest_end_status_filter widens connecting or generating', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 1 }));
    // The row was promoted to "generating" between the REST read and the write.
    db.db.collection('morph_sessions').documents.push(wsRow({ status: 'generating' }));
    const outcome = await endSessionRowAndRelease(asDb(db), PRODUCT, 'user-1', 'ws-1', 'connecting', 'client');
    expect(outcome.transitioned).toBe(true);
    expect(outcome.slot_released).toBe(true);
  });

  test('a second writer gets no transition and never double-releases', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 1 }));
    db.db.collection('morph_sessions').documents.push(wsRow({ status: 'connecting' }));
    await endSessionRowAndRelease(asDb(db), PRODUCT, 'user-1', 'ws-1', 'connecting', 'client');
    const second = await endSessionRowAndRelease(asDb(db), PRODUCT, 'user-1', 'ws-1', 'connecting', 'client');
    expect(second).toEqual({ transitioned: false, slot_released: false });
    const user = db.db.collection('users').documents[0] as unknown as { active_sessions: number };
    expect(user.active_sessions).toBe(0);
  });

  test('an unclaimed row never releases another session slot', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 1 }));
    db.db.collection('morph_sessions').documents.push(wsRow({ status: 'connecting', slot_claimed: false }));
    const outcome = await endSessionRowAndRelease(asDb(db), PRODUCT, 'user-1', 'ws-1', 'connecting', 'claim_commit_failed');
    expect(outcome).toEqual({ transitioned: true, slot_released: false });
    const user = db.db.collection('users').documents[0] as unknown as { active_sessions: number };
    expect(user.active_sessions).toBe(1);
  });

  test('the release is clamped at zero', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 0 }));
    db.db.collection('morph_sessions').documents.push(wsRow({ status: 'generating' }));
    await endSessionRowAndRelease(asDb(db), PRODUCT, 'user-1', 'ws-1', 'generating', 'reaper_timeout');
    const user = db.db.collection('users').documents[0] as unknown as { active_sessions: number };
    expect(user.active_sessions).toBe(0);
  });

  test('acknowledgement clears stop_pending and pulls the id, idempotently', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(
      userRow({ active_sessions: 0, stopping_session_ids: ['ws-1'] }),
    );
    db.db.collection('morph_sessions').documents.push(wsRow({ status: 'ended', stop_pending: true }));
    expect(await finishPendingSessionStop(asDb(db), PRODUCT, 'user-1', 'ws-1')).toBe(true);
    const row = db.db.collection('morph_sessions').documents[0] as unknown as {
      stop_pending: boolean;
      stopped_at: Date;
    };
    expect(row.stop_pending).toBe(false);
    expect(row.stopped_at).toBeInstanceOf(Date);
    const user = db.db.collection('users').documents[0] as unknown as { stopping_session_ids: string[] };
    expect(user.stopping_session_ids).toEqual([]);
    // A repeat acknowledgement is a no-op, not an error.
    expect(await finishPendingSessionStop(asDb(db), PRODUCT, 'user-1', 'ws-1')).toBe(false);
  });

  test('one pending stop blocks admission until it is acknowledged', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(
      userRow({ active_sessions: 0, stopping_session_ids: ['ws-1'] }),
    );
    db.db.collection('morph_sessions').documents.push(wsRow({ status: 'ended', stop_pending: true }));
    expect(await claimSessionSlot(coll(db.db.collection('users')), 'user-1', 1)).toBe(0);
    await finishPendingSessionStop(asDb(db), PRODUCT, 'user-1', 'ws-1');
    expect(await claimSessionSlot(coll(db.db.collection('users')), 'user-1', 1)).toBe(1);
  });
});

// ── the reaper and startup cleanup (streaming.rs:518-621) ──────────────────

describe('reaper and startup cleanup', () => {
  test('a stale WS row is ended with the durable barrier and released once', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 1 }));
    db.db.collection('morph_sessions').documents.push(
      wsRow({ status: 'generating', last_activity_at: new Date(Date.now() - 11 * 60_000) }),
    );
    const reaped = await reapStaleSessions(asDb(db), PRODUCT, null, new Date(Date.now() - 10 * 60_000));
    expect(reaped).toBe(1);
    const row = db.db.collection('morph_sessions').documents[0] as unknown as {
      status: string;
      end_reason: string;
      stop_pending: boolean;
    };
    expect(row.status).toBe('ended');
    expect(row.end_reason).toBe('reaper_timeout');
    expect(row.stop_pending).toBe(true);
    const user = db.db.collection('users').documents[0] as unknown as { active_sessions: number };
    expect(user.active_sessions).toBe(0);
  });

  test('a heartbeating row is never reaped', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 1 }));
    db.db.collection('morph_sessions').documents.push(wsRow({ status: 'generating', last_activity_at: new Date() }));
    expect(await reapStaleSessions(asDb(db), PRODUCT, null, new Date(Date.now() - 10 * 60_000))).toBe(0);
  });

  test('an abandoned REST intent expires too (the reaper includes "live")', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 0 }));
    db.db.collection('morph_sessions').documents.push(
      intentRow({ last_activity_at: new Date(Date.now() - 11 * 60_000) }),
    );
    expect(await reapStaleSessions(asDb(db), PRODUCT, null, new Date(Date.now() - 10 * 60_000))).toBe(1);
  });

  test('startup cleanup marks this instance rows with a server_restart reason', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 1 }));
    db.db.collection('morph_sessions').documents.push(
      wsRow({ status: 'connecting', instance_id: 'instance-a', last_activity_at: new Date(Date.now() - 5 * 60_000) }),
    );
    const count = await cleanupStartupOrphans(asDb(db), PRODUCT, null, new Date(), 'instance-a', false);
    expect(count).toBe(1);
    const row = db.db.collection('morph_sessions').documents[0] as unknown as { end_reason: string };
    expect(row.end_reason).toBe('server_restart');
  });

  test('startup cleanup judges a foreign replica row by the same heartbeat evidence', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 1 }));
    // Fresh heartbeats keep another replica's row alive: `activity_stale_filter`
    // is the shared evidence for rows without a matching instance id.
    db.db.collection('morph_sessions').documents.push(
      wsRow({ status: 'connecting', instance_id: 'instance-b', last_activity_at: new Date() }),
    );
    expect(await cleanupStartupOrphans(asDb(db), PRODUCT, null, new Date(), 'instance-a', false)).toBe(0);
    // Once that heartbeat goes quiet past the 90 s horizon, either replica may
    // reap it.
    db.db.collection('morph_sessions').documents[0] = wsRow({
      status: 'connecting',
      instance_id: 'instance-b',
      last_activity_at: new Date(Date.now() - 5 * 60_000),
    });
    expect(await cleanupStartupOrphans(asDb(db), PRODUCT, null, new Date(), 'instance-a', false)).toBe(1);
  });
});

// ── stop-barrier reconciliation and the slot healer (streaming.rs:743-970) ─

describe('reconciliation', () => {
  test('reconstructs a lost barrier without decrementing the counter twice', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 0 }));
    db.db.collection('morph_sessions').documents.push(wsRow({ status: 'ended', stop_pending: true }));
    expect(await reconcileStoppingSessionIds(asDb(db), PRODUCT, new Date())).toBe(1);
    const user = db.db.collection('users').documents[0] as unknown as {
      active_sessions: number;
      stopping_session_ids: string[];
    };
    expect(user.stopping_session_ids).toEqual(['ws-1']);
    expect(user.active_sessions).toBe(0);
  });

  test('a false-marker leftover is repaired immediately', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(
      userRow({ active_sessions: 0, stopping_session_ids: ['ws-1'] }),
    );
    db.db.collection('morph_sessions').documents.push(wsRow({ status: 'ended', stop_pending: false }));
    expect(await reconcileStoppingSessionIds(asDb(db), PRODUCT, new Date())).toBe(1);
    const user = db.db.collection('users').documents[0] as unknown as { stopping_session_ids: string[] };
    expect(user.stopping_session_ids).toEqual([]);
  });

  test('the healer refuses to zero the last slot while a stop is unacknowledged', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 1, session_claim_epoch: 0 }));
    db.db.collection('morph_sessions').documents.push(wsRow({ status: 'ended', stop_pending: true }));
    expect(await reconcileSessionSlotClaim(asDb(db), PRODUCT, 'user-1')).toBe(false);
    const user = db.db.collection('users').documents[0] as unknown as { active_sessions: number };
    expect(user.active_sessions).toBe(1);
  });

  test('the healer refuses to heal while a claim is still pending its commit', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 1, session_claim_epoch: 0 }));
    db.db.collection('morph_sessions').documents.push(wsRow({ status: 'connecting', slot_claimed: false }));
    expect(await reconcileSessionSlotClaim(asDb(db), PRODUCT, 'user-1')).toBe(false);
  });

  test('the healer repairs a stale counter on a quiescent user', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 3, session_claim_epoch: 7 }));
    db.db.collection('morph_sessions').documents.push(wsRow({ status: 'generating' }));
    expect(await reconcileSessionSlotClaim(asDb(db), PRODUCT, 'user-1')).toBe(true);
    const user = db.db.collection('users').documents[0] as unknown as { active_sessions: number };
    expect(user.active_sessions).toBe(1);
  });

  test('the healer does nothing when the observation matches', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 1, session_claim_epoch: 7 }));
    db.db.collection('morph_sessions').documents.push(wsRow({ status: 'generating' }));
    expect(await reconcileSessionSlotClaim(asDb(db), PRODUCT, 'user-1')).toBe(false);
  });

  test('the claim-epoch guard rejects a stale CAS write', () => {
    const filter = slotClaimCasFilter('user-1', 3, 7);
    expect(rawGet(filter, '_id')).toBe('user-1');
    expect(JSON.stringify(filter)).toContain('session_claim_epoch');
  });
});

// ── the W row's promotion, release and activity touch ─────────────────────

describe('W row promotion, release and heartbeat', () => {
  test('note_upstream_generation only promotes an active row', async () => {
    const db = fakeDb();
    const sessions = db.db.collection('morph_sessions');
    sessions.documents.push(wsRow({ status: 'connecting' }));
    sessions.documents.push(wsRow({ _id: 'ws-ended', status: 'ended' }));
    expect(await noteUpstreamGeneration(asDb(db), PRODUCT, 'ws-1', 'decart-1')).toBe(true);
    expect((sessions.documents[0] as unknown as { status: string }).status).toBe('generating');
    expect((sessions.documents[0] as unknown as { decart_session_id: string }).decart_session_id).toBe('decart-1');
    // A late provider event must not resurrect an ended row.
    expect(await noteUpstreamGeneration(asDb(db), PRODUCT, 'ws-ended', 'decart-1')).toBe(false);
  });

  test('mark_session_ended releases the slot for a claimed row', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 1 }));
    db.db.collection('morph_sessions').documents.push(wsRow({ status: 'generating' }));
    await markSessionEnded(asDb(db), PRODUCT, 'user-1', 'ws-1', 'client_or_upstream_closed');
    const row = db.db.collection('morph_sessions').documents[0] as unknown as { status: string; end_reason: string };
    expect(row.status).toBe('ended');
    expect(row.end_reason).toBe('client_or_upstream_closed');
    const user = db.db.collection('users').documents[0] as unknown as { active_sessions: number };
    expect(user.active_sessions).toBe(0);
  });

  test('mark_session_ended pays its acknowledgement when another writer ended the row', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(
      userRow({ active_sessions: 0, stopping_session_ids: ['ws-1'] }),
    );
    db.db.collection('morph_sessions').documents.push(wsRow({ status: 'ended', stop_pending: true }));
    await markSessionEnded(asDb(db), PRODUCT, 'user-1', 'ws-1', 'client_or_upstream_closed');
    const row = db.db.collection('morph_sessions').documents[0] as unknown as { stop_pending: boolean };
    expect(row.stop_pending).toBe(false);
    const user = db.db.collection('users').documents[0] as unknown as { stopping_session_ids: string[] };
    expect(user.stopping_session_ids).toEqual([]);
  });

  test('mark_session_ended never releases an unclaimed row', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 1 }));
    db.db.collection('morph_sessions').documents.push(wsRow({ status: 'connecting', slot_claimed: false }));
    await markSessionEnded(asDb(db), PRODUCT, 'user-1', 'ws-1', 'claim_commit_failed');
    const user = db.db.collection('users').documents[0] as unknown as { active_sessions: number };
    expect(user.active_sessions).toBe(1);
  });

  test('the heartbeat touches W and the linked intent, and never an ended intent', async () => {
    const db = fakeDb();
    const sessions = db.db.collection('morph_sessions');
    sessions.documents.push(wsRow({ status: 'generating', last_activity_at: new Date(Date.now() - 60_000) }));
    sessions.documents.push(intentRow({ last_activity_at: new Date(Date.now() - 60_000) }));
    const now = new Date();
    await touchLinkedSessionActivity(asDb(db), PRODUCT, 'user-1', 'ws-1', 'intent-1', now);
    expect((sessions.documents[0] as unknown as { last_activity_at: Date }).last_activity_at.getTime()).toBe(now.getTime());
    expect((sessions.documents[1] as unknown as { last_activity_at: Date }).last_activity_at.getTime()).toBe(now.getTime());

    // An ended intent is never resurrected by a stray touch.
    sessions.documents[1] = intentRow({ status: 'ended', last_activity_at: new Date(Date.now() - 60_000) });
    const later = new Date(now.getTime() + 1_000);
    await touchLinkedSessionActivity(asDb(db), PRODUCT, 'user-1', 'ws-1', 'intent-1', later);
    expect((sessions.documents[1] as unknown as { last_activity_at: Date }).last_activity_at.getTime()).not.toBe(later.getTime());
  });

  test('a miss on the W row stops the heartbeat before the intent is touched', async () => {
    const db = fakeDb();
    const sessions = db.db.collection('morph_sessions');
    sessions.documents.push(intentRow({ last_activity_at: new Date(Date.now() - 60_000) }));
    await touchLinkedSessionActivity(asDb(db), PRODUCT, 'user-1', 'ws-missing', 'intent-1', new Date());
    expect((sessions.documents[0] as unknown as { last_activity_at: Date }).last_activity_at.getTime()).toBeLessThan(
      Date.now() - 59_000,
    );
  });

  test('registration liveness requires the W row and a live intent', async () => {
    const db = fakeDb();
    const sessions = db.db.collection('morph_sessions');
    sessions.documents.push(wsRow({ status: 'connecting' }));
    sessions.documents.push(intentRow());
    expect(await registrationIsLive(coll(sessions), 'user-1', 'ws-1', 'intent-1')).toBe(true);
    sessions.documents[1] = intentRow({ status: 'ended' });
    expect(await registrationIsLive(coll(sessions), 'user-1', 'ws-1', 'intent-1')).toBe(false);
    sessions.documents[0] = wsRow({ status: 'ended' });
    expect(await registrationIsLive(coll(sessions), 'user-1', 'ws-1', 'intent-1')).toBe(false);
    // Legacy clients with no intent id only need the W row.
    sessions.documents[1] = intentRow({ status: 'ended' });
    sessions.documents[0] = wsRow({ status: 'connecting', intent_id: null });
    expect(await registrationIsLive(coll(sessions), 'user-1', 'ws-1', null)).toBe(true);
  });

  test('watermark recovery needs the owner predicate', async () => {
    const db = fakeDb();
    const sessions = db.db.collection('morph_sessions');
    sessions.documents.push(wsRow({ decart_session_id: 'decart-1', billed_watermark: 999 }));
    // An earlier WS row of THIS user for the same Decart session resumes its
    // watermark; another user's row must never be read (proxy.rs:1163-1164).
    sessions.documents.push(
      wsRow({ _id: 'ws-other', user_id: 'user-2', decart_session_id: 'decart-1', billed_watermark: 12.5 }),
    );
    sessions.documents.push(
      wsRow({ _id: 'ws-reconnect', user_id: 'user-1', decart_session_id: 'decart-1', billed_watermark: 42 }),
    );
    expect(await previousBillingWatermark(asDb(db), PRODUCT, 'user-1', 'ws-1', 'decart-1')).toBe(42);
    expect(await previousBillingWatermark(asDb(db), PRODUCT, 'user-2', 'ws-1', 'decart-1')).toBe(12.5);
  });
});

// ── the billing watermark (proxy.rs:1860-1938) ────────────────────────────

describe('generation charge plan — watermark, not a counter', () => {
  test('ticks bill complete seconds only', () => {
    const plan = generationChargePlan('epoch', 0, 10, false);
    expect(plan.watermark).toBe(10);
    expect(plan.charges).toHaveLength(10);
    expect(plan.charges[0]?.charge_id).toBe('epoch:second:1');
    expect(plan.charges[9]?.charge_id).toBe('epoch:second:10');
    expect(plan.charges[9]?.delta_secs).toBe(1);
  });

  test('a fractional tick floors its watermark', () => {
    const plan = generationChargePlan('epoch', 0, 10.5, false);
    expect(plan.watermark).toBe(10);
    expect(plan.charges).toHaveLength(10);
  });

  test('only generation_ended bills the fractional tail', () => {
    const plan = generationChargePlan('epoch', 10, 10.5, true);
    expect(plan.watermark).toBe(10.5);
    expect(plan.charges).toHaveLength(1);
    expect(plan.charges[0]?.charge_id).toBe('epoch:second:10.5');
    expect(plan.charges[0]?.delta_secs).toBeCloseTo(0.5, 10);
  });

  test('repeating a terminal event replays the same id, never a new fee', () => {
    const first = generationChargePlan('epoch', 10, 10.5, true);
    const replay = generationChargePlan('epoch', first.watermark, 10.5, true);
    expect(replay.charges).toHaveLength(0);
    expect(replay.watermark).toBe(10.5);
  });

  test('full-second ids are shared between the tick and final paths', () => {
    const tick = generationChargePlan('epoch', 0, 5, false);
    const final = generationChargePlan('epoch', tick.watermark, 5, true);
    expect(tick.charges.map((charge) => charge.charge_id)).toEqual([
      'epoch:second:1',
      'epoch:second:2',
      'epoch:second:3',
      'epoch:second:4',
      'epoch:second:5',
    ]);
    expect(final.charges).toHaveLength(0);
  });

  test('a tick below the recorded watermark bills nothing', () => {
    const plan = generationChargePlan('epoch', 7, 7, false);
    expect(plan.charges).toHaveLength(0);
    expect(plan.watermark).toBe(7);
  });

  test('non-finite inputs produce an empty plan echoing the input', () => {
    const plan = generationChargePlan('epoch', Number.NaN, 5, false);
    expect(plan.charges).toHaveLength(0);
    expect(plan.watermark).toEqual(Number.NaN);
  });

  test('the operation and ledger identity namespaces are stable', () => {
    expect(chargeOperationId('user-1', 'epoch', 'epoch:second:1')).toBe('user-1:epoch:epoch:second:1');
    expect(chargeLedgerRef('epoch', 'epoch:second:1')).toBe('epoch:epoch:second:1');
  });
});

// ── the exactly-once wallet debit (proxy.rs:2162-2404) ────────────────────

describe('chargeUser', () => {
  test('bonus is spent before credits in one atomic debit', async () => {
    const db = fakeDb();
    const config = appConfig();
    const users = db.db.collection('users');
    users.documents.push(userRow({ credit_balance: 10, bonus_balance: 4 }));
    await chargeUser(asDb(db), config, 'user-1', 6, 1, 'epoch', 'epoch:second:1', PRODUCT);
    const row = users.documents[0] as unknown as {
      credit_balance: number;
      bonus_balance: number;
      billed_charges: string[];
      charge_operations: Document[];
    };
    expect(row.bonus_balance).toBe(0);
    expect(row.credit_balance).toBe(8);
    expect(row.billed_charges).toEqual(['epoch:second:1']);
    const operation = row.charge_operations[0] as unknown as {
      _id: string;
      bonus_debit: number;
      credit_debit: number;
      amount: number;
    };
    expect(operation.bonus_debit).toBe(4);
    expect(operation.credit_debit).toBe(2);
    expect(operation.amount).toBe(6);
  });

  test('a replayed charge neither re-debits nor changes the split', async () => {
    const db = fakeDb();
    const config = appConfig();
    const users = db.db.collection('users');
    users.documents.push(userRow({ credit_balance: 10, bonus_balance: 4 }));
    await chargeUser(asDb(db), config, 'user-1', 6, 1, 'epoch', 'epoch:second:1', PRODUCT);
    await chargeUser(asDb(db), config, 'user-1', 6, 1, 'epoch', 'epoch:second:1', PRODUCT);
    const row = users.documents[0] as unknown as {
      credit_balance: number;
      bonus_balance: number;
      charge_operations: unknown[];
    };
    expect(row.credit_balance).toBe(8);
    expect(row.bonus_balance).toBe(0);
    expect(row.charge_operations).toHaveLength(1);
  });

  test('an insufficient balance is reported as insufficient_credits', () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ credit_balance: 1 }));
    expect(chargeUser(asDb(db), appConfig(), 'user-1', 6, 1, 'epoch', 'epoch:second:1', PRODUCT)).rejects.toThrow(
      'insufficient_credits',
    );
  });

  test('a non-positive amount is a no-op', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow());
    await chargeUser(asDb(db), appConfig(), 'user-1', 0, 1, 'epoch', 'epoch:second:1', PRODUCT);
    const row = db.db.collection('users').documents[0] as unknown as { credit_balance: number };
    expect(row.credit_balance).toBe(100);
  });

  test('a refunded charge never re-debits', () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(
      userRow({ credit_balance: 10, refunded_charges: ['epoch:second:1'] }),
    );
    expect(
      chargeUser(asDb(db), appConfig(), 'user-1', 6, 1, 'epoch', 'epoch:second:1', PRODUCT),
    ).rejects.toThrow('platform_budget_exhausted: charge was already refunded');
    const row = db.db.collection('users').documents[0] as unknown as { credit_balance: number };
    expect(row.credit_balance).toBe(10);
  });

  test('every debit writes one usage ledger row', async () => {
    const db = fakeDb();
    const users = db.db.collection('users');
    users.documents.push(userRow({ credit_balance: 20 }));
    await chargeUser(asDb(db), appConfig(), 'user-1', 6, 1, 'epoch', 'epoch:second:1', PRODUCT);
    await chargeUser(asDb(db), appConfig(), 'user-1', 6, 1, 'epoch', 'epoch:second:2', PRODUCT);
    const ledger = db.db.collection('credit_ledger');
    expect(ledger.documents).toHaveLength(2);
    const entry = ledger.documents[0] as unknown as { kind: string; delta: number; ref_id: string; note: string };
    expect(entry.kind).toBe('usage');
    expect(entry.delta).toBe(-6);
    expect(entry.ref_id).toBe('epoch:epoch:second:1');
    expect(entry.note).toBe('decart generation_tick');
  });
});

// ── the realtime wire frames (proxy.rs:189-459) ───────────────────────────

describe('nonfatal validation events', () => {
  test('prompt answers on the prompt_ack channel and echoes the prompt', () => {
    const event = nonfatalValidationEvent('prompt', 'a cat', 'prompt_too_long');
    expect(event).toEqual({ type: 'prompt_ack', success: false, error: 'prompt_too_long', prompt: 'a cat' });
  });

  test('set_image answers on the set_image_ack channel', () => {
    expect(nonfatalValidationEvent('set_image', null, 'frame_too_large')).toEqual({
      type: 'set_image_ack',
      success: false,
      error: 'frame_too_large',
    });
  });

  test('everything else answers on the validation_ack channel', () => {
    expect(nonfatalValidationEvent('answer', null, 'unknown_message_type')).toEqual({
      type: 'validation_ack',
      success: false,
      error: 'unknown_message_type',
    });
    expect(nonfatalValidationEvent(null, null, 'invalid_json')).toEqual({
      type: 'validation_ack',
      success: false,
      error: 'invalid_json',
    });
  });

  test('success is a boolean false, never the string "false"', () => {
    const event = nonfatalValidationEvent('answer', null, 'unknown_message_type');
    expect(event['success']).toBe(false);
  });
});

describe('prompt ack correlation', () => {
  test('a provider ack without a prompt borrows the pending one', () => {
    const correlator = new PromptAckCorrelator();
    expect(correlator.track('a cat')).toBe(true);
    const ack: Record<string, unknown> = { type: 'prompt_ack', success: true };
    expect(correlator.correlate(ack)).toBe(true);
    expect(ack['prompt']).toBe('a cat');
    expect(correlator.pendingCount).toBe(0);
  });

  test('a supplied prompt consumes the matching pending entry', () => {
    const correlator = new PromptAckCorrelator();
    correlator.track('a cat');
    correlator.track('a dog');
    const ack: Record<string, unknown> = { type: 'prompt_ack', success: true, prompt: 'a dog' };
    expect(correlator.correlate(ack)).toBe(false);
    expect(correlator.pendingCount).toBe(1);
  });

  test('the deque is bounded at 256 pending prompts', () => {
    const correlator = new PromptAckCorrelator();
    for (let index = 0; index < 256; index += 1) expect(correlator.track(`p${index}`)).toBe(true);
    expect(correlator.track('overflow')).toBe(false);
  });

  test('only prompt_ack frames are rewritten', () => {
    const correlator = new PromptAckCorrelator();
    correlator.track('a cat');
    const other: Record<string, unknown> = { type: 'generation_tick', seconds: 1 };
    expect(correlator.correlate(other)).toBe(false);
    expect(correlator.pendingCount).toBe(1);
  });
});

describe('subprotocol credential parsing', () => {
  /** Their `parseLivekitProtocols` answers with a `HandshakeResult`. */
  function parsed(header: string | null): { credential: string | null; negotiate: string | null } {
    const result = parseLivekitProtocols(header);
    if (!result.ok) throw new Error(result.failure.message);
    return result.value;
  }

  test('the marker is selected without the credential', () => {
    const auth = parsed('livekit, livemorph-auth.secret-token');
    expect(auth.negotiate).toBe('livekit');
    expect(auth.credential).toBe('secret-token');
  });

  test('the api_key and bearer prefixes are also accepted', () => {
    expect(parsed('api_key.abc').credential).toBe('abc');
    expect(parsed('bearer.abc').credential).toBe('abc');
  });

  test('two different credentials are ambiguous', () => {
    expect(() => parsed('livemorph-auth.a, livemorph-auth.b')).toThrow(
      'ambiguous realtime subprotocol credentials',
    );
  });

  test('a credential over 512 bytes is rejected', () => {
    expect(() => parsed(`livemorph-auth.${'x'.repeat(513)}`)).toThrow(
      'invalid realtime subprotocol credential',
    );
  });

  test('a credential with a control character is rejected', () => {
    expect(() => parsed('livemorph-auth.ab\tc')).toThrow('invalid realtime subprotocol credential');
  });

  test('an absent header yields neither marker nor credential', () => {
    expect(parsed(null)).toEqual({ credential: null, negotiate: null });
  });
});

describe('ByteBudget / SignalingChannel', () => {
  test('rejects overfill and recovers after a receive', async () => {
    // 8 messages of capacity, 10 bytes of budget: `12345` + `67890` fills it.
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
    expect(channel.budget.usedBytes).toBe(0);
  });

  test('a failed transfer refunds its bytes', async () => {
    // One slot of capacity and a generous byte cap, so a failure can only come
    // from the queue rather than the budget.
    const channel = new SignalingChannel(1, 100);
    expect(channel.trySend('a')).toBe(true);
    // `try_send_text` on a full queue refunds (`proxy.rs:74-79`).
    expect(channel.trySend('b')).toBe(false);
    expect(channel.budget.usedBytes).toBe(1);
    channel.dispose();
    // `BudgetReservation::drop` (`proxy.rs:21-30`): an unsuccessful send always
    // returns its bytes, because `select!` drops the losing send future.
    expect(await channel.send('c')).toBe(false);
    expect(channel.budget.usedBytes).toBe(1);
    // The queued message itself is untouched by either failed transfer.
    expect(await channel.recv()).toBe('a');
  });

  test('the budget rejects an overflow instead of wrapping', () => {
    const budget = new ByteBudget(10);
    expect(budget.reserve(Number.MAX_SAFE_INTEGER)).toBe(false);
    expect(budget.reserve(10)).toBe(true);
    expect(budget.reserve(1)).toBe(false);
    budget.release(10);
    expect(budget.reserve(1)).toBe(true);
  });
});

// ── route handlers over an in-memory store ────────────────────────────────

function headerReader(map: Readonly<Record<string, string>>): { get(name: string): string | null } {
  const entries = new Map<string, string>();
  for (const [key, value] of Object.entries(map)) entries.set(key.toLowerCase(), value);
  return { get: (name: string): string | null => entries.get(name.toLowerCase()) ?? null };
}

function request(overrides: Partial<HandlerRequest> = {}): HandlerRequest {
  return {
    headers: headerReader({}),
    rawQuery: '',
    body: null,
    params: {},
    peerAddress: null,
    rawBody: null,
    ...overrides,
  };
}

function authorized(
  base: HandlerRequest,
  product: 'livemorph' | 'secondary' = 'livemorph',
): HandlerRequest {
  const config = cfg();
  const token = issuePairFor(config, 'user-1', 'user@example.com', product, 0).access_token;
  return {
    ...base,
    headers: headerReader({ authorization: `Bearer ${token}`, 'x-frontend-id': product }),
  };
}

/**
 * The test app context. `rustEnv: development` + `allowCreditsAdjust` disables
 * the platform-budget enforcement so the wallet math does not need a wallet;
 * `publicBaseUrl` is the https form the response URLs are built from.
 */
function authApp(fake: FakeDb): { db: Db; config: Config } {
  return {
    db: asDb(fake),
    config: cfg({ publicBaseUrl: 'https://example.test', rustEnv: 'development', allowCreditsAdjust: true }),
  };
}

describe('POST /streaming/session-start', () => {
  test('creates the intent row and returns the handshake credential', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow());
    const app = authApp(db);
    const response = await sessionStart(authorized(request({ body: { model: 'lucy-2.1' } })), app);
    expect(response.status).toBe(200);
    const body = response.body as Record<string, unknown>;
    expect(typeof body['api_key']).toBe('string');
    // `new_id() + new_id()`, and Rust's `new_id` is `Uuid::new_v4().to_string()`
    // — the DASHED form, so the credential is 72 characters. The spec's
    // "64 hex chars" note (`streaming.md` §4.1) is wrong about the form.
    expect((body['api_key'] as string).length).toBe(72);
    expect(body['model']).toBe('lucy-2.1');
    expect(body['realtime_url']).toBe('wss://example.test/api/v1/realtime');
    expect(body['realtime_base_url']).toBe('wss://example.test/api/v1/realtime');
    expect(body['product']).toBe('livemorph');
    expect((body['credits'] as Record<string, unknown>)['total']).toBe(100);
    expect((body['credits'] as Record<string, unknown>)['remaining']).toBe(100);

    const sessions = db.db.collection('morph_sessions').documents;
    expect(sessions).toHaveLength(1);
    const row = sessions[0] as unknown as { status: string; tier: string; credits_burned: unknown };
    expect(row.status).toBe('live');
    expect(row.tier).toBe('standard');
    // `credits_burned: 0.0` is a BSON Double, not an Int32.
    expect(row.credits_burned).toBeInstanceOf(Double);
  });

  test('an unknown model is a 400 before any credential is minted', () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow());
    expect(
      sessionStart(authorized(request({ body: { model: 'nope-9' } })), authApp(db)),
    ).rejects.toThrow('bad request: unknown model');
    expect(db.db.collection('morph_sessions').documents).toHaveLength(0);
  });

  test('HD without entitlement is a 403', () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow());
    expect(
      sessionStart(authorized(request({ body: { tier: 'hd' } })), authApp(db)),
    ).rejects.toThrow('forbidden: HD tier requires an eligible paid plan');
  });

  test('an empty wallet is a 402 insufficient credits', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ credit_balance: 0 }));
    const error = await sessionStart(authorized(request({ body: {} })), authApp(db)).catch((err: unknown) => err);
    expect((error as { code: string }).code).toBe('insufficient_credits');
    expect((error as { wireMessage(): string }).wireMessage()).toBe('insufficient credits');
  });

  test('the operator kill switch answers 503 without touching the store', async () => {
    process.env['STREAMING_UNAVAILABLE'] = '1';
    try {
      const db = fakeDb();
      db.db.collection('users').documents.push(userRow());
      const response = await sessionStart(authorized(request({ body: {} })), authApp(db));
      expect(response.status).toBe(503);
      expect(response.body).toEqual({
        error: 'streaming_unavailable',
        message: 'streaming is temporarily unavailable',
      });
      expect(db.db.collection('morph_sessions').documents).toHaveLength(0);
    } finally {
      delete process.env['STREAMING_UNAVAILABLE'];
    }
  });

  test('an unauthenticated caller is a 401 not authenticated', () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow());
    expect(sessionStart(request({ body: {} }), authApp(db))).rejects.toThrow('unauthorized: not authenticated');
  });

  test('a re-key requires the same id, user, model and tier', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow());
    const app = authApp(db);
    const created = await sessionStart(authorized(request({ body: { model: 'lucy-2.1' } })), app);
    const sid = (created.body as Record<string, unknown>)['session_id'] as string;
    await sessionStart(
      authorized(request({ body: { session_id: sid, model: 'lucy-2.1' } })),
      app,
    );
    expect(db.db.collection('morph_sessions').documents).toHaveLength(1);
    // A mismatched model is rejected instead of silently re-keying (the HD
    // entitlement gate runs first, so `tier: hd` would answer 403 here).
    expect(
      sessionStart(authorized(request({ body: { session_id: sid, model: 'lucy-2.6' } })), app),
    ).rejects.toThrow('bad request: unknown or mismatched session intent');
    expect(db.db.collection('morph_sessions').documents).toHaveLength(1);
  });
});

describe('POST /streaming/end', () => {
  test('ending the intent id stops every linked WS row', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 1 }));
    const sessions = db.db.collection('morph_sessions');
    sessions.documents.push(intentRow());
    sessions.documents.push(wsRow({ _id: 'ws-1', intent_id: 'intent-1' }));
    sessions.documents.push(wsRow({ _id: 'ws-2', intent_id: 'intent-1' }));
    const app = authApp(db);
    const response = await sessionEnd(authorized(request({ body: { session_id: 'intent-1' } })), app);
    expect(response.status).toBe(200);
    expect(response.body).toEqual({ ok: true });
    const statuses = sessions.documents.map((row) => (row as unknown as { status: string }).status);
    expect(statuses).toEqual(['ended', 'ended', 'ended']);
    const user = db.db.collection('users').documents[0] as unknown as { active_sessions: number };
    expect(user.active_sessions).toBe(0);
  });

  test('without a session id every live row of the user is ended', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 1 }));
    const sessions = db.db.collection('morph_sessions');
    sessions.documents.push(intentRow());
    sessions.documents.push(wsRow({ _id: 'ws-1' }));
    await sessionEnd(authorized(request({ body: {} })), authApp(db));
    const statuses = sessions.documents.map((row) => (row as unknown as { status: string }).status);
    expect(statuses).toEqual(['ended', 'ended']);
  });

  test('the default end reason is the literal client', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 1 }));
    db.db.collection('morph_sessions').documents.push(wsRow());
    await sessionEnd(authorized(request({ body: { session_id: 'ws-1' } })), authApp(db));
    const row = db.db.collection('morph_sessions').documents[0] as unknown as { end_reason: string };
    expect(row.end_reason).toBe('client');
  });

  test('an already-ended row is never re-released', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow({ active_sessions: 0 }));
    db.db.collection('morph_sessions').documents.push(wsRow({ status: 'ended', stop_pending: false }));
    await sessionEnd(authorized(request({ body: { session_id: 'ws-1' } })), authApp(db));
    const user = db.db.collection('users').documents[0] as unknown as { active_sessions: number };
    expect(user.active_sessions).toBe(0);
  });
});

describe('background presets and selection', () => {
  test('GET /streaming/background-presets is unauthenticated', async () => {
    const response = await backgroundPresets(request());
    expect(response.status).toBe(200);
    const body = response.body as { presets: Record<string, unknown>[]; product: string };
    expect(body.presets).toHaveLength(6);
    expect(body.presets[0]).toEqual({ id: 'none', name: 'None', prompt: '', premium: false });
    expect(body.product).toBe('livemorph');
    expect(body.presets.every((preset) => preset['premium'] === false)).toBe(true);
  });

  test('a selection is persisted with the resolved prompt', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow());
    const response = await backgroundSelect(
      authorized(request({ body: { preset_id: 'studio' } })),
      authApp(db),
    );
    expect(response.status).toBe(200);
    expect(response.body).toEqual({
      ok: true,
      preset_id: 'studio',
      prompt: 'clean studio backdrop',
      product: 'livemorph',
    });
    const stored = db.db.collection('background_selections').documents;
    expect(stored).toHaveLength(1);
    const row = stored[0] as unknown as { user_id: string; preset_id: string; prompt: string };
    expect(row.user_id).toBe('user-1');
    expect(row.prompt).toBe('clean studio backdrop');
  });

  test('the body prompt wins over the preset prompt', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow());
    const response = await backgroundSelect(
      authorized(request({ body: { preset_id: 'studio', prompt: '  a custom backdrop  ' } })),
      authApp(db),
    );
    expect((response.body as Record<string, unknown>)['prompt']).toBe('a custom backdrop');
  });

  test('an unknown preset id is a 400', () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow());
    expect(
      backgroundSelect(authorized(request({ body: { preset_id: 'nope' } })), authApp(db)),
    ).rejects.toThrow('bad request: unknown preset_id');
  });

  test('a prompt over 4000 chars is rejected', () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow());
    expect(
      backgroundSelect(authorized(request({ body: { preset_id: 'none', prompt: 'x'.repeat(4001) } })), authApp(db)),
    ).rejects.toThrow('bad request: prompt too long (max 4000 chars)');
  });

  test('selection requires authentication', () => {
    const db = fakeDb();
    expect(backgroundSelect(request({ body: { preset_id: 'none' } }), authApp(db))).rejects.toThrow(
      'unauthorized: not authenticated',
    );
  });
});

describe('GET /webrtc/ice-servers', () => {
  test('the fallback carries the camelCase iceServers key', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow());
    const response = await iceServers(authorized(request()), authApp(db));
    expect(response.status).toBe(200);
    expect(response.body).toEqual({
      iceServers: [
        { urls: 'stun:stun.l.google.com:19302' },
        { urls: 'stun:stun1.l.google.com:19302' },
      ],
    });
  });

  test('a configured array is wrapped, not echoed', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow());
    const app = authApp(db);
    app.config = defaultConfig({ iceServersJson: JSON.stringify([{ urls: 'stun:stun.example.com' }]) });
    expect((await iceServers(authorized(request()), app)).body).toEqual({
      iceServers: [{ urls: 'stun:stun.example.com' }],
    });
  });

  test('an object that already carries iceServers is echoed verbatim', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow());
    const app = authApp(db);
    const configured = { iceServers: [{ urls: 'turn:turn.example.com', username: 'u' }], extra: 'kept' };
    app.config = defaultConfig({ iceServersJson: JSON.stringify(configured) });
    expect((await iceServers(authorized(request()), app)).body).toEqual(configured);
  });

  test('malformed JSON silently falls back to the STUN list', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow());
    const app = authApp(db);
    app.config = defaultConfig({ iceServersJson: '{not json' });
    const body = (await iceServers(authorized(request()), app)).body as Record<string, unknown>;
    expect(Object.keys(body)).toEqual(['iceServers']);
  });

  test('an anonymous caller is rejected — the list may hold paid credentials', () => {
    const db = fakeDb();
    expect(iceServers(request(), authApp(db))).rejects.toThrow('unauthorized: not authenticated');
  });
});

describe('the echo endpoints (stream.rs / recording.rs)', () => {
  test('POST /stream/start reports the configured port', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow());
    const response = await streamStart(authorized(request()), authApp(db));
    expect(response.body).toEqual({
      ok: true,
      port: 4789,
      url: 'http://127.0.0.1:4789/stream',
      status: 'running',
    });
  });

  test('POST /stream/frame ignores the body', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow());
    const response = await frame(authorized(request({ body: { anything: true } })), authApp(db));
    expect(response.body).toEqual({ ok: true });
  });

  test('GET /stream/status and /vc/status report the fixed intents', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow());
    const app = authApp(db);
    expect((await status(authorized(request()), app)).body).toEqual({ status: 'idle' });
    expect((await vcStatus(authorized(request()), app)).body).toEqual({ status: 'unavailable', active: false });
  });

  test('GET /recordings/directory is plural and product-scoped', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userRow());
    // The secondary slot reads its own user store.
    db.dbSecondary.collection('users').documents.push(userRow());
    const primary = await directory(authorized(request()), authApp(db));
    expect(primary.body).toEqual({ directory: 'Videos/LiveMorph' });

    const secondary = await directory(authorized(request(), 'secondary'), authApp(db));
    expect(secondary.body).toEqual({ directory: 'Videos/secondary' });
  });
});

describe('health, version and bootstrap', () => {
  test('GET /health/live is dependency-free', async () => {
    const response = await healthLive();
    expect(response.status).toBe(200);
    expect(response.body).toEqual({ status: 'ok' });
  });

  test('GET /bootstrap echoes snake_case endpoint keys and the wire product id', async () => {
    const response = await bootstrapHandler(request({ headers: headerReader({ 'x-frontend-id': 'secondary' }) }), {
      config: appConfig(),
    });
    const body = response.body as Record<string, unknown>;
    expect(body['product']).toBe('secondary');
    expect(body['config_revision']).toBe('1.8.0');
    const endpoints = body['endpoints'] as Record<string, unknown>;
    expect(endpoints['realtime_ws']).toBe('wss://example.test/api/v1/realtime');
    expect(endpoints['ice_servers']).toBe('https://example.test/api/v1/webrtc/ice-servers');
    expect(endpoints['streaming_availability']).toBe('https://example.test/api/v1/settings/streaming-availability');
    const features = body['features'] as Record<string, unknown>;
    expect(features['license_keys']).toBe(true);
    expect(features['catalog']).toBe(false);
  });

  test('GET /bootstrap for the primary product carries the catalog and recording keys', async () => {
    const response = await bootstrapHandler(request(), { config: appConfig() });
    const body = response.body as Record<string, unknown>;
    const endpoints = body['endpoints'] as Record<string, unknown>;
    expect(endpoints['catalog']).toBe('https://example.test/api/v1/catalog');
    expect(endpoints['recording']).toBe('https://example.test/api/v1/recordings/directory');
    expect(endpoints['stream']).toBe('https://example.test/api/v1/stream/status');
  });

  test('GET /catalog projects the public character shape', async () => {
    resetRateLimiterForTests();
    const db = fakeDb();
    const character: Record<string, unknown> = {
      _id: 'crimson-knight',
      name: 'Crimson Knight',
      category: 'Fantasy',
      image: 'qrc:/assets/starters/crimson-knight.webp',
      prompt: 'Armored knight',
      is_premium: false,
      is_starter: true,
      sort_order: 1,
      created_at: new Date(),
    };
    db.db.collection('characters').documents.push(character);
    const response = await getCatalog(request({ peerAddress: '203.0.113.9' }), authApp(db));
    expect(response.status).toBe(200);
    expect(response.headers['cache-control']).toBe('public, max-age=60');
    expect(response.headers['vary']).toBe('X-Frontend-Id, X-Client-Product, Accept-Encoding');
    const body = response.body as Record<string, unknown>[];
    expect(body[0]).toEqual({
      id: 'crimson-knight',
      name: 'Crimson Knight',
      category: 'Fantasy',
      image: 'qrc:/assets/starters/crimson-knight.webp',
      prompt: 'Armored knight',
      is_premium: false,
      is_starter: true,
    });
  });

  test('the catalog throttle is per IP with the Rust tuple', () => {
    resetRateLimiterForTests();
    const db = fakeDb();
    const character: Record<string, unknown> = {
      _id: 'a',
      name: 'A',
      category: 'C',
      image: '',
      prompt: '',
      is_premium: false,
      is_starter: false,
      sort_order: 0,
      created_at: new Date(),
    };
    db.db.collection('characters').documents.push(character);
    for (let index = 0; index < 60; index += 1) {
      expect(checkRateLimit('198.51.100.7', 'catalog', 60, 60)).toBe(true);
    }
    expect(checkRateLimit('198.51.100.7', 'catalog', 60, 60)).toBe(false);
    expect(checkRateLimit('198.51.100.8', 'catalog', 60, 60)).toBe(true);
  });
});
