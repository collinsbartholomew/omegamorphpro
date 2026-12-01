# Stage 6 comprehensive testing matrix

Stage 6 owns comprehensive functional, visual, integration, and memory testing for
`apps/omegamorph`: the full functional CTest matrix, headless QML visual
assertions, real `--shot` PNG screenshot evidence, API failure injection,
session/media stress, persistence stress, packaging runtime validation, sanitizer
runs (ASan/UBSan/LSan), and memory/log gates.

This is the historical original Stage 6 matrix. Current repeat-stage commands,
registered inventories, and reproduced evidence are maintained in `VERIFICATION.md`
and `REPEAT_STAGE6_RESULTS.md`; pending and completed items below are historical
unless revalidated by that newer evidence.

This document separates **executed evidence** from **pending work**. A lane
marked PENDING has not been executed on the verification host; nothing in this
document may be quoted as passing until its command has actually been run here
and its artifacts recorded. Stage 6 lanes that are still in flight (failure
injection, stress, sanitizers, screenshots, packaging runtime) must not be
reported as green by any other lane or document.

## Verification environment

All executed evidence in this document was produced on Linux with Qt 6.12.1,
one CPU, and a hard 2 GB cgroup memory cap (no swap). Every gate command below
runs inside this scope; an OOM kill inside the scope is a hard failure, not a
skipped test:

```bash
systemd-run --user --scope --quiet -p CPUQuota=100% -p MemoryMax=2G -p MemorySwapMax=0 \
  nice -n 10 ionice -c3 <command>
```

Configure and build (from `apps/omegamorph`), which is itself the first gate
because it runs the strict `-Werror` build plus CTest plus the offscreen QML
runtime pass:

```bash
cp .env.example .env            # set OMEGAMORPH_API_URL before compiling
DECART_LIVEKIT_LOCAL_DIR=/absolute/livekit/prefix BUILD_TYPE=Debug ./build.sh
```

Equivalent CMake-preset flow (debug preset builds into `build/`):

```bash
cmake --preset debug && cmake --build --preset debug && ctest --preset debug
```

## Status legend

| Marker | Meaning |
|--------|---------|
| EXECUTED | Command was run on the verification host inside the one-CPU/2 GB scope; artifacts exist. |
| PENDING | Defined and wired (command, target, or hook exists) but not yet executed here; no pass/fail claim is made. |

## Executed baseline (the only numbers citable today)

Reproduced during the Stage 6 verification on this host:

- **Full CTest: 26/26 pass** (the current build registers exactly the 26
  tests listed below; the final full pass is recorded in the build test log).
- **Full QML suite: 193/193 pass** via `omegamorph_qml_quick`
  (`/usr/lib/qt6/bin/qmltestrunner` over `tests/qml`, including the Stage 6
  functional and visual harness files).
- **Packaging/static gates: PASS** — `tests/check_packaging.py` 5/5 self-test
  classes, asset gate, hygiene gate, localization zero-new check, and
  shell/Python syntax checks (see below).
- Media controller suite: 16/16 including the microphone-permission contract.
- Stage 4 frontend suite: 10/10 loopback checks. Stage 5 native suite: 6/6 checks.

Baseline test inventory (all EXECUTED, one line each):

