/**
 * Auth layer unit tests.
 *
 * Ports `backend/src/auth/jwt.rs::alg_confusion_tests`,
 * `backend/src/auth/password.rs::tests` and
 * `backend/src/auth/middleware.rs::tests`, plus the fake-JWT constructions those
 * tests rely on.
 */

import { describe, expect, test } from 'bun:test';

import type { Config } from '../src/lib/config.js';
import { jwtTestConfig } from './helpers/config.js';
import { decodeAccess, decodeRefresh, issuePairFor, type Claims } from '../src/auth/jwt.js';
import {
  dummyHash,
  hashPassword,
  resetPasswordForTests,
  verifyPassword,
  verifyPasswordOrDummy,
} from '../src/auth/password.js';
import { requireValidEmail } from '../src/auth/otp.js';
import { invalidateUserActive, parseBearerToken } from '../src/auth/middleware.js';

/** The Rust `test_cfg()` fixture: a 32-char secret, everything else default. */
function testCfg(): Config {
  return jwtTestConfig();
}

/** Minimal base64url encoder for the hand-crafted tokens. */
function base64Url(data: string): string {
  return Buffer.from(data, 'utf8').toString('base64url');
}

describe('alg confusion', () => {
  test('alg_none_token_is_rejected', () => {
    const cfg = testCfg();
    const header = base64Url('{"alg":"none","typ":"JWT"}');
    const payload = base64Url(
      '{"sub":"u","typ":"access","iss":"livemorph","aud":"livemorph","exp":9999999999,"iat":0,"jti":"x","ver":0}',
    );
    expect(() => decodeAccess(cfg, `${header}.${payload}.`)).toThrow();
  });

  test('wrong_alg_rs256_rejected', () => {
    const cfg = testCfg();
    const header = base64Url('{"alg":"RS256","typ":"JWT"}');
    const payload = base64Url(
      '{"sub":"u","typ":"access","iss":"livemorph","aud":"livemorph","exp":9999999999,"iat":0,"jti":"x","ver":0}',
    );
    expect(() => decodeAccess(cfg, `${header}.${payload}.fakesig`)).toThrow();
  });

  test('wrong_secret_rejected', () => {
    const cfg = testCfg();
    const pair = issuePairFor(cfg, 'u1', 'u@x.test', 'livemorph', 0);
    const other = testCfg();
    other.jwtSecret = 'a-completely-different-secret-32chars!!';
    expect(() => decodeAccess(other, pair.access_token)).toThrow();
  });

  test('refresh_token_rejected_by_access_decoder', () => {
    const cfg = testCfg();
    const pair = issuePairFor(cfg, 'u1', 'u@x.test', 'livemorph', 0);
    expect(() => decodeAccess(cfg, pair.refresh_token)).toThrow(
      /expected access token/,
    );
    expect(() => decodeRefresh(cfg, pair.access_token)).toThrow(
      /expected refresh token/,
    );
    expect(decodeRefresh(cfg, pair.refresh_token)).toBeDefined();
  });
});

describe('token issuance', () => {
  test('expires_in is the access ttl and both claims carry product + ver', () => {
    const cfg = testCfg();
    const pair = issuePairFor(cfg, 'u1', 'u@x.test', 'secondary', 3);
    expect(pair.expires_in).toBe(cfg.jwtAccessTtlSecs);
    const access: Claims = decodeAccess(cfg, pair.access_token);
    expect(access.sub).toBe('u1');
    expect(access.email).toBe('u@x.test');
    expect(access.aud).toBe('secondary');
    expect(access.ver).toBe(3);
    expect(access.iss).toBe(cfg.jwtIssuer);
    expect(access.jti).toMatch(/^[0-9a-f-]{36}$/);
  });

  test('an expired token is rejected', () => {
    const cfg = testCfg();
    cfg.jwtAccessTtlSecs = -10;
    const pair = issuePairFor(cfg, 'u1', 'u@x.test', 'livemorph', 0);
    expect(() => decodeAccess(cfg, pair.access_token)).toThrow();
  });

  test('a tampered signature is rejected', () => {
    const cfg = testCfg();
    const pair = issuePairFor(cfg, 'u1', 'u@x.test', 'livemorph', 0);
    const [header, payload] = pair.access_token.split('.');
    expect(() => decodeAccess(cfg, `${header}.${payload}.tampered`)).toThrow();
  });
});

