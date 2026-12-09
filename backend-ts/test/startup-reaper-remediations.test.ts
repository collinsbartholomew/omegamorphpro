/**
 * Startup orphan cleanup and the reaper's durable stop/ack admission barrier.
 *
 * Port of `backend/tests/startup_reaper_remediations.rs` (5 tests, 760 lines).
 * The Rust suite runs against an isolated MongoDB (`LIVEMORPH_TEST_MONGODB_URI`)
 * and injects a `failCommand` failpoint to interrupt the user-side durable tail;
 * this port drives the same code through an in-memory Mongo subset, including a
 * one-shot update failpoint, so the observable state is asserted identically.
 *
 * What these tests pin that nothing else does:
 *
 *  1. `startup_uses_credential_and_intent_timeouts_and_preserves_heartbeats` —
 *     the 90 s WS horizon vs the 300 s intent horizon vs the consumed-credential
 *     case, the legacy row with no `instance_id`, a foreign replica's fresh
 *     heartbeat surviving, this replica's own row dying even with a fresh
 *     heartbeat, and `SERVER_RESTART` as the end reason.
 *  2. `reaper_stop_ack_blocks_replacement_until_old_upstream_ack` — the reaper's
 *     10-minute cutoff, the durable `stop_pending` barrier, and the fact that a
 *     replacement claim is blocked until the proxy acknowledges teardown.
 *  3. `startup_bulk_path_releases_each_slot_once_behind_stop_barriers` — the bulk
 *     path releases each slot exactly once, behind per-row stop barriers, and a
 *     later pass cannot re-release.
 *  4. `interrupted_stop_tail_signals_and_recovers_without_opening_unacknowledged_upstream` —
 *     an interrupted durable tail still signals the proxy, the healer fails
 *     closed, and the reconciler restores only the missing barrier.
 *  5. `single_instance_restart_acknowledges_dead_owner_and_admits_replacement` —
 *     `SINGLE_INSTANCE` acknowledges a dead owner's pending stops and admits a
 *     replacement.
 */

import { describe, expect, test } from 'bun:test';

import { Double } from 'mongodb';
import type { Document } from 'bson';

import type { AnyCollection, Db } from '../src/lib/db.js';
import {
  acknowledgeSingleInstanceStartupStops,
  claimSessionSlot,
  cleanupStartupOrphans,
  finishPendingSessionStop,
  reapStaleSessions,
  reconcileStoppingSessionIdsWithTasks,
  reconcileSessionSlotClaims,
  type SessionCloser,
} from '../src/routes/streaming.js';

// ── the in-memory Mongo subset ────────────────────────────────────────────

/** A document read as raw fields; every value is `unknown` until narrowed. */
type Raw = Readonly<Record<string, unknown>>;

/** Read one field of a document-shaped value. */
function rawGet(value: unknown, key: string): unknown {
  if (typeof value !== 'object' || value === null) return undefined;
  return (value as Raw)[key];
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

/** Resolve a (possibly dotted) field path over a document. */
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
    return evaluateOperator(operator, object[operator], root);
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

function isOperatorObject(value: object): boolean {
  const keys = Object.keys(value);
  return keys.length > 0 && keys.every((key) => key.startsWith('$'));
}

/** An assignment value: a computed expression evaluates against the pre-image. */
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
    applyUpdateOperator(document, operator, rawGet(update, operator));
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
        Reflect.deleteProperty(document, path);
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
    for (const path of Object.keys(operand as Record<string, unknown>)) {
      Reflect.deleteProperty(document, path);
    }
    return;
  }
  throw new Error(`unsupported pipeline stage: ${operator}`);
}

/** One in-memory collection. */
class FakeCollection {
  readonly documents: Document[] = [];
  /** The `failCommand` failpoint: the next N updates throw. */
  private failUpdates = 0;

  constructor(readonly collectionName: string) {}

  /** `configureFailPoint` — fail the next `times` update commands. */
  failNextUpdate(times: number): void {
    this.failUpdates = times;
  }

  insertOne(document: Document): void {
    this.documents.push(clone(document));
  }

