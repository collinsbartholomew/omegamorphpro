/**
 * OTP issuance, hashing, verification and email validation.
 *
 * Port of `backend/src/auth/otp.rs`.
 *
 * `hashToken`, `hashOtp`, `verifyOtp`, `generateOtp`, `constantTimeEqual` and
 * `validateEmail` all live in `src/lib/crypto.ts` because `routes::auth` and
 * `realtime::proxy` use them without the auth module; this file re-exports them
 * so an import of `../auth/otp.js` behaves like Rust's `auth::otp::*`.
 */

import { warn } from '../lib/logger.js';
import {
  DEV_PEPPER,
  generateOtp,
  hashOtp,
  hashToken,
  otpPepper,
  resetCryptoForTests,
  validateEmail,
  verifyOtp,
} from '../lib/crypto.js';
import { badRequest } from '../lib/errors.js';

export {
  DEV_PEPPER,
  generateOtp,
  hashOtp,
  hashToken,
  otpPepper,
  resetCryptoForTests,
  validateEmail,
  verifyOtp,
};

/**
 * `validate_email` in the `AppResult` shape the routes use: throws
 * `AppError::BadRequest("invalid email")` instead of returning the reason.
 */
export function requireValidEmail(email: string): void {
  const problem = validateEmail(email);
  if (problem !== null) {
    throw badRequest(problem);
  }
}

/**
 * `otp_pepper()` with the Rust dev-warning. Kept as a function (not a const) so
 * the warning is emitted on first use, matching `LazyLock`.
 */
export function pepperWithWarning(): string {
  const raw = process.env['OTP_PEPPER'];
  if (raw !== undefined && Buffer.byteLength(raw, 'utf8') >= 16) {
    return raw;
  }
  warn('OTP_PEPPER unset/short — using dev-only pepper; set a >=16-char OTP_PEPPER in production');
  return DEV_PEPPER;
}

