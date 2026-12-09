/**
 * Document access helpers shared by the auth and service layers.
 *
 * Rust reads BSON with type-safe accessors (`doc.get_str("_id")`,
 * `doc.get_i64("token_version")`). The MongoDB Node driver hands back plain
 * JS objects, so these helpers reproduce the Rust behaviour: a field of the
 * wrong type reads as absent rather than throwing.
 */

import type { UpdateFilter } from 'mongodb';
import type { Document } from 'bson';

/** `Document::get_str` — a string field, or `null` when absent/other type. */
export function readString(document: Document, field: string): string | null {
  const value: unknown = document[field];
  return typeof value === 'string' ? value : null;
}

/** `Document::get_bool` — a boolean field, or `null` when absent/other type. */
export function readBool(document: Document, field: string, fallback: boolean): boolean {
  const value: unknown = document[field];
  return typeof value === 'boolean' ? value : fallback;
}

/** `Document::get_i64` / `get_f64` — a number, or `null` when absent/other. */
export function readNumber(document: Document, field: string): number | null {
  const value: unknown = document[field];
  return typeof value === 'number' && Number.isFinite(value) ? value : null;
}

/** `bson::DateTime` values arrive as JS `Date`; anything else is absent. */
export function readDate(document: Document, field: string): Date | null {
  const value: unknown = document[field];
  return value instanceof Date ? value : null;
}

/** A field is present at all (the Rust `{ "field": { "$exists": true } }` probe). */
export function hasField(document: Document, field: string): boolean {
  return Object.prototype.hasOwnProperty.call(document, field);
}

/** Every key present in the document, for the Rust `doc.keys()` walk. */
export function documentKeys(document: Document): string[] {
  return Object.keys(document);
}

/**
 * The shape of every stored document in this service.
 *
 * The driver types `_id` as `ObjectId` by default, but every id here is a uuid4
 * string — `new_id()` is `Uuid::new_v4().to_string()`
 * (`backend/src/db/mod.rs:883-885`). Declaring `_id: string` removes the
 * `ObjectId` narrowing at the type level, so a collection can be read and written
 * without an `as unknown as` cast anywhere. Every route module previously
 * declared its own equivalent; use this one so there is a single definition.
 */
export interface DocumentRow extends Document {
  _id: string;
  [key: string]: unknown;
}

/**
 * An update document built from a plain spec, in the Rust `doc!` macro's shape.
 *
 * `updateOne(idFilter({_id: id}), upd({ $set: {...} }))` reads like the Rust call
 * site. The spec stays structurally typed against `DocumentRow`, so no cast is
 * introduced.
 */
export function upd(spec: UpdateSpec): UpdateFilter<DocumentRow> {
  return spec;
}

/**
 * The Rust `doc!` update shape: a partial row plus the Mongo operators.
 *
 * `DocumentRow`'s index signature keeps this permissive, and
 * `UpdateFilter<DocumentRow>` is what `Collection<DocumentRow>::updateOne`
 * accepts, so no cast is needed at any call site.
 */
export type UpdateSpec = Partial<DocumentRow> & Record<string, unknown>;

/**
 * Filter helper. The driver narrows `_id` to `ObjectId`, but every id in this
 * service is a string (uuid4), so filters are built in the raw document form
 * the Rust `doc!` macro produces.
 */
export function idFilter(filter: Record<string, unknown>): Document {
  return filter;
}

export type { Document };

/**
 * A row without its `_id`, for a `$set` that must not try to rewrite `_id`.
 *
 * Rust writes `doc! { "$set": { ...fields } }` where `_id` is simply absent from
 * the literal; `DocumentRow._id` is required, so removing it needs an explicit
 * step rather than a `delete`, which TypeScript rejects on a required property.
 */
export function withoutId(row: DocumentRow): Record<string, unknown> {
  const { _id: _ignored, ...rest } = row;
  return rest;
}
