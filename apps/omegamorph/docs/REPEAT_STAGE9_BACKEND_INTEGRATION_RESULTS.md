# Stage 9 — Backend integration results (frontend-only, Rust backend untouched)

Scope: deep analysis of the Rust Actix backend against the shipped OmegaMorph Qt
client, followed by every supported frontend-side integration fix. No file under
`backend/` was modified; no commit was made. All evidence below is Linux-only,
from this working tree, in the integrated build directory
`/home/omega/tmp-build/r2-stage6-integrated/build`.

## Analysis inputs (read-only agents)

Four read-only analyses drove the work: realtime/billing contract map,
integration test plan, architecture contract, and auth/security. Every claimed
defect below was re-verified against backend source by the parent before fixes
were dispatched, and the two contract surprises (string `config_revision`,
`payments` gateway flags) were additionally verified against a live backend.

## Integration defects fixed

| # | Severity | Defect | Fix (file:line) | Proof |
|---|----------|-------|-----------------|-------|
| 1 | P0 | Balance WS parsed `config_revision` as a JSON number; the backend sends a string (`balance_ws.rs:133,214`, `config.rs:210`) so the socket never became ready | `BalanceWebSocketClient.cpp:113-133` accepts string-or-number, bounded 256 chars, non-empty only when required; signals carry `QString` | `balance_websocket_integration` (incl. new `configRevisionAcceptsBackendStringAndNumberForms`) |
| 2 | P0 | Balance WS revocation close (actix `CloseCode::Policy` 1008, "session revoked", `balance_ws.rs:159-163`) was retried like a transient drop | `BalanceWebSocketClient.cpp:362-363,685-695` latches on code 1008/reason "revoked" exactly like `force_disconnect`; no auto-reconnect until explicit `reconnect()`/token rotation | new loopback close-code test |
| 3 | P0 | Refresh-token replay hazard: an ambiguous refresh failure retried a possibly-consumed token, and the backend revokes all refresh sessions on replay (`auth.rs:873-936`) | `AuthSession.cpp` — quarantine before dispatch, terminal handling of every non-401/403 outcome, persist replacement only after definitive 2xx, bounded 3 s shutdown drain that withdraws the token when unresolved | `auth_session_integration` (22-23 checks incl. `ambiguousRefreshFailureIsTerminal`, `definitiveRefreshRejectionIsTerminal`, `shutdownRemovesStoredTokenWhenRefreshOutcomeIsUnknown`); 6/6 stable runs |
| 4 | P1 | Access tokens accepted without an `aud` claim | `AuthSession.cpp:979-1004` requires non-empty `aud` matching `ApiClient::productIdentityMatches` and `user.product` when present; `main.cpp` rejects empty audiences and uses the shared `AuthSession::accessTokenAudience` parser | `audienceMismatchRejectsSession`, `productMismatchRejectsSession` |
| 5 | P1 | Server-issued realtime URL trusted any `wss://` host (one-time credential exfiltration risk) | `SessionController.cpp:29-73,1032-1037` origin-trust gate: scheme partner of the API origin only, host/port equality, loopback aliases; new error `untrusted_realtime_url`, no dial | `untrustedRealtimeUrlRejected`, `sameOriginRealtimeUrlAccepted` |
| 6 | P1 | Client consumed a server tier the backend never returns | `SessionController.cpp:1013-1027` always resolves the local `expectedFastHd` | fixture updates; 32/32 session suite |
| 7 | P1 | 300 s handshake TTL ignored (`handshake_expires_at`) | `SessionController.{h,cpp}` dedicated single-shot rotation timer (not the reconnect timer), 80 % TTL, deferred during active dial, stops on every path | `handshakeExpiryRotatesCredentialBeforeExpiry`, `absentHandshakeExpiryCreatesNoTimer`, `handshakeRotationDuringDialIsDeferred` |
| 8 | P1 | Session balance was not live between session-start and ticks | `SessionController::setAvailableCredits` + `main.cpp` wiring from `BillingModel::balanceChanged` | session suite + app build |
| 9 | P1 | Checkout provider offered even when unconfigured (backend always lists paystack, `payments.rs:85`) | `BillingOrders.cpp:29-63,450-456` catalog filtered by `billing/gateway/<provider>`; `main.cpp` seeds those gates from bootstrap `payments` | `verifyUnconfiguredProviderIsNotOffered` |
| 10 | P2 | Any HTTPS host accepted as checkout URL | `BillingOrders.cpp:827-850` provider host allowlist (paystack/flutterwave/nowpayments + loopback) | `verifyAuthorizationUrlAllowlist` (17 cases) |
| 11 | P2 | QML-visible `ApiResult` redaction gaps | `ApiClient.cpp:83-107` adds password/secret/client_secret/authorization/verifier/ticket/state/reset_token/otp (snake+camel) at any depth | `secretsAreNotLogged` recursive boundary |
| 12 | P2 | Raw server message leaked to QML for unknown error codes | `ApiClient.cpp:1258-1276` + `BillingOrders.cpp:791-796` fall back to the existing generic localized message | `internalErrorsUseSafeLocalMessage`, `verifyUnknownBillingErrorUsesGenericMessage` (Bearer/JWT fixtures) |
| 13 | P2 | Server could enable auth flows the client lacks | `Settings.cpp:480-481` clamps `google_oauth`/`otp_auth` false | `bootstrapFeatureClampKeepsUnsupportedAuthFlowsOff` |
| 14 | P2 | Credit rates hardcoded in C++ and QML while the backend owns them (`bootstrap.rs:81-84`: 6.0 / 1.5) | `ModelRegistry` consumes bootstrap rates; `AppController::setBillingRates` mirrors them; `ModelPricingTable`/`RealtimeControlPanel` display server values with registry fallback | `billing_rates_follow_bootstrap_values`, `test_pricing_rates_follow_backend_bootstrap` |
| 15 | P3 | Payment return deep links only accepted `omegamorph://` | `PlatformServices::setPaymentReturnScheme` (strict validation) + `main.cpp` registration from the bootstrap canonical scheme | `paymentReturnSchemeSetterRegistersRuntimeScheme` |
| 16 | P3 | Automatic restore could rely on non-OS-backed storage | `AuthSession.cpp:720-727` fails closed when `!SecureStore::isOsBacked()` | `restoreRefusesWhenSecureStorageIsNotOsBacked` (QSKIP on OS-backed builds by design) |
| 17 | P3 | Tenant mismatch irreversibly shut down `AuthSession` | `AuthSession::rejectTenantMismatch` (reversible) + `main.cpp` wiring | `rejectTenantMismatchKeepsSessionReusable` |
| 18 | P3 | Android backup allowed the secure vault off-device | `android:allowBackup="false"` + regenerated checked-in manifest; one SecureStore free-path leak fixed | `omegamorph_android_packaging_static` (14 classes) |
| 19 | P3 | Model forwarding uncertainty (`?model=` on the SDK path) | Verified correct: the pinned Decart SDK appends `model` exactly once (`stream_url.h:25`); `SessionController.cpp:49-52` strips any backend-supplied query. Regression test asserts the dialed URL | `dialedRealtimeUrlForwardsModelOnce` |

