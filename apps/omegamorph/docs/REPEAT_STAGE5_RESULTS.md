# Repeat Stage 5 results: platform/accessibility/packaging DONE

Repeat Stage 5 used exactly 16 agents across four NVIDIA providers (four per provider), with the original distribution of 8 `moonshotai/kimi-k3.1-pro`, 2 `mistralai/mistral-large-4-1t-a52b`, 2 `stepfun-ai/step-5-preview`, 2 `z-ai/glm-5.3-flash`, and 2 `minimaxai/minimax-m3.1-flash`. Failed lanes were resumed within their existing agent identities and allowed model set; no replacement agents were added.

The independent platform/evidence auditor's initial `NOT_DONE` findings were repaired in the same lanes. Its final verdict is **DONE** for implementation, packaging declarations, accessibility, registered evidence, and Linux runtime/package evidence, with only target-runtime limitations. No Rust/backend files or Git metadata were edited by this work.

## Platform and accessibility repairs

- `QApplication`/Qt Widgets is now required and linked consistently on desktop, Android, and iOS. Qt 6.12 test runners are selected explicitly without unrelated-Qt fallback.
- Settings and PlatformServices expose matching capability profiles: native file pickers and deep links are desktop-only, with deterministic mobile/no-native-services profiles and honest unavailable reasons.
- Native URL dispatch, per-scheme ownership/destruction, cold-start Qt file-open routing, payment validation, localhost reveal, event-filter teardown, and shutdown behavior are covered by **22/22** focused platform checks. Synthetic events are documented as in-process evidence only.
- Accessibility repairs include Return/keypad-Enter activation, dialog metadata/focus return, conditional scrollbar focus order, one visible dialog title, safe folder dismissal, StyledScrollBar coverage, width-driven 44 px compact targets, and a fullscreen/focus-safe realtime preset dialog. The full QML suite passes **251/251**.
- Locale selection survives asynchronous failed/offline translation settlement; a deterministic smoke regression brings smoke to **24/24**. Embedded fonts, QRC coverage, cache containment, and offline English behavior are revalidated.

## Packaging contracts

- Android uses a configured manifest with API 28/37, optional camera/microphone features, and legacy plus backend payment filters. Focused checker: **12 classes**, including `aapt2` variants.
- iOS has strict ATS, camera/microphone declarations, configured schemes, an opaque 18-image icon catalog, entitlements, and dedicated validation/package helpers. Registered static validator: **15 classes**. CMake includes the asset catalog without introducing host-tool dependencies.
- macOS requires microphone/camera text, safe generated product metadata, Qt path containment, relocatable install names, and signing/notarization honesty. Static suite: **22 tests**.
- Windows packaging fixes StrictMode validation, QML paths, wildcard handling, and per-user HKCU register/unregister scripts with ownership-limited cleanup. AST and synthetic validators pass without claiming Windows execution.
- OpenBSD uses configured desktop schemes, OpenBSD-compatible path/packing-list/ldd handling, and explicit unsigned/dependency-incomplete limits. No OpenBSD runtime is claimed.
- Linux desktop/installer/CPack metadata declares configured valid product schemes, RUNPATH is scrubbed only on the packaged copy, and dependency validation is cached/batched. The previous infinite MIME loop and repeated dependency scans are removed.
- Uniform URI policy: valid configured schemes accompany `omegamorph`; CMake-valid but URI-invalid products explicitly produce `omegamorph`-only metadata. No bogus handlers and no package failure solely for that reason. Primary/malformed IDs remain rejected.

## Reproduced central verification

An external cleanup removed `/home/omega/tmp-build` after earlier successful gates. The following final evidence comes from a newly recreated, clean offline build at `/home/omega/tmp-build/om-livekit`, not from interrupted earlier attempts. All commands used one CPU and a 2 GB cgroup memory cap.

- Clean offline configure and strict build: PASS (`r2-stage5-configure-clean.log`, `r2-stage5-build-clean.log`).
- Complete CTest suite: **37/37 pass** in 844.90 seconds (`r2-stage5-ctest-clean.log`).
- Full Qt Quick suite: **251/251 pass** (`/home/omega/tmp-build/om-livekit/Testing/Temporary/LastTest.log`).
- Native QML runtime traversal: `OmegaMorph --verify-qml` PASS.
- Final native screenshot matrix: **30/30 real PNG captures** at `/home/omega/tmp-build/r2-stage5-shots-final`; structure, dimensions, hashes, and evidence JSON validated (`r2-stage5-visual-final.log`).
- Localization: **1,937 source texts**, with **0 new** on the repeated update (`r2-stage5-lupdate-first.log`, `r2-stage5-lupdate-second.log`).
- Assets: 150 files, 47,573,072 bytes, 53 production references, zero unresolved paths or integrity violations.
- Hygiene: zero violations across 526 text files and 162 binary assets.
- Packaging metadata/static gate: PASS with `URL schemes=omegamorph,secondary`.
- Visual verifier self-test: **3/3 classes pass**.

### Actual Linux package runtime

`omegamorph_package_runtime` passes in **209.10 seconds**, including fresh-build verification, package metadata and RUNPATH checks, archive extraction, relocation to a path with spaces, isolated launcher QML startup, and mocked desktop-handler installation. It does not claim clean-machine or real OS URL-delivery evidence.

- Archive: `/home/omega/tmp-build/om-livekit/package-runtime/OmegaMorph-1.0.0-linux-x86_64.tar.gz`
- Size: **191,030,477 bytes**
- SHA-256: `301adf3c8346dfcecb1363d7338e70f1dc62a9548eb3d23dbbdcbdb7fca60abb`
- Main executable RUNPATH: `$ORIGIN/../lib`
- Runtime objects checked: **222**
- Evidence: `/home/omega/tmp-build/om-livekit/package-runtime/package-runtime-evidence.json`

Additional registered evidence includes configure regressions, install-layout validation, packaging metadata/selftests, Android and iOS static validators, and package-runtime selftests. The actual package runtime is registered only for supported native Linux SDK builds and fails explicitly outside that scope.

## Scope limits and remaining work

No target-host Windows, macOS, Android, iOS, or OpenBSD build/package/sign/install was verified. No real browser-to-app URL delivery, physical camera/microphone, OS permission prompt, screen reader, clean-machine package, SmartScreen/Gatekeeper result, external payment, or real Decart/LiveKit/TURN/provider session was exercised. Linux `xdg-mime` evidence uses a mock, not the host MIME database. Production recording still lacks a production video writer. These limitations are explicit and are not presented as completed runtime certification.

The external `.git` reinitialization described in `REPEAT_STAGE3_RESULTS.md` still prevents a valid comparison or `git diff --check` against `bd0568a`; the source tree remains intact and no commit was created by this work. Repeat Stage 6 owns comprehensive functional, visual, integration, memory, sanitizer, and final stress verification.
