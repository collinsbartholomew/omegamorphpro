/**
 * Realtime session documents.
 *
 * Port of `backend/src/models/session.rs`.
 *
 * `generation_seconds` and `credits_charged` are the billing watermark pair:
 * the watermark is only ever advanced, never re-billed when the upstream
 * counter resets (see `docs/specs/streaming.md`).
 */

/** `bson::DateTime` on the Rust side; a UTC-millisecond `Date` here. */
export type SessionDate = Date;

export interface MorphSession {
  /** `#[serde(rename = "_id")] pub id` */
  _id: string;
  user_id: string;
  model: string;
  /** Decart's own session id, assigned once the WS handshake completes. */
  decart_session_id: string | null;
  /** connecting | live | ended */
  status: string;
  started_at: SessionDate;
  /** `#[serde(default, skip_serializing_if = "Option::is_none")]` */
  ended_at: SessionDate | null;
  /** Billing watermark: seconds already charged. */
  generation_seconds: number;
  credits_charged: number;
  end_reason: string | null;
  prompt: string | null;
  character_id: string | null;
  /** standard | hd */
  tier: string;
}

/** The document form written to Mongo. */
export type MorphSessionDocument = Omit<MorphSession, 'ended_at'> & {
  ended_at?: SessionDate;
};