# Repeat Stage 3 results: UI_PARITY_DONE

Repeat Stage 3 used exactly 16 agents across four NVIDIA providers (four per provider), with the original distribution of 8 `moonshotai/kimi-k3.1-pro`, 2 `mistralai/mistral-large-4-1t-a52b`, 2 `stepfun-ai/step-5-preview`, 2 `z-ai/glm-5.3-flash`, and 2 `minimaxai/minimax-m3.1-flash`. Failed lanes were resumed within their existing agent identities and allowed model set; no replacement agents were added.

## Final acceptance

All 16 implementation/audit lanes reported `UI_PARITY_DONE`. Two independent reviewers then inspected the actual final current-binary PNG matrix and both reported `UI_PARITY_DONE`.

The final visual iteration closed three screenshot-proven defects:

- Desktop and tablet model breadcrumbs render `Models` at its natural width instead of `Mod…` (`qml/components/AppHeader.qml`).
- The desktop Try-On selector renders `Lucy Virtual Try-On 3.6` in full (`qml/workspace/ModelWorkspace.qml`).
- Mobile Hero use-case tabs no longer show a misleading partial word at the viewport/arrow edge; selected tabs scroll fully into the arrow-free region (`qml/home/HeroShowcase.qml`).

Earlier integrated repairs included responsive 44/32 px variation clear targets, authenticated Personal-account routing, single-title dialogs, shared styled scrollbars, dialog scroll affordances, visual-token compliance, checkout deduplication, usage precision/loading states, Lucy registry/API/About contracts, preset-create draft propagation, and realtime reference/responsive lifecycle fixes. TokenUsage now rejects numeric radius/z literals and default ScrollBar attachments in addition to hard-coded colors.

## Reproduced central verification

All commands used the persistent offline LiveKit build at `/home/omega/tmp-build/om-livekit`, Qt 6.12.1 tools, one CPU, and a 2 GB cgroup memory cap.

- Full strict build: PASS (`/home/omega/tmp-build/r2-stage3-build-final.log`).
- Complete CTest suite: **27/27 pass** in 339.56 seconds (`/home/omega/tmp-build/r2-stage3-ctest-final.log`).
- Full Qt Quick suite: **236/236 pass**, including the new six-state breadcrumb regression and full model-version label assertions (`/home/omega/tmp-build/om-livekit/Testing/Temporary/LastTest.log`).
- Native QML runtime traversal: `OmegaMorph --verify-qml` PASS.
- Final native screenshot matrix: **30/30 real PNG captures** at `/home/omega/tmp-build/r2-stage3-shots-final`; structure, dimensions, hashes, and `stage6-evidence.json` validated (`/home/omega/tmp-build/r2-stage3-visual-final.log`).
- Visual verifier self-test: **3/3 classes pass**.
- Localization: **1,909 source texts**, with **0 new** on the repeated final `lupdate` (`r2-stage3-lupdate-final-first.log` and `r2-stage3-lupdate-final-second.log`).
- Assets: 150 files, 47,573,072 bytes, 53 production references, zero unresolved paths or integrity violations.
- Hygiene: zero violations across 493 text files and 144 binary assets.
- Packaging metadata/static gate: PASS for Android/iOS metadata and Windows/macOS/Linux/OpenBSD packaging checks.

The full build retains the known non-fatal LiveKit OpenSSL 3/system OpenSSL 4 coexistence linker warnings. Test-harness qrc warnings are expected; the native runtime and screenshot runs resolve the embedded resources.

## Git metadata limitation

`HEAD` was restored to `bd0568a` with mixed resets during integration, preserving all working files. A subsequent external process reinitialized `.git`, deleting the original refs and object database. The documented legacy backup is absent, the remaining replacement backup does not contain `bd0568a`, and neither the original nor renamed accessible remote exposes that commit. The current repository is therefore an externally created unborn `master` with the source tree intact. No commit was created by this work.

Because the original object database is unavailable, a valid final `git diff --check`/status comparison against `bd0568a` cannot be claimed. Source-level whitespace checks, agent checks, and all executable/static gates above were run instead. Restoring the deleted backup or another object database containing `bd0568a50aec037ae2a4167058fc0fcbf55dc5dc` is required before that metadata gate can be reproduced.

## Scope limits

This is a Linux offscreen/fake-driver verification result, not physical-device or provider certification. Production video recording, real Decart/LiveKit/TURN/CGNAT sessions, physical cameras, external payments, native Windows/macOS/mobile/OpenBSD builds, screen-reader sessions, and clean-machine/oldest-distribution packaging remain outside this UI parity verdict. No Rust backend files were edited by this work.
