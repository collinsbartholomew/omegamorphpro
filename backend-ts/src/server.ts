/**
 * Mongo connect (bounded retry), startup orphan reconciliation, the 60 s reaper,
 * listen, and graceful shutdown — the tail of `main.rs` `main()` after
 * `--check-config`.
 *
 * The reaper/orphan passes call the REAL helpers from `routes/streaming.ts`
 * (`cleanupStartupOrphans`, `reapStaleSessions`, `reconcile*`), the same functions
 * the Rust cascade calls. Their `tasks` argument is currently `null` because
 * `realtime/proxy.ts` is still landing; at startup the registry is empty, so the
 * behaviour matches Rust's `Some(proxy_tasks)`. Once impl-realtime supplies a
 * `SessionCloser`-shaped registry, install it with `installProxyRegistry` and the
 * runtime reaper re-signal starts working with no other change here.
 */

import type { FastifyInstance } from 'fastify';

import type { Config } from './lib/config.js';
import type { Db } from './lib/db.js';
import { connect } from './lib/db.js';
import type { ProductId } from './lib/product.js';
import { instanceId } from './lib/crypto.js';
import { info, warn } from './lib/logger.js';
import { buildApp } from './app.js';
import { sweepPendingOrders } from './routes/payments.js';
import { reconcileOrphanedProvisions } from './services/billing.js';
import type { SessionCloser } from './routes/streaming.js';
import {
  acknowledgeSingleInstanceStartupStops,
  cleanupStartupOrphans,
  reapStaleSessions,
  reconcileSessionSlotClaims,
  reconcileStoppingSessionIdsWithTasks,
} from './routes/streaming.js';