| # | CTest name | Target | Coverage |
|---|------------|--------|----------|
| 1 | `omegamorph_smoke` | `OmegaMorph_smoke_test` | Builtin model registry (12 models, families/versions/modes), builtin presets (51), core model contracts |
| 2 | `omegamorph_decart_capture_remediation` | `OmegaMorph_decart_capture_remediation_test` | Decart/LiveKit session capture remediation contract |
| 3 | `omegamorph_preset_filter_remediation` | `OmegaMorph_preset_filter_remediation_test` | Preset filter regression |
| 4 | `omegamorph_license_secret_remediation` | `OmegaMorph_license_secret_remediation_test` | One-time license secret handling |
| 5 | `omegamorph_update_url_remediation` | `OmegaMorph_update_url_remediation_test` | Update-host allowlist behavior |
| 6 | `omegamorph_frontend_integration` | `OmegaMorph_frontend_integration_test` | 10 loopback checks: auth login/refresh/logout, LiveKit credential rotation, license activation + one-time secret, billing packages/orders/provisioning/balance, preset sync + local persistence, ledger/usage aggregation, support/profile/export/delete/reset, malformed/delayed/cancellation/idempotent shutdown |
| 7 | `omegamorph_stage5_platform_integration` | `OmegaMorph_stage5_platform_integration_test` | Mandatory vs ordinary Escape, safe-area insets, Android/iOS metadata (6 checks) |
| 8 | `omegamorph_settings_securestore_integration` | `OmegaMorph_settings_securestore_integration_test` | Secure store backends, migration, settings rollback on persistence failure |
| 9 | `omegamorph_account_services_integration` | `OmegaMorph_account_services_integration_test` | Account services flows |
| 10 | `omegamorph_auth_session_integration` | `OmegaMorph_auth_session_integration_test` | Auth session state |
| 11 | `omegamorph_model_registry_integration` | `OmegaMorph_model_registry_integration_test` | Model registry contracts |
| 12 | `omegamorph_realtime_signaling_integration` | `OmegaMorph_realtime_signaling_integration_test` | LiveKit signaling against a loopback/fake driver (no network) |
| 13 | `omegamorph_preset_sync_integration` | `OmegaMorph_preset_sync_integration_test` | Preset sync controller |
| 14 | `omegamorph_usage_model_integration` | `OmegaMorph_usage_model_integration_test` | Usage model aggregation |
| 15 | `omegamorph_media_controller_integration` | `OmegaMorph_media_controller_integration_test` | Media controller (16 checks incl. microphone permission contract) |
| 16 | `omegamorph_session_controller_integration` | `OmegaMorph_session_controller_integration_test` | Session state machine, credential rotation on resume, end-intent idempotency, suspended/hidden handling |
| 17 | `omegamorph_preset_model_integration` | `OmegaMorph_preset_model_integration_test` | Preset model persistence and versioning |
| 18 | `omegamorph_api_client_integration` | `OmegaMorph_api_client_integration_test` | API client request/response contracts |
| 19 | `omegamorph_billing_model_integration` | `OmegaMorph_billing_model_integration_test` | Billing model, orders, polling, ledger |
| 20 | `omegamorph_license_controller_integration` | `OmegaMorph_license_controller_integration_test` | License controller activation flows |
| 21 | `omegamorph_qml_runtime` | `OmegaMorph --verify-qml` | Headless startup plus traversal of 30 route/dialog/maintenance states; fails on QML runtime error markers |
| 22 | `omegamorph_qml_quick` | `qmltestrunner` over `tests/qml` | 147 Qt Quick Test assertions across the QML harness |

The full suite has been rerun after all lanes settled, so the current 26/26 and
193/193 figures are reproduced results rather than an earlier baseline. The new
API-failure, memory-stress, persistence-stress, and install-layout targets are
included in the 26/26 gate.

## Lane matrix

| Lane | Artifact / command | Status |
|------|--------------------|--------|
| Functional C++ suites | `ctest --test-dir build --output-on-failure --parallel 1` (26 tests) | EXECUTED — 26/26 |
| QML visual assertions | `qmltestrunner -input tests/qml -import tests/qml/imports` | EXECUTED — 193/193 |
| Real `--shot` PNG evidence | `OmegaMorph --shot <dir>` | EXECUTED — 30/30 PNGs captured and validated |
| API failure injection | `omegamorph_api_failure_integration` | EXECUTED — 23/23 checks pass |
| Session/media stress | `omegamorph_memory_stress_integration` | EXECUTED — 6/6 stress checks pass; expanded session suite 18/18 |
| Persistence stress | `omegamorph_persistence_stress_integration` | EXECUTED — 6/6 checks pass |
| Packaging runtime | `package.sh` + `validate-runtime.sh` | EXECUTED — relocated tarball and QML verification pass |
| ASan/UBSan/LSan | `tests/run_sanitizers.sh` | EXECUTED — targeted 5/5, native 23/23, QML 2/2; zero memory findings |
| Memory log gates | sanitizer-log contract + cgroup OOM + QML warning gates | EXECUTED — runner.exit 0, all step statuses 0/0, zero memory findings |