  async findOne(filter: Document, options: { readonly sort?: Document } = {}): Promise<Document | null> {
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

  async countDocuments(filter: Document = {}): Promise<number> {
    return Promise.resolve(this.select(filter).length);
  }

  async updateOne(
    filter: Document,
    update: Document | readonly Document[],
    options: { readonly upsert?: boolean } = {},
  ): Promise<{ matchedCount: number; modifiedCount: number }> {
    if (this.failUpdates > 0) {
      this.failUpdates -= 1;
      throw new Error('failCommand: update blocked by failpoint (errorCode 8000)');
    }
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

  async findOneAndUpdate(
    filter: Document,
    update: Document | readonly Document[],
    options: { readonly returnDocument?: 'before' | 'after'; readonly sort?: Document } = {},
  ): Promise<Document | null> {
    if (this.failUpdates > 0) {
      this.failUpdates -= 1;
      throw new Error('failCommand: update blocked by failpoint (errorCode 8000)');
    }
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
      for (const row of this.select(typeof query === 'object' && query !== null ? query : {})) {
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
      // `row` is an untyped projected document; read the field through a
      // narrow so the assignment cannot smuggle an `any` into the output.
      const value: unknown = readUnknownField(row, field);
      out[field] = value;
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
    const target =
      typeof updateName === 'string' ? updateName : typeof distinctName === 'string' ? distinctName : '';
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

/** Present a fake collection to the ported functions, which type it as `AnyCollection`. */
function coll(collection: FakeCollection): AnyCollection {
  return collection as unknown as AnyCollection;
}

// ── fixtures ──────────────────────────────────────────────────────────────

const PRODUCT = 'livemorph' as const;

/** A `SessionCloser` that mirrors `ProxyTasks`: only registered sessions signal. */
function spyCloser(): {
  readonly registered: string[];
  readonly closed: string[];
  readonly closer: SessionCloser;
} {
  const registered: string[] = [];
  const closed: string[] = [];
  return {
    registered,
    closed,
    closer: {
      // Rust's `close_session` removes the entry and signals its watch channel;
      // an unregistered id is a no-op, which is what "registry loss" means.
      closeSession: (sessionId: string): Promise<void> => {
        if (registered.includes(sessionId)) closed.push(sessionId);
        return Promise.resolve();
      },
    },
  };
}

/** Read one field of an untyped projected document. */
function readUnknownField(row: unknown, field: string): unknown {
  if (typeof row !== 'object' || row === null) return undefined;
  return (row as Document)[field];
}

/** `Fixture::insert_user` — a typed `User` row read back as raw BSON. */
function userDoc(id: string, activeSessions: number): Document {
  const row: Document = {
    _id: id,
    email: `${id}@example.test`,
    is_active: true,
    token_version: 0,
    credit_balance: 0,
    bonus_balance: 0,
    tier: 'free',
    plan: null,
    active_sessions: activeSessions,
  };
  return row;
}

/** `activity_fields` — `started_at` and `last_activity_at` share one age. */
function activityFields(ageSeconds: number): Record<string, unknown> {
  const at = new Date(Date.now() - ageSeconds * 1_000);
  return { started_at: at, last_activity_at: at };
}

/** `Fixture::insert_session`. */
function sessionDoc(
  id: string,
  userId: string,
  ageSeconds: number,
  fields: Record<string, unknown>,
): Document {
  const row: Document = { _id: id, user_id: userId, ...activityFields(ageSeconds), ...fields };
  return row;
}

/** `Fixture::session` — the row must exist. */
function sessionRow(db: FakeDb, id: string): Document {
  const row = db.db.collection('morph_sessions').documents.find((candidate) => candidate['_id'] === id);
  if (row === undefined) throw new Error(`session ${id} exists`);
  return row;
}

/** `Fixture::user`. */
function userRowDoc(db: FakeDb, id: string): Document {
  const row = db.db.collection('users').documents.find((candidate) => candidate['_id'] === id);
  if (row === undefined) throw new Error(`user ${id} exists`);
  return row;
}

/** `integer()` — an Int32/Int64 field, or a panic in Rust. */
function integer(row: Document, field: string): number {
  const value = numberOr(rawGet(row, field), Number.NaN);
  if (Number.isNaN(value)) throw new Error(`missing integer field ${field}`);
  return value;
}

/** `stopping_ids()`. */
function stoppingIds(db: FakeDb, userId: string): string[] {
  const ids = rawGet(userRowDoc(db, userId), 'stopping_session_ids');
  if (!Array.isArray(ids)) return [];
  return ids.filter((id): id is string => typeof id === 'string');
}

/** `assert_admission_blocked` — a pending old-upstream stop blocks admission. */
async function assertAdmissionBlocked(db: FakeDb, userId: string): Promise<void> {
  expect(
    await claimSessionSlot(coll(db.db.collection('users')), userId, 1),
    'a pending old-upstream stop must block replacement admission',
  ).toBe(0);
}

// ── 1. startup horizons, heartbeats and the legacy row ────────────────────

describe('startup orphan cleanup — lifetimes', () => {
  test('startup_uses_credential_and_intent_timeouts_and_preserves_heartbeats', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userDoc('lifetimes-user', 0));
    const sessions = db.db.collection('morph_sessions');
    const userId = 'lifetimes-user';
    const now = Date.now();

    // Defect A reproduced: activity older than 90 seconds, but the unconsumed
    // 300-second credential is still valid, so the intent is still usable.
    sessions.documents.push(
      sessionDoc('intent-valid', userId, 120, {
        status: 'live',
        instance_id: 'this-replica',
        handshake_expires_at: new Date(now + 180_000),
      }),
    );
    sessions.documents.push(
      sessionDoc('intent-expired', userId, 301, {
        status: 'live',
        handshake_expires_at: new Date(now - 1_000),
      }),
    );
    // Legacy rows have no `handshake_expires_at`; the 300 s intent-timeout
    // fallback judges them by activity instead.
    sessions.documents.push(sessionDoc('legacy-intent-valid', userId, 299, { status: 'live' }));
    sessions.documents.push(sessionDoc('legacy-intent-expired', userId, 301, { status: 'live' }));
    // A consumed credential is reaped by activity, not by its own expiry.
    sessions.documents.push(
      sessionDoc('connected-intent-quiet', userId, 120, {
        status: 'live',
        handshake_consumed_at: new Date(),
        handshake_expires_at: new Date(now - 1_000),
      }),
    );
    sessions.documents.push(
      sessionDoc('connected-intent-stale', userId, 301, {
        status: 'live',
        handshake_consumed_at: new Date(),
      }),
    );

    // Another replica's quiet but heartbeating WS must survive startup.
    sessions.documents.push(
      sessionDoc('ws-other-fresh', userId, 30, {
        status: 'generating',
        instance_id: 'another-replica',
        slot_claimed: false,
      }),
    );
    // Legacy rows have no instance id. Old `started_at` must not override a
    // fresh heartbeat from another still-running replica.
    sessions.documents.push(
      sessionDoc('ws-legacy-fresh', userId, 30, {
        status: 'generating',
        slot_claimed: false,
        started_at: new Date(now - 30 * 60_000),
      }),
    );
    sessions.documents.push(
      sessionDoc('ws-other-stale', userId, 120, {
        status: 'generating',
        instance_id: 'another-replica',
        slot_claimed: false,
      }),
    );
    // A row owned by this process is orphaned even with a fresh heartbeat:
    // startup has destroyed the process's previous sockets.
    sessions.documents.push(
      sessionDoc('ws-owned-fresh', userId, 0, {
        status: 'connecting',
        instance_id: 'this-replica',
        slot_claimed: false,
      }),
    );

    const spy = spyCloser();
    spy.registered.push('ws-other-fresh', 'ws-other-stale', 'ws-owned-fresh');

    const transitioned = await cleanupStartupOrphans(
      asDb(db),
      PRODUCT,
      spy.closer,
      new Date(),
      'this-replica',
      false,
    );
    expect(transitioned).toBe(5);

    for (const id of [
      'intent-valid',
      'legacy-intent-valid',
      'connected-intent-quiet',
      'ws-other-fresh',
      'ws-legacy-fresh',
    ]) {
      expect(
        readText(sessionRow(db, id), 'status'),
        `${id} must survive startup cleanup`,
      ).not.toBe('ended');
    }
    for (const id of [
      'intent-expired',
      'legacy-intent-expired',
      'connected-intent-stale',
      'ws-other-stale',
      'ws-owned-fresh',
    ]) {
      // The label is the slot id itself; `id` is already a string.
      expect(readText(sessionRow(db, id), 'status'), id).toBe('ended');
      expect(readText(sessionRow(db, id), 'end_reason'), `${id} reason`).toBe('server_restart');
    }
    // Of the three registered rows, only the stale one and the one this
    // process owned were stopped; the fresh foreign heartbeat was left alone.
    expect(spy.closed).toEqual(['ws-other-stale', 'ws-owned-fresh']);

    // Live intents and explicitly unclaimed WS rows never owned a slot.
    expect(integer(userRowDoc(db, userId), 'active_sessions')).toBe(0);
    expect(stoppingIds(db, userId)).toEqual([]);
  });
});

/** `row.get_str("..").unwrap()` for the assertions that read a text field. */
function readText(row: Document, field: string): string {
  const value = rawGet(row, field);
  if (typeof value !== 'string') throw new Error(`missing string field ${field}`);
  return value;
}

/** `row.get_bool("..").unwrap()`. */
function readFlag(row: Document, field: string): boolean {
  const value = rawGet(row, field);
  if (typeof value !== 'boolean') throw new Error(`missing boolean field ${field}`);
  return value;
}

// ── 2. the reaper's durable stop/ack admission barrier ────────────────────

describe('reaper — stop acknowledgement blocks replacement', () => {
  test('reaper_stop_ack_blocks_replacement_until_old_upstream_ack', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userDoc('reaper-user', 1));
    db.db.collection('morph_sessions').documents.push(
      sessionDoc('reaper-old-ws', 'reaper-user', 601, {
        status: 'generating',
        instance_id: 'replica-a',
        slot_claimed: true,
      }),
    );
    const spy = spyCloser();
    spy.registered.push('reaper-old-ws');

    const reaped = await reapStaleSessions(
      asDb(db),
      PRODUCT,
      spy.closer,
      new Date(Date.now() - 10 * 60_000),
    );
    expect(reaped).toBe(1);
    expect(spy.closed, 'reaper did not interrupt old upstream').toEqual(['reaper-old-ws']);

    const ended = sessionRow(db, 'reaper-old-ws');
    expect(readText(ended, 'status')).toBe('ended');
    expect(readText(ended, 'end_reason')).toBe('reaper_timeout');
    expect(readFlag(ended, 'stop_pending')).toBe(true);
    expect(rawGet(ended, 'stop_pending_at')).toBeInstanceOf(Date);
    expect(integer(userRowDoc(db, 'reaper-user'), 'active_sessions')).toBe(0);
    expect(stoppingIds(db, 'reaper-user')).toEqual(['reaper-old-ws']);

    // The replacement race: the counter already has capacity, but the durable
    // stopping id must keep admission closed until teardown is acknowledged.
    await assertAdmissionBlocked(db, 'reaper-user');

    expect(
      await finishPendingSessionStop(asDb(db), PRODUCT, 'reaper-user', 'reaper-old-ws'),
      'proxy acknowledgement',
    ).toBe(true);
    const acknowledged = sessionRow(db, 'reaper-old-ws');
    expect(readFlag(acknowledged, 'stop_pending')).toBe(false);
    expect(rawGet(acknowledged, 'stopped_at')).toBeInstanceOf(Date);
    expect(Object.prototype.hasOwnProperty.call(acknowledged, 'stop_pending_at')).toBe(false);
    expect(stoppingIds(db, 'reaper-user')).toEqual([]);
    expect(
      await claimSessionSlot(coll(db.db.collection('users')), 'reaper-user', 1),
      'acknowledged teardown must reopen admission',
    ).toBe(1);
  });
});

// ── 3. the bulk startup path releases each slot exactly once ──────────────

describe('startup orphan cleanup — bulk release behind stop barriers', () => {
  test('startup_bulk_path_releases_each_slot_once_behind_stop_barriers', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userDoc('bulk-user', 2));
    const sessions = db.db.collection('morph_sessions');
    for (const [id, status] of [
      ['bulk-ws-a', 'connecting'],
      ['bulk-ws-b', 'generating'],
    ] as const) {
      sessions.documents.push(
        sessionDoc(id, 'bulk-user', 0, {
          status,
          instance_id: 'this-replica',
          slot_claimed: true,
        }),
      );
    }
    sessions.documents.push(
      sessionDoc('bulk-unclaimed-ws', 'bulk-user', 0, {
        status: 'connecting',
        instance_id: 'this-replica',
        slot_claimed: false,
      }),
    );
    sessions.documents.push(
      sessionDoc('bulk-expired-intent', 'bulk-user', 301, {
        status: 'live',
        handshake_expires_at: new Date(Date.now() - 1_000),
      }),
    );

    const spy = spyCloser();
    spy.registered.push('bulk-ws-a', 'bulk-ws-b');

    expect(
      await cleanupStartupOrphans(asDb(db), PRODUCT, spy.closer, new Date(), 'this-replica', false),
      'bulk startup cleanup',
    ).toBe(4);
    expect(spy.closed).toEqual(['bulk-ws-a', 'bulk-ws-b']);

    const user = userRowDoc(db, 'bulk-user');
    expect(integer(user, 'active_sessions')).toBe(0);
    const ids = stoppingIds(db, 'bulk-user');
    expect([...ids].sort()).toEqual(['bulk-ws-a', 'bulk-ws-b']);
    expect(readFlag(sessionRow(db, 'bulk-unclaimed-ws'), 'stop_pending')).toBe(false);
    expect(readFlag(sessionRow(db, 'bulk-expired-intent'), 'stop_pending')).toBe(false);

    await assertAdmissionBlocked(db, 'bulk-user');
    expect(
      await finishPendingSessionStop(asDb(db), PRODUCT, 'bulk-user', 'bulk-ws-a'),
    ).toBe(true);
    await assertAdmissionBlocked(db, 'bulk-user');
    expect(
      await finishPendingSessionStop(asDb(db), PRODUCT, 'bulk-user', 'bulk-ws-b'),
    ).toBe(true);
    expect(
      await claimSessionSlot(coll(db.db.collection('users')), 'bulk-user', 1),
    ).toBe(1);

    // A later startup/reaper pass cannot re-release either old slot.
    expect(
      await cleanupStartupOrphans(asDb(db), PRODUCT, spy.closer, new Date(), 'this-replica', false),
      'a second pass releases nothing',
    ).toBe(0);
    expect(integer(userRowDoc(db, 'bulk-user'), 'active_sessions')).toBe(1);
    expect(stoppingIds(db, 'bulk-user')).toEqual([]);
  });
});

