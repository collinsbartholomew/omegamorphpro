/**
 * OTP challenges.
 *
 * Port of `backend/src/models/otp.rs`.
 *
 * `product` is stamped on the challenge so a Secondary header can never consume
 * a LiveMorph OTP and vice-versa; it defaults to `livemorph` on decode exactly
 * like the Rust `#[serde(default = "default_product")]`.
 */

import type { MongoDate } from './user.js';

export interface OtpChallenge {
  /** `#[serde(rename = "_id")] pub id` */
  _id: string;
  email: string;
  /** livemorph | secondary — cross-product consumption is impossible. */
  product: string;
  /** HMAC-SHA256 (pepper-keyed) of the code (never store plaintext). */
  code_hash: string;
  attempts: number;
  max_attempts: number;
  expires_at: MongoDate;
  created_at: MongoDate;
  consumed: boolean;
}

/** `#[serde(default = "default_product")]` */
export const DEFAULT_OTP_PRODUCT = 'livemorph';