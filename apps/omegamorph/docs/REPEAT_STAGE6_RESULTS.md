# Repeat Stage 6 results: comprehensive verification DONE

Repeat Stage 6 used exactly 16 agents across four NVIDIA providers (four per provider), with 8 `moonshotai/kimi-k3.1-pro`, 2 `mistralai/mistral-large-4-1t-a52b`, 2 `stepfun-ai/step-5-preview`, 2 `z-ai/glm-5.3-flash`, and 2 `minimaxai/minimax-m3.1-flash`. Failed and follow-up lanes were resumed within their existing agent identities and allowed model set; no replacement agents were added.

The independent evidence auditor returned **DONE** for the Linux-only verification scope on 2026-12-01 after revalidating every integrated artifact. The independent visual reviewer returned **UI_PARITY_DONE** for all 30 current captures. No Rust/backend files or Git metadata were edited, and no commit was created.

## Final integrated result

The final frozen-tree run used Qt 6.12.1, C++23, GCC 16.2.1, Ninja, Decart C++ SDK 0.3.3, LiveKit C++ SDK 1.13.1, FFmpeg n9.1, one CPU, a hard 2 GB cgroup memory cap, no swap, and disconnected local dependency sources. Realtime tests link the production SDK while using fake drivers and loopback HTTP/WebSocket services.

- Fresh CPack-enabled offline configure and strict build: PASS.
- Final uninterrupted registered suite: **38/38 pass in 630.94 seconds** with `OMEGAMORPH_ENABLE_CPACK=ON` (37 registered tests without CPack).
- Full Qt Quick suite: **281/281 pass**; separate recovery QML suite: **7/7 pass**.
- Native QML runtime traversal: `OmegaMorph --verify-qml` PASS.
- Frontend integration: **12/12**; platform integration: **25/25**; media controller: **16/16**; session controller: **18/18**.
- API failure injection: **52/52**; memory stress: **13/13**; persistence stress: **13/13**; native performance regression: **20/20**.
- Quantitative memory evidence: outbound flood RSS **89,272 -> 89,304 KiB**; churn RSS **89,360 -> 89,360 KiB**; threads **3 -> 3**; fake drivers **99 constructed / 99 destroyed**.

Primary evidence:

```text
/home/omega/tmp-build/r2-stage6-integrated/configure.log
/home/omega/tmp-build/r2-stage6-integrated/build.log
/home/omega/tmp-build/r2-stage6-integrated/build-final.log
/home/omega/tmp-build/r2-stage6-integrated/ctest-final-clean.log
/home/omega/tmp-build/r2-stage6-integrated/build/Testing/Temporary/LastTest.log
/home/omega/tmp-build/r2-stage6-integrated/memory-stress.log
```

`ctest-final-clean.log` SHA-256: `57ec25a6cb20241f3203002f473e555ba8307f38df114f27f868a995db36b5b4`. The superseded `LastTestsFailed.log` was removed; the authoritative final CTest log and `LastTest.log` are both green.

## Sanitizer and memory findings

Final ASan/UBSan/LSan evidence:

```text
/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/build-sanitizers/sanitizer-logs/20261201T034455Z-262059
```

- Targeted suite: **5/5 pass**.
- Native suite without application-leak suppression: **26/26 pass**.
- QML suite with function-scoped third-party offscreen Qt suppressions: **2/2 pass**.
- `runner.exit=0`; configure, build, targeted, native, QML, and memory-gate statuses all report `command_exit=0` and `tee_exit=0`.
- `check_memory.py`: **0 unique findings, 0 occurrences**, with `sanitizer=0` and `operational=0`.
- Evidence hashes: `/home/omega/tmp-build/r2-stage6-integrated/sanitizer-evidence.sha256`.
- Runner selftest: **5 scenarios, 30 step checks**; memory-gate selftest: **16 checks**. Seeded application-leak and timeout controls remain detectable.

The instrumented native filter covers 26 tests. Its QML filter explicitly selects `omegamorph_qml_quick` and `omegamorph_recovery_qml`; it does not instrument `omegamorph_qml_runtime` or the configure/packaging helpers. The sanitizer build registers 37 tests with CPack off. Those excluded gates pass in the normal 38-test suite and are not claimed as sanitizer coverage. No full TSan run is claimed.

Two findings from the predecessor ASan run were repaired at their roots:

- `tests/api_failure_integration.cpp`: a result pointer was invalidated by `QList::append`; the test now retains the generation value before mutation. Focused ASan/UBSan result: **52/52 pass**, with the pre-fix failure reproduced. Evidence: `/home/omega/tmp-build/stage6-api-failure-asan-full.log`.
- `tests/session_controller_integration.cpp`: the reentrant-reconnect test now waits for the initial loopback request before completing it, rather than racing request dispatch. Focused normal and ASan/UBSan results: **18/18 pass**, plus **8/8** targeted repetitions. Final integrated session evidence: `session-fix-ctest.log`.

## Visual acceptance

The native `--shot` runner captured and validated **30/30 real PNGs** at:

```text
/home/omega/tmp-build/r2-stage6-integrated/shots
```

Structure, dimensions, hashes, freshness, blank/duplicate detection, manifest semantics, native capture routing, and QML state expectations pass. The only drift from the prior baseline is the intended `desktop-access-keys.png` repair: Revalidate and Activate license now render side by side without clipping or overlap.

The independent reviewer inspected every image and found no wrong route, clipping, overlap, blank frame, duplicate title, or mobile touch-layout defect. Its persisted verdict is `/home/omega/tmp-build/r2-stage6-integrated/visual-review.json`; capture and verifier output is `visual.log`. The defect register in `tests/visual/approved-defects.json` records the fixed Access Keys finding and no open approved defect.