function messageOf(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

/** `anyhow::bail!` reached from the server stage. */
function fatalBail(message: string): never {
  process.stderr.write(`Error: ${message}\n`);
  process.exit(1);
}

/**
 * A cancelable delay.
 *
 * The timeout must be cancelled when the race is won, otherwise a pending timer
 * keeps the event loop alive and the process never exits after a healthy boot.
 */
function sleep(ms: number): { promise: Promise<void>; cancel: () => void } {
  let handle: ReturnType<typeof setTimeout> | undefined;
  const promise = new Promise<void>((resolve) => {
    handle = setTimeout(resolve, ms);
  });
  return {
    promise,
    cancel: () => {
      if (handle !== undefined) clearTimeout(handle);
    },
  };
}

/** Mongo connect: 5 attempts, 60 s each, `1 << (n-1)` s backoff (`main.rs:261-286`). */
async function connectWithRetry(cfg: Config): Promise<Db> {
  let attempt = 0;
  for (;;) {
    attempt += 1;
    const timer = sleep(60_000);
    try {
      const db = await Promise.race([
        connect(cfg),
        timer.promise.then(() => {
          throw new Error('__mongo_timeout__');
        }),
      ]);
      timer.cancel();
      return db;
    } catch (err) {
      timer.cancel();
      const message = messageOf(err);
      const timedOut = message === '__mongo_timeout__';
      if (attempt >= 5) {
        if (timedOut) fatalBail('mongo connect/init timed out after 5 attempts');
        fatalBail(message);
      }
      warn(
        `mongo connect/init ${timedOut ? 'timed out' : 'failed'} — retrying attempt=${attempt}` +
          (timedOut ? '' : ` error=${message}`),
      );
    }
    await sleep(1000 * 2 ** (attempt - 1)).promise;
  }
}

/** `SINGLE_INSTANCE` (`main.rs:305`): "1" or case-insensitive "true". */
function readSingleInstance(): boolean {
  const value = process.env['SINGLE_INSTANCE'];
  return value === '1' || (value?.toLowerCase() ?? '') === 'true';
}

const BOTH_PRODUCTS: readonly ProductId[] = ['livemorph', 'secondary'];

/**
 * The registry of live proxy sessions, so a reaper can close an orphaned Decart
 * stream. Installed by `realtime/proxy.ts` at boot; `null` until then.
 */
let proxyRegistry: ProxyRegistry | null = null;

/**
 * The contract `realtime/proxy.ts` must satisfy to plug into the reaper and the
 * shutdown path: the streaming module's `SessionCloser` for one session, plus
 * `closeAll` for the bounded shutdown drain.
 */
export interface ProxyRegistry extends SessionCloser {
  closeAll(): Promise<void>;
}

/** `realtime` installs its registry here once its module is wired. */
export function installProxyRegistry(registry: ProxyRegistry): void {
  proxyRegistry = registry;
}

/** Close every locally-registered proxy session (shutdown path). */
async function closeAllProxies(): Promise<void> {
  if (proxyRegistry === null) return;
  await proxyRegistry.closeAll();
}

/**
 * Startup session-claim reset (`main.rs:309-372`). Safe to run per replica: it
 * only touches rows carrying this process's `instance_id` or a legacy row with
 * none.
 */
async function startupOrphanCleanup(db: Db, singleInstance: boolean): Promise<void> {
  const now = new Date();
  for (const product of BOTH_PRODUCTS) {
    try {
      const count = await cleanupStartupOrphans(db, product, null, now, instanceId, singleInstance);
      if (count > 0) {
        warn(`startup: marked orphaned sessions ended with durable stop barriers count=${count}`);
      }
    } catch (err) {
      warn(`startup session cleanup failed: ${messageOf(err)}`);
    }
    if (singleInstance) {
      try {
        const count = await acknowledgeSingleInstanceStartupStops(db, product);
        if (count > 0) {
          warn(
            'startup: acknowledged stopped upstreams from the previous single-instance process ' +
              `count=${count}`,
          );
        }
      } catch (err) {
        warn(`startup: dead-owner stop acknowledgement failed: ${messageOf(err)}`);
      }
    }
    try {
      await reconcileStoppingSessionIdsWithTasks(db, product, null, now);
    } catch (err) {
      warn(`startup: stopping-session reconciliation failed: ${messageOf(err)}`);
    }
    try {
      await reconcileSessionSlotClaims(db, product);
    } catch (err) {
      warn(`startup: safe active_sessions reconciliation failed: ${messageOf(err)}`);
    }
  }
  info('startup: replica-safe orphan session cleanup complete');
}

/** One reaper tick (`main.rs:388-472`). Never throws. */
async function reaperTick(db: Db, cfg: Config): Promise<void> {
  const cutoff = new Date(Date.now() - 10 * 60 * 1000);
  for (const product of BOTH_PRODUCTS) {
    try {
      const count = await reapStaleSessions(db, product, proxyRegistry, cutoff);
      if (count > 0) warn(`reaper: marked stale ${product} sessions as ended count=${count}`);
    } catch (err) {
      warn(`reaper: ${product} cleanup failed: ${messageOf(err)}`);
    }
  }
  for (const product of BOTH_PRODUCTS) {
    try {
      await reconcileStoppingSessionIdsWithTasks(db, product, null, new Date());
    } catch (err) {
      warn(`reaper: stopping-session reconciliation failed: ${messageOf(err)}`);
    }
  }
  for (const product of BOTH_PRODUCTS) {
    try {
      const count = await reconcileSessionSlotClaims(db, product);
      if (count > 0) warn(`reaper: safely healed active_sessions claims count=${count}`);
    } catch (err) {
      warn(`reaper: safe slot reconciliation failed: ${messageOf(err)}`);
    }
  }
  // `reconcile_orphaned_provisions` (main.rs:461-464): audit-only, never `$inc`s.
  try {
    const fixed = await reconcileOrphanedProvisions(db);
    if (fixed > 0) warn(`reaper: reconciled orphaned provisions count=${fixed}`);
  } catch (err) {
    warn(`reaper: orphaned provision reconciler failed: ${messageOf(err)}`);
  }
  // `sweep_pending_orders` (main.rs:465-471): settles stale pending orders.
  try {
    const swept = await sweepPendingOrders(db, cfg);
    if (swept > 0) warn(`reaper: swept pending orders count=${swept}`);
  } catch (err) {
    warn(`reaper: pending order sweep failed: ${messageOf(err)}`);
  }
}

/** Bounded proxy drain, 5 s (`main.rs:565-569`). */
async function closeAllBounded(): Promise<void> {
  const timer = sleep(5_000);
  try {
    await Promise.race([closeAllProxies(), timer.promise]);
  } finally {
    timer.cancel();
  }
}

/** Graceful shutdown (`main.rs:559-576`). */
function installShutdownHandler(app: FastifyInstance): void {
  let shuttingDown = false;
  const handler = (): void => {
    if (shuttingDown) return;
    shuttingDown = true;
    void (async () => {
      info('shutdown signal received — closing realtime sessions gracefully');
      await closeAllBounded();
      await app.close();
      // `main.rs:572-573` leaves a short window for each proxy's billing tail to
      // finish before the process exits; app.close() drains in-flight requests,
      // and the proxies close first.
    })();
  };
  process.on('SIGTERM', handler);
  process.on('SIGINT', handler);
}

export async function runServer(cfg: Config): Promise<void> {
  const db = await connectWithRetry(cfg);
  info('mongo connected');

  // `main.rs:300`/`:547` install `ProxyTasks` as app data, so the realtime
  // registry and the session-state machine are wired by the same boot step
  // rather than by a module-load side effect. Without this the wake that
  // `routes/streaming.ts` performs would silently fall through to `null`.
  const { installRealtimeRegistry } = await import('./routes/realtime.js');
  await installRealtimeRegistry();
  info('realtime registry installed');

  // ── startup session-claim reset (main.rs:303-372) ───────────────────
  startupOrphanCleanup(db, readSingleInstance()).catch((err: unknown) => {
    warn(`startup: orphan cleanup failed: ${messageOf(err)}`);
  });

  // `reconcile_orphaned_provisions` at startup (main.rs:374-381).
  reconcileOrphanedProvisions(db)
    .then((fixed) => {
      if (fixed > 0) warn(`startup: reconciled orphaned provisions count=${fixed}`);
    })
    .catch((err: unknown) => {
      warn(`startup: orphaned provision reconciler failed: ${messageOf(err)}`);
    });

  // ── session reaper, every 60 s (main.rs:383-474) ─────────────────────
  const reaperTimer = setInterval(() => {
    void reaperTick(db, cfg);
  }, 60_000);
  reaperTimer.unref();

  // ── build + listen (main.rs:484-555) ─────────────────────────────────
  const app = await buildApp({ cfg, db });
  await app.listen({ host: cfg.host, port: cfg.port });
  info(`listening on ${cfg.host}:${String(cfg.port)}`);

  // ── graceful shutdown (main.rs:559-576) ─────────────────────────────
  installShutdownHandler(app);
}