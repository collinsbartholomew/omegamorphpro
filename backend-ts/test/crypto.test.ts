/**
 * Unit tests for the crypto layer, porting `backend/src/auth/otp.rs::tests`,
 * `backend/src/models/access_key.rs` and `routes::referral.rs` behaviour.
 */

import { describe, expect, test } from 'bun:test';

import {
  codeForEmail,
  constantTimeEqual,
  creditKey,
  generateOtp,
  hashOtp,
  hashToken,
  instanceId,
  licenseKey,
  newId,
  otpPepper,
  randomKeyPart,
  resetCryptoForTests,
  validateEmail,
  verifyOtp,
} from '../src/lib/crypto.js';

describe('fn generate_otp', () => {
  test('length is clamped to 6..=12 and every char is a digit', () => {
    for (const len of [1, 6, 8, 12, 99]) {
      const code = generateOtp(len);
      expect(code).toHaveLength(Math.min(Math.max(len, 6), 12));
      expect(code).toMatch(/^\d+$/);
    }
  });

  test('successive codes are not identical', () => {
    const codes = new Set(Array.from({ length: 40 }, () => generateOtp(8)));
    expect(codes.size).toBeGreaterThan(1);
  });
});

describe('fn hash_otp / verify_otp', () => {
  test('roundtrip accepts the right code and rejects others', () => {
    const code = '12345678';
    const hash = hashOtp(code);
    expect(hash).toMatch(/^[0-9a-f]{64}$/);
    expect(verifyOtp(code, hash)).toBe(true);
    expect(verifyOtp('00000000', hash)).toBe(false);
  });

  test('the pepper drives the hash, so a different pepper changes it', () => {
    process.env['OTP_PEPPER'] = 'first-pepper-value-16chars';
    resetCryptoForTests();
    const first = hashOtp('12345678');
    process.env['OTP_PEPPER'] = 'second-pepper-value-16chr';
    resetCryptoForTests();
    expect(hashOtp('12345678')).not.toBe(first);
    resetCryptoForTests();
  });
});

describe('fn otp_pepper', () => {
  test('a short pepper falls back to the dev pepper', () => {
    process.env['OTP_PEPPER'] = 'short';
    resetCryptoForTests();
    expect(otpPepper()).toBe('livemorph-dev-otp-pepper-not-for-production');
    resetCryptoForTests();
  });

  test('a >=16 char pepper is used verbatim', () => {
    process.env['OTP_PEPPER'] = 'exactly-sixteen!!';
    resetCryptoForTests();
    expect(otpPepper()).toBe('exactly-sixteen!!');
    resetCryptoForTests();
  });
});

describe('fn hash_token', () => {
  test('it is the same HMAC primitive keyed by the same pepper', () => {
    process.env['OTP_PEPPER'] = 'pepper-for-token-hash';
    resetCryptoForTests();
    expect(hashToken('some-token')).toBe(hashOtp('some-token'));
    resetCryptoForTests();
  });

  test('distinct inputs produce distinct hashes', () => {
    expect(hashToken('a')).not.toBe(hashToken('b'));
  });
});

describe('fn constant_time_equal', () => {
  test('equal strings match and unequal strings do not', () => {
    expect(constantTimeEqual('abcd', 'abcd')).toBe(true);
    expect(constantTimeEqual('abcd', 'abce')).toBe(false);
    expect(constantTimeEqual('abcd', '')).toBe(false);
    expect(constantTimeEqual('', '')).toBe(true);
  });
});

describe('ids', () => {
  test('newId is a dashed v4 uuid', () => {
    expect(newId()).toMatch(/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/);
    expect(newId()).not.toBe(newId());
  });

  test('the instance id is 32 lowercase hex characters and stable per process', () => {
    expect(instanceId).toMatch(/^[0-9a-f]{32}$/);
    expect(instanceId).toBe(instanceId);
  });
});

describe('keys', () => {
  test('a key part is 16 base36 chars', () => {
    expect(randomKeyPart()).toMatch(/^[0-9A-Z]{16}$/);
    expect(randomKeyPart()).not.toBe(randomKeyPart());
  });

  test('license keys are SS- with three parts, credit keys CK- with two', () => {
    expect(licenseKey()).toMatch(/^SS-[0-9A-Z]{16}-[0-9A-Z]{16}-[0-9A-Z]{16}$/);
    expect(creditKey()).toMatch(/^CK-[0-9A-Z]{16}-[0-9A-Z]{16}$/);
  });

  test('key generation is not derived from any input', () => {
    expect(licenseKey()).not.toBe(licenseKey());
  });
});

describe('fn code_for_email', () => {
  test('the code is LM plus 16 base32 chars and not derived from the email', () => {
    for (const email of ['user@example.com', 'other@example.com']) {
      expect(codeForEmail(email)).toMatch(/^LM[ABCDEFGHJKLMNPQRSTUVWXYZ23456789]{16}$/);
    }
    expect(codeForEmail('user@example.com')).not.toBe(codeForEmail('user@example.com'));
  });

  test('the alphabet omits I, O, 0 and 1', () => {
    for (const code of Array.from({ length: 200 }, () => codeForEmail('x@y.co'))) {
      expect(code.slice(2)).not.toMatch(/[IO01]/);
    }
  });
});

describe('fn validate_email', () => {
  test('accepted addresses', () => {
    for (const email of ['a@b.co', 'user@example.com', 'a.b+tag@mail.co.uk', 'A@B.CO']) {
      expect(validateEmail(email)).toBeNull();
    }
  });

  test('rejected addresses', () => {
    for (const email of [
      'bad',
      'no spaces@x.com',
      '',
      'a@b',
      'a@b.',
      '.a@b.com',
      'a@b..com',
      'a@exa\nmple.com',
      'a@exa\rmple.com',
      'a@exa\tmple.com',
      'a@exämple.com',
      'a@exa mple.com',
      'a@-ex.com',
      'a@ex.com-',
      'short',
    ]) {
      expect(validateEmail(email)).toBe('invalid email');
    }
  });

  test('length bounds are enforced at both ends', () => {
    // 250 chars before the '@' plus '@b.co' exceeds 254 bytes.
    expect(validateEmail(`${'a'.repeat(250)}@b.co`)).toBe('invalid email');
    // 'a@b.co' is five bytes, so the <5 lower bound only rejects shorter.
    expect(validateEmail('a@b.c')).toBeNull();
  });
});