This is offscreen software rendering, not GPU/display certification. Usage and billing show honest no-backend states; UsageChart assertions provide separate chart evidence. PNG hashes are not golden-image approvals. The requested AI-agent parity audit is complete, while the manifest's mandatory human release review remains unperformed. QML-test resource warnings are not application-runtime evidence; native runtime, screenshots, and packages resolve the resources.

## Static, localization, and manual gates

The following manual scripted lanes are intentionally documented rather than represented as CTest-registered tests:

| Gate | Result | Evidence under `/home/omega/tmp-build/r2-stage6-integrated` |
|---|---|---|
| Assets | **0 violations**; 150 aliases/files, 47,573,072 bytes, 137 resolved production references | `assets-final.log` |
| Hygiene | **0 violations** across 532 text files, 162 binary files skipped | `hygiene-final.log` |
| Packaging metadata | PASS; schemes `omegamorph,secondary` | `packaging-final.log` |
| Localization catalog | **1,938 texts**, **0 new** on both repeated updates | `/home/omega/tmp-build/r3-stage6-gate/final/lupdate_run1.log`, `lupdate_run2.log` |
| Production non-English UI | **25/25 pass**; Spanish render, all 1,569 sources over loopback, cache reload with no new requests, negative control detected | `i18n-production-final.log` |
| Visual state expectations | PASS; manifest, router, native shot matrix, QML assertions, and defect register agree | `visual.log` |

The asset selftest passes **25 cases**, hygiene selftest **36 violation classes**, and the registered packaging, Android/iOS static, visual, and package-runtime selftests pass in the 38-test suite.

## Relocated Linux packages

Both archives passed checksum, build-freshness, development-exclusion, layout, dependency, relocatable-RUNPATH, isolated launcher, and relocated QML checks. Main executable RUNPATH is `$ORIGIN/../lib`; the prior six absolute third-party RUNPATH entries are gone.

| Package | Bytes | SHA-256 | Runtime evidence |
|---|---:|---|---|
| `package-runtime/OmegaMorph-1.0.0-linux-x86_64.tar.gz` | 191,136,777 | `68fd6261320832636d5d741277bef6d654efd43a55b5be60bb61127c22b67af7` | `build/package-runtime/package-runtime-evidence.json`; 222 runtime objects; mocked XDG handler check |
| `cpack-runtime/packages/OmegaMorph-1.0.0-Linux-x86_64.tar.gz` | 252,501,536 | `fdd4f36246bed4109c67f494886091b0138cfc9c8d5d44f4fefc428523f020ac` | `build/cpack-runtime/cpack-runtime-evidence.json`; 422 runtime objects; generated install layout PASS |

Paths in this table are relative to `/home/omega/tmp-build/r2-stage6-integrated/build/`. The strict timestamp freshness check once rejected an externally touched shared CMake input despite Ninja reporting no work; an explicit application relink followed by passing package gates and the final uninterrupted 38/38 run closed that operational failure.

## Reproduction commands

Configure and build used the offline source overrides recorded in `configure.log`, with the following essential arguments:

```bash
cmake --preset debug -B /home/omega/tmp-build/r2-stage6-integrated/build \
  -DOMEGAMORPH_ENV_FILE=/home/omega/tmp-build/omegamorph-r2.env \
  -DOMEGAMORPH_ENABLE_CPACK=ON \
  -DDECART_LIVEKIT_LOCAL_DIR=/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/livemorph/build-audit/livekit-sdk/livekit-sdk-ubuntu-24.04-x64-1.13.1 \
  -DFETCHCONTENT_SOURCE_DIR_DECART=/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/livemorph/build-livekit-real/_deps/decart-src \
  -DFETCHCONTENT_SOURCE_DIR_NLOHMANN_JSON=/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/livemorph/build-livekit-real/_deps/nlohmann_json-src \
  -DFETCHCONTENT_SOURCE_DIR_IXWEBSOCKET=/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/livemorph/build-livekit-real/_deps/ixwebsocket-src \
  -DFETCHCONTENT_FULLY_DISCONNECTED=ON
cmake --build /home/omega/tmp-build/r2-stage6-integrated/build --parallel 1
ctest --test-dir /home/omega/tmp-build/r2-stage6-integrated/build \
  --output-on-failure --no-tests=error --parallel 1
```

Every build/test command ran inside `systemd-run --user --scope` with `CPUQuota=100%`, `MemoryMax=2G`, and `MemorySwapMax=0`. The sanitizer command used `OMEGAMORPH_SANITIZER_RESUME=1`, the same local SDK/source overrides, and `TARGETED_FILTER='^omegamorph_(smoke|decart_capture_remediation|preset_filter_remediation|license_secret_remediation|update_url_remediation)$'`.

## Scope limits and Stage 7 follow-up

No real Decart/LiveKit provider session, TURN/CGNAT path, external payment provider, physical camera/microphone, screen-reader session, real OS/browser deep-link delivery, clean-machine or oldest-distribution dependency certification, GPU/interactive-display run, native Windows/macOS/OpenBSD/Android/iOS build, signing, notarization, installation, or device runtime is claimed. Linux XDG handler evidence uses a mock. Production recording still lacks a production video writer. A golden/perceptual visual baseline and quantitative performance timing/RSS ceilings remain hardening work for Repeat Stage 7.

`STAGE6_RESULTS.md`, `STAGE6_TESTING.md`, and `STAGE7_RESULTS.md` contain historical original-stage counts and artifacts; they are not Repeat Stage 6 evidence. The externally reinitialized, unborn Git repository still has no object database containing `bd0568a`, so a valid `git diff --check` against that commit cannot be claimed. Source-level whitespace, hygiene, and executable gates were run instead.
