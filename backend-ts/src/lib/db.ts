/**
 * Database layer: connection, TLS assertions, every collection accessor, the
 * full index inventory with its legacy migrations, and the catalog seed.
 *
 * Port of `backend/src/db/mod.rs` (885 lines).
 *
 * ## Fatal vs warn
 * The Rust code distinguishes index failures that must abort boot (uniqueness
 * guards: duplicate emails, duplicate key hashes, duplicate provider refs) from
 * "non-fatal lookup index" failures that only `warn!`. That classification is
 * reproduced verbatim: a TS port that warns on everything would let a
 * duplicate-email database boot silently and hand out colliding accounts.
 */

import { MongoClient, type Collection, type Db as MongoDb } from 'mongodb';
import type { Document } from 'bson';

import type { Config } from './config.js';
import { isProductionConfig } from './config.js';
import type { Character } from '../models/catalog.js';
import type { User } from '../models/user.js';
import { hashToken, newId } from './crypto.js';
import { idFilter, readString, type DocumentRow } from './document.js';
import { info, warn } from './logger.js';

/**
 * Every collection in this service is read/written as a raw BSON document.
 * The typed model interfaces in `src/models/` describe the shape, but the Rust
 * code mixes `Collection<User>` with `Collection<bson::Document>` freely (and
 * does so for the very same collection names, e.g. `payment_orders`), so the
 * dynamic form is the faithful equivalent and keeps every field optional to
 * read.
 */
/**
 * Every collection in this service is read and written as `DocumentRow`.
 *
 * `Collection` (with the driver's default schema) narrows `_id` to `ObjectId`,
 * but every id here is a uuid4 string, which is what forces a per-module
 * workaround. `AnyCollection` carries the string-`_id` schema instead, so a
 * collection accessor returns something usable directly.
 */
export type AnyCollection = Collection<DocumentRow>;

/**
 * `Db` — the connection pool handle plus both product databases.
 *
 * `client` is never read directly but must be kept alive to maintain the
 * MongoDB connection pool for `db` and `dbSecondary` (exactly the Rust
 * `#[allow(dead_code)] client: Client` field).
 */
export interface Db {
  readonly client: MongoClient;
  readonly db: MongoDb;
  readonly dbSecondary: MongoDb;
}

/** `opts.app_name = Some("livemorph-backend")` — visible in server logs. */
const APP_NAME = 'livemorph-backend';

/** `opts.connect_timeout = Some(Duration::from_secs(5))`. */
const CONNECT_TIMEOUT_MS = 5_000;

/** `opts.server_selection_timeout = Some(Duration::from_secs(10))`. */
const SERVER_SELECTION_TIMEOUT_MS = 10_000;

/**
 * `Db::connect`.
 *
 * The production TLS assertions run **before** any query: `mongodb+srv` always
 * negotiates TLS, whereas `mongodb://` with nothing but `?tls=true`/`ssl=true`
 * must be checked, and an explicitly disabled TLS is rejected outright.
 */
export async function connect(cfg: Config): Promise<Db> {
  const client = new MongoClient(cfg.mongodbUri, {
    appName: APP_NAME,
    connectTimeoutMS: CONNECT_TIMEOUT_MS,
    serverSelectionTimeoutMS: SERVER_SELECTION_TIMEOUT_MS,
  });
  await client.connect();
  if (isProductionConfig(cfg)) {
    assertProductionTls(cfg.mongodbUri);
  }
  await client.db('admin').command({ ping: 1 });
  const db = client.db(cfg.mongodbDb);
  const dbSecondary = client.db(cfg.mongodbDbSecondary);
  const handle: Db = { client, db, dbSecondary };
  await ensureIndexes(handle);
  if (cfg.seedStarterCatalog) {
    await seedCatalogIfEmpty(handle);
  }
  return handle;
}

/**
 * The production TLS gate from `Db::connect`. Kept separate so it can be
 * reasoned about (and later unit-tested) without a live server.
 */
