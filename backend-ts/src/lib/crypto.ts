/**
 * Deterministic hashing, key minting, process identity and constant-time
 * comparison helpers.
 *
 * Port of the scattered implementations in the Rust tree:
 *   `routes::auth::hash_token`        → {@link hashToken}
 *   `auth::otp::{otp_pepper, hash_otp, verify_otp, generate_otp, validate_email}`
 *   `db::new_id` / `INSTANCE_ID`      → {@link newId} / {@link instanceId}
 *   `models::access_key`              → {@link randomKeyPart}, {@link licenseKey},
 *                                        {@link creditKey}
 *   `routes::referral::code_for_email` → {@link codeForEmail}
 *
 * Everything here is synchronous and pure except the pepper, which is read from
 * the environment once per process (Rust `LazyLock`).
 */

import { createHmac, randomBytes, randomUUID, timingSafeEqual } from 'node:crypto';

/** Dev-only pepper, byte-identical to the Rust fallback literal. */
export const DEV_PEPPER = 'livemorph-dev-otp-pepper-not-for-production';

let pepper: string | null = null;

/**
 * Server-side pepper for OTP and token hashes. Required in production (checked
 * at boot); in development a fixed local pepper is used with a loud warning so a
 * DB dump still can't be brute-forced without the pepper.
 */
export function otpPepper(): string {
  if (pepper === null) {
    const raw = process.env['OTP_PEPPER'];
    if (raw !== undefined && Buffer.byteLength(raw, 'utf8') >= 16) {
      pepper = raw;
    } else {
      process.emitWarning(
        'OTP_PEPPER unset/short — using dev-only pepper; set a >=16-char OTP_PEPPER in production',
      );
      pepper = DEV_PEPPER;
    }
  }
  return pepper;
}

/** Test-only reset of the cached pepper. */
export function resetCryptoForTests(): void {
  pepper = null;
}

/** HMAC-SHA256(key, message) rendered as lowercase hex, as `hex::encode` does. */
function hmacSha256(key: string, message: string): string {
  const mac = createHmac('sha256', key);
  mac.update(message, 'utf8');
  return mac.digest('hex');
}

export function hashToken(token: string): string {
  // HMAC-SHA256 keyed with the server pepper (same secret as OTP) — a DB dump
  // alone can't replay stored refresh/reset tokens.
  return hmacSha256(otpPepper(), token);
}

export function hashOtp(code: string): string {
  return hmacSha256(otpPepper(), code);
}

/**
 * Byte-wise constant-time equality mirroring `subtle::ConstantTimeEq`. The two
 * operands must be same-length hex strings; a length mismatch performs a dummy
 * comparison of a dummy value so the failure timing does not leak the hash
 * length, exactly as `verify_otp` does in Rust.
 */
export function constantTimeEqual(a: string, b: string): boolean {
  const left = Buffer.from(a, 'utf8');
  const right = Buffer.from(b, 'utf8');
  if (left.length !== right.length) {
    timingSafeEqual(right, right);
    return false;
  }
  return timingSafeEqual(left, right);
}

export function verifyOtp(code: string, hash: string): boolean {
  return constantTimeEqual(hashOtp(code), hash);
}

export function generateOtp(len: number): string {
  const clamped = Math.min(Math.max(len, 6), 12);
  let code = '';
  for (let index = 0; index < clamped; index += 1) {
    code += String(randomInt(10));
  }
  return code;
}

/** Dashed UUID4 string, matching `Uuid::new_v4().to_string()`. */
export function newId(): string {
  return randomUUID();
}

/**
 * Per-process instance id, stamped on every session row this process creates.
 * The startup orphan reset only ends rows carrying this id (or legacy rows with
 * none), so multiple replicas can coexist without clobbering each other.
 */
export const instanceId: string = randomUUID().replace(/-/g, '');

/**
 * 16 base36 chars ≈ 82 bits per part; a CK- key has 2 parts (~165 bits) and an
 * SS- license key has 3 (~248 bits) — both well above the 128-bit bar so a DB
 * dump alone cannot be brute-forced against the rate-limited redemption.
 */
export function randomKeyPart(): string {
  const alphabet = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ';
  let part = '';
  for (let index = 0; index < 16; index += 1) {
    part += alphabet.at(randomInt(36)) ?? '';
  }
  return part;
}

/** Secondary license key: `SS-<part>-<part>-<part>`. */
export function licenseKey(): string {
  return `SS-${randomKeyPart()}-${randomKeyPart()}-${randomKeyPart()}`;
}

/** Credit key: `CK-<part>-<part>`. */
export function creditKey(): string {
  return `CK-${randomKeyPart()}-${randomKeyPart()}`;
}

/**
 * Random per-user code — never derived from the email (predictable codes enable
 * referral farming and collisions). 16 base32 chars = 80 bits, so birthday
 * collisions stay negligible at any realistic user count.
 */
export function codeForEmail(_email: string): string {
  const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; // no I/O/0/1
  let code = 'LM';
  for (let index = 0; index < 16; index += 1) {
    code += alphabet.at(randomInt(alphabet.length)) ?? '';
  }
  return code;
}

/**
 * `validate_email` — hand-rolled, not RFC-compliant on purpose. Every rule
 * below exists to keep a dangerous address out of an SMTP header builder.
 * Returns the reject reason or `null` when the address is acceptable.
 */
export function validateEmail(email: string): string | null {
  const address = email.trim().toLowerCase();
  if (address.length < 5 || address.length > 254) return 'invalid email';
  for (const char of address) {
    const code = char.codePointAt(0) ?? 0;
    // Rust `char::is_control()` covers C0 and C1; `!is_ascii()` covers the rest.
    const isControl = code <= 0x1f || (code >= 0x7f && code <= 0x9f);
    if (isControl || code > 0x7f) return 'invalid email';
  }
  if (
    address.includes(' ') ||
    address.includes('..') ||
    address.startsWith('.') ||
    address.endsWith('.')
  ) {
    return 'invalid email';
  }
  const at = address.indexOf('@');
  if (at === -1) return 'invalid email';
  const local = address.slice(0, at);
  const domain = address.slice(at + 1);
  if (
    local === '' ||
    domain === '' ||
    !domain.includes('.') ||
    domain.startsWith('.') ||
    domain.endsWith('.') ||
    domain.startsWith('-') ||
    domain.endsWith('-')
  ) {
    return 'invalid email';
  }
  // Rust: `.` | `_` | `%` | `+` | `-` (auth/otp.rs:84). Verified against the live
  // oracle: `a_b@example.com` is ACCEPTED (200).
  if (!allAsciiAlnumOr(local, '.', '_', '%', '+', '-')) return 'invalid email';
  if (!allAsciiAlnumOr(domain, '-', '.')) return 'invalid email';
  return null;
}

/** `chars().all(|c| c.is_ascii_alphanumeric() || allowed.contains(c))`. */
function allAsciiAlnumOr(text: string, ...allowed: readonly string[]): boolean {
  for (const char of text) {
    const code = char.codePointAt(0) ?? -1;
    const isAlnum = (code >= 0x30 && code <= 0x39) || (code >= 0x41 && code <= 0x5a) || (code >= 0x61 && code <= 0x7a);
    if (!isAlnum && !allowed.includes(char)) return false;
  }
  return true;
}

/** Uniform random integer in `[0, bound)`, sufficient for non-secret selection. */
function randomInt(bound: number): number {
  return randomBytes(4).readUInt32BE(0) % bound;
}