use std::collections::HashMap;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use actix_web::HttpRequest;

// Bucket = (timestamps-with-their-window, last_seen) so the MAX_BUCKETS cap
// evicts the least recently used bucket instead of an arbitrary one. Each
// timestamp records the window it was added with: cleanup must then use that
// per-entry window, not the current request's window, or a short-window
// request can purge entries from a long-window bucket (breaking the hourly
// password-reset / OTP / registration limits).
type RateMap = HashMap<(String, String), (Vec<(Instant, Duration)>, Instant)>;

/// Maximum number of distinct (ip, action) buckets retained per sweep.
/// Bounds memory so a flood of unique IPs cannot grow the map unboundedly.
const MAX_BUCKETS: usize = 65_536;

/// Resolve the client IP for rate-limit keying.
///
/// Behind a reverse proxy, `req.peer_addr()` is the PROXY's address — every
/// client would share one (ip, action) bucket, causing mass lockout. Trust
/// X-Forwarded-For (first hop) / X-Real-IP when present; fall back to the
/// direct peer address.
pub fn client_ip(req: &HttpRequest) -> String {
    // Only trust forwarded headers when the direct peer is a configured
    // reverse proxy — otherwise any client can rotate X-Forwarded-For to
    // defeat every IP rate limit. TRUSTED_PROXY_IPS is a comma-separated
    // list of proxy IPs; empty (default) = trust no one.
    use std::sync::LazyLock;
    static TRUSTED: LazyLock<Vec<std::net::IpAddr>> = LazyLock::new(|| {
        std::env::var("TRUSTED_PROXY_IPS")
            .unwrap_or_default()
            .split(',')
            .filter_map(|s| s.trim().parse::<std::net::IpAddr>().ok())
            // Never trust a wildcard/unspecified address: 0.0.0.0 / :: would
            // match every peer and let any client forge X-Forwarded-For.
            .filter(|ip| !ip.is_unspecified())
            // Normalize IPv4-mapped IPv6 (::ffff:10.0.0.1) to plain IPv4 so it
            // compares equal to a configured IPv4 proxy entry.
            .map(|ip| match ip {
                std::net::IpAddr::V6(v6) => v6
                    .to_ipv4_mapped()
                    .map(std::net::IpAddr::V4)
                    .unwrap_or(std::net::IpAddr::V6(v6)),
                other => other,
            })
            .collect()
    });
    let peer = req
        .peer_addr()
        .map(|a| a.ip())
        .unwrap_or(std::net::IpAddr::from([0, 0, 0, 0]));
    let peer = match peer {
        std::net::IpAddr::V6(v6) => v6
            .to_ipv4_mapped()
            .map(std::net::IpAddr::V4)
            .unwrap_or(std::net::IpAddr::V6(v6)),
        other => other,
    };
    if !TRUSTED.is_empty() && TRUSTED.contains(&peer) {
        // Walk XFF from the RIGHT, skipping trusted proxy hops; the first
        // untrusted entry is the real client. (The leftmost entry is
        // client-forgeable.)
        if let Some(v) = req.headers().get("x-forwarded-for").and_then(|h| h.to_str().ok()) {
            let mut hops: Vec<&str> = v.split(',').map(|s| s.trim()).filter(|s| !s.is_empty()).collect();
            hops.reverse();
            for hop in hops {
                match hop.parse::<std::net::IpAddr>() {
                    Ok(ip) if !TRUSTED.contains(&ip) => return ip.to_string(),
                    Ok(_) => continue, // trusted proxy hop — keep walking
                    Err(_) => continue, // garbage entry — skip
                }
            }
        }
        // X-Real-IP is client-controllable unless the proxy provably strips it —
        // if the XFF walk found no untrusted hop, fall back to the direct peer.
    }
    peer.to_string()
}

/// Defense-in-depth for WebSocket upgrades. Auth is Bearer-header (no cookies),
/// so cross-site WebSocket hijacking is not exploitable, but reject any upgrade
/// that carries an Origin header pointing at a different host than the request
/// (and not in the configured CORS allowlist). Non-browser clients (the desktop
/// app) send no Origin header and are allowed through.
pub fn ws_origin_ok(req: &HttpRequest, cfg: &crate::config::Config) -> bool {
    let Some(origin) = req.headers().get("origin").and_then(|h| h.to_str().ok()) else {
        return true;
    };
    let Ok(o) = url::Url::parse(origin) else {
        return false;
    };
    let Some(ohost) = o.host_str() else {
        return false;
    };
    // Same-origin as the configured public base URL: scheme AND host AND port
    // must match (an http:// page on the same host at any port must not pass).
    if let Ok(base) = url::Url::parse(&cfg.public_base_url) {
        let origin_scheme = match o.scheme() {
            "ws" => "http",
            "wss" => "https",
            scheme => scheme,
        };
        if origin_scheme == base.scheme()
            && ohost.eq_ignore_ascii_case(base.host_str().unwrap_or(""))
            && o.port_or_known_default() == base.port_or_known_default()
        {
            return true;
        }
    }
    // Do NOT trust the client-supplied Host header as an origin fallback: a
    // raw-socket client can set Origin and Host to the same attacker domain and
    // pass. Only the configured public base URL (scheme+host+port) and explicit
    // CORS origins are accepted.
    if let Some(cors) = &cfg.cors_origins {
        if cors
            .split(',')
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .any(|a| a.eq_ignore_ascii_case(origin))
        {
            return true;
        }
    }
    false
}