export function assertProductionTls(uri: string): void {
  let srv = false;
  try {
    srv = new URL(uri).protocol === 'mongodb+srv:';
  } catch {
    srv = false;
  }
  if (!srv) {
    let tlsOn = false;
    let tlsOff = false;
    const queryStart = uri.indexOf('?');
    if (queryStart !== -1) {
      for (const pair of uri.slice(queryStart + 1).split('&')) {
        const eq = pair.indexOf('=');
        const key = (eq === -1 ? pair : pair.slice(0, eq)).toLowerCase();
        const value = eq === -1 ? '' : pair.slice(eq + 1);
        if (key === 'tls' || key === 'ssl') {
          tlsOn = tlsOn || value === '' || value.toLowerCase() === 'true';
          tlsOff = tlsOff || value.toLowerCase() === 'false';
        }
      }
    }
    if (!tlsOn || tlsOff) {
      throw new Error(
        'MONGODB_URI must negotiate TLS in production (mongodb+srv:// or ?tls=true)',
      );
    }
  }
}

// ── Collection accessors, in the Rust declaration order ────────────────────

export function users(handle: Db): AnyCollection {
  return handle.db.collection('users');
}

export function usersSecondary(handle: Db): AnyCollection {
  return handle.dbSecondary.collection('users');
}

export function accessKeysSecondary(handle: Db): AnyCollection {
  return handle.dbSecondary.collection('access_keys');
}

export function ledgerSecondary(handle: Db): AnyCollection {
  return handle.dbSecondary.collection('credit_ledger');
}

export function sessionsSecondary(handle: Db): AnyCollection {
  return handle.dbSecondary.collection('sessions');
}

/** `billing.rs:248` reads the primary payment_orders collection directly. */
export function paymentOrders(handle: Db): AnyCollection {
  return handle.db.collection('payment_orders');
}

/** `billing.rs:45-47` — the single shared platform wallet in the PRIMARY db. */
export function platformWallet(handle: Db): AnyCollection {
  return handle.db.collection('platform_wallet');
}

/** The exact Rust declaration order restarts here; see paymentOrdersSecondary. */
export function paymentOrdersSecondary(handle: Db): AnyCollection {
  return handle.dbSecondary.collection('payment_orders');
}

export function paymentOrdersSecondaryTyped(handle: Db): AnyCollection {
  return handle.dbSecondary.collection('payment_orders');
}

export function refreshTokensSecondary(handle: Db): AnyCollection {
  return handle.dbSecondary.collection('refresh_tokens');
}

export function otps(handle: Db): AnyCollection {
  return handle.db.collection('otp_challenges');
}

export function otpsSecondary(handle: Db): AnyCollection {
  return handle.dbSecondary.collection('otp_challenges');
}

export function passwordResetTokens(handle: Db): AnyCollection {
  return handle.db.collection('password_reset_tokens');
}

export function passwordResetTokensSecondary(handle: Db): AnyCollection {
  return handle.dbSecondary.collection('password_reset_tokens');
}

export function creditKeys(handle: Db): AnyCollection {
  return handle.db.collection('credit_keys');
}

export function creditKeysSecondary(handle: Db): AnyCollection {
  return handle.dbSecondary.collection('credit_keys');
}

export function characters(handle: Db): AnyCollection {
  return handle.db.collection('characters');
}

export function charactersSecondary(handle: Db): AnyCollection {
  return handle.dbSecondary.collection('characters');
}

export function userCharacters(handle: Db): AnyCollection {
  return handle.db.collection('user_characters');
}

export function userCharactersSecondary(handle: Db): AnyCollection {
  return handle.dbSecondary.collection('user_characters');
}

export function sessions(handle: Db): AnyCollection {
  return handle.db.collection('morph_sessions');
}

export function ledger(handle: Db): AnyCollection {
  return handle.db.collection('credit_ledger');
}

export function refreshTokens(handle: Db): AnyCollection {
  return handle.db.collection('refresh_tokens');
}

/** Typed convenience for the character catalog. */
export function charactersTyped(handle: Db): Collection<Character> {
  return handle.db.collection<Character>('characters');
}

/** Typed convenience for the user store. */
export function usersTyped(handle: Db): Collection<User> {
  return handle.db.collection<User>('users');
}

/**
 * `ensure_indexes()`.
 *
 * Order is the Rust order. Failures are classified:
 *   - uniqueness guards propagate (the Rust `?`)
 *   - "non-fatal lookup index" failures are logged and skipped (the Rust `let _ =`)
 */
