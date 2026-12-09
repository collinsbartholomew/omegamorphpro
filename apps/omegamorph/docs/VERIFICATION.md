# OmegaMorph verification

Run all commands from `apps/omegamorph`. Current build verification is Linux-only and uses one CPU with a hard 2 GB cgroup memory cap.

## Build and registered tests

```bash
cp .env.example .env
DECART_LIVEKIT_LOCAL_DIR=/absolute/livekit/prefix BUILD_TYPE=Debug ./build.sh
```

The helper configures the selected preset with Decart v0.3.3 and the supplied LiveKit v1.13.1 prefix, builds with `--parallel 1`, runs CTest, and performs the offscreen QML runtime pass. It requires `systemd-run`, `nice`, and `ionice`. Realtime tests use fake Decart drivers without network access while linking the production SDK; the unavailable-driver build is not a production fallback.

Run the complete registered suite again with:

```bash
systemd-run --user --scope --quiet -p MemoryMax=2G -p MemorySwapMax=0 -p CPUQuota=100% nice -n 10 ionice -c3 ctest --test-dir build --output-on-failure --parallel 1
```

The current LiveKit build registers 40 tests with CPack enabled (39 otherwise):

- `omegamorph_smoke` plus focused remediation and recovery tests.
- Native integration and validation suites covering frontend workflows, platform behavior, API/auth/failure injection, settings/security, account, catalog, LiveKit signaling/session/media, balance WebSocket behavior, presets, usage, billing, licenses, memory stress, persistence stress, native performance regressions, and install layout.
- `omegamorph_backend_e2e_integration`: real-backend end-to-end harness (health, bootstrap, register/login/me/balance/ledger/logout, refresh rotation plus replay revocation, streaming session-start/reconnect/idempotent end, balance WebSocket, manual-provider order lifecycle). It skips loudly without `OMEGAMORPH_E2E_BASE_URL`; set it to a reachable `http://127.0.0.1:<port>` base URL to enable it. API failures: 53/53. Session lifecycle: 32/32 (adds untrusted-realtime-URL, handshake-expiry rotation, and model-forwarding regressions).
- `omegamorph_qml_runtime`: application startup and route/dialog traversal through `OmegaMorph --verify-qml`.
- `omegamorph_qml_quick`: 298 Qt Quick Test checks, including registry/allowlist contracts, Stage 4 service states, Stage 5 accessibility, Stage 6 functional/visual coverage, Stage 7 lifecycle/layout regressions, Stage 8 UI-coverage/sibling-state checks, and backend-driven billing-rate display.
- `omegamorph_recovery_qml`: focused native recovery QML contracts.
- `omegamorph_qmllint`: Qt 6.12 qmllint over `qml/` and `tests/qml` as a registered lint gate.

