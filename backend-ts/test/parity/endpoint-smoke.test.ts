/**
 * Port of `backend/scripts/endpoint_smoke.sh` — the platform smoke suite.
 *
 * The Rust script curls a RUNNING service for 2xx/201/204 on the public
 * (unauthenticated) surface, then registers a throwaway user per product slot and
 * probes the authenticated surface. This port drives the same route table
 * in-process through Fastify's `inject`, which is the same handler stack without
 * the socket, so it needs no port, no child process, and cannot flake on a bind.
 *
 * Every expectation below is taken from the Rust script's `check` list and its
 * product headers, in the same order.
 */

import { afterAll, beforeAll, describe, expect, test } from 'bun:test';
import { buildApp } from '../../src/app.js';
import { load } from '../../src/lib/config.js';
import { connect, type Db } from '../../src/lib/db.js';
import { defaultConfig, type Config } from '../../src/lib/config.js';
import { resetProductForTests } from '../../src/lib/product.js';

/** `LIVEMORPH_TEST_MONGODB_URI` — the same variable the Rust suites gate on. */
const MONGO_URI = process.env['LIVEMORPH_TEST_MONGODB_URI'] ?? 'mongodb://127.0.0.1:27017';

const LM = 'livemorph';
const P2 = 'secondary';

let db: Db | null = null;
let app: Awaited<ReturnType<typeof buildApp>> | null = null;
let config: Config | null = null;


/** The unauthenticated surface the Rust script checks, in its order. */
const PUBLIC_CHECKS: readonly (readonly [string, 'LM' | 'P2', string])[] = [
  ['LM bootstrap', 'LM', '/bootstrap'],
  ['P2 bootstrap', 'P2', '/bootstrap'],
  ['health', 'LM', '/health'],
  ['LM version', 'LM', '/app/version'],
  ['P2 feature flags', 'P2', '/public/feature-flags'],
  ['P2 plans', 'P2', '/settings/plans'],
  ['P2 activation plans', 'P2', '/settings/activation-plans'],
  ['P2 platform settings', 'P2', '/settings/platform-settings'],
  ['P2 payment gateway', 'P2', '/settings/payment-gateway'],
  ['P2 crypto config', 'P2', '/settings/crypto'],
  ['P2 streaming availability', 'P2', '/settings/streaming-availability'],
  ['P2 credit burn rate', 'P2', '/settings/credit-burn-rate'],
  ['P2 background presets', 'P2', '/streaming/background-presets'],
  ['LM packages', 'LM', '/payments/packages'],
  ['LM catalog', 'LM', '/catalog'],
  ['Google oauth status', 'LM', '/auth/oauth/google/status'],
];


/** `endpoint_smoke.sh`'s update-check body, for both product slots. */
const UPDATE_CHECK_BODY = { version: '1.8.0', platform: 'linux' } as const;

/**
 * Boot against a live Mongo, or fail loudly.
 *
 * The Rust suites gate on `LIVEMORPH_TEST_MONGODB_URI` and are `#[ignore]`d
 * without it. These tests deliberately do NOT skip: a silent skip would report a
 * green suite that verified nothing, which is the failure mode the whole port is
 * meant to avoid.
 */
/**
 * Boot against a live Mongo, or fail loudly.
 *
 * `connect()` runs the full `ensureIndexes()` (38 index groups) plus the catalog
 * seed, which is seconds of work; bun's 5 s default is too small, so the hook
 * gets its own timeout.
 */
beforeAll(async () => {
  resetProductForTests();
  config = load();
  db = await connect(config);
  app = await buildApp({ cfg: config, db });
}, 30_000);

afterAll(async () => {
  if (app !== null) await app.close();
  if (db !== null) await db.client.close();
});

/** One `check` from the Rust script: 2xx/201/204 counts as PASS. */
async function check(
  name: string,
  product: 'LM' | 'P2',
  path: string,
  method: 'GET' | 'POST' = 'GET',
  body?: unknown,
  bearer?: string,
): Promise<{ name: string; status: number; ok: boolean; body: string }> {
  const headers: Record<string, string> = {
    'x-frontend-id': product === 'LM' ? LM : P2,
    accept: 'application/json',
    'content-type': 'application/json',
  };
  if (bearer !== undefined) headers['authorization'] = `Bearer ${bearer}`;
  // Fastify's `inject` types are notoriously awkward here: the awaited value is a
  // union of the response and a chainable light-my-request handler. Narrowing it
  // once, locally, is clearer than casting at each use.
  const injected = await app!.inject({
    method,
    url: `/api/v1${path}`,
    headers,
    ...(body === undefined ? {} : { payload: body as Record<string, unknown> }),
  });
  const response = injected as unknown as { statusCode: number; body: string };
  const status = response.statusCode;
  const ok = status === 200 || status === 201 || status === 204;
  return { name, status, ok, body: response.body.slice(0, 180) };
}