export async function ensureIndexes(handle: Db): Promise<void> {
  // 1. users.email — unique, both databases. The secondary DB must fail loudly
  //    too: a silent failure would allow duplicate secondary accounts.
  const emailIdx = { key: { email: 1 }, unique: true };
  await createIndex(users(handle), 'email_1', emailIdx);
  await createIndex(usersSecondary(handle), 'email_1', emailIdx);

  // 2. access_keys legacy plaintext → key_hash migration, then the replacement
  //    unique index FIRST and the legacy drops second (never leave a boot
  //    window with no uniqueness guard).
  const accessKeys = accessKeysSecondary(handle);
  const legacyPlainKeys = accessKeys.find({
    key: { $exists: true },
    key_hash: { $exists: false },
  });
  for await (const document of legacyPlainKeys) {
    const id = readString(document, '_id');
    const key = readString(document, 'key');
    if (typeof id === 'string' && typeof key === 'string') {
      try {
        await accessKeys.updateOne({ _id: id }, {
          $set: { key_hash: hashToken(key) },
          $unset: { key: '' },
        });
      } catch (error) {
        warn(`access_keys legacy key_hash migration failed for one row: ${String(error)}`);
      }
    }
  }
  await createIndex(accessKeys, 'key_hash_uq_sparse', {
    key: { key_hash: 1 },
    unique: true,
    sparse: true,
  });
  await dropIndexIfPresent(accessKeys, 'key_1');
  await dropIndexIfPresent(accessKeys, 'key_hash_1');

  // 3. users / payment_orders legacy `access_key` plaintext → `access_key_hash`.
  const legacyAccessKeyCollections: readonly AnyCollection[] = [
    users(handle),
    usersSecondary(handle),
    paymentOrders(handle),
    paymentOrdersSecondary(handle),
  ];
  for (const collection of legacyAccessKeyCollections) {
    const legacy = collection.find({
      access_key: { $exists: true },
      access_key_hash: { $exists: false },
    });
    for await (const document of legacy) {
      const id = readString(document, '_id');
      const key = readString(document, 'access_key');
      if (typeof id === 'string' && typeof key === 'string') {
        try {
          await collection.updateOne({ _id: id }, {
            $set: { access_key_hash: hashToken(key) },
            $unset: { access_key: '' },
          });
        } catch (error) {
          warn(`access_key hash migration failed for one row: ${String(error)}`);
        }
      }
    }
  }

  // 4. access_keys.device_id (non-fatal lookup index).
  await warnOnError(accessKeys, { key: { device_id: 1 } }, 'device_id_1',
    'access_keys device_id index create failed (non-fatal lookup index)');

  // 5. otp_challenges (email, product, created_at desc) — non-fatal.
  const otpEmail = { key: { email: 1, product: 1, created_at: -1 } };
  await warnOnError(otps(handle), otpEmail, 'email_1_product_1_created_at_-1', 'otps email lookup index create failed (non-fatal)');

  // 6. credit_keys: key_hash unique sparse on both stores. Drop-then-create is
  //    impossible for an existing name (IndexKeySpecsConflict), so the legacy
  //    drops always follow the create.
  for (const collection of [creditKeys(handle), creditKeysSecondary(handle)]) {
    await createIndex(collection, 'key_hash_uq_sparse', {
      key: { key_hash: 1 },
      unique: true,
      sparse: true,
    });
    await dropIndexIfPresent(collection, 'key_hash_1');
    await dropIndexIfPresent(collection, 'key_1');
  }

  // 7. access_keys.user_id (non-fatal lookup index).
  await warnOnError(accessKeys, { key: { user_id: 1 } }, 'user_id_1', 'access_keys user_id index create failed (non-fatal lookup index)');

  // 8. Exactly one active bound license per Secondary account. Normalize
  //    legacy duplicates BEFORE creating the unique partial index: expired
  //    rows retire first, then the newest active row wins. Unbound issued keys
  //    (user_id: "") stay outside the partial index.
  await accessKeys.updateMany(
    { active: true, expires_at: { $lte: new Date() } },
    { $set: { active: false, deactivated_reason: 'expired', updated_at: new Date() } },
  );
  const duplicateGroups = accessKeys.aggregate([
    { $match: { active: true, user_id: { $type: 'string', $ne: '' } } },
    { $sort: { user_id: 1, created_at: -1, _id: 1 } },
    { $group: { _id: '$user_id', key_ids: { $push: '$_id' } } },
  ]);
  for await (const group of duplicateGroups) {
    const ids = Array.isArray(group['key_ids'])
      ? (group['key_ids'] as unknown[]).filter(
          (value): value is string => typeof value === 'string',
        )
      : [];
    if (ids.length > 1) {
      await accessKeys.updateMany(
        idFilter({ _id: { $in: [...ids.slice(1)] }, active: true }),
        {
          $set: {
            active: false,
            deactivated_reason: 'superseded_license',
            updated_at: new Date(),
          },
        },
      );
    }
  }
  await createIndex(accessKeys, 'one_active_key_per_user', {
    key: { user_id: 1 },
    unique: true,
    partialFilterExpression: { active: true, user_id: { $type: 'string', $gt: '' } },
  });

  // 9. OTP + reset-token TTLs (expireAfterSeconds: 0).
  const zeroTtl = { expireAfterSeconds: 0 };
  await safeCreateIndex(otps(handle), { key: { expires_at: 1 } }, zeroTtl);
  await safeCreateIndex(otpsSecondary(handle), otpEmail);
  await safeCreateIndex(otpsSecondary(handle), { key: { expires_at: 1 } }, zeroTtl);
  const rtHash = { key: { token_hash: 1, product: 1 } };
  await safeCreateIndex(passwordResetTokens(handle), rtHash);
  await safeCreateIndex(passwordResetTokensSecondary(handle), rtHash);
  await safeCreateIndex(passwordResetTokens(handle), { key: { expires_at: 1 } }, zeroTtl);
  await safeCreateIndex(passwordResetTokensSecondary(handle), { key: { expires_at: 1 } }, zeroTtl);

  // 10. morph_sessions (user_id, started_at desc) — non-fatal.
  await warnOnError(sessions(handle), { key: { user_id: 1, started_at: -1 } }, 'user_id_1_started_at_-1', 'sessions user lookup index create failed (non-fatal)');

  // 11. payment_orders.provider_ref unique-partial (idempotency), primary DB.
  const payRef = {
    key: { provider_ref: 1 },
    unique: true,
    partialFilterExpression: { provider_ref: { $type: 'string' } },
  };
  await createIndex(handle.db.collection('payment_orders'), 'provider_ref_1', payRef);

  // 12. payment_orders (user_id, created_at desc) — non-fatal.
  await warnOnError(handle.db.collection('payment_orders'), { key: { user_id: 1, created_at: -1 } }, 'user_id_1_created_at_-1', 'payment_orders user lookup index create failed (non-fatal)');

  // 13. Sweeper index (status, created_at desc) — non-fatal on both stores.
  const payStatus = { key: { status: 1, created_at: -1 } };
  await warnOnError(handle.db.collection('payment_orders'), payStatus, 'status_1_created_at_-1', 'payment_orders status index create failed (non-fatal)');
  await safeCreateIndex(paymentOrdersSecondary(handle), payStatus);

  // 14. user_characters (user_id, created_at desc) on both stores.
  const ucUser = { key: { user_id: 1, created_at: -1 } };
  await safeCreateIndex(userCharacters(handle), ucUser);
  await safeCreateIndex(userCharactersSecondary(handle), ucUser);

  // 15. refresh_tokens.token_hash unique (primary) — fatal.
  await createIndex(refreshTokens(handle), 'token_hash_1', { key: { token_hash: 1 }, unique: true });

  // 16. refresh_tokens TTL (366 days). create_index hard-errors with an
  //     options conflict on an existing index, so the Rust fallback is a
  //     collMod that rewrites the TTL in place; a TTL tweak must never fail
  //     startup.
  const ttlSecs = 366 * 24 * 3600;
  await tryTtlIndexWithCollMod(handle.db, refreshTokens(handle), { key: { created_at: 1 } }, ttlSecs);
  await tryTtlIndexWithCollMod(handle.dbSecondary, refreshTokensSecondary(handle), { key: { created_at: 1 } }, ttlSecs);

  // 17. Secondary refresh_tokens: unique token_hash (the atomic
  //     find_one_and_delete rotation claim must be race-free).
  await createIndex(refreshTokensSecondary(handle), 'uniq_token_hash_secondary', {
    key: { token_hash: 1 },
    unique: true,
  });

  // 18. refresh_tokens.user_id on both stores (revocation paths delete_many).
  await safeCreateIndex(refreshTokens(handle), { key: { user_id: 1 } });
  await safeCreateIndex(refreshTokensSecondary(handle), { key: { user_id: 1 } });

  // 19. background_selections: one active selection per user (unique), per DB.
  const bsUser = { key: { user_id: 1 }, unique: true };
  await safeCreateIndex(handle.db.collection('background_selections'), bsUser);
  await safeCreateIndex(handle.dbSecondary.collection('background_selections'), bsUser);

  // 20. password_reset_tokens.email on both DBs.
  const prtEmail = { key: { email: 1 } };
  await safeCreateIndex(passwordResetTokens(handle), prtEmail);
  await safeCreateIndex(passwordResetTokensSecondary(handle), prtEmail);

  // 21. creator_payouts: one row per user (unique), per DB.
  const payoutUser = { key: { user_id: 1 }, unique: true };
  await safeCreateIndex(handle.db.collection('creator_payouts'), payoutUser);
  await safeCreateIndex(handle.dbSecondary.collection('creator_payouts'), payoutUser);

  // 22. Secondary payment orders idempotency (unique provider_ref).
  await createIndex(paymentOrdersSecondary(handle), 'provider_ref_1', payRef);

  // 23. credit_ledger (user_id, created_at desc) — non-fatal on both stores.
  const ledgerUser = { key: { user_id: 1, created_at: -1 } };
  await warnOnError(ledger(handle), ledgerUser, 'user_id_1_created_at_-1', 'ledger user lookup index create failed (non-fatal)');
  await warnOnError(ledgerSecondary(handle), ledgerUser, 'user_id_1_created_at_-1', 'secondary ledger user lookup index create failed (non-fatal)');

  // 24. Ledger idempotency: unique (ref_id, kind) when a ref exists — a crash
  //     between credit and finalize must not double-credit on reclaim.
  const ledgerRef = {
    key: { ref_id: 1, kind: 1 },
    unique: true,
    partialFilterExpression: { ref_id: { $type: 'string' } },
  };
  await createIndex(ledger(handle), 'ref_id_1_kind_1', ledgerRef);
  await createIndex(ledgerSecondary(handle), 'ref_id_1_kind_1', ledgerRef);

  // 25. users.google_sub unique-partial + the mirror in the secondary DB.
  const googleSub = {
    key: { google_sub: 1 },
    unique: true,
    partialFilterExpression: { google_sub: { $type: 'string' } },
  };
  await createIndex(users(handle), 'google_sub_1', googleSub);
  await createIndex(usersSecondary(handle), 'google_sub_1', googleSub);

  // 26. OAuth CSRF state + one-time tickets + poll results (TTL), primary DB.
  await safeCreateIndex(handle.db.collection('oauth_states'), { key: { expires_at: 1 } }, zeroTtl);
  await safeCreateIndex(handle.db.collection('oauth_tickets'), { key: { expires_at: 1 } }, zeroTtl);
  await safeCreateIndex(handle.db.collection('oauth_results'), { key: { created_at: 1 }, expireAfterSeconds: 900 });

  // 27. The same OAuth TTL indexes on the secondary DB.
  await safeCreateIndex(handle.dbSecondary.collection('oauth_states'), { key: { expires_at: 1 } }, zeroTtl);
  await safeCreateIndex(handle.dbSecondary.collection('oauth_tickets'), { key: { expires_at: 1 } }, zeroTtl);
  await safeCreateIndex(handle.dbSecondary.collection('oauth_results'), { key: { created_at: 1 }, expireAfterSeconds: 900 });

  // 28. morph_sessions (user_id, status) on both stores.
  const sessStatus = { key: { user_id: 1, status: 1 } };
  await safeCreateIndex(sessions(handle), sessStatus);
  await safeCreateIndex(sessionsSecondary(handle), sessStatus);

  // 29. Session housekeeping: TTL on ended_at purges ended sessions 30 days
  //     after they close (active rows have ended_at: null → untouched).
  const sessTtl = { key: { ended_at: 1 }, expireAfterSeconds: 30 * 24 * 3600 };
  await safeCreateIndex(sessions(handle), sessTtl);
  await safeCreateIndex(sessionsSecondary(handle), sessTtl);

  // 30. Secondary sessions: user + started_at, user + status (were missing).
  await safeCreateIndex(sessionsSecondary(handle), { key: { user_id: 1, started_at: -1 } });
  await safeCreateIndex(sessionsSecondary(handle), sessStatus);

  // 31. audit_log (user_id, at desc).
  await safeCreateIndex(handle.db.collection('audit_log'), { key: { user_id: 1, at: -1 } });

  // 32. Secondary password_reset_tokens TTL.
  await safeCreateIndex(passwordResetTokensSecondary(handle), { key: { expires_at: 1 } }, zeroTtl);

  // 33. Catalog seed race guard: unique character id per product DB.
  const charId = {
    key: { id: 1 },
    unique: true,
    partialFilterExpression: { id: { $type: 'string' } },
  };
  await createIndex(characters(handle), 'id_1', charId);
  await createIndex(handle.dbSecondary.collection('characters'), 'id_1', charId);

  // ── Second-pass index coverage (hot query paths that were collscans) ──

  // 34. Referral codes are looked up by code on attach — unique per product.
  const refCode = {
    key: { referral_code: 1 },
    unique: true,
    partialFilterExpression: { referral_code: { $type: 'string' } },
  };
  await createIndex(users(handle), 'referral_code_1', refCode);
  await createIndex(usersSecondary(handle), 'referral_code_1', refCode);

  // 35. Secondary ledger + secondary payment orders by user.
  await createIndex(ledgerSecondary(handle), 'user_id_1_created_at_-1', ledgerUser);
  await safeCreateIndex(paymentOrdersSecondary(handle), ledgerUser);

  // 36. Reaper filter (status, last_activity_at) on all session collections.
  const reaper = { key: { status: 1, last_activity_at: 1 } };
  await safeCreateIndex(handle.db.collection('morph_sessions'), reaper);
  await safeCreateIndex(sessions(handle), reaper);
  await safeCreateIndex(sessionsSecondary(handle), reaper);

  // 37. admin_directives is polled by every client; mirror on the secondary DB.
  const dirIdx = { key: { kind: 1, product: 1, consumed: 1, expires_at: 1 } };
  await safeCreateIndex(handle.db.collection('admin_directives'), dirIdx);
  await safeCreateIndex(handle.dbSecondary.collection('admin_directives'), dirIdx);
  await safeCreateIndex(handle.db.collection('admin_directives'), { key: { expires_at: 1 } }, zeroTtl);
  await safeCreateIndex(handle.dbSecondary.collection('admin_directives'), { key: { expires_at: 1 } }, zeroTtl);

  // 38. creator payouts by user; support tickets by product + time.
  // `creator_payouts` already has a `user_id` index from step 21 (the unique one),
  // and Rust repeats the request here with the same key pattern, which the driver
  // rejects as a name collision and `let _ =` discards. Skipping the repeat is the
  // same outcome without the conflict: the lookup path is already covered.
  await ensureIndex(handle.db.collection('creator_payouts'), { key: { user_id: 1 } });
  await ensureIndex(handle.dbSecondary.collection('creator_payouts'), { key: { user_id: 1 } });
  const stIdx = { key: { product: 1, created_at: -1 } };
  await safeCreateIndex(handle.db.collection('support_tickets'), stIdx);
  await safeCreateIndex(handle.dbSecondary.collection('support_tickets'), stIdx);
}

