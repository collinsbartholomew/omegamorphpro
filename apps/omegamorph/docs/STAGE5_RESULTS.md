# Stage 5 verification evidence

Completed cross-platform behavior, accessibility, and packaging work with exactly 16 assigned agents: 12 Kimi, 2 Mistral, and 2 GLM distributed evenly across four NVIDIA providers. Transient failures were resumed without adding agents. The Windows packaging and packaging-gate lanes were completed directly after repeated transport EOF failures, preserving the stage count.

This is the historical original Stage 5 record. Current repeat-stage evidence and counts are recorded in `REPEAT_STAGE4_RESULTS.md` and subsequent repeat result documents; the figures below are not a current support claim.

## Implemented

- Shared controls, pages, dialogs, and studio flows now expose stronger accessible names, descriptions, states, keyboard actions, focus traps, route focus handoff, and deterministic focus restoration. New accessibility tests cover buttons, switches, segmented controls, comparison slider, prompt keyboard behavior, preset grid, account menu, confirmation dialogs, mobile drawer, and maintenance overlay.
- Global Escape now honors mandatory `NoAutoClose` dialogs in `AppController`; ordinary dialogs and mobile navigation retain Escape behavior. Invalid `Keys` attachments on non-`Item` dialog roots were moved to their content items. Preset-editor delete, history, and comparison actions are routed through the library with fallbacks.
- `PlatformServices` exposes bounded safe-area insets and hardens native URL, clipboard, file reveal, and deep-link behavior. The shell uses mobile screen sizing and safe-area margins.
- `SessionController` handles active/inactive/hidden/suspended states, defers suspended starts, disconnects transport on suspension, and rotates a fresh credential on the same intent during resume. `main.cpp` uses the single native application-state connection.
- `MediaController` exposes camera and microphone permission state, requests both where required, and gates mobile capture accordingly. Android `content://` uploads are MIME-checked, size-bounded, copied into the app cache, and then validated through the normal local-file path.
- Android manifest and Apple property-list metadata declare camera/microphone usage and `omegamorph://payment/{orderId}` deep links. Android can use the authenticated file vault when native OpenSSL is available; no Keystore support is claimed otherwise.
- Secure storage received memory-clearing, native-backend, encrypted-fallback, migration, and error-reporting hardening. Settings writes now roll back in-memory values on persistence failure and disable organization-level fallback mixing.
- Native packaging exists for Windows, macOS, Linux, and OpenBSD, including runtime validation, relocation checks, redistribution notices, and honest signing/platform limitations. `tests/check_packaging.py` validates packaging structure and has synthetic negative tests.

## Reproduced verification

Verified on Linux with Qt 6.12.1, one CPU, and a hard 2 GB cgroup memory cap:

- Offline configure and full strict build: PASS with the official Decart/LiveKit SDKs.
- Full CTest: **22/22 tests pass** after the final localized rebuild.
- New Stage 5 native suite: **6/6 pass**, covering mandatory/ordinary Escape behavior, safe-area insets, and Android/iOS metadata.
- Full QML suite: **147/147 pass**. The focused accessibility suite passes **12/12** checks.
- Media controller suite: **16/16 pass**, including the new microphone-permission contract.
- Packaging gate: PASS; **5/5 self-test classes pass** for missing permissions, placeholders, truncated licenses, malformed metadata, and missing metadata.
- Assets: 150 files, 47,573,072 bytes, 53 production references, zero violations; all 16 asset self-tests pass.
- Hygiene: zero violations across 296 text files and 144 binary assets; all 19 self-test classes pass.
- Localization: 1,876 source texts, zero new on repeat. The catalog was rebuilt and the complete CTest suite rerun.
- `OmegaMorph --verify-qml`: PASS without safe-area, `Accessible` attachment, or `Keys` attachment errors. Packaging shell/Python syntax checks pass; PowerShell execution was unavailable on Linux.

## Limitations

No native Windows, macOS, OpenBSD, Android, or iOS build, package run, signing, notarization, or device test was performed. Packaging validation is static on this host; OpenBSD output remains an unsigned, dependency-incomplete evaluation package. No physical camera/microphone, clean-machine package, external payment provider, real Decart/LiveKit session, TURN/CGNAT path, sanitizer pass, or screenshot matrix was verified.

Android Keystore and native incoming Android/iOS URL forwarding remain unimplemented; their absence is documented rather than emulated. Desktop payment deep-link parsing and billing verification remain covered by native tests. The existing LiveKit OpenSSL 3/system OpenSSL 4 coexistence linker warnings remain non-fatal.

No commit was made and no Rust backend source was edited. Stage 6 owns comprehensive functional, visual, integration, and memory tests, including screenshot capture and sanitizer/stress coverage. Stage 7 owns final auditing, optimization, repair, and production-readiness verification.