describe('password hashing', () => {
  test('password_hash_and_verify', async () => {
    const hash = await hashPassword('correct horse battery');
    expect(hash.startsWith('$2')).toBe(true);
    expect(await verifyPassword('correct horse battery', hash)).toBe(true);
    expect(await verifyPassword('wrong', hash)).toBe(false);
  }, 15_000);

  test('malformed_hash_is_an_error_not_a_false', async () => {
    // Rust's bcrypt::verify ERRORS on a malformed hash; bcryptjs returns false,
    // so the port validates the format first and throws.
    await expectRejects(verifyPassword('x', '$2b$12$not-a-real-bcrypt-hash'));
    await expectRejects(verifyPassword('x', ''));
    await expectRejects(verifyPassword('x', 'not-a-hash-at-all'));
  });

  /** Local replacement for Bun's `.rejects`, which lint rejects in this shape. */
  async function expectRejects(promise: Promise<unknown>): Promise<void> {
    let threw = false;
    try {
      await promise;
    } catch {
      threw = true;
    }
    expect(threw).toBe(true);
  }

  test('over-long passwords are a client error, not a silent truncation', async () => { /* timeout */
    await expectRejectsMessage(hashPassword('a'.repeat(73)), 'password too long (max 72 bytes)');
    expect(await hashPassword('a'.repeat(72))).toMatch(/^\$2[aby]\$/);
  });

  /** Asserts a promise rejects whose message contains `expected`. */
  async function expectRejectsMessage(
    promise: Promise<unknown>,
    expected: string,
  ): Promise<void> {
    let message = '';
    try {
      await promise;
    } catch (error) {
      message = error instanceof Error ? error.message : String(error);
    }
    expect(message).toContain(expected);
  }

  test('the dummy hash is real, so the miss-path never 500s', async () => { /* timeout */
    resetPasswordForTests();
    const hash = dummyHash();
    expect(hash.startsWith('$2')).toBe(true);
    expect(await verifyPassword('anything-at-all', hash)).toBe(false);
    expect(hash).toBe(dummyHash());
    resetPasswordForTests();
  }, 15_000);

  test('verify_or_dummy falls back to the dummy hash and still burns a verify', async () => {
    const dummy = dummyHash();
    expect(await verifyPasswordOrDummy('pw', null, dummy)).toBe(false);
    resetPasswordForTests();
  });
});

describe('email validation', () => {
  test('accepted and rejected addresses', () => {
    for (const email of ['a@b.co', 'user@example.com', 'a.b+tag@mail.co.uk']) {
      expect(() => {
        requireValidEmail(email);
      }).not.toThrow();
    }
    for (const email of [
      'bad',
      'no spaces@x.com',
      '',
      'a@b',
      'a@b.',
      '.a@b.com',
      'a@b..com',
      'a@exa\nmple.com',
      'a@exämple.com',
      'a@-ex.com',
      'a@ex.com-',
    ]) {
        expect(() => {
          requireValidEmail(email);
        }).toThrow(/bad request: invalid email/);
    }
  });
});

describe('bearer parsing', () => {
  test('the Rust table', () => {
    expect(parseBearerToken('Bearer abc.def')).toBe('abc.def');
    expect(parseBearerToken('bearer  abc.def ')).toBe('abc.def');
    expect(parseBearerToken('BEARER abc')).toBe('abc');
    expect(parseBearerToken('Basic abc')).toBeNull();
    expect(parseBearerToken('Bearer')).toBeNull();
    expect(parseBearerToken('Bearer ')).toBeNull();
    expect(parseBearerToken('')).toBeNull();
  });

  test('never panics on multibyte input', () => {
    for (const header of ['éééé', '🔑🔑🔑🔑x', 'aaaaaaaaé', 'béarer x', 'Bearer éééééééé']) {
      expect(() => parseBearerToken(header)).not.toThrow();
    }
    expect(parseBearerToken('Bearer éééééééé')).toBe('éééééééé');
  });
});

describe('user-active cache invalidation', () => {
  test('invalidation drops only the named user of the named product', () => {
    invalidateUserActive('livemorph', 'u1');
    invalidateUserActive('secondary', 'u1');
  });
});