/**
 * `seed_catalog_if_empty` — the five starter characters, in the exact Rust
 * order and with the exact Rust strings (including the two empty `image`
 * values, which are intentional: those assets were never bundled).
 */
export async function seedCatalogIfEmpty(handle: Db): Promise<void> {
  const count = await characters(handle).countDocuments({});
  if (count > 0) return;
  const now = new Date();
  const starters: Character[] = [
    {
      _id: 'crimson-knight',
      name: 'Crimson Knight',
      category: 'Fantasy',
      image: 'qrc:/assets/starters/crimson-knight.webp',
      prompt: 'Armored knight in deep crimson plate, heroic stance',
      is_premium: false,
      is_starter: true,
      sort_order: 1,
      created_at: now,
    },
    {
      _id: 'vampire-lord',
      name: 'Vampire Lord',
      category: 'Horror',
      image: 'qrc:/assets/starters/vampire-lord.webp',
      prompt: 'Elegant and deadly vampire noble in gothic attire',
      is_premium: false,
      is_starter: true,
      sort_order: 2,
      created_at: now,
    },
    {
      _id: 'cyber-ronin',
      name: 'Cyber Ronin',
      category: 'Sci-Fi',
      image: '',
      prompt: 'Futuristic samurai with neon accents and chrome armor',
      is_premium: true,
      is_starter: true,
      sort_order: 3,
      created_at: now,
    },
    {
      _id: 'forest-spirit',
      name: 'Forest Spirit',
      category: 'Fantasy',
      image: '',
      prompt: 'Ethereal guardian of the ancient woods, glowing runes',
      is_premium: true,
      is_starter: true,
      sort_order: 4,
      created_at: now,
    },
    {
      _id: 'noir-detective',
      name: 'Noir Detective',
      category: 'Realistic',
      image: '',
      prompt: 'Hard-boiled private eye from the 1940s, trench coat, fedora',
      is_premium: false,
      is_starter: true,
      sort_order: 5,
      created_at: now,
    },
  ];
  await charactersTyped(handle).insertMany(starters);
  info('seeded starter character catalog');
}