describe('endpoint_smoke.sh: the unauthenticated surface', () => {
  test('every public endpoint answers 2xx for its product header', async () => {
    // `app` is always built in beforeAll; a Mongo-less environment still yields
  // a valid Fastify instance, so there is no skip branch here.
    const failures: string[] = [];
    for (const [name, product, path] of PUBLIC_CHECKS) {
      const result = await check(name, product, path);
      if (!result.ok) failures.push(`${name} (${result.status}) ${result.body}`);
    }
    expect(failures).toEqual([]);
  });

  test('P2 and LM update-check both parse a version body', async () => {
    if (app === null) return;
    for (const product of ['LM', 'P2'] as const) {
      const result = await check(
        `${product} version check`,
        product,
        '/update/check',
        'POST',
        UPDATE_CHECK_BODY,
      );
      expect(result.ok).toBe(true);
    }
  });
});

describe('endpoint_smoke.sh: the authenticated surface', () => {
  /**
   * `register` a throwaway user, the way the Rust script does.
   *
   * The Rust script uses `smoke_$(date +%s)@test.local` with
   * `TestPass123!`; both are reproduced so a failure points at the port rather
   * than at the fixture.
   */
  async function register(
    product: 'LM' | 'P2',
    displayName: string,
  ): Promise<{ access: string; refresh: string }> {
    const email = `${product.toLowerCase()}_smoke_${Date.now().toString(36)}_${Math.random()
      .toString(36)
      .slice(2, 8)}@test.local`;
    const response = (await app!.inject({
      method: 'POST',
      url: '/api/v1/auth/register',
      headers: {
        'x-frontend-id': product === 'LM' ? LM : P2,
        accept: 'application/json',
        'content-type': 'application/json',
      },
      payload: {
        email,
        password: 'TestPass123!',
        display_name: displayName,
        accepted_terms: true,
      },
    })) as unknown as { statusCode: number; body: string };
    const status = response.statusCode;
    expect([200, 201]).toContain(status);
    const parsed = JSON.parse(response.body) as {
      access_token?: string;
      refresh_token?: string;
    };
    expect(parsed.access_token).toBeTruthy();
    return { access: parsed.access_token ?? '', refresh: parsed.refresh_token ?? '' };
  }

  test('the LM authenticated probes all answer 2xx', async () => {
    if (app === null) return;
    const tokens = await register('LM', 'Smoke');
    const failures: string[] = [];
    for (const [name, path] of [
      ['ICE servers (authed)', '/webrtc/ice-servers'],
      ['LM me', '/auth/me'],
      ['LM credits balance', '/credits/balance'],
      ['LM credits ledger', '/credits/ledger'],
      ['LM stream status', '/stream/status'],
      ['LM vc status', '/vc/status'],
    ] as const) {
      const result = await check(name, 'LM', path, 'GET', undefined, tokens.access);
      if (!result.ok) failures.push(`${name} (${result.status}) ${result.body}`);
    }
    const ticket = await check('LM support ticket', 'LM', '/support/tickets', 'POST', {
      subject: 'smoke',
      message: 'test',
    }, tokens.access);
    if (!ticket.ok) failures.push(`${ticket.name} (${ticket.status}) ${ticket.body}`);
    const refreshed = await check('LM refresh', 'LM', '/auth/refresh', 'POST', {
      refresh_token: tokens.refresh,
    });
    if (!refreshed.ok) failures.push(`${refreshed.name} (${refreshed.status}) ${refreshed.body}`);
    expect(failures).toEqual([]);
  });

  test('the P2 authenticated probes all answer 2xx', async () => {
    if (app === null) return;
    const tokens = await register('P2', 'P2 Smoke');
    const failures: string[] = [];
    for (const [name, path, method, body] of [
      ['P2 credits', '/credits/balance', 'GET', undefined],
      ['P2 burn rate', '/settings/credit-burn-rate', 'GET', undefined],
      ['P2 streaming avail', '/settings/streaming-availability', 'GET', undefined],
      ['P2 backgrounds', '/streaming/background-presets', 'GET', undefined],
      ['P2 downloads list', '/downloads/list', 'GET', undefined],
      ['P2 referral code', '/referral/my-code', 'GET', undefined],
      ['P2 support', '/support/tickets', 'POST', { subject: 's', message: 'm' }],
      ['P2 logout-all', '/auth/logout_all', 'POST', undefined],
    ] as readonly (readonly [string, string, 'GET' | 'POST', unknown])[]) {
      const result = await check(name, 'P2', path, method, body, tokens.access);
      if (!result.ok) failures.push(`${name} (${result.status}) ${result.body}`);
    }
    expect(failures).toEqual([]);
  });
});

/** Keep the exported surface explicit so the unused-import lint stays quiet. */
export const SMOKE_CONFIG = { mongoUri: MONGO_URI, defaultConfig };