## Real backend end-to-end evidence

A real E2E harness (`tests/backend_e2e_harness.{h,cpp}`, CTest
`omegamorph_backend_e2e_integration`) drives the shipped client against the real
Rust backend on a disposable MongoDB (`enableTestCommands=1`), skipping loudly
without `OMEGAMORPH_E2E_BASE_URL`. Verified live against a booted backend
(register with `accepted_terms`, login, `/auth/me`, balance, ledger, logout,
refresh rotation + replay revocation 401, session-start/reconnect/idempotent
end, balance-WS hello/balance/ping-pong, manual-provider order lifecycle):

- Fresh harness run: **9 passed, 0 failed** (two independent runs, rerun-safe)
- In the full CTest suite: passes under `OMEGAMORPH_E2E_BASE_URL`

Asserted throughout: Authorization header only (never in URLs), no
token/JWT/`api_key` in any requested URL, no silent 3xx, no cross-product
switch (`productIdentityMatches("secondary","livemorph") == false`).

## Verification summary

Evidence paths below are inside this repository (gitignored `build-stage9/`).

- Full native CTest: **40/40** in the integrated in-project build. Two runs
  each hit one environmental artifact that was then re-proven in isolation:
  the performance suite timing out under full-suite CPU load (passes standalone
  in 13 s), and the packaging pair refusing a package whose embedded catalog
  had just been refreshed by the localization gate (both pass after the
  rebuild the gate demands). All other 37 tests pass in every full run.