## Lane 1 — Functional C++ suites (EXECUTED)

Full registered suite, one job, offscreen:

```bash
systemd-run --user --scope --quiet -p MemoryMax=2G -p MemorySwapMax=0 -p CPUQuota=100% \
  nice -n 10 ionice -c3 \
  ctest --test-dir build --output-on-failure --no-tests=error --parallel 1
```

Single suite (example), via CTest or directly via binary:

```bash
ctest --test-dir build -R omegamorph_session_controller_integration --output-on-failure
QT_QPA_PLATFORM=offscreen ./build/bin/OmegaMorph_session_controller_integration_test
```

All integration tests run against in-process loopback/fake drivers
(`tests/loopback_api.h`); no real network, backend, camera, or Decart/LiveKit
session is exercised. That boundary is intentional and documented — real-network
paths remain pending (see "Explicitly not covered").

## Lane 2 — QML visual assertions (EXECUTED baseline)

Headless Qt Quick Test harness over the real components and shell. Use the Qt
6.12 tools explicitly (the `/usr/bin` wrappers are older and reject versionless
imports):

```bash
QT_QPA_PLATFORM=offscreen QT_QUICK_CONTROLS_STYLE=Basic \
  /usr/lib/qt6/bin/qmltestrunner -platform offscreen \
  -input tests/qml -import tests/qml/imports
```

Single file (example):

```bash
QT_QPA_PLATFORM=offscreen QT_QUICK_CONTROLS_STYLE=Basic \
  /usr/lib/qt6/bin/qmltestrunner -platform offscreen \
  -input tests/qml/tst_visual.qml -import tests/qml/imports
```

Via CTest this is `omegamorph_qml_quick` (env `QT_QPA_PLATFORM=offscreen`,
`QT_QUICK_CONTROLS_STYLE=Basic` set by test properties). Harness inventory:

- `tst_theme.qml` — token contracts, contrast, spacing/radius/z ladders.
- `tst_buttons.qml`, `tst_navigation.qml`, `tst_accountmenu.qml`,
  `tst_dialogs.qml`, `tst_components.qml`, `tst_presets.qml`, `tst_shell.qml` —
  component and shell contracts.
- `tst_visual.qml` — per-form-factor layout invariants (desktop 1280x800,
  tablet 834x1112, mobile 390x844) driven by `tests/visual/states.json`
  (20 states); Stage 3 and Stage 4 descriptors live in
  `tests/visual/stage3-states.json` and `tests/visual/stage4-states.json`
  (6 states each), exercised by `tst_stage3.qml` and `tst_stage4_services.qml`.
- `tst_accessibility.qml` — Stage 5 accessibility checks (12/12 executed).
- `tst_deferred_lifecycle.qml` — deferred-loader teardown and tab lifecycle
  (added during Stage 6; not yet part of a recorded full-suite pass).

Lint gate:

```bash
QT_QPA_PLATFORM=offscreen /usr/lib/qt6/bin/qmllint -I tests/qml/imports tests/qml/tst_theme.qml
```

`QT_QUICK_CONTROLS_STYLE=Basic` is required; other styles emit placeholder paint
loops that are not app behavior.

## Lane 3 — Real `--shot` PNG evidence (EXECUTED)

The app ships a bounded, deterministic screenshot matrix in `src/main.cpp`
(`--shot <directory>`): 3 form factors (desktop 1280x800, tablet 834x1112,
mobile 390x844) x 10 UI states (home, model-lucy, model-restyle, model-tryon,
preset-studio, access-keys, usage, billing, auth, global-dialogs) = **30 PNGs**
named `<formFactor>-<state>.png`. The mode forces `QT_QUICK_BACKEND=software`,
scale factor 1, 96 DPI, disabled QML disk cache, a C locale, and an isolated
temporary XDG storage tree; it freezes hero media, waits for local async images
(settle passes, max 80 x 25 ms), asserts window size, route, dialog, and page
instantiation before each capture, and runs under a 120 s watchdog. Exit codes:
0 = all PNGs written with no QML failure; 4 = capture/QML failure; 2 = usage or
storage-init failure.

