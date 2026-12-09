/**
 * Credit ledger entries.
 *
 * Port of `backend/src/models/credit_ledger.rs`.
 *
 * `kind` is deliberately a free `string`: the Rust struct comments list
 * `signup_bonus | purchase | generation | adjustment | refund` but the type is
 * not an enum, so an unlisted kind must remain writable.
 */

import type { MongoDate } from './user.js';

export interface CreditLedgerEntry {
  /** `#[serde(rename = "_id")] pub id` */
  _id: string;
  user_id: string;
  /** Signed change applied by this entry. */
  delta: number;
  /** Balance immediately after this entry was applied. */
  balance_after: number;
  /** signup_bonus | purchase | generation | adjustment | refund */
  kind: string;
  ref_id: string | null;
  note: string | null;
  created_at: MongoDate;
}