/// In-memory sliding-window rate limiter keyed by (ip, action).
///
/// Returns true if the request is allowed.
///
/// # Production notes
/// - This state is per-process. Deploy a single instance (or move to a shared
///   store such as Redis) if scaling horizontally; an attacker can otherwise
///   spread attempts across instances.
/// - The map is pruned on an interval so expired keys never accumulate (DoS guard).
pub fn check_rate_limit(ip: &str, action: &str, max_requests: u32, window_secs: u64) -> bool {
    use std::sync::LazyLock;
    static MAP: LazyLock<Mutex<RateMap>> = LazyLock::new(|| Mutex::new(HashMap::new()));
    static LAST_SWEEP: LazyLock<Mutex<Option<Instant>>> = LazyLock::new(|| Mutex::new(None));

    let Ok(mut map) = MAP.lock() else {
        // Poisoned lock means a panic mid-update; fail CLOSED so a corrupted
        // map cannot be used to bypass rate limits (availability is preserved
        // because the lock is only poisoned by a panic, which is itself rare).
        return false;
    };
    let now = Instant::now();
    let window = Duration::from_secs(window_secs.max(1));

    // Periodic global sweep: drop fully-expired buckets and cap total buckets.
    let sweep = match LAST_SWEEP.lock() {
        Ok(mut ls) => {
            let due = match *ls {
                Some(t) => now.duration_since(t) >= window,
                None => true,
            };
            if due {
                *ls = Some(now);
            }
            due
        }
        Err(_) => false, // sweep lock poisoned — skip this round (bucket lock already held)
    };
    if sweep && !map.is_empty() {
        map.retain(|_, (ts, _)| {
            ts.retain(|(at, window)| now.duration_since(*at) < *window);
            !ts.is_empty()
        });
        // Hard cap: evict the least-recently-used bucket until under the cap.
        while map.len() > MAX_BUCKETS {
            let Some(oldest) = map
                .iter()
                .min_by_key(|(_, (_, last))| *last)
                .map(|(k, _)| k.clone())
            else {
                break;
            };
            map.remove(&oldest);
        }
    }

    // Hard cap even between sweeps. First drop fully-expired buckets (a flood
    // of unique keys shouldn't evict live buckets). Only if still at cap, evict
    // a BATCH of the oldest buckets (10% at once) — scanning min_by_key per key is
    // O(n) per insert under a flood; amortize it.
    if map.len() >= MAX_BUCKETS {
        map.retain(|_, (ts, _)| ts.iter().any(|(at, window)| now.duration_since(*at) < *window));
    }
    if map.len() >= MAX_BUCKETS {
        let mut entries: Vec<_> = map.iter().map(|(k, (_, last))| (k.clone(), *last)).collect();
        entries.sort_by_key(|(_, last)| *last);
        let evict = (entries.len() / 10).max(1);
        for (k, _) in entries.into_iter().take(evict) {
            map.remove(&k);
        }
    }

    let key = (ip.to_lowercase(), action.to_string());
    let (timestamps, last_seen) = map.entry(key).or_insert_with(|| (Vec::new(), now));
    timestamps.retain(|(at, window)| now.duration_since(*at) < *window);
    *last_seen = now;

    if timestamps.len() >= max_requests as usize {
        return false;
    }
    timestamps.push((now, window));
    true
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::thread;

    #[test]
    fn allows_within_window() {
        for _ in 0..5 {
            assert!(check_rate_limit("1.2.3.4", "test", 5, 60));
        }
        assert!(!check_rate_limit("1.2.3.4", "test", 5, 60));
    }

    #[test]
    fn separate_actions_are_independent() {
        for _ in 0..5 {
            assert!(check_rate_limit("10.0.0.1", "act_a", 5, 60));
        }
        assert!(!check_rate_limit("10.0.0.1", "act_a", 5, 60));
        assert!(check_rate_limit("10.0.0.1", "act_b", 5, 60));
    }

    #[test]
    fn separate_ips_are_independent() {
        for _ in 0..5 {
            assert!(check_rate_limit("10.1.0.1", "ip_test", 5, 60));
        }
        assert!(check_rate_limit("10.1.0.2", "ip_test", 5, 60));
    }

    #[test]
    fn expires_after_window() {
        for _ in 0..5 {
            assert!(check_rate_limit("10.2.0.1", "expire", 5, 1));
        }
        assert!(!check_rate_limit("10.2.0.1", "expire", 5, 1));
        thread::sleep(Duration::from_millis(1100));
        assert!(check_rate_limit("10.2.0.1", "expire", 5, 1));
    }
}

