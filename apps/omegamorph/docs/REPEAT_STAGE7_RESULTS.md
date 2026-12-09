# Repeat Stage 7 results: production audit and Linux verification

Repeat Stage 7 completed the final audit, repair, and Linux verification pass for `apps/omegamorph` with exact 16-agent lanes in the required model/provider distribution. Complex transport, media, platform, persistence, and integration work was focused in `moonshotai/kimi-k3.1-pro`, with supporting lanes in `mistralai/mistral-large-4-1t-a52b`, `stepfun-ai/step-5-preview`, `z-ai/glm-5.3-flash`, and `minimaxai/minimax-m3.1-flash`.

This document records executed Linux evidence only. It is not a non-Linux runtime or provider certification.

## Final integrated verification

All commands below were re-run against the same frozen verification tree using `/home/omega/tmp-build/r2-stage6-integrated/build`, Qt 6.12.1, C++23, GCC 16.2.1, Ninja, one CPU, one capped job at a time, and a hard 1.8 GB memory cap with no swap.

- Full normal build: **PASS** (`r2-stage7-final-build.log`).
- Full CTest: **38/38 pass in 970.10 seconds** (`r2-stage7-final-ctest.log`, `build/Testing/Temporary/LastTest.log`).
- Qt Quick suite: **282 checks pass**; recovery QML: **7 checks pass**.
- Focused native evidence: smoke **24/24**, auth **17/17**, settings/secure store **44/44 with 8 documented native-only skips**, platform **7/7**, realtime signaling **9/9**, balance WS **11/11**, preset sync **10/10**, usage **20/20**, media controller **26/26**, billing **24/24**, backend API client **91/91**, API failure injection **52/52**, persistence stress **13/13**, native performance **25/25**.
- Both relocated package gates pass: native Linux tarball and CPack archive.

## Sanitizer and concurrency evidence

- ASan/UBSan/LSan generic suite: **5/5 targeted, 26/26 native, 2/2 QML pass** with `runner.exit=0` and `check_memory.py --summary` reporting **0 unique findings, 0 occurrences, sanitizer=0, operational=0**:
  - `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/build-sanitizers/sanitizer-logs/20261203T114320Z-164523`.
- The generic sanitizer build disables live desktop-unix libsecret forwarding so tests cannot access, mutate, or race against a developer Secret Service.
- A dedicated libsecret native-double ASan/UBSan build verifies the native wipe/free contract with **44 passed, 0 failed, 8 intentional skips**:
  - `/home/omega/tmp-build/stage7-libsecret-asan-test.log`.

TSan is **not claimed as production-clean in this environment**. The full TSan run completed, but it produced unstable internal `sanitizer_thread_registry` CHECK failures and numerous uninstrumented Qt/GLib synchronization false positives in this mixed Qt6 library set. Unsafe broad suppression was rejected because it can hide application races. Clean-room or instrumented-Qt TSan remains a certification task, not current evidence.

## Major production repairs verified in this pass

- Real production recording writer with deterministic 30 fps frame clocks, MPEG-4 output, duration cap, failure cleanup, external-session isolation, and valid positive packet durations/monotonic DTS. Regression evidence is encoded-output, not a mocked recorder.
- LiveKit terminal/non-fatal error semantics, post-terminal fencing, credential no-fallback and redaction, reference-state preservation, native RGBA validation, and remote fanout recovery.
- SecureStore removal now always deletes the authenticated fallback copy while still reporting native-clear failure; libsecret strings are wiped and freed.
- ApiClient shutdown flushes deferred reply deletion and clears the Qt network connection cache before manager destruction.
- Duplicate Basic-style dialog headers removed in workspace/access-key dialogs; the production QML stub no longer overreports recording or OBS/global-shortcut capability; desktop-only capability producers now agree.
- Android/iOS packaging and native URL/activity integration completed statically, including manifest activity subclass, launcher icons, and build overlay glue.
- Real TSan-probed Qt pool/network teardown paths were analyzed and the actionable network teardown defect was repaired. The remaining TSan report was classified as an incompatible sanitizer/Qt-module issue and documented rather than suppressed.

## Remaining non-certified scope

No real Decart/LiveKit provider session, TURN/CGNAT path, physical camera/microphone, OS/browser URL delivery, clean-machine or oldest-distribution dependency certification, GPU/interactive-display session, screen-reader session, native Windows/macOS/OpenBSD/Android/iOS runtime, signing, notarization, or device installation was exercised in this repeat. The Git repository remains an externally reinitialized unborn repository without `bd0568a`, so a valid `git diff --check` against that historical commit cannot be claimed.