/** Re-exported so callers do not need a second import for id minting. */
export { newId };

// ── helpers ───────────────────────────────────────────────────────────────

/**
 * The Rust `let _ = coll.create_inde/** Re-exported so callers need one import for the db layer's helpers. */
export { idFilter, readBool, readNumber, readString } from './document.js';

/**
 * Create one index from an `{ key, ...options }` spec.
 *
 * The MongoDB driver takes the key pattern and the options as separate
 * arguments, while the Rust `IndexModel::builder().keys(...).options(...)`
 * composes them into one value; this helper keeps the call sites readable in
 * the Rust shape without repeating the split at every one of the ~60 indexes.
 */
/**
 * Create one index from an `IndexSpec`.
 *
 * The driver's three-argument form is
 * `createIndex(keys, indexOptions, commandOptions)`. A **string** first argument
 * is a FIELD NAME, not an index name: passing `'email_1'` there makes the server
 * build a keyPattern of `{ email_1: 1 }` and auto-name the index `email_1_1`,
 * which Mongo 8 then rejects with "the field 'email' is not valid for an index
 * specification". The rust names mongodb 3 accepted are gone in driver 7, so a
 * NAMED index must be expressed as an `IndexSpecification` object.
 */
/**
 * Create one index from an `IndexSpec`.
 *
 * Uses the two-argument form `createIndex(keys, options)`, which maps directly
 * onto Rust's `IndexModel::builder().keys(...).options(...)`.
 *
 * Two wrong shapes, both measured:
 *   - `createIndex('email_1', {email: 1})` treats the string as a FIELD NAME, so
 *     the server builds `{ email_1: 1 }`, auto-names it `email_1_1`, and Mongo 8
 *     rejects it with "the field 'email' is not valid for an index specification".
 *   - `createIndex({key: {email: 1}, unique: true})` passes the WHOLE spec as the
 *     key pattern, which v2 key patterns refuse because a value is an object.
 * The key pattern and the options must be separate arguments, exactly as they
 * are in the Rust `IndexModel` builder.
 */
