/**
 * In-memory sliding-window rate limiter keyed by (ip, action).
 *
 * Port of `backend/src/auth/ratelimit.rs::check_rate_limit` and its four
 * in-file tests.
 *
 * Production notes (inherited from Rust):
 *   - State is per-process. Deploy a single instance (or move to a shared store
 *     such as Redis) if scaling horizontally; an attacker can otherwise spread
 *     attempts across instances.
 *   - The map is pruned on an interval so expired keys never accumulate (DoS
 *     guard).
 *
 * Node has no mutexes, so the Rust "poisoned lock ⇒ fail closed" path has no
 * analogue here and no equivalent failure mode to reproduce.
 */

/** Bucket = (timestamps, lastSeen) so the cap evicts the least recently used
 * bucket instead of an arbitrary one, exactly like the Rust tuple value. */
interface Bucket {
  timestamps: number[];
  lastSeen: number;
}

/** Maximum number of distinct (ip, action) buckets retained per sweep.
 * Bounds memory so a flood of unique IPs cannot grow the map unboundedly. */
const MAX_BUCKETS = 65_536;

const buckets = new Map<string, Bucket>();

let lastSweep: number | null = null;

/** Test-only reset of the whole limiter state. */
export function resetRateLimiterForTests(): void {
  buckets.clear();
  lastSweep = null;
}

/** Test-only inspection of retained bucket count. */
export function bucketCountForTests(): number {
  return buckets.size;
}

export const MAX_BUCKETS_FOR_TESTS = MAX_BUCKETS;

/** Returns true if the request is allowed. */
export function checkRateLimit(ip: string, action: string, maxRequests: number, windowSecs: number): boolean {
  const now = Date.now();
  const windowMs = Math.max(windowSecs, 1) * 1000;

  // Periodic global sweep: drop fully-expired buckets and cap total buckets.
  const due = lastSweep === null || now - lastSweep >= windowMs;
  if (due) {
    lastSweep = now;
    if (buckets.size > 0) {
      for (const [key, bucket] of buckets) {
        bucket.timestamps = bucket.timestamps.filter((t) => now - t < windowMs);
        if (bucket.timestamps.length === 0) buckets.delete(key);
      }
      // Hard cap: evict the least-recently-used bucket until under the cap.
      while (buckets.size > MAX_BUCKETS) {
        const oldest = leastRecentlyUsedKey();
        if (oldest === null) break;
        buckets.delete(oldest);
      }
    }
  }

  // Hard cap even between sweeps. First drop fully-expired buckets (a flood of
  // unique keys shouldn't evict live buckets). Only if still at cap, evict a
  // BATCH of the oldest buckets (10% at once) — scanning LRU per key is O(n)
  // per insert under a flood; amortize it.
  if (buckets.size >= MAX_BUCKETS) {
    for (const [key, bucket] of buckets) {
      if (!bucket.timestamps.some((t) => now - t < windowMs)) buckets.delete(key);
    }
  }
  if (buckets.size >= MAX_BUCKETS) {
    const entries = [...buckets.entries()].sort((left, right) => left[1].lastSeen - right[1].lastSeen);
    const evict = Math.max(Math.trunc(entries.length / 10), 1);
    for (const [key] of entries.slice(0, evict)) {
      buckets.delete(key);
    }
  }

  const key = `${ip.toLowerCase()}\u0000${action}`;
  let bucket = buckets.get(key);
  if (bucket === undefined) {
    bucket = { timestamps: [], lastSeen: now };
    buckets.set(key, bucket);
  }
  bucket.timestamps = bucket.timestamps.filter((t) => now - t < windowMs);
  bucket.lastSeen = now;

  if (bucket.timestamps.length >= maxRequests) {
    return false;
  }
  bucket.timestamps.push(now);
  return true;
}

function leastRecentlyUsedKey(): string | null {
  let oldestKey: string | null = null;
  let oldestSeen = Number.POSITIVE_INFINITY;
  for (const [key, bucket] of buckets) {
    if (bucket.lastSeen < oldestSeen) {
      oldestSeen = bucket.lastSeen;
      oldestKey = key;
    }
  }
  return oldestKey;
}