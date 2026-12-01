# Stage 4 verification evidence

Completed frontend services, API mappings, native persistence, account/license/billing/preset workflows, and the LiveKit realtime migration with 16 assigned agent lanes plus integration repair. OmegaMorph now uses the official Decart C++ SDK v0.3.3 and LiveKit C++ SDK v1.13.1 through one shared native session. Raw SDP/ICE orchestration and the obsolete GStreamer peer path are not used.

## Reproduced verification

Verified on Linux with Qt 6.12.1, one CPU, and a hard 2 GB cgroup memory cap using the offline build at `/home/omega/tmp-build/om-livekit`:

- Offline CMake configure and full strict build: PASS with real Decart/LiveKit SDK linkage.
- Full CTest: **21/21 tests pass**, including the new `omegamorph_frontend_integration` target and both QML gates.
- New `tests/frontend_integration.cpp`: **10/10 pass** (eight workflows plus setup/cleanup): auth login/refresh/logout; LiveKit credential creation and same-intent rotation; license activation/status and one-time secret consumption; billing packages/order/provisioning/balance; preset server create/update/delete and persistence; ledger download and usage aggregation; support/profile/export/delete/reset; malformed responses, delayed cancellation, and idempotent shutdown.
- New `tests/qml/tst_stage4_services.qml`: **8/8 pass** (six service-state tests plus setup/cleanup). Full Qt Quick suite: **131/131 pass**.
- Service suites reproduced in the full gate: ApiClient 45, AuthSession 13, AccountServices 5, ModelRegistry 7, RealtimeSignaling 8, SessionController 10, MediaController 15, PresetModel 16, PresetSync 5, UsageModel 8, BillingModel 16, LicenseController 6, and Settings/SecureStore 36 passing checks.
- `OmegaMorph --verify-qml`: PASS across the native route/dialog traversal.
- Assets: 150 files, 47,573,072 bytes, 53 production references, zero unresolved paths or integrity violations. Asset self-test: all 16 cases pass.
- Hygiene: zero violations across 253 text files and 144 binary assets; all 17 self-test violation classes pass.
- Localization: 1,841 source texts; the repeated `lupdate` reports zero new texts. The embedded catalog was rebuilt and the full 21-test suite was rerun successfully afterward.
- `tests/visual/stage4-states.json`: six Stage 4 service-state descriptors across desktop, tablet, and mobile form factors. These are executable QML evidence descriptors, not a captured screenshot matrix.

The full build emits the existing LiveKit OpenSSL 3/system OpenSSL 4 coexistence linker warnings; all application and test targets link and pass.

## LiveKit behavior covered

The tests verify REST-issued single-use credentials, separation from the user JWT, same-intent credential rotation on reconnect, shared session attachment, prompt delivery, fake-driver frame/capture paths, independent sink ownership, external-session destruction safety, bounded reconnect behavior, terminal platform-budget errors, first-frame watchdog behavior, and idempotent teardown. Production transport is linked against the official SDK; fake drivers exist only in tests.

## Limitations

No physical camera, real Decart/LiveKit provider session, real TURN/CGNAT path, external payment provider, native Windows/macOS/OpenBSD/mobile build, sanitizer pass, or screenshot matrix was verified in this stage. HTTP evidence uses deterministic loopback servers and realtime evidence uses fake drivers. Unsupported server contracts remain honestly disabled.

Original Git metadata was restored from `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH.legacy-live-20261125-072929` after the earlier documented backup path was found absent. `HEAD` is `master` at `bd0568a`; only the index was reset and working files were preserved. The replacement metadata is retained at `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH.replacement-stage4-20261126-121510`. No commit was made and no Rust backend source was edited by this work.

Stage 5 owns cross-platform behavior, accessibility, and packaging. Stage 6 owns comprehensive functional/visual/memory testing. Stage 7 owns final auditing, optimization, repair, and production-readiness verification.