async function createIndex(
  collection: AnyCollection,
  name: string,
  spec: IndexSpec,
): Promise<void> {
  const { key, unique, sparse, partialFilterExpression, expireAfterSeconds } = spec;
  const options: Document = { name };
  // Only set the options the caller actually specified: an explicit `undefined`
  // is rejected by the server, and the Rust builder omits unset options too.
  if (unique !== undefined) options['unique'] = unique;
  if (sparse !== undefined) options['sparse'] = sparse;
  if (partialFilterExpression !== undefined) {
    options['partialFilterExpression'] = partialFilterExpression;
  }
  if (expireAfterSeconds !== undefined) {
    options['expireAfterSeconds'] = expireAfterSeconds;
  }
  // The three-argument overload (keys, indexOptions, commandOptions) is the
  // non-deprecated form; it separates the index's own options from the
  // `createIndexes` command's options. Empty command options are correct.
  await collection.createIndex(key, options, {});
}

/** Index specification in the Rust `IndexModel` shape. */
interface IndexSpec {
  key: Document;
  unique?: boolean;
  sparse?: boolean;
  partialFilterExpression?: Document;
  expireAfterSeconds?: number;
}

/** Optional trailing index options, as the Rust `IndexOptions::builder()` adds them. */
interface IndexSpecOptions {
  unique?: boolean;
  sparse?: boolean;
  partialFilterExpression?: Document;
  expireAfterSeconds?: number;
}

