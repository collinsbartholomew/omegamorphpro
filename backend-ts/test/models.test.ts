/**
 * Model layer unit tests.
 *
 * Ports the Rust in-file model tests plus the constructor/serialization
 * invariants that are not covered there: the `_id` mapping, the
 * `skip_serializing_if` omissions, and the plaintext-key-never-persisted rule.
 */

import { describe, expect, test } from 'bun:test';

import {
  accessKeyToDocument,
  characterPublicView,
  completeAmounts,
  createAccessKey,
  createUser,
  DEFAULT_OTP_PRODUCT,
  hdEntitled,
  tokenPackageByKey,
  tokenPackageCatalog,
  totalCredits,
  userCharacterPublicView,
  userPublicView,
  WALLET_ID,
} from '../src/models/index.js';
import { creditKey, licenseKey } from '../src/lib/crypto.js';

describe('user constructors', () => {
  test('the display name falls back to the email local part', () => {
    expect(createUser('Omega@Example.COM', null, 100).display_name).toBe('Omega');
    expect(createUser('a@b.co', '', 0).display_name).toBe('a');
    expect(createUser('a@b.co', '   ', 0).display_name).toBe('a');
    expect(createUser('a@b.co', 'Omega', 0).display_name).toBe('Omega');
  });

  test('the email is lowercased and defaults are Rust-identical', () => {
    const user = createUser('Mixed@Case.COM', 'Mixed', 250);
    expect(user.email).toBe('mixed@case.com');
    expect(user.credit_balance).toBe(0);
    expect(user.bonus_balance).toBe(250);
    expect(user.tier).toBe('free');
    expect(user.product).toBe('livemorph');
    expect(user.password_hash).toBeNull();
    expect(user.is_active).toBe(true);
    expect(user.token_version).toBe(0);
    expect(user.active_sessions).toBe(0);
    expect(user.last_login_at).toBeNull();
    expect(user.referral_code).not.toBeNull();
  });

  test('a brand-new user has no password, plan, device or phone', () => {
    const user = createUser('a@b.co', null, 0);
    expect(user.password_hash).toBeNull();
    expect(user.plan).toBeNull();
    expect(user.device_id).toBeNull();
    expect(user.phone).toBeNull();
    expect(user.google_sub).toBeNull();
    expect(user.access_key_hash).toBeNull();
    expect(user.referred_by).toBeNull();
    expect(user.referral_earned).toBeNull();
  });

  test('createdAt and updatedAt are equal on creation', () => {
    const user = createUser('a@b.co', null, 0);
    expect(user.created_at.getTime()).toBe(user.updated_at.getTime());
  });
});

describe('user arithmetic', () => {
  test('total credits is the sum of the two balances', () => {
    const user = createUser('a@b.co', null, 100);
    user.credit_balance = 40;
    expect(totalCredits(user)).toBe(140);
  });
});

describe('hd entitlement', () => {
  test('only paid tiers are HD-entitled on the tier field', () => {
    const entitled: readonly string[] = ['starter', 'pro', 'mid', 'creator', 'premium', 'elite'];
    for (const tier of entitled) {
      const user = createUser('a@b.co', null, 0);
      user.tier = tier;
      expect(hdEntitled(user)).toBe(true);
    }
    for (const tier of ['free', 'standard', 'basic', '']) {
      const user = createUser('a@b.co', null, 0);
      user.tier = tier;
      expect(hdEntitled(user)).toBe(false);
    }
  });

  test('a paid plan grants HD even when the tier does not', () => {
    const user = createUser('a@b.co', null, 0);
    user.tier = 'free';
    user.plan = 'pro';
    expect(hdEntitled(user)).toBe(true);
  });

  test('no plan and no HD tier means no HD', () => {
    const user = createUser('a@b.co', null, 0);
    user.tier = 'free';
    user.plan = 'free';
    expect(hdEntitled(user)).toBe(false);
  });

  test('a null plan does not throw', () => {
    const user = createUser('a@b.co', null, 0);
    user.tier = 'free';
    user.plan = null;
    expect(hdEntitled(user)).toBe(false);
  });
});

describe('public projections', () => {
  test('UserPublic drops the secrets but keeps product and plan', () => {
    const user = createUser('a@b.co', 'A', 10);
    user.credit_balance = 5;
    user.plan = 'pro';
    const view = userPublicView(user);
    expect(Object.keys(view).sort()).toEqual([
      'bonus_balance',
      'credit_balance',
      'display_name',
      'email',
      'id',
      'plan',
      'product',
      'tier',
    ]);
    expect(view.credit_balance).toBe(5);
    expect(view.plan).toBe('pro');
    expect(view.product).toBe('livemorph');
  });

  test('CharacterPublic drops sortOrder and createdAt', () => {
    const view = characterPublicView({
      _id: 'c1',
      name: 'Nova',
      category: 'cats',
      image: 'https://x/y.png',
      prompt: 'p',
      is_premium: true,
      is_starter: false,
      sort_order: 7,
      created_at: new Date(),
    });
    expect(Object.keys(view).sort()).toEqual([
      'category',
      'id',
      'image',
      'is_premium',
      'is_starter',
      'name',
      'prompt',
    ]);
    expect(view.is_premium).toBe(true);
  });

  test('UserCharacterPublic is a flat copy of the writable fields', () => {
    const now = new Date();
    const view = userCharacterPublicView({
      _id: 'u1',
      user_id: 'user-1',
      name: 'Mine',
      prompt: 'p',
      image_url: null,
      is_favorite: true,
      created_at: now,
      updated_at: now,
    });
    expect('user_id' in view).toBe(false);
    expect(view.is_favorite).toBe(true);
    expect(view.created_at.getTime()).toBe(now.getTime());
  });
});