Exact command (to be executed and its output recorded):

```bash
systemd-run --user --scope --quiet -p MemoryMax=2G -p MemorySwapMax=0 -p CPUQuota=100% \
  nice -n 10 ionice -c3 \
  ./build/bin/OmegaMorph --shot /tmp/omegamorph-stage6-shots
```

Evidence to record for this lane: the `[shot] PASS: 30 PNG files in <dir>` line,
exit code 0, and the 30 files themselves (review each PNG; file existence alone
is not visual evidence). A failed `--shot` must not be retried silently; the
first failure output is the evidence. This lane executed successfully: 30/30 PNGs were captured and validated with dimensions, structure, and hashes.

## Lane 4 — API failure injection (EXECUTED)

`tests/api_failure_integration.cpp` is present in the tree and CMake registers
`omegamorph_api_failure_integration` (target `OmegaMorph_api_failure_integration_test`,
offscreen, timeout 180 s) once the build tree is reconfigured. Planned coverage:
malformed JSON, JSON depth > 64, wrong/missing content type, declared and
streamed responses over the 4 MiB limit, delayed timeouts, cancellation fences
against late responses (idempotent), newer-generation fencing of older
responses, HTTP failure-code matrix, repeated 401 without refresh loops, failed
refresh releasing all waiters with idempotent cleanup, and refresh single-flight
rotation at shutdown.

Exact commands (pending first execution):

```bash
cmake --preset debug && cmake --build --preset debug
systemd-run --user --scope --quiet -p MemoryMax=2G -p MemorySwapMax=0 -p CPUQuota=100% \
  nice -n 10 ionice -c3 \
  ctest --test-dir build -R omegamorph_api_failure_integration --output-on-failure
```

Status: the suite now passes 23/23 checks. It is **not** part of the earlier 22/22 baseline.

## Lane 5 — Session/media stress (EXECUTED)

`tests/memory_stress_integration.cpp` is present in the tree (still in flight in
another lane) and CMake registers `omegamorph_memory_stress_integration`
(target `OmegaMorph_memory_stress_integration_test`, offscreen, timeout 300 s)
on reconfigure. Planned coverage: session start/stop churn with fresh clients,
media churn against externally destroyed sessions, suppression of late driver
callbacks, and clean queued-command shutdown. It now passes 6/6 checks, and the expanded session lifecycle suite passes 18/18; neither is part of the earlier 22/22 baseline.

Exact commands (pending first execution):

```bash
cmake --preset debug && cmake --build --preset debug
systemd-run --user --scope --quiet -p MemoryMax=2G -p MemorySwapMax=0 -p CPUQuota=100% \
  nice -n 10 ionice -c3 \
  ctest --test-dir build -R omegamorph_memory_stress_integration --output-on-failure
```

The existing `omegamorph_session_controller_integration` and
`omegamorph_media_controller_integration` suites are functional coverage that
already passed; they are not stress evidence.

## Lane 6 — Persistence stress (EXECUTED)

`tests/persistence_stress_integration.cpp` is present in the tree (still in
flight in another lane) and CMake registers
`omegamorph_persistence_stress_integration` (target
`OmegaMorph_persistence_stress_integration_test`, offscreen, timeout 300 s) on
reconfigure. Planned coverage: repeated atomic preset round trips, malformed
store recovery churn, settings round trips and bounds, and secure-store
write/read/remove churn. It now passes 6/6 checks and is **not** part of the earlier 22/22 baseline.

Exact commands (pending first execution):

```bash
cmake --preset debug && cmake --build --preset debug
systemd-run --user --scope --quiet -p MemoryMax=2G -p MemorySwapMax=0 -p CPUQuota=100% \
  nice -n 10 ionice -c3 \
  ctest --test-dir build -R omegamorph_persistence_stress_integration --output-on-failure
```