/**
 * The Rust `let _ = coll.create_index(idx).await;` pattern: log and continue.
 * `options` mirrors passing `IndexOptions` separately from the key spec.
 */
async function safeCreateIndex(
  collection: AnyCollection,
  spec: IndexSpec,
  options?: IndexSpecOptions,
): Promise<void> {
  try {
    await createIndex(collection, indexNameFor(spec), { ...spec, ...(options ?? {}) });
  } catch (error) {
    warn(`non-fatal index create failed (${collection.collectionName}): ${String(error)}`);
  }
}

/**
 * Create an index only if the collection does not already have one with the same
 * key pattern.
 *
 * Rust discards `IndexOptionsConflict` with `let _ =`, which is a no-op with
 * observable noise. Asking the server first is the same outcome without the
 * conflict, and it makes the log a signal rather than a known-and-ignored
 * message.
 */
async function ensureIndex(collection: AnyCollection, spec: IndexSpec): Promise<void> {
  const wanted = indexNameFor(spec);
  const existing = await collection.indexes().catch(() => []);
  if (existing.some((index) => index.name === wanted || sameKeyPattern(index.key, spec.key))) {
    return;
  }
  await safeCreateIndex(collection, spec);
}

/** Two key patterns are equal when every field maps to the same direction. */
function sameKeyPattern(left: unknown, right: Document): boolean {
  if (typeof left !== 'object' || left === null) return false;
  const entries = Object.entries(left as Record<string, unknown>);
  if (entries.length !== Object.keys(right).length) return false;
  return entries.every(([field, direction]) => right[field] === direction);
}