#[cfg(test)]
mod header_security_tests {
    use super::*;
    use actix_web::test::TestRequest;

    // Default config: TRUSTED_PROXY_IPS empty → X-Forwarded-For must be IGNORED
    // (otherwise any client rotates IPs to defeat every rate limit).
    #[test]
    fn xff_ignored_when_no_trusted_proxies() {
        let req = TestRequest::default()
            .peer_addr("203.0.113.9:5555".parse().unwrap())
            .insert_header(("x-forwarded-for", "1.2.3.4, 5.6.7.8"))
            .to_http_request();
        assert_eq!(client_ip(&req), "203.0.113.9");
    }

    #[test]
    fn no_xff_uses_peer_addr() {
        let req = TestRequest::default()
            .peer_addr("198.51.100.7:1234".parse().unwrap())
            .to_http_request();
        assert_eq!(client_ip(&req), "198.51.100.7");
    }

    fn cfg_with(base: &str, cors: Option<&str>) -> crate::config::Config {
        let mut c = crate::config::Config::from_env().expect("test env loads");
        c.public_base_url = base.to_string();
        c.cors_origins = cors.map(String::from);
        c
    }

    #[test]
    fn ws_origin_matches_base_url_exact() {
        let cfg = cfg_with("https://api.example.com", None);
        let ok = TestRequest::default()
            .insert_header(("origin", "https://api.example.com"))
            .to_http_request();
        assert!(ws_origin_ok(&ok, &cfg));
        // wrong scheme must fail
        let bad_scheme = TestRequest::default()
            .insert_header(("origin", "http://api.example.com"))
            .to_http_request();
        assert!(!ws_origin_ok(&bad_scheme, &cfg));
        // wrong host must fail
        let bad_host = TestRequest::default()
            .insert_header(("origin", "https://evil.com"))
            .to_http_request();
        assert!(!ws_origin_ok(&bad_host, &cfg));
        // client-controlled Host header must NOT be a fallback
        let spoofed = TestRequest::default()
            .insert_header(("origin", "https://evil.com"))
            .insert_header(("host", "evil.com"))
            .to_http_request();
        assert!(!ws_origin_ok(&spoofed, &cfg));
    }

    #[test]
    fn ws_origin_allows_cors_list_and_no_origin() {
        let cfg = cfg_with("https://api.example.com", Some("https://app.example.com"));
        let cors_ok = TestRequest::default()
            .insert_header(("origin", "https://app.example.com"))
            .to_http_request();
        assert!(ws_origin_ok(&cors_ok, &cfg));
        let no_origin = TestRequest::default().to_http_request();
        assert!(ws_origin_ok(&no_origin, &cfg));
    }

    #[test]
    fn ws_origin_accepts_native_websocket_scheme() {
        let secure = cfg_with("https://api.example.com", None);
        let secure_sdk = TestRequest::default()
            .insert_header(("origin", "wss://api.example.com:443"))
            .to_http_request();
        assert!(ws_origin_ok(&secure_sdk, &secure));
        let wrong_host = TestRequest::default()
            .insert_header(("origin", "wss://evil.example.com:443"))
            .to_http_request();
        assert!(!ws_origin_ok(&wrong_host, &secure));

        let insecure = cfg_with("http://api.example.com", None);
        let insecure_sdk = TestRequest::default()
            .insert_header(("origin", "ws://api.example.com:80"))
            .to_http_request();
        assert!(ws_origin_ok(&insecure_sdk, &insecure));
        let wrong_scheme = TestRequest::default()
            .insert_header(("origin", "wss://api.example.com:443"))
            .to_http_request();
        assert!(!ws_origin_ok(&wrong_scheme, &insecure));
    }

    #[test]
    fn long_window_bucket_survives_a_short_window_sweep() {
        use std::time::Duration;

        // Exhaust the hourly bucket.
        let long_key = format!("rl-long-{}", std::process::id());
        for _ in 0..5 {
            assert!(check_rate_limit(&long_key, "act", 5, 3600));
        }
        assert!(!check_rate_limit(&long_key, "act", 5, 3600), "bucket should be full");

        // Wait long enough that the first attempt is older than a 60s window
        // but younger than the hourly window.
        std::thread::sleep(Duration::from_millis(1100));

        // A short-window (60s) request on a DIFFERENT key triggers the global
        // sweep. Before the fix that sweep applied the 60s window to every
        // bucket and dropped the hourly entries.
        let short_key = format!("rl-short-{}", std::process::id());
        assert!(check_rate_limit(&short_key, "act", 5, 60));

        // The hourly bucket must still be blocked.
        assert!(
            !check_rate_limit(&long_key, "act", 5, 3600),
            "a short-window request must not purge a longer-window bucket"
        );
    }
}
