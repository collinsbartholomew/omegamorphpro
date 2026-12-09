/**
 * Unit tests for client IP resolution, WebSocket origin validation and the
 * sliding-window rate limiter.
 *
 * Ports `backend/src/auth/ratelimit.rs`'s two `#[cfg(test)] mod` blocks
 * (`header_security_tests` and the four limiter tests) plus the extra trust
 * boundaries documented in that file.
 */

import { describe, expect, test } from 'bun:test';

import { clientIp, resetNetForTests, wsOriginOk, type ForwardedRequest } from '../src/lib/net.js';
import {
  bucketCountForTests,
  checkRateLimit,
  MAX_BUCKETS_FOR_TESTS,
  resetRateLimiterForTests,
} from '../src/lib/ratelimit.js';

function request(peerAddress: string, headers: Record<string, string> = {}): ForwardedRequest {
  const lowered = new Map<string, string>();
  for (const [key, value] of Object.entries(headers)) {
    lowered.set(key.toLowerCase(), value);
  }
  return { peerAddress, headers: { get: (name) => lowered.get(name.toLowerCase()) ?? null } };
}

function runWithEnv(trusted: string | undefined, body: () => void): void {
  const saved = process.env['TRUSTED_PROXY_IPS'];
  if (trusted === undefined) delete process.env['TRUSTED_PROXY_IPS'];
  else process.env['TRUSTED_PROXY_IPS'] = trusted;
  resetNetForTests();
  try {
    body();
  } finally {
    if (saved === undefined) delete process.env['TRUSTED_PROXY_IPS'];
    else process.env['TRUSTED_PROXY_IPS'] = saved;
    resetNetForTests();
  }
}

describe('fn client_ip', () => {
  test('x-forwarded-for is ignored when no trusted proxies are configured', () => {
    runWithEnv(undefined, () => {
      expect(clientIp(request('203.0.113.9', { 'x-forwarded-for': '1.2.3.4, 5.6.7.8' }))).toBe(
        '203.0.113.9',
      );
      expect(clientIp(request('203.0.113.9', { 'x-real-ip': '1.2.3.4' }))).toBe('203.0.113.9');
    });
    runWithEnv('', () => {
      expect(clientIp(request('198.51.100.7', { 'x-forwarded-for': '1.2.3.4' }))).toBe('198.51.100.7');
    });
  });

  test('no x-forwarded-for uses the peer address', () => {
    runWithEnv(undefined, () => {
      expect(clientIp(request('198.51.100.7'))).toBe('198.51.100.7');
    });
  });

  test('a trusted peer walks xff from the right', () => {
    // Rust returns the FIRST (rightmost) entry that is not itself a trusted
    // proxy; only trusted intermediate hops are skipped.
    runWithEnv('10.0.0.1,10.0.0.2', () => {
      expect(clientIp(request('10.0.0.1', { 'x-forwarded-for': '203.0.113.5, 10.0.0.2' }))).toBe(
        '203.0.113.5',
      );
    });
    // The rightmost hop is untrusted, so it is the answer immediately.
    runWithEnv('10.0.0.1', () => {
      expect(clientIp(request('10.0.0.1', { 'x-forwarded-for': '203.0.113.5, 10.0.0.2' }))).toBe(
        '10.0.0.2',
      );
    });
    // Every hop trusted: fall back to the direct peer, never to X-Real-IP.
    runWithEnv('10.0.0.1,10.0.0.2,10.0.0.3', () => {
      expect(clientIp(request('10.0.0.1', { 'x-forwarded-for': '10.0.0.2, 10.0.0.3' }))).toBe(
        '10.0.0.1',
      );
    });
    // Garbage entries are skipped, not fatal.
    runWithEnv('10.0.0.1', () => {
      expect(clientIp(request('10.0.0.1', { 'x-forwarded-for': 'nonsense, 203.0.113.6' }))).toBe(
        '203.0.113.6',
      );
      expect(clientIp(request('10.0.0.1', { 'x-forwarded-for': '203.0.113.6, nonsense' }))).toBe(
        '203.0.113.6',
      );
    });
  });

  test('an untrusted peer never gains xff trust', () => {
    runWithEnv('10.0.0.1', () => {
      expect(clientIp(request('192.0.2.9', { 'x-forwarded-for': '1.2.3.4' }))).toBe('192.0.2.9');
    });
  });

  test('ipv4-mapped ipv6 peers are folded before comparison', () => {
    runWithEnv('10.0.0.1', () => {
      expect(
        clientIp(request('::ffff:10.0.0.1', { 'x-forwarded-for': '203.0.113.7' })),
      ).toBe('203.0.113.7');
    });
  });

  test('wildcard proxies are refused outright', () => {
    runWithEnv('0.0.0.0, ::', () => {
      expect(clientIp(request('0.0.0.0', { 'x-forwarded-for': '1.2.3.4' }))).toBe('0.0.0.0');
      expect(clientIp(request('::', { 'x-forwarded-for': '1.2.3.4' }))).toBe('::');
    });
  });

  test('a missing peer address becomes 0.0.0.0', () => {
    runWithEnv(undefined, () => {
      expect(clientIp({ peerAddress: null, headers: { get: () => null } })).toBe('0.0.0.0');
    });
  });

  test('unparseable proxy entries are dropped, valid ones kept', () => {
    runWithEnv('not-an-ip,10.0.0.9,999.999.999.999', () => {
      expect(clientIp(request('10.0.0.9', { 'x-forwarded-for': '203.0.113.8' }))).toBe(
        '203.0.113.8',
      );
      expect(clientIp(request('10.0.0.8', { 'x-forwarded-for': '203.0.113.8' }))).toBe('10.0.0.8');
    });
  });
});

