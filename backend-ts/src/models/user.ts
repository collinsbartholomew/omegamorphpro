/**
 * `User` and `UserPublic` documents.
 *
 * Port of `backend/src/models/user.rs`.
 *
 * ## Field naming (verified against the live Rust oracle)
 * The Rust structs carry no `rename_all`, so serde emits the **exact Rust
 * identifier**: `credit_balance`, `bonus_balance`, `is_active`, `token_version`,
 * `last_login_at`. The same holds for the BSON documents written to MongoDB.
 * A camelCase port would break every response body and every document write.
 * Only `_id` is renamed (from `id`), via `#[serde(rename = "_id")]`.
 */

/**
 * `bson::DateTime` is a UTC-millisecond instant, identical to a JS `Date`, so no
 * conversion helper is needed in either direction.
 */
export type MongoDate = Date;


/** `#[serde(default = "default_product")]` on the `User` struct. */
const DEFAULT_PRODUCT = 'livemorph';

/** `#[serde(default)]` on the `UserPublic` struct: a Rust `String` default. */
const DEFAULT_PUBLIC_PRODUCT = '';

/** `HD_TIERS` from `User::hd_entitled`. */
const HD_TIERS: readonly string[] = ['starter', 'pro', 'mid', 'creator', 'premium', 'elite'];

/**
 * The primary product-scoped user document.
 *
 * Optional Rust fields (`Option<T>`) map to `T | null`. `skip_serializing_if =
 * "Option::is_none"` means the key is omitted entirely when the value is null.
 */
export interface User {
  /** `#[serde(rename = "_id")] pub id` */
  _id: string;
  email: string;
  /** Argon2id hash — never returned to clients: API responses use `UserPublic`. */
  password_hash: string | null;
  google_sub: string | null;
  display_name: string;
  phone: string | null;
  credit_balance: number;
  bonus_balance: number;
  /** free | standard | pro */
  tier: string;
  /** Product origin: livemorph | secondary */
  product: string;
  /** HMAC hash of the bound license key (hash-at-rest; never the plaintext). */
  access_key_hash: string | null;
  plan: string | null;
  device_id: string | null;
  referral_code: string | null;
  referred_by: string | null;
  referral_earned: number | null;
  is_active: boolean;
  /** Bumped on logout_all / password reset / account deletion. */
  token_version: number;
  created_at: MongoDate;
  updated_at: MongoDate;
  last_login_at: MongoDate | null;
  /** Atomic count of active realtime sessions. */
  active_sessions: number;
}

/** The public projection returned by every user-facing API response. */
export interface UserPublic {
  id: string;
  email: string;
  display_name: string;
  credit_balance: number;
  bonus_balance: number;
  tier: string;
  /** `#[serde(default)]` */
  product: string;
  plan: string | null;
}

/** `User::new` — including the local-part fallback display name. */
export function createUser(email: string, displayName: string | null, signupBonus: number): User {
  const now = new Date();
  const trimmed = displayName ?? null;
  const name =
    trimmed !== null && trimmed.trim() !== '' ? trimmed : (email.split('@')[0] ?? 'user');
  return {
    _id: newId(),
    email: email.toLowerCase(),
    password_hash: null,
    google_sub: null,
    display_name: name,
    phone: null,
    credit_balance: 0.0,
    bonus_balance: signupBonus,
    tier: 'free',
    product: DEFAULT_PRODUCT,
    access_key_hash: null,
    plan: null,
    device_id: null,
    referral_code: codeForEmail(email),
    referred_by: null,
    referral_earned: null,
    is_active: true,
    token_version: 0,
    created_at: now,
    updated_at: now,
    last_login_at: null,
    active_sessions: 0,
  };
}

/** `User::total_credits`. */
export function totalCredits(user: User): number {
  return user.credit_balance + user.bonus_balance;
}

