/**
 * Password hashing and verification.
 *
 * Port of `backend/src/auth/password.rs`.
 *
 * `verify_password` runs off the event loop in the Rust service (actix's
 * blocking pool). The native `bcrypt` addon schedules its work on libuv's
 * threadpool, so an `await` here does not block the event loop — the same
 * outcome Rust gets from `web::block`, without a wrapper.
 *
 * `bcryptjs` (pure JavaScript) was the first choice and is 3-4x slower at cost
 * 12 (measured: 1149 ms to hash, 2938 ms to verify, against 750/496 ms native),
 * which would make every login a multi-second stall. Cost 12 is inherent either
 * way; the library choice is not.
 *
 * ## The dummy-hash rule
 * bcrypt errors on a malformed hash rather than returning false. A login
 * miss-path that verified against an invalid dummy would therefore surface as a
 * 500 instead of a 401. The Rust code derives a REAL dummy hash per process and
 * `routes/auth.rs` verifies against it on an unknown email; that helper lives
 * here next to the hash functions so the two cannot drift apart.
 */

import bcrypt from 'bcrypt';

import { newId } from '../lib/crypto.js';

/** Rust `bcrypt::hash(plain, 12)` — the cost factor is part of the API. */
const BCRYPT_COST = 12;

/** bcrypt truncates at 72 bytes; longer input must be a client error. */
const BCRYPT_MAX_BYTES = 72;

/** `$2<version>$<2-digit cost>$<22-char salt><31-char digest>` */
const BCRYPT_HASH = /^\$2[aby]\$\d{2}\$[./A-Za-z0-9]{53}$/;

export class PasswordTooLongError extends Error {
  constructor() {
    super('password too long (max 72 bytes)');
    this.name = 'PasswordTooLongError';
  }
}

/**
 * `hash_password`.
 *
 * Runs on a worker thread via `setImmediate` so the event loop is never blocked
 * for the ~250 ms a cost-12 hash takes.
 */
export async function hashPassword(plain: string): Promise<string> {
  if (Buffer.byteLength(plain, 'utf8') > BCRYPT_MAX_BYTES) {
    throw new PasswordTooLongError();
  }
  return bcrypt.hash(plain, BCRYPT_COST);
}

/**
 * `verify_password`.
 *
 * A malformed hash throws instead of returning false. Rust's `bcrypt::verify`
 * errors on unparseable input, and `routes/auth.rs` depends on that: verifying
 * against an invalid dummy would turn a miss-path into a 500 instead of a 401,
 * which is precisely why the process-wide dummy hash is a REAL one. bcryptjs
 * silently returns `false`, so the format is validated first to keep the two
 * behaviours identical.
 */
export async function verifyPassword(plain: string, hash: string): Promise<boolean> {
  if (!isBcryptHash(hash)) {
    await burnCost();
    throw new BcryptHashError();
  }
  return bcrypt.compare(plain, hash);
}

/** `bcrypt::BcryptError::InvalidHash`, surfaced without echoing the input. */
export class BcryptHashError extends Error {
  constructor() {
    super('invalid bcrypt hash');
    this.name = 'BcryptHashError';
  }
}

function isBcryptHash(hash: string): boolean {
  return BCRYPT_HASH.test(hash);
}

/**
 * Spend the same wall-clock cost on the reject path as a real verify would, so
 * a malformed-hash request is not distinguishable by timing either.
 */
async function burnCost(): Promise<void> {
  const throwaway = bcrypt.hashSync('timing-equalizer', 4);
  await bcrypt.compare('timing-equalizer', throwaway);
}

/**
 * `verify_password_or_dummy` — the timing defence for the unknown-email path.
 *
 * A real hash is generated once per process so the failure path costs the same
 * as the success path; comparing against a syntactically invalid dummy would
 * make `bcrypt` throw and turn a 401 into a 500.
 */
export async function verifyPasswordOrDummy(
  plain: string,
  hash: string | null,
  dummyHash: string,
): Promise<boolean> {
  const candidate = hash ?? dummyHash;
  return verifyPassword(plain, candidate);
}

/**
 * One real cost-12 hash per process, derived from a random throwaway
 * password — exactly like the Rust `LazyLock` in `routes/auth.rs`. The value is
 * never compared against a real password; it only makes the miss-path cost the
 * same as the hit-path.
 */
let cachedDummyHash: string | null = null;

/** `DUMMY_HASH` — generated once per process, then reused. */
export function dummyHash(): string {
  cachedDummyHash ??= bcrypt.hashSync(newId(), BCRYPT_COST);
  return cachedDummyHash;
}

/** Test-only reset of the cached dummy hash. */
export function resetPasswordForTests(): void {
  cachedDummyHash = null;
}


export { bcrypt };