// ── 4. an interrupted durable tail still signals and recovers ─────────────

describe('reaper — interrupted stop tail', () => {
  test('interrupted_stop_tail_signals_and_recovers_without_opening_unacknowledged_upstream', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userDoc('stop-failure-user', 1));
    db.db.collection('morph_sessions').documents.push(
      sessionDoc('stop-failure-ws', 'stop-failure-user', 601, {
        status: 'generating',
        instance_id: 'replica-a',
        slot_claimed: true,
      }),
    );
    const spy = spyCloser();
    spy.registered.push('stop-failure-ws');

    // `configureFailPoint` for one `update` command: the user-side durable tail
    // is injected to fail, exactly as the Rust suite does.
    db.db.collection('users').failNextUpdate(1);

    const interrupted = await reapStaleSessions(
      asDb(db),
      PRODUCT,
      spy.closer,
      new Date(Date.now() - 10 * 60_000),
    ).then(
      () => null,
      (cause: unknown) => cause,
    );
    expect(interrupted, 'the user-side durable tail is injected to fail').not.toBeNull();

    expect(
      spy.closed,
      'an interrupted durable tail must not suppress the proxy stop signal',
    ).toEqual(['stop-failure-ws']);

    const ended = sessionRow(db, 'stop-failure-ws');
    expect(readText(ended, 'status')).toBe('ended');
    expect(readFlag(ended, 'stop_pending')).toBe(true);
    // The interrupted decrement never landed, so no barrier id exists yet.
    expect(integer(userRowDoc(db, 'stop-failure-user'), 'active_sessions')).toBe(1);
    expect(stoppingIds(db, 'stop-failure-user')).toEqual([]);
    await assertAdmissionBlocked(db, 'stop-failure-user');

    expect(
      await reconcileSessionSlotClaims(asDb(db), PRODUCT),
      'the slot healer must fail closed on an unacknowledged ended row',
    ).toBe(0);
    expect(integer(userRowDoc(db, 'stop-failure-user'), 'active_sessions')).toBe(1);

    // Simulate recovery long after the process/registry entry is gone. The
    // row-side scan reconstructs the missing user barrier, but age alone is not
    // proof that a remote upstream closed and must not synthesize an ACK.
    await db.db
      .collection('morph_sessions')
      .updateOne(
        { _id: 'stop-failure-ws' },
        { $set: { stop_pending_at: new Date(Date.now() - 2 * 60 * 60_000) } },
      );
    const emptyRegistry = spyCloser();
    expect(
      await reconcileStoppingSessionIdsWithTasks(asDb(db), PRODUCT, emptyRegistry.closer, new Date(Date.now() - 60 * 60_000)),
    ).toBe(1);
    expect(stoppingIds(db, 'stop-failure-user')).toEqual(['stop-failure-ws']);
    expect(readFlag(sessionRow(db, 'stop-failure-ws'), 'stop_pending')).toBe(true);
    expect(emptyRegistry.closed, 'registry loss must not synthesise an ACK').toEqual([]);
    await assertAdmissionBlocked(db, 'stop-failure-user');

    expect(
      await finishPendingSessionStop(asDb(db), PRODUCT, 'stop-failure-user', 'stop-failure-ws'),
    ).toBe(true);
    expect(stoppingIds(db, 'stop-failure-user')).toEqual([]);
    expect(readFlag(sessionRow(db, 'stop-failure-ws'), 'stop_pending')).toBe(false);
    // The interrupted decrement never landed. Once real teardown ACK is durable,
    // the ordinary CAS healer can safely repair that stale count.
    await assertAdmissionBlocked(db, 'stop-failure-user');
    expect(
      await reconcileSessionSlotClaims(asDb(db), PRODUCT),
    ).toBe(1);
    expect(
      await claimSessionSlot(coll(db.db.collection('users')), 'stop-failure-user', 1),
    ).toBe(1);
  });
});

