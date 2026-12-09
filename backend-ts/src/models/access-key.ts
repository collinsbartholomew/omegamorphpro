/**
 * Secondary-slot license / access keys.
 *
 * Port of `backend/src/models/access_key.rs`.
 *
 * `key` is the plaintext, held in memory only at mint time and returned once to
 * the issuer. It is `#[serde(skip)]` on the Rust struct, so it is NEVER written
 * to the database: in TypeScript that is expressed by `accessKeyToDocument()`
 * omitting the field, which is why every write path goes through it rather than
 * spreading the object.
 */

import type { MongoDate } from './user.js';
import { hashToken, licenseKey, newId } from '../lib/crypto.js';

export interface AccessKey {
  /** `#[serde(rename = "_id")] pub id` */
  _id: string;
  /** Plaintext key — in memory only at mint time. Never persisted. */
  key: string;
  /** HMAC-SHA256(pepper, key) — the stored and lookup form of the key. */
  key_hash: string;
  user_id: string;
  /** First device that successfully activated this key (SHA-stable machine id). */
  device_id: string | null;
  plan: string;
  credits_granted: number;
  /**
   * Original grant amount, preserved when `credits_granted` is zeroed at claim
   * time so an interrupted redemption can be resumed exactly once.
   */
  credits_consumed: number;
  active: boolean;
  created_at: MongoDate;
  activated_at: MongoDate | null;
  /** Annual license: 365 days from issuance. */
  expires_at: MongoDate | null;
}

/** `AccessKey::new` — mints a fresh `SS-` key and its hash. */
export function createAccessKey(plan: string, credits: number): AccessKey {
  const now = new Date();
  const key = licenseKey();
  const expiresAt = new Date(now);
  expiresAt.setUTCDate(expiresAt.getUTCDate() + 365);
  return {
    _id: newId(),
    key,
    key_hash: hashToken(key),
    user_id: '',
    device_id: null,
    plan,
    credits_granted: credits,
    credits_consumed: 0.0,
    active: true,
    created_at: now,
    activated_at: null,
    expires_at: expiresAt,
  };
}

/**
 * The persisted form of an `AccessKey`.
 *
 * Mirrors `#[serde(skip)] key` plus the three `skip_serializing_if` fields:
 * `device_id`, `activated_at` and `expires_at` are optional and omitted when
 * null, while every non-Option field is required even at its default.
 */
export type AccessKeyDocument = Omit<AccessKey, 'key' | 'device_id' | 'activated_at' | 'expires_at'> & {
  device_id?: string;
  activated_at?: MongoDate;
  expires_at?: MongoDate;
};

export function accessKeyToDocument(accessKey: AccessKey): AccessKeyDocument {
  const document: AccessKeyDocument = {
    _id: accessKey._id,
    key_hash: accessKey.key_hash,
    user_id: accessKey.user_id,
    plan: accessKey.plan,
    credits_granted: accessKey.credits_granted,
    credits_consumed: accessKey.credits_consumed,
    active: accessKey.active,
    created_at: accessKey.created_at,
  };
  if (accessKey.device_id !== null) document.device_id = accessKey.device_id;
  if (accessKey.activated_at !== null) document.activated_at = accessKey.activated_at;
  if (accessKey.expires_at !== null) document.expires_at = accessKey.expires_at;
  return document;
}

/** Decode a stored document back into the in-memory shape. */
export function accessKeyFromDocument(document: AccessKeyDocument): AccessKey {
  return {
    _id: document._id,
    key: '',
    key_hash: document.key_hash,
    user_id: document.user_id,
    device_id: document.device_id ?? null,
    plan: document.plan,
    credits_granted: document.credits_granted,
    credits_consumed: document.credits_consumed,
    active: document.active,
    created_at: document.created_at,
    activated_at: document.activated_at ?? null,
    expires_at: document.expires_at ?? null,
  };
}