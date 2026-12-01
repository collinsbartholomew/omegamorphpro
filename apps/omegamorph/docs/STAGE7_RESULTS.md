# Stage 7 audit, repair, and Linux verification results

Stage 7's 16-agent audit/repair pass and the subsequent integration verification
are complete on this Linux host. This is the historical original Stage 7 record
for that earlier Qt/LiveKit implementation, not a current cross-platform production
certification or a repeat-stage result. Current repeat-stage evidence is maintained
in `VERIFICATION.md` and `REPEAT_STAGE6_RESULTS.md`. Paths are relative to
`apps/omegamorph/` unless absolute.

## Environment and scope

- Run date: 2026-11-27.
- Qt 6.12.1, C++23, GCC 16.2.1, Ninja, Decart C++ SDK 0.3.3, LiveKit C++ SDK
  1.13.1, FFmpeg n9.1.
- Build/test scopes used one CPU, a hard 2 GB cgroup memory cap, and no swap.
- Builds used local dependency sources with `FETCHCONTENT_FULLY_DISCONNECTED=ON`.
- Realtime tests linked the production SDK but used deterministic fake drivers
  and loopback HTTP. No real provider, camera, payment service, or TURN/CGNAT
  path was exercised.
- The Rust backend was not edited by this work. No commit was created.

## Repairs completed

- LiveKit capture conversion runs off the GUI producer path. Outbound work is
  bounded/latest-wins, scratch frames are reused, stale driver callbacks are
  fenced, shutdown is idempotent, and duplicate remote frame payloads are
  suppressed using bounded SHA-256 digests rather than retained image history.
- Session terminal notifications are atomic against reentrant observers. Frame
  notifications are throttled without changing frame accounting.
- Preset settings writes use a 75 ms trailing debounce. Explicit `persist()`
  remains the synchronous durability barrier. Generic `Settings::setValue()`
  remains synchronous because its production use is low-frequency disclosure
  acknowledgement and its API reports immediate persistence failure.
- Heavy dialogs are lazy-loaded and retained for reuse. Routes and workspace
  surfaces dispose inactive items. Deferred focus, refresh, video-sink, and hero
  media work is owned by cancellable timers or teardown fences, including rapid
  multi-route destruction.
- Preset grids virtualize delegates with bounded visible rows and keyboard
  navigation. Preset and comparison image decode sizes are bounded. Usage-chart
  Y-axis labels size to their content with bounded elision.
- Shared, page, and workspace controls received mobile touch-target, text
  elision, responsive reflow, and horizontal-containment repairs.
- Android content uploads use bounded inspection and cooperative background
  copying with generation cancellation and shutdown draining. Device probing
  and camera startup preserve their existing public contracts.
- Desktop deep links support native URL handlers, file-open events, command-line
  delivery, and authenticated owner-only single-instance forwarding.
- Packaging now includes local Qt, OpenSSL, ICU, Decart, LiveKit,
  nlohmann_json, and IXWebSocket notices as applicable. Realtime-only notices
  are omitted and rejected in non-realtime packages. SDK symlinks must resolve
  within the declared SDK prefix.
- CPack uses the native Linux launcher/libexec layout, root `licenses` on
  Windows, `Contents/Resources/Licenses` on macOS, co-located Windows DLLs,
  install-time deploy paths, patchelf, and the offscreen plugin needed by the
  runtime gate. Native CPack validation passed on Linux. Other operating-system
  flows remain statically validated only.

## Reproduced functional and QML gates

The final offline build and CTest command was:

```bash
systemd-run --user --scope --quiet -p MemoryMax=2G -p MemorySwapMax=0 \
  -p CPUQuota=100% nice -n 10 ionice -c3 \
  ctest --test-dir /home/omega/tmp-build/om-livekit --output-on-failure --parallel 1
```

Final results:

| Gate | Result | Evidence |
|------|--------|----------|
| Complete CTest suite | **27/27 pass**, 238.58 s | `/home/omega/tmp-build/stage7-final-ctest.log` |
| Full QML suite | **201/201 pass** | `Testing/Temporary/LastTest.log` in `/home/omega/tmp-build/om-livekit` |
| Native performance regression | **7/7 pass**, including init/cleanup | CTest test 24 and `tests/performance_regression.cpp` |
| Media controller integration | **16/16 pass**; 12 additional full-suite stress iterations pass | `/home/omega/tmp-build/media-stress-*.log` |
| Session controller integration | **18/18 pass**; 8 additional full-suite stress iterations pass | `/home/omega/tmp-build/session-stress-*.log` |
| API failure injection | **23/23 pass** | Final CTest test 22 |
| Memory and persistence stress | **6/6 and 6/6 pass** | Final CTest tests 21 and 23 |
| Install-layout configure cases | Pass | Final CTest test 27 |
| Production QML runtime | `--verify-qml` pass, with no missing-qrc warnings | `/home/omega/tmp-build/stage7-verify-qml.log` |