// ── 5. SINGLE_INSTANCE acknowledges a dead owner's pending stops ──────────

describe('startup orphan cleanup — single-instance restart', () => {
  test('single_instance_restart_acknowledges_dead_owner_and_admits_replacement', async () => {
    const db = fakeDb();
    db.db.collection('users').documents.push(userDoc('restart-active', 1));
    db.db.collection('morph_sessions').documents.push(
      sessionDoc('restart-active-ws', 'restart-active', 600, {
        status: 'generating',
        instance_id: 'dead-replica',
        slot_claimed: true,
      }),
    );
    db.db.collection('users').documents.push(userDoc('restart-tail', 1));
    db.db.collection('morph_sessions').documents.push(
      sessionDoc('restart-tail-ws', 'restart-tail', 600, {
        status: 'ended',
        instance_id: 'dead-replica',
        slot_claimed: true,
        stop_pending: true,
      }),
    );
    const emptyRegistry = spyCloser();

    expect(
      await cleanupStartupOrphans(asDb(db), PRODUCT, emptyRegistry.closer, new Date(), 'new-replica', true),
    ).toBe(1);
    expect(readFlag(sessionRow(db, 'restart-active-ws'), 'stop_pending')).toBe(true);
    await assertAdmissionBlocked(db, 'restart-active');
    await assertAdmissionBlocked(db, 'restart-tail');

    expect(
      await acknowledgeSingleInstanceStartupStops(asDb(db), PRODUCT),
    ).toBe(2);
    for (const id of ['restart-active-ws', 'restart-tail-ws']) {
      expect(readFlag(sessionRow(db, id), 'stop_pending')).toBe(false);
    }
    for (const userId of ['restart-active', 'restart-tail']) {
      expect(stoppingIds(db, userId)).toEqual([]);
    }
    // `restart-active`'s slot was already released by the durable transition, so
    // only the tail user's stale counter is healed.
    expect(
      await reconcileSessionSlotClaims(asDb(db), PRODUCT),
    ).toBe(1);
    for (const userId of ['restart-active', 'restart-tail']) {
      expect(
        await claimSessionSlot(coll(db.db.collection('users')), userId, 1),
      ).toBe(1);
    }
  });
});