describe('fn ws_origin_ok', () => {
  const BASE = 'https://api.example.com';

  test('same-origin as the configured base url passes', () => {
    resetNetForTests();
    expect(wsOriginOk('https://api.example.com', BASE, null)).toBe(true);
    expect(wsOriginOk('https://API.EXAMPLE.COM', BASE, null)).toBe(true);
  });

  test('wrong scheme, wrong host and no origin', () => {
    resetNetForTests();
    expect(wsOriginOk('http://api.example.com', BASE, null)).toBe(false);
    expect(wsOriginOk('https://evil.com', BASE, null)).toBe(false);
    expect(wsOriginOk(null, BASE, null)).toBe(true);
  });

  test('the cors list is an exact case-insensitive match', () => {
    resetNetForTests();
    expect(wsOriginOk('https://app.example.com', BASE, 'https://app.example.com')).toBe(true);
    expect(wsOriginOk('https://APP.example.com', BASE, 'https://app.example.com')).toBe(true);
    expect(wsOriginOk('https://app.example.com', BASE, 'https://app.example.comx')).toBe(false);
    expect(wsOriginOk('https://app.example.com', BASE, 'https://other.example')).toBe(false);
  });

  test('native websocket schemes are normalised', () => {
    resetNetForTests();
    expect(wsOriginOk('wss://api.example.com:443', BASE, null)).toBe(true);
    expect(wsOriginOk('ws://api.example.com:80', 'http://api.example.com', null)).toBe(true);
    expect(wsOriginOk('wss://evil.example.com:443', BASE, null)).toBe(false);
    expect(wsOriginOk('wss://api.example.com:443', 'http://api.example.com', null)).toBe(false);
  });

  test('the port must match, not just the host', () => {
    resetNetForTests();
    expect(wsOriginOk('https://api.example.com:8443', BASE, null)).toBe(false);
    expect(wsOriginOk('https://api.example.com:443', BASE, null)).toBe(true);
  });

  test('an unparseable origin is rejected', () => {
    resetNetForTests();
    expect(wsOriginOk('not-a-url', BASE, null)).toBe(false);
    expect(wsOriginOk('file:///etc/passwd', BASE, null)).toBe(false);
  });

  test('empty cors entries are ignored rather than matching anything', () => {
    resetNetForTests();
    expect(wsOriginOk('https://app.example.com', BASE, ',  ,')).toBe(false);
  });
});