describe('access keys', () => {
  test('the minted key format and hash', () => {
    const accessKey = createAccessKey('pro', 500);
    expect(accessKey._id).toMatch(/^[0-9a-f-]{36}$/);
    expect(accessKey.key).toMatch(/^SS-[0-9A-Z]{16}-[0-9A-Z]{16}-[0-9A-Z]{16}$/);
    expect(accessKey.key_hash).toMatch(/^[0-9a-f]{64}$/);
    expect(accessKey.key_hash).not.toBe(accessKey.key);
    expect(accessKey.user_id).toBe('');
    expect(accessKey.credits_granted).toBe(500);
    expect(accessKey.credits_consumed).toBe(0);
    expect(accessKey.active).toBe(true);
    expect(accessKey.device_id).toBeNull();
    expect(accessKey.activated_at).toBeNull();
  });

  test('expiresAt is 365 days after createdAt', () => {
    const accessKey = createAccessKey('pro', 1);
    const days = (accessKey.expires_at!.getTime() - accessKey.created_at.getTime()) / 86_400_000;
    expect(days).toBe(365);
  });

  test('the persisted document never carries the plaintext', () => {
    const accessKey = createAccessKey('pro', 1);
    const document = accessKeyToDocument(accessKey);
    expect(Object.keys(document)).not.toContain('key');
    expect(JSON.stringify(document)).not.toContain(accessKey.key);
  });

  test('null optionals are omitted, matching skip_serializing_if', () => {
    const accessKey = createAccessKey('pro', 1);
    const document = accessKeyToDocument(accessKey);
    expect('device_id' in document).toBe(false);
    expect('activated_at' in document).toBe(false);
    // `expires_at` is always `Some` at mint (365 days out), so it is emitted
    // even though it carries `skip_serializing_if`.
    expect('expires_at' in document).toBe(true);
    expect(document.credits_consumed).toBe(0);
    expect(document.active).toBe(true);
  });

  test('set optionals are emitted', () => {
    const accessKey = createAccessKey('pro', 1);
    const activatedAt = new Date();
    accessKey.device_id = 'device-1';
    accessKey.activated_at = activatedAt;
    const document = accessKeyToDocument(accessKey);
    expect(document.device_id).toBe('device-1');
    expect(document.activated_at?.getTime()).toBe(activatedAt.getTime());
    expect(document.expires_at).toBeDefined();
  });

  test('CK- credit keys have two parts', () => {
    expect(creditKey()).toMatch(/^CK-[0-9A-Z]{16}-[0-9A-Z]{16}$/);
  });
});

describe('token packages', () => {
  test('catalog order, values and the popular flag', () => {
    const catalog = tokenPackageCatalog();
    expect(catalog.map((pack) => pack.key)).toEqual(['basic', 'starter', 'mid', 'pro']);
    expect(catalog.map((pack) => pack.name)).toEqual(['Spark', 'Creator', 'Studio', 'Stage']);
    expect(catalog.map((pack) => pack.credits)).toEqual([500, 1_200, 3_000, 8_000]);
    expect(catalog.map((pack) => pack.price_usd)).toEqual([5, 10, 20, 45]);
    expect(catalog.map((pack) => pack.price_ngn_kobo)).toEqual([750_000, 1_500_000, 3_000_000, 6_750_000]);
    expect(catalog.filter((pack) => pack.popular).map((pack) => pack.key)).toEqual(['mid']);
  });

  test('by_key finds the first match and misses cleanly', () => {
    expect(tokenPackageByKey('pro')?.name).toBe('Stage');
    expect(tokenPackageByKey('nope')).toBeNull();
  });
});

describe('settlement snapshots', () => {
  test('a complete snapshot returns both amounts', () => {
    expect(completeAmounts({ revenue_usd: 10, decart_budget_usd: 7.5 })).toEqual([10, 7.5]);
  });

  test('an incomplete, non-finite or negative snapshot is rejected', () => {
    expect(completeAmounts({ revenue_usd: null, decart_budget_usd: 7.5 })).toBeNull();
    expect(completeAmounts({ revenue_usd: 1, decart_budget_usd: null })).toBeNull();
    expect(completeAmounts({ revenue_usd: Number.POSITIVE_INFINITY, decart_budget_usd: 7.5 })).toBeNull();
    expect(completeAmounts({ revenue_usd: Number.NaN, decart_budget_usd: 7.5 })).toBeNull();
    expect(completeAmounts({ revenue_usd: -1, decart_budget_usd: 7.5 })).toBeNull();
    expect(completeAmounts({ revenue_usd: 1, decart_budget_usd: -0.5 })).toBeNull();
  });
});

describe('constants', () => {
  test('the wallet id and OTP product default match Rust', () => {
    expect(WALLET_ID).toBe('platform');
    expect(DEFAULT_OTP_PRODUCT).toBe('livemorph');
  });

  test('license keys and credit keys differ in shape', () => {
    expect(licenseKey().split('-')).toHaveLength(4);
    expect(creditKey().split('-')).toHaveLength(3);
  });
});