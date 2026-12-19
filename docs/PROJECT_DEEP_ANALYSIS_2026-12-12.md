# LiveMorph Platform — Deep Analysis (2026-12-12)

Full-platform audit of the repository: the Rust backend, both Qt/QML desktop
clients (`apps/livemorph` primary slot, `apps/omegamorph` secondary slot), the
shared `apps/common` libraries, packaging matrices, and deployment tooling.
Read-only; nothing was built or modified for this analysis.

## 1. Platform shape

| Surface | Tech | Size signals | Role |
|---|---|---|---|
| `backend/` | Rust 1.88 / Actix-web 4 / MongoDB | one `/api/v1` scope, ~25 route modules, 15 integration suites | credits, auth, payments, bootstrap, Decart WS signaling proxy |
| `apps/livemorph` | Qt 6.5+ / C++20 / QML | 18 `.cpp` + 17 `.h`, 59 `.qml` (~21k LOC), 7 native test binaries | LiveMorph desktop client (primary slot) |
| `apps/omegamorph` | Qt 6.5+ / C++20 / QML | 51 `.cpp`/`.h` (~29k LOC), 121 `.qml` (~32k LOC), 29 native test binaries + 17 Python gates | OmegaMorph desktop client (secondary slot) incl. billing/licensing |
| `apps/common` | C++ static libs | `gstpeer`, `streamserver`, `i18n` | GStreamer media plane, local MJPEG server, runtime i18n |
| Tooling | bash + python | `verify.sh` (7 phases), deploy scripts, 5 packaging matrices | verification + packaging |

Product identity is carried only by `X-Frontend-Id` / `X-Client-Product`
(headers, query, or body); `livemorph` is default, the secondary slot answers to
`SECONDARY_PRODUCT_ID` (default `secondary`) with its own Mongo database, JWT
audience, plan catalogue and bootstrap. Media is peer-to-peer Qt↔Decart; the
backend only proxies signaling and bills credits.

## 2. Backend (audited: routes, auth, billing, realtime, config, security)

- **Routing**: single `web::scope("/api/v1")` (`backend/src/main.rs`) wiring
  health, bootstrap, auth, catalog, webrtc, payments (+webhooks), credits,
  streaming, realtime (+WS proxy), keys, settings, presets, user, misc. No
  product-named scopes.
- **Auth**: HS256 JWT with product-bound `aud` + token-version claim, OTP
  magic-link (HMAC keyed by `OTP_PEPPER`), password register/login, Google OAuth
  one-time tickets; per-IP rate limiting with lockout
  (`auth/ratelimit.rs`), fail-closed on poisoned state, LRU sweep, 65 536 cap.
- **Billing**: watermark billing (never re-bills delivered seconds), admission
  gate `max(min_credits_to_start, first-second charge)`, durable stop/ownership
  protocol for sessions, credit ledger with atomic provision + reconciliation.
- **Payments**: Paystack + NOWPayments HMAC-SHA512 webhooks (raw body,
  constant-time-ish fail-closed), Flutterwave verify-by-reference; economics
  validated so no pack sells more Decart compute than it funds.
- **Config fails closed**: `RUST_ENV` unset/typo ⇒ production; `Config::validate()`
  rejects non-wss signaling, non-https base URL, non-TLS Mongo, short secrets,
  wildcard CORS, manual-payment flags; `main.rs` panics on shipped test secrets
  and placeholder values.
- **Security headers**: nosniff, DENY framing, no-referrer, no-store,
  `Permissions-Policy`, HSTS; content-type-aware CSP; access log uses `%U`
  (path only) so WS `?token=` never lands in logs.
- **Gaps affecting this deployment** (see `docs/OMEGA_VM_DEPLOYMENT_PLAN.md`
  for the fixes): `TRUSTED_PROXY_IPS` must be set behind the reverse proxy or
  every client shares one rate-limit bucket; no HOST-header validation
  middleware; `/org/management-key` uses a non-constant-time admin secret
  compare; no OpenAPI; in-memory limiters mean single-instance scaling.
- **Tests**: 119 standard + 66 Mongo-backed cargo tests, 73 live integration
  checks, 36 endpoint-smoke checks, plus 64 Python deployment assertions. All
  green in the final gate except one timing-flaky meta test that passes
  standalone.

## 3. LiveMorph client (primary slot)

- **Architecture**: 14 QML singletons wired before `engine.load`
  (`src/main.cpp`); `AppController` navigation + lock-screen + deep links;
  `SessionManager` explicit `Status`/`ErrorKind` state machine with
  Electron-parity reconnect ladder (5 attempts, exp backoff + jitter, 60 s
  connect / 35 s first-frame watchdogs); `BackendClient` REST with refresh-once
  retry, 10 MiB caps, local rate limiting, redirect policy always manual;
  `DecartLiveKitSession` worker/capture threads + aux sinks; local-only
  `StreamServer` MJPEG feed for OBS; GStreamer recording pipelines; OBS-guided
  virtual camera (not a kernel driver).
- **Product identity**: headers + WS query + body field, all `livemorph`.
- **Client-side hard requirements for the VM origin**: REST and realtime WS must
  be the **same origin host and port** (path fixed to `/api/v1/realtime`) or
  sessions are refused; non-loopback `http` is silently upgraded, `ws://`
  refused; update/download host allowlist = configured API host
  (`apps/livemorph/src/services/BackendClient.cpp:129`); deep-link callback
  accepted only at `https://<api host>/payments/callback…` or the custom
  schemes. The Rust backend exposes exactly that path
  (`routes/payments.rs:62`).
- **CI wiring already matches the plan**: `.github/workflows/release.yml:171,173`
  bake `https://morph.omegarevelation.com` into both apps' `.env` at build time.