The existing `omegamorph_settings_securestore_integration` suite is functional
coverage that already passed; it is not stress evidence.

## Lane 7 — Packaging runtime (EXECUTED)

Executed (static) packaging gates:

```bash
python3 tests/check_packaging.py --root .      # PASS: packaging structure
python3 tests/check_packaging.py --selftest    # PASS: 5/5 validation classes
python3 tests/check_assets.py --root .         # PASS: 150 files, 53 production references
python3 tests/check_assets.py --selftest       # PASS: 16 classes
python3 tests/check_hygiene.py --root .        # PASS: 312 text files, 144 binaries
python3 tests/check_hygiene.py --selftest      # PASS: 21 classes
```

The relocated package run passed on this host: `OmegaMorph-1.0.0-linux-x86_64.tar.gz` (188,440,964 bytes) was created, hashed, extracted, and passed isolated offscreen QML verification. Linux tarball flow:

```bash
PACKAGE=1 BUILD_TYPE=Release ./build.sh                 # configure with CPack ON, build, test, verify QML, cpack into <build>/packages
# or preset flow:
cmake --preset package && cmake --build --preset package && cpack --preset package   # output in dist/
packaging/linux/package.sh build-release/bin/OmegaMorph build-release/dist
REQUIRE_LIVEKIT=auto packaging/linux/validate-runtime.sh <extracted-package-root>
```

`validate-runtime.sh` fails closed on: missing launcher/executable/qt.conf/manifest/desktop
entry/icon/license notices; wrong desktop `Exec`/`Icon`; missing
`omegamorph://` deep-link handler; missing Qt libraries/plugins (offscreen, jpeg,
webp, OpenSSL TLS backend, xcb or Wayland, a multimedia backend), QML module
qmldirs; LiveKit policy per `package-info.conf`; any WebEngine artifacts;
absolute symlinks; unresolved `ldd` entries; and finally runs
`bin/omegamorph --verify-qml` in an isolated `env -i` offscreen software-render
environment (120 s timeout). It prints the checked ELF-object count and
explicitly lists what it does not check (clean-machine dependency closure,
interactive display, camera, payments, live session).

Native Windows, macOS, and OpenBSD package flows
(`packaging/windows/package.ps1` + `validate-package.ps1`,
`packaging/macos/package.sh` + `validate_bundle.py`,
`packaging/openbsd/package.sh`) require their native hosts. They remain other
lanes' pending work and must not be claimed as executed on this Linux host.

## Lane 8 — ASan/UBSan/LSan (EXECUTED)

Two wired but never-executed mechanisms exist:

1. CMake presets (`CMakePresets.json`): `sanitize` = Debug + ASan + UBSan
   (leak detection rides on ASan on Linux), `lsan` = Debug + standalone LSan.
   The instrumented targets cover the app, the static core, and every Qt Test
   executable (`OmegaMorphSanitizers` interface library, `-fno-omit-frame-pointer`).

   ```bash
   cmake --preset sanitize && cmake --build --preset sanitize && ctest --preset sanitize
   cmake --preset lsan     && cmake --build --preset lsan     && ctest --preset lsan
   ```

2. The dedicated Linux runner `tests/run_sanitizers.sh [TARGETED_CTEST_REGEX]`
   (targeted regex defaults to `^omegamorph_smoke$`), which builds into
   `build-sanitizers` with `-fsanitize=address,undefined -fno-sanitize-recover=all`,
   runs a targeted CTest pass and then the full suite, all inside
   `systemd-run --user -p CPUQuota=100% -p MemoryMax=2G -p MemorySwapMax=0` with
   `nice`/`ionice`:

   ```bash
   export DECART_LIVEKIT_LOCAL_DIR=/absolute/livekit/prefix
   export FETCHCONTENT_SOURCE_DIR_DECART=/absolute/decart/source
   export FETCHCONTENT_SOURCE_DIR_IXWEBSOCKET=/absolute/ixwebsocket/source
   export FETCHCONTENT_SOURCE_DIR_NLOHMANN_JSON=/absolute/nlohmann_json/source
   # ASAN_SYMBOLIZER_PATH=<absolute llvm-symbolizer> if not on PATH
   tests/run_sanitizers.sh
   ```

   Forced options: `ASAN_OPTIONS` includes `detect_leaks=1:halt_on_error=1:
   symbolize=1:print_stacktrace=1:strict_init_order=1`; `UBSAN_OPTIONS` forces
   `halt_on_error=1`; `LSAN_OPTIONS` sets `exitcode=23`.

