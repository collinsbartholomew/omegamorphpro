# Repeat Stage 4 results: services/API/LiveKit/persistence DONE

Repeat Stage 4 used exactly 16 agents across four NVIDIA providers (four per provider), with the original distribution of 8 `moonshotai/kimi-k3.1-pro`, 2 `mistralai/mistral-large-4-1t-a52b`, 2 `stepfun-ai/step-5-preview`, 2 `z-ai/glm-5.3-flash`, and 2 `minimaxai/minimax-m3.1-flash`. Failed lanes were resumed within their existing agent identities and allowed model set; no replacement agents were added.

The independent cross-service auditor's initial `NOT_DONE` findings were repaired in the same lanes. Its final source revalidation is `DONE`: all original P1/P2/P3 contract findings and the four follow-up residuals are closed. No Rust/backend files or Git metadata were edited by this work.

## Contract repairs completed

- Product tenancy is validated with `ApiClient::productIdentityMatches`. Bootstrap rejects unknown/primary-fallback identities before configuration or authenticated startup traffic; restored credentials remain stored until a valid tenant is confirmed. License status/activation accepts canonical renamed-secondary identities without admitting LiveMorph.
- `decart.allowed_models` now flows through AppController, exact canonical QML offers, and every SessionController start/reconnect/rotation/response guard. `lucy-latest` resolves to `lucy-2.6`; accepted-empty produces no fabricated selection; Batch/API/About retain their recovered registry behavior.
- `BalanceWebSocketClient` implements `/api/v1/ws` bearer-header authentication, product/user envelope checks, hello/balance/config updates, JSON and protocol ping/pong, bounded reconnect and bearer rotation, and forced-disconnect latching. Main wires live billing updates, bootstrap refresh, and session termination without coupling this socket to Decart media.
- Realtime uses the validated backend-issued proxy path and official Decart SDK `/v1/stream` flow. Same-intent credential rotation, separate room credentials, bounded latest-wins capture, callback lifetime, independent sink fanout, external destruction, recording isolation, and honest `iceState() == "unavailable"` are covered. No raw SDP/trickle ICE or GStreamer path was introduced.
- Operation-aware recursive QML redaction covers nested license/payment credentials and snake_case variants while preserving native credential flow and public health metadata. Billing orders no longer persist or emit provider secrets, live pushes supersede older HTTP snapshots, untrusted references are rejected, and known `creating` orders cannot issue a futile cancel.
- Auth/settings/preset persistence repairs cover secure-store outage recovery, password-echo prevention, organization-fallback isolation, sticky QSettings recovery, retry server-id preservation, superseding stale jobs, and hermetic storage tests. Locale selection is no longer overwritten by the currently displayed language during startup/download.
- Backend `{product}://payments/return?reference=…&order_id=…` and legacy `omegamorph://payment/{id}` links share strict validation. Accepted bootstrap canonical product schemes are registered for native delivery, including deferred cold-start links. OS package declaration of canonical schemes is assigned to Repeat Stage 5.
- Contract documentation now distinguishes SDK 0.3.3's single-use WebSocket query `api_key` from user JWTs, records path-only logging, corrects room-credential timing and the 6 MiB reference cap, enumerates callerless optional typed routes, and documents the new balance channel and payment-return forms.

## Reproduced central verification

All final commands used `/home/omega/tmp-build/om-livekit`, explicit Qt 6.12.1 tools, one CPU, and a 2 GB cgroup memory cap.

- Offline strict build: PASS (`/home/omega/tmp-build/r2-stage4-build-definitive.log`).
- Complete CTest suite: **30/30 pass** in 384.39 seconds (`/home/omega/tmp-build/r2-stage4-ctest-definitive.log`).
- Full Qt Quick suite: **241/241 pass** (`/home/omega/tmp-build/om-livekit/Testing/Temporary/LastTest.log`).
- Native QML runtime traversal: `OmegaMorph --verify-qml` PASS.
- Final native screenshot matrix: **30/30 real PNG captures** at `/home/omega/tmp-build/r2-stage4-shots-final`; structure, dimensions, hashes, and evidence JSON validated (`r2-stage4-visual-final.log`).
- Localization: **1,935 source texts**, with **0 new** on both repeated final updates (`r2-stage4-lupdate-final-first.log` and `r2-stage4-lupdate-final-second.log`).
- Assets: 150 files, 47,573,072 bytes, 53 production references, zero unresolved paths or integrity violations.
- Hygiene: zero violations across 502 text files and 144 binary assets.
- Packaging metadata/static gate: PASS for Android/iOS metadata and Windows/macOS/Linux/OpenBSD checks.
- Visual verifier self-test: **3/3 classes pass**.

Key focused evidence reproduced by the lanes includes ApiClient **85/85**, AuthSession **17/17**, SessionController **18/18**, LiveKit remediation **10/10** plus transport performance **9/9**, MediaController **16/16** plus performance **11/11**, BalanceWebSocket **9/9**, integration/frontend/memory/API-failure aggregate **55/55**, Settings/SecureStore **41/41**, UsageModel **20/20**, BillingModel **24/24**, LicenseController **7/7**, AccountServices **5/5**, ModelRegistry **7/7**, Platform **17/17**, and API failure **37/37**. The focused Stage 3 QML registry/allowlist suite is **19/19**. Central CTest reruns all registered targets after integration.

The final build retains the known non-fatal LiveKit OpenSSL 3/system OpenSSL 4 coexistence linker warnings and benign headless VDPAU/test-harness resource warnings. Concurrent focused builds occasionally damaged shared Ninja state; final evidence comes from the clean, serialized central rebuild and full CTest run above, not those interrupted attempts.

## Scope limits and remaining work

Evidence is Linux-only with loopback HTTP/WebSocket and fake Decart drivers linked against the real SDK. No real provider, physical camera, TURN/CGNAT path, external payment, native Windows/macOS/mobile/OpenBSD build, screen-reader session, or clean-machine/oldest-distribution package was verified. Production video recording still has frame fanout/lifecycle coverage but no production writer. Native OS package registration for canonical product URL schemes belongs to Repeat Stage 5, alongside platform packaging/accessibility revalidation.

The external `.git` reinitialization described in `REPEAT_STAGE3_RESULTS.md` still prevents a valid comparison or `git diff --check` against `bd0568a`; the source tree remains intact and no commit was created by this work.