The Stage 7 QML checks explicitly cover lazy dialog construction/context and
retention, route/surface destruction, strict invalid-context warning rejection,
compact touch targets and text elision, narrow confirmation layout, comparison
image decode caps, and usage-axis overflow. Loader-aware and virtualization-aware
Stage 6 tests were updated to exercise the intended behavior rather than assume
eager construction.

Two test-double races were fixed at their source: media fake callbacks are
published before `connectCount`, using release/acquire ordering, and the
reconnect test waits for the initial REST request before completing it.

## Sanitizer and memory evidence

Final sanitizer evidence:

```text
/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/build-sanitizers/sanitizer-logs/20261127T063638Z-3006835
```

- Targeted suite: **5/5 pass**.
- Native suite without suppression: **25/25 pass**.
- QML suite with the narrow third-party offscreen Qt suppression: **2/2 pass**.
- `runner.exit=0`; configure, build, targeted, full-native, and QML step status
  files all report `command_exit=0` and `tee_exit=0`.
- `check_memory.py`: **0 unique findings and 0 occurrences** across all five
  logs; memory self-tests **9/9 pass**.

An earlier run (`20261127T022114Z-2767888`) was externally terminated during
compilation and is incomplete, with `runner.exit=125`; it is not cited as a
pass. The final run used `OMEGAMORPH_SANITIZER_RESUME=1`, which preserves the
instrumented build, then reran configure, incremental build, and every test
phase with fresh logs and statuses.

## Visual and package evidence

### Real UI captures

`tests/visual/capture.sh` produced **30/30 real PNG captures** across desktop,
tablet, and mobile form factors. Dimensions, PNG structure, and SHA-256 values
were validated, and verifier self-tests passed **3/3**.

```text
/home/omega/tmp-build/stage7-shots-final
/home/omega/tmp-build/stage7-shots-final/stage6-evidence.json
```

### Native Linux tarball

`tests/package_runtime_integration.py` created, hashed, relocated, and ran
isolated QML verification on:

```text
Archive: /home/omega/tmp-build/stage7-package-final/OmegaMorph-1.0.0-linux-x86_64.tar.gz
Bytes: 189260767
SHA-256: 1ac42855a8e9991db19b6e8d5d7f4946d26e91f0da39d924bfa5d4e34d2b085c
Relocated QML verification: PASS
```

The packager's in-place and relocated validators both passed. Package-runtime
self-tests passed **3/3**.

### CPack TGZ

The CPack archive was generated, extracted, checked for the native launcher and
offscreen plugin, and passed isolated `--verify-qml` plus main-executable `ldd`
resolution:

```text
Archive: /home/omega/tmp-build/om-livekit/packages/OmegaMorph-1.0.0-Linux-x86_64.tar.gz
Bytes: 250198493
SHA-256: fd93a461758194d69c426fe67a428b331eabf6475bb577309b44f7d51dbb4023
Runtime log: /home/omega/tmp-build/stage7-cpack-final-runtime.log
```

## Static and localization gates

- Assets: **150 files**, **47,573,072 bytes**, **53 production references**,
  zero violations; all asset self-tests pass.
- Hygiene: zero violations across **487 text files** and **144 binary assets**;
  **21 self-test classes** pass.
- Packaging validator: zero violations and **6 self-test classes** pass.
- Localization: **1,864 source texts**; repeated `lupdate` reports **0 new**.
- `git diff --check`: clean.

## Explicit limitations and unfinished areas

- Windows, macOS, OpenBSD, Android, iOS, and other Qt targets have code and
  static packaging coverage only. No native builds, signing, notarization,
  installers, or device runs were performed for those targets.
- No clean-machine dependency certification, interactive display/GPU session,
  screen-reader session, physical camera/microphone, real payment provider, real
  Decart/LiveKit provider session, or TURN/CGNAT run is claimed.
- Android Keystore and native incoming Android/iOS URL forwarding remain
  unimplemented. The dedicated iOS asset-catalog/package flow and libsecret
  wiring also remain open.
- Production recording remains `PENDING` in `PARITY_MATRIX.md`: frame fanout and
  the recording state machine are tested, but no production video writer is
  wired. It is not represented as completed functionality.
- LiveKit OpenSSL 3 and system OpenSSL 4 coexistence produces non-fatal linker
  warnings on this host. Package linkage resolves here, but oldest-supported
  distribution and clean-machine validation remain required.
- QML test-runner warnings about missing `qrc:` images come from that harness
  not linking the application resource bundle. The application runtime,
  screenshots, native tarball, and CPack package all resolve the embedded
  resources successfully.

These limitations must not be converted into support claims without target-host
runtime evidence.