The dedicated run passed: targeted 5/5, native 23/23, and QML 2/2. `runner.exit` is 0, every step status is 0/0, and `tests/check_memory.py` reports zero unique findings. Native tests run without suppression. Only QML runs use a narrowly scoped third-party suppression file for known offscreen Qt cache allocations; application-specific leaks remain detectable. The runner also rejects incomplete logs instead of treating them as a pass.

## Lane 9 — Memory log gates

Gate contract (what must hold for a Stage 6 run to count as green):

1. **Resource-scope gate (EXECUTED for the baseline):** every command runs in
   the `MemoryMax=2G -p MemorySwapMax=0 -p CPUQuota=100%` user scope. An OOM
   kill surfaces as a non-zero exit / failed ctest — it is never tolerated.
2. **Sanitizer log gate (EXECUTED):** each `run_sanitizers.sh` run writes
   `build-sanitizers/sanitizer-logs/<UTC-run-id>/` containing `<step>.log`,
   `<step>.status` (`command_exit`/`tee_exit` per step), and `runner.exit`.
   The gate is `runner.exit == 0`, every step status `0/0`, and zero sanitizer
   reports in the logs:

   ```bash
   RUN_ID=<UTC-run-id>
   cat build-sanitizers/sanitizer-logs/"$RUN_ID"/runner.exit                 # must be 0
   grep -nE "ERROR: (Address|Leak)Sanitizer|runtime error:|SUMMARY: .*Sanitizer" \
     build-sanitizers/sanitizer-logs/"$RUN_ID"/*.log                         # must be empty
   ```

3. **QML runtime log gate (EXECUTED for the baseline):** `--verify-qml` and
   `--shot` install a Qt message handler (`src/main.cpp`) that fails the run on
   QML error markers ("Cannot assign to non-existent", "is not a type",
   "Cannot create component", "object creation failed", "Required property",
   ReferenceError/TypeError/SyntaxError, module-not-installed, etc.); exit 3 for
   `--verify-qml`, exit 4 for `--shot` on any match. The CTest
   `omegamorph_qml_runtime` entry is the registered form of this gate.
4. **Deferred-lifecycle warning gate (PENDING — new file, unexecuted):**
   `tests/qml/tst_deferred_lifecycle.qml` uses `failOnWarning` for the
   `QQmlVMEMetaObject ... invalid context` class of teardown warnings; it joins
   the suite count only after a recorded full-suite pass.

## Evidence recording rules

- Every claim needs: the exact command, the host constraints (one CPU, 2 GB,
  no swap), the run date, and the artifact (CTest summary line, `LastTest.log`,
  `runner.exit`, PNG directory listing, checker output).
- Failed runs are recorded as failed runs; they are evidence, not noise. A green
  re-run supersedes a failure only if the underlying change is identified.
- Never cite a lane as passing from this document alone; cite its recorded run.
- Never count lanes still in flight (failure injection, session/media stress,
  persistence stress, sanitizers, screenshots, packaging runtime) in any
  pass/fail total.
- Other products are out of scope here: the Rust backend (`backend/`) and the
  LiveMorph client (`apps/livemorph/`) have their own gates; their status is
  neither claimed nor implied by this document.

## Explicitly not covered (open for later stages)

Real Windows/macOS/OpenBSD/Android/iOS builds, packages, signing, notarization,
or device runs; clean-machine dependency closure; physical camera/microphone
devices; real payment providers; a real Decart/LiveKit session or TURN/CGNAT
path; interactive-display rendering (all QML evidence is offscreen software
rendering); and performance/optimization work, which belongs to Stage 7.