describe('fn check_rate_limit', () => {
  test('allows within the window then blocks', () => {
    resetRateLimiterForTests();
    for (let attempt = 0; attempt < 5; attempt += 1) {
      expect(checkRateLimit('1.2.3.4', 'test', 5, 60)).toBe(true);
    }
    expect(checkRateLimit('1.2.3.4', 'test', 5, 60)).toBe(false);
  });

  test('separate actions are independent', () => {
    resetRateLimiterForTests();
    for (let attempt = 0; attempt < 5; attempt += 1) {
      expect(checkRateLimit('10.0.0.1', 'act_a', 5, 60)).toBe(true);
    }
    expect(checkRateLimit('10.0.0.1', 'act_a', 5, 60)).toBe(false);
    expect(checkRateLimit('10.0.0.1', 'act_b', 5, 60)).toBe(true);
  });

  test('separate ips are independent', () => {
    resetRateLimiterForTests();
    for (let attempt = 0; attempt < 5; attempt += 1) {
      expect(checkRateLimit('10.1.0.1', 'ip_test', 5, 60)).toBe(true);
    }
    expect(checkRateLimit('10.1.0.2', 'ip_test', 5, 60)).toBe(true);
  });

  test('the key is case-insensitive on the ip but not the action', () => {
    resetRateLimiterForTests();
    expect(checkRateLimit('10.1.1.1', 'a', 2, 60)).toBe(true);
    expect(checkRateLimit('10.1.1.1', 'a', 2, 60)).toBe(true);
    expect(checkRateLimit('10.1.1.1', 'a', 2, 60)).toBe(false);
    expect(checkRateLimit('10.1.1.1', 'A', 2, 60)).toBe(true);
  });

  test('expires after the window', () => {
    resetRateLimiterForTests();
    for (let attempt = 0; attempt < 5; attempt += 1) {
      expect(checkRateLimit('10.2.0.1', 'expire', 5, 1)).toBe(true);
    }
    expect(checkRateLimit('10.2.0.1', 'expire', 5, 1)).toBe(false);
    // The Rust test sleeps 1.1s; JS keeps the same observable boundary.
    const start = Date.now();
    while (Date.now() - start < 1100) {
      /* busy wait keeps the suite free of timers */
    }
    expect(checkRateLimit('10.2.0.1', 'expire', 5, 1)).toBe(true);
  });

  test('a window below one second is clamped to one', () => {
    resetRateLimiterForTests();
    expect(checkRateLimit('10.3.0.1', 'clamp', 1, 0)).toBe(true);
    expect(checkRateLimit('10.3.0.1', 'clamp', 1, 0)).toBe(false);
  });

  test('expired buckets are swept away', () => {
    resetRateLimiterForTests();
    expect(checkRateLimit('10.4.0.1', 'sweep', 2, 1)).toBe(true);
    expect(bucketCountForTests()).toBe(1);
    const start = Date.now();
    while (Date.now() - start < 1100) {
      /* busy wait keeps the suite free of timers */
    }
    // The next call sweeps the fully-expired bucket first.
    expect(checkRateLimit('10.4.0.2', 'sweep', 2, 1)).toBe(true);
    expect(bucketCountForTests()).toBe(1);
  });

  test('the bucket cap is honoured and the constant is the Rust value', () => {
    resetRateLimiterForTests();
    expect(MAX_BUCKETS_FOR_TESTS).toBe(65_536);
    const before = MAX_BUCKETS_FOR_TESTS;
    // Six distinct keys cannot exceed the cap but must all be retained.
    for (let index = 0; index < 6; index += 1) {
      expect(checkRateLimit(`10.5.0.${index}`, 'cap', 1, 300)).toBe(true);
    }
    expect(bucketCountForTests()).toBe(6);
    expect(MAX_BUCKETS_FOR_TESTS).toBe(before);
  });
});