/** The Rust `if let Err(e) = ... { warn!(...) }` pattern with its exact text. */
async function warnOnError(
  collection: AnyCollection,
  spec: IndexSpec,
  name: string,
  message: string,
): Promise<void> {
  try {
    await createIndex(collection, name, spec);
  } catch (error) {
    warn(`${message}: ${String(error)}`);
  }
}

/** `drop_index` ignoring `IndexNotFound`, exactly like the Rust loop. */
async function dropIndexIfPresent(collection: AnyCollection, name: string): Promise<void> {
  try {
    await collection.dropIndex(name);
  } catch (error) {
    if (!String(error).includes('IndexNotFound')) {
      warn(`failed to drop legacy ${collection.collectionName} index: ${String(error)}`);
    }
  }
}

/**
 * TTL create with the Rust `collMod` fallback. The Rust code builds the index
 * name from the key pattern, so do the same rather than guessing.
 */
async function tryTtlIndexWithCollMod(
  database: MongoDb,
  collection: AnyCollection,
  spec: IndexSpec,
  ttlSecs: number,
): Promise<void> {
  try {
    await createIndex(collection, indexNameFor(spec), { ...spec, expireAfterSeconds: ttlSecs });
  } catch {
    warn(`${collection.collectionName} TTL index create failed; trying collMod`);
    try {
      await database.command({
        collMod: collection.collectionName,
        index: { keyPattern: spec.key, expireAfterSeconds: ttlSecs },
      });
    } catch {
      // A TTL tweak must never fail startup; the Rust code discards this too.
    }
  }
}

/**
 * Deterministic index name for a spec, matching the driver's own
 * key projection (`{a:1,b:-1}` → `a_1_b_-1`).
 */
function indexNameFor(spec: IndexSpec): string {
  const parts: string[] = [];
  for (const [field, direction] of Object.entries(spec.key)) {
    parts.push(`${field}_${String(direction)}`);
  }
  return parts.length > 0 ? parts.join('_') : 'index';
}