/**
 * `User::hd_entitled` — the server-side HD gate. The client's `?tier=hd` is a
 * request, never the billing input, so a free/basic user cannot stream HD while
 * being billed at the standard rate (undercharge).
 */
export function hdEntitled(user: User): boolean {
  return HD_TIERS.includes(user.tier) || (user.plan !== null && HD_TIERS.includes(user.plan));
}

/** `User::public_view`. */
export function userPublicView(user: User): UserPublic {
  return {
    id: user._id,
    email: user.email,
    display_name: user.display_name,
    credit_balance: user.credit_balance,
    bonus_balance: user.bonus_balance,
    tier: user.tier,
    product: user.product,
    plan: user.plan,
  };
}

/**
 * The document form written to Mongo. Every nullable Rust field is optional
 * here so `skip_serializing_if` is reproduced exactly, while the non-Option
 * fields stay required even at their defaults.
 */
export type UserDocument = Omit<User, 'password_hash' | 'google_sub' | 'phone' | 'plan' | 'device_id' | 'referral_code' | 'referred_by' | 'referral_earned' | 'last_login_at' | 'access_key_hash'> & {
  password_hash?: string;
  access_key_hash?: string;
  google_sub?: string;
  phone?: string;
  plan?: string;
  device_id?: string;
  referral_code?: string;
  referred_by?: string;
  referral_earned?: number;
  last_login_at?: MongoDate;
};

/** `User` as decoded from Mongo (absent optional keys read as `null`). */
export function userFromDocument(document: UserDocument): User {
  return {
    _id: document._id,
    email: document.email,
    password_hash: document.password_hash ?? null,
    google_sub: document.google_sub ?? null,
    display_name: document.display_name,
    phone: document.phone ?? null,
    credit_balance: document.credit_balance,
    bonus_balance: document.bonus_balance,
    tier: document.tier,
    product: document.product,
    access_key_hash: document.access_key_hash ?? null,
    plan: document.plan ?? null,
    device_id: document.device_id ?? null,
    referral_code: document.referral_code ?? null,
    referred_by: document.referred_by ?? null,
    referral_earned: document.referral_earned ?? null,
    is_active: document.is_active,
    token_version: document.token_version,
    created_at: document.created_at,
    updated_at: document.updated_at,
    last_login_at: document.last_login_at ?? null,
    active_sessions: document.active_sessions,
  };
}

/**
 * The document form of `UserPublic`: `plan` carries `skip_serializing_if`, so a
 * null plan is OMITTED from the response body, not emitted as `null`.
 *
 * Verified against the live oracle's `/auth/me`: `plan` is absent when the user
 * has no plan, and `userPublicView()` — the in-memory projection — always
 * carries it. Any handler returning a `UserPublic` must use this.
 */
export type UserPublicDocument = Omit<UserPublic, 'plan'> & { plan?: string };

/** `UserPublic` → the response body, honouring `skip_serializing_if`. */
export function userPublicToDocument(view: UserPublic): UserPublicDocument {
  const document: UserPublicDocument = {
    id: view.id,
    email: view.email,
    display_name: view.display_name,
    credit_balance: view.credit_balance,
    bonus_balance: view.bonus_balance,
    tier: view.tier,
    product: view.product,
  };
  if (view.plan !== null) document.plan = view.plan;
  return document;
}

/** `UserPublic` decoded with `product` defaulting to `""`, not `"livemorph"`. */
export function userPublicFromDocument(value: Partial<UserPublic>): UserPublic {
  return {
    id: value.id ?? '',
    email: value.email ?? '',
    display_name: value.display_name ?? '',
    credit_balance: value.credit_balance ?? 0,
    bonus_balance: value.bonus_balance ?? 0,
    tier: value.tier ?? '',
    product: value.product ?? DEFAULT_PUBLIC_PRODUCT,
    plan: value.plan ?? null,
  };
}

import { codeForEmail, newId } from '../lib/crypto.js';