- **Quality**: 0 TODO/FIXME; motion ban and design-token compliance enforced
  (55/59 QML files on `Colors.*`); no secrets in logs; strict single-instance
  guard with peer-credential check; Draw-H compliance (PIE/RELRO/fortify).
- **Debt**: Windows deep-link registration referenced by
  `packaging/deploy-windows.ps1` has no NSIS implementation (CMake only ships a
  DEB generator); root-level `deploy-linux.sh` contradicts
  `packaging/deploy-linux.sh` and mislabels version 1.0.0 vs 1.8.0;
  `WebRtcSignalingClient` compiled but unwired; `openExternal` has no host
  allowlist.

## 4. OmegaMorph client (secondary slot)

- **Architecture**: same wiring discipline (fixed construction order, singletons
  via `qmlRegisterSingletonInstance`), plus the commercial surface
  (`BillingModel` + auto-top-up/ledger/orders/polling, `LicenseController`,
  `AccountServices`, `PresetSyncController`, `BalanceWebSocketClient`,
  `UsageModel`, `LocaleController`). `ApiClient` is the single REST constructor;
  product identity `secondary` by default with `productIdentityMatches()`
  cross-check against the bootstrap audience.
- **IOs**: `--verify-qml` headless walk, 40 CTest registrations (native,
  QML-runtime, qmllint, configure/install-layout, packaging static,
  Linux package-runtime integration), sanitizer suites, memory/asset/i18n/
  hygiene/visual harnesses. Verified in the final gate: 37/37 CTest + hygiene
  0 violations + `qml_quick` 281/281.
- **Security/data**: OS keystore first (DPAPI/Keychain) else AES-GCM vault with
  honest `isOsBacked()` reporting; refresh token the only persisted secret,
  dropped when storage is not OS-backed; update URL allowlist = API host
  ∪ `OMEGAMORPH_UPDATE_HOSTS`, HTTPS-only outside loopback; Android cleartext
  disabled, iOS ATS default.
- **Findings**:
  1. `qml/components/Sidebar.qml:91-99` uses `resources/icons/brand/wordmark.svg`
     whose asset is a **Decart logo** (Tailwind class attribute,
     `<title>Decart Logo</title>`) as the product's own sidebar lockup.
     Third-party vendor branding presented as house branding — should be
     replaced with the approved emblem/wordmark.
  2. `apps/common/i18n/I18nManager.cpp` hardcodes the machine-translation
     endpoint `https://clients5.google.com/translate_a/t` for both clients'
     non-English UI, outside both apps' hygiene roots (privacy + dependency
     exposure). Recommend a build-time knob with no remote default, or an
     explicit approved-endpoint decision.
  3. `StreamServer` is linked but never referenced in OmegaMorph `src/`/`qml/`
     (dead link weight) while packaging still expects it.
  4. macOS/Windows/iOS/Android are validated **statically only**; only the
     Linux package runtime is genuinely executed.

## 5. Shared libraries

- `gstpeer` — GStreamer `webrtcbin` media plane; unique aux-sink support for
  popout/preview; `GST_LIBRARY_DIRS` now PUBLIC so cross builds link.
- `streamserver` — loopback MJPEG server (4789) for OBS/virtual camera.
- `i18n` — embedded English catalog + online translate with 7-day cache; see
  finding 4.2.

## 6. Consolidated risk register (highest first)

| # | Risk | Impact | Action |
|---|---|---|---|
| 1 | VM shape is 1 OCPU/1 GB while backend + Mongo + Caddy must share it | OOM/service death under load | MongoDB Atlas M0 (free, TLS srv) or upgrade shape; cap WiredTiger cache |
| 2 | `TRUSTED_PROXY_IPS` missing in production templates | all clients share one rate-limit bucket; login/OTP lockouts; wrong client IPs in logs | set `127.0.0.1,::1` behind same-host proxy (see plan doc) |
| 3 | Decart logo asset as OmegaMorph sidebar brand | vendor branding presented as product branding | replace with approved emblem/wordmark |
| 4 | Machine-translation endpoint outside hygiene scope | privacy + silent dependency | build knob or documented approved endpoint |
| 5 | Windows/macOS/iOS/Android never executed in CI (static checks only) | release claims exceed evidence | accept explicitly or add runners |
| 6 | Windows deep-link registration unimplemented | OAuth/payment return broken on Windows | implement NSIS/HKCU step referenced by deploy-windows.ps1 |
| 7 | Duplicate/stale `deploy-linux.sh` at app root, version drift 1.0.0 vs 1.8.0 | wrong artifact names/metadata | delete or regenerate from `packaging/` |
| 8 | No OpenAPI; single-instance in-memory limiters; no HOST validation; non-constant-time management-key compare | ops/security hardening debt | backlog hardening items |
| 9 | Live provider credentials still absent (Decart 401 in earlier window) | realtime unverified end-to-end | provider keys needed for the only untested path |
| 10 | `LiveMorph_livekit_probe` built but not registered as a test | silent coverage gap | add `add_test` |

## 7. Deployment readiness for `morph.omegarevelation.com`

DNS delegation completed 2026-12-12 (Route 53 NS → Oracle Cloud DNS, A record →
the VM), security list opened to 80/443, VM identified, and the exact runbook
(env, Caddyfile, systemd/Docker, verification commands, sizing cautions) is in
[`OMEGA_VM_DEPLOYMENT_PLAN.md`](./OMEGA_VM_DEPLOYMENT_PLAN.md). Both clients
already compile against this origin in CI; the same host serves REST and WSS on
one origin, satisfying the client's same-origin rule.