The reproduced Repeat Stage 4 gate is 30/30 CTest tests passing; Repeat Stage 5 passes 37/37, Repeat Stage 7 passes 38/38 on the pre-UI-coherence tree, and Repeat Stage 8 passes 39/39 on the compacted tree with the added registered qmllint gate, Repeat Stage 9 (backend integration) passes 40/40 including the real-backend E2E harness and the packaging runtime gates, and Repeat Stage 10 (holistic UI relationship/style/layout repair) is green with 298 QML checks, 30/30 captures, ASan at zero findings, and the ThreadSanitizer lane at zero sanitizer findings on the final tree (two genuine races found by the lanes were fixed; the lane's last run kept only an operational 60 s startup-ceiling failure that passes standalone under instrumentation and is documented in `docs/REPEAT_STAGE10_UI_RELATIONSHIP_RESULTS.md`). The full native CTest count on the final tree is 39/39 including the real-backend E2E harness and both packaging lanes. The frontend suite passes 12/12 checks, the platform suite passes 25/25, API failure injection passes 53/53, session lifecycle passes 32/32, memory stress passes 13/13, persistence stress passes 13/13, and native performance regression passes 20/20 including setup and cleanup. Repeat Stage 8 details are in `docs/REPEAT_STAGE8_UI_COHERENCE_RESULTS.md`; Stage 9 backend-integration details, the full defect table, and the real-backend E2E evidence are in `docs/REPEAT_STAGE9_BACKEND_INTEGRATION_RESULTS.md`; the Stage 10 holistic UI repair record is in `docs/REPEAT_STAGE10_UI_RELATIONSHIP_RESULTS.md`; earlier repeat evidence is in `docs/REPEAT_STAGE4_RESULTS.md`, `docs/REPEAT_STAGE5_RESULTS.md`, and `docs/REPEAT_STAGE6_RESULTS.md`, and `docs/REPEAT_STAGE7_RESULTS.md`.

## Direct QML checks

Use the Qt 6.12 tools, not the older `/usr/bin` compatibility tools:

```bash
systemd-run --user --scope --quiet -p MemoryMax=2G -p MemorySwapMax=0 -p CPUQuota=100% nice -n 10 ionice -c3 /bin/sh -c 'QT_QPA_PLATFORM=offscreen QT_QUICK_CONTROLS_STYLE=Basic /usr/lib/qt6/bin/qmltestrunner -input tests/qml -import tests/qml/imports'
systemd-run --user --scope --quiet -p MemoryMax=2G -p MemorySwapMax=0 -p CPUQuota=100% nice -n 10 ionice -c3 /bin/sh -c 'QT_QPA_PLATFORM=offscreen ./build/bin/OmegaMorph --verify-qml'
```

The shared visual descriptors are in `tests/visual/states.json`, Stage 3 descriptors are in `tests/visual/stage3-states.json`, Stage 4 service-state descriptors are in `tests/visual/stage4-states.json`, and the real capture matrix is in `tests/visual/stage6-states.json`. `tests/qml/tst_visual.qml` exercises the desktop, tablet, and mobile layout contracts; `tests/qml/tst_stage4_services.qml` covers Stage 4 states and `tests/qml/tst_stage6_functional.qml` plus `tests/qml/tst_stage6_visual.qml` cover the Stage 6 states. The native `--shot` mode captured all 30 PNGs; `tests/visual/verify_visual.py` validates structure, dimensions, hashes, drift, staleness, and blank/duplicate frames. `tests/visual/check_state_expectations.py` cross-checks manifest expectations with native capture routing and the QML route matrix. `tests/visual/approved-defects.json` records only reviewed open/fixed/withdrawn defects and never approves shipping; removal requires a production fix, passing assertions, and fresh human-reviewed captures.

## Real screenshots and package runtime

```bash
tests/visual/capture.sh /absolute/path/to/OmegaMorph /absolute/path/to/stage6-shots
python3 tests/visual/verify_visual.py --selftest
python3 tests/package_runtime_integration.py --root . --build-dir /absolute/build --livekit-dir /absolute/livekit/prefix --output-dir /absolute/package-output
python3 tests/package_runtime_integration.py --selftest
```

The screenshot runner captures 30 native PNGs and validates all of them. The package runner creates and hashes a relocatable Linux tarball, then verifies QML startup after relocation. These are not clean-machine dependency, GPU/display, hardware, or provider certifications. The Repeat Stage 10 accepted capture set and visual verdict are recorded at `apps/omegamorph/build-stage9/shots-final5`; PNG hashes are not golden-image approvals and physical human release review remains unperformed.

## Sanitizers and memory findings

```bash
tests/run_sanitizers.sh '^(omegamorph_smoke|omegamorph_realtime_signaling_integration|omegamorph_session_controller_integration|omegamorph_media_controller_integration|omegamorph_memory_stress_integration)$'
python3 tests/check_memory.py --log /absolute/sanitizer-log --summary
python3 tests/check_memory.py --selftest
```

The sanitizer runner builds offline with ASan/UBSan/LSan, preserves per-step logs and exit statuses, and rejects incomplete runs. `OMEGAMORPH_SANITIZER_MODE=tsan` selects the separate `build-tsan` ThreadSanitizer lane with its own marker; mode changes cannot share a resume build. If an outer process terminates a lengthy build, `OMEGAMORPH_SANITIZER_RESUME=1` reuses the existing instrumented build without `--fresh`; configure, incremental build, and every test phase still run and receive fresh status/log files. QML and recovery-QML suites have narrowly scoped known third-party Qt function suppressions; native tests run without suppression. Seeded application-leak and TSan race controls prove findings remain detectable. A green run requires `runner.exit=0`, all step statuses 0/0, and zero memory findings. The instrumented native filter covers 26 tests and the QML filter covers `omegamorph_qml_quick` plus `omegamorph_recovery_qml`; `omegamorph_qml_runtime` and the configure/packaging helpers run in the normal suite and are not claimed as instrumented coverage. Generic sanitizer builds disable live libsecret so tests cannot access host credentials; a dedicated native-double ASan build verifies the native wipe/free contract separately. A full TSan run is separate evidence and is not implied by an ASan/UBSan/LSan pass.

## Asset integrity and local-only hygiene

```bash
python3 tests/check_assets.py --root .
python3 tests/check_assets.py --selftest
python3 tests/check_hygiene.py --root .
python3 tests/check_hygiene.py --selftest
python3 tests/check_packaging.py --root .
python3 tests/check_packaging.py --selftest
```

The asset gate verifies QRC coverage, manifest coverage, sizes, SHA-256 hashes, duplicate content, production resource references, deployment/analytics hygiene, and known-absent media. Regenerate the manifest only after intentional asset changes:

```bash
python3 tests/check_assets.py --root . --generate
```

The hygiene gate rejects browser-runtime artifacts, original deployment references, analytics, hardcoded remote runtime URLs, secrets, missing QML registration, singleton metadata errors, and prohibited motion elements. Its `I18N-LUPDATE-NEW`, `I18N-LUPDATE-REMOVED`, and `I18N-LUPDATE-FAILED` rules also copy the catalog into scratch and require two consecutive zero-new lupdate results without modifying the source catalog. Its self-test must remain green after checker changes.

## Localization

After adding or changing user-visible strings:

```bash
systemd-run --user --scope --quiet -p MemoryMax=2G -p MemorySwapMax=0 -p CPUQuota=100% nice -n 10 ionice -c3 /usr/lib/qt6/bin/lupdate qml src -ts i18n/omegamorph_en.ts -no-obsolete
```

A repeated update must report zero new source texts. Rebuild afterward so the embedded catalog and generated translations are refreshed. Run `python3 tests/check_i18n_production.py` for the hermetic real-catalog, real-QML non-English regression: it compiles its harness on demand and verifies baseline English, loopback translation, cache persistence/reload with zero further requests, and a negative control that must fail.