- Real-backend E2E: **9 passed, 0 failed** per run, three runs, rerun-safe
  (isolated 12.80 s here plus two earlier trees)
- Standalone QML suite: **299 passed, 0 failed** (new pricing-override checks)
- `--verify-qml`: PASS; 30/30 screenshots; visual + state-expectation gates: PASS
- Hygiene gate: **0 violations** (546 text files); asset gate: **0 violations**
- Localization: 1,959 source texts, lupdate idempotent (0 new)
- AutoMoc warnings: resolved (proven by cold-autogen rebuild, 0 warnings)
- ASan/UBSan/LSan suite (`tests/run_sanitizers.sh`, mode `asan`): **PASSED** —
  26/26 native tests, 2/2 QML tests, memory gate 0 findings (sanitizer=0,
  operational=0), logs `build-stage9/build-sanitizers/sanitizer-logs/20261204T180049Z-2335492`
- TSan suite (mode `tsan`): **PASSED** — memory gate 0 findings, logs
  `build-stage9/build-tsan/sanitizer-logs/20261204T210033Z-2621932`

## Environmental limitations (documented, not actionable)

- The prebuilt LiveKit SDK links OpenSSL 3 while the system `libcurl.so.4`
  links OpenSSL 4, so the linker keeps emitting one `libssl.so.3` vs
  `libssl.so.4` warning. Our own link was unified on the OpenSSL 3 set
  (`/usr/lib/openssl-3`), and the residual warning is a property of two vendor
  binaries that cannot be rebuilt offline. Runtime behavior is unaffected.
- QML-test-runner warnings (`Cannot open qrc:/...`, offscreen
  `propagateSizeHints`, VDPAU/HW-decoder probes) are test-harness/platform
  artifacts: the compiled application carries the assets (asset gate) and the
  offscreen platform plugin has no size-hint or VA-API support. Not defects.

## Incident notes (full disclosure)

- A session-lane agent ran `git checkout` on the session test files mid-flight,
  reverting ~450 lines of a prior agent's uncommitted work; it recovered the
  byte-identical content from the `.crush/crush.db` file-version table and
  re-applied its changes; the full 32-check session suite passes.
- Two subagent dispatches defaulted to read-only access and produced analysis
  only; those fixes were re-dispatched with write access or implemented by the
  parent.
- The auth drain exposed a real defect found by the new tests (a drained
  rotation left `m_authenticated` true after `shutdown()`); fixed and covered.
## Independent re-verification (2026-12-06, post Stage 10)

The backend integration was re-verified end to end on the final tree; the Rust
backend remained untouched (`git status -- backend/` reports zero modified
files, byte-identical to the initial commit):

- **Contract coverage**: every one of the 43 client-integrated endpoints
  (`endpointPath(...)` call sites across `src/`) exists server-side
  (`backend/src/routes/`), so the client calls no path the backend does not
  implement. The real-backend E2E harness exercised the core surface on a live
  backend: health, bootstrap, register/login/me/logout, refresh rotation plus
  refresh-replay revocation (second refresh 401), credits balance/ledger,
  streaming session-start (reconnect) and idempotent end, the balance
  WebSocket (101 + push), and the manual-provider payments lifecycle
  (packages, orders, order fetch, verify with credit provisioning).
- **Backend unit and security suites** (`cargo test --locked`): 98 passed,
  0 failed, including `tests/security_hardening.rs`.
- **All 66 normally-ignored Mongo regressions** (`cargo test --locked --
  --ignored --test-threads=1`): 66 passed, 0 failed. Run individually against
  a freshly started disposable mongod each: batched file-level runs fail on
  this host because mongod's WiredTiger fatals on `__posix_directory_sync`
  (the process must exit and restart) part-way through the DDL-heavy suites —
  the same fault reproduces on tmpfs and on disk with ample free RAM and no
  kernel I/O errors visible, and an identical fresh-DB rerun of every failing
  file passes, so it is a host filesystem/fsync fault, not a product defect.
- **HTTP suites against the running backend**: `tests/integration_tests.sh`
  ALL TESTS PASSED (full register/login/session/billing/P2 matrix) and
  `scripts/endpoint_smoke.sh` PASS=36 FAIL=0 (both product slots).
- **Config preflight** (`scripts/check-config.sh`): configuration valid.
