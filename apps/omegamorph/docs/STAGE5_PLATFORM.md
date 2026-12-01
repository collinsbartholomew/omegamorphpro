# Stage 5 platform, accessibility, and packaging evidence

Stage 5 covers cross-platform behavior, accessibility, and packaging for the OmegaMorph Qt 6.12/C++23 client. This document records a truthful support matrix for Windows, macOS, Linux, OpenBSD, Android, and iOS, and separates three evidence levels: behavior exercised by the passing Linux build and test suites, behavior that is implemented or statically validated only, and behavior with no runtime evidence at all.

State recorded 2026-11-26 after Stage 5 integration; line-level references are indicative, not frozen. The numerical results below are historical to that run. Current repeat-stage evidence begins in `REPEAT_STAGE4_RESULTS.md`; this matrix is updated only where earlier labels misstate the evidence boundary.

## How to read the matrix

- **Verified (Linux)** — exercised by this stage's passing Linux build, CTest, and QML suites in a one-CPU, 2 GB environment.
- **Static** — present and checked only by host-side static validation on Linux: CMake configure-time guards, packaging self-tests, XML/property assertions, or content checks. The target platform was never compiled or executed.
- **Coded, unverified** — implementation and build wiring exist in the tree; the target platform has never been compiled or run.
- **Pending** — named work that is not in the tree.
- **None** — nothing implemented.

Every non-Linux row is at best "Coded, unverified" or "Static": no Windows, macOS, OpenBSD, Android, or iOS configure, build, install, sign, launch, or device run was performed in this environment, and no real Decart/LiveKit provider session was exercised on any platform.

## Verification environment and reproduced results

Linux host, Qt 6.12.1, one CPU, hard 2 GB memory cap with no swap (`systemd-run --user --scope` enforced by `build.sh` on Linux):

- Full CMake configure and strict build (warnings as errors): PASS.
- CTest: **22/22 pass**, including the new `omegamorph_stage5_platform_integration` suite.
- Stage 5 native suite (`tests/stage5_platform_integration.cpp`): **6/6 pass** (mandatory-dialog escape policy, ordinary-dialog escape, safe-area inset bounds/observability, mobile packaging metadata).
- Media suite: **16/16 pass**, covering the microphone permission flow alongside capture and surface behavior.
- QML suite: **147/147 pass**, including the new `tests/qml/tst_accessibility.qml`.
- Packaging validation gate plus its five self-test groups: pass on the Linux host.
- Localization: **1,876 localized texts** in the single embedded English source catalog `i18n/omegamorph_en.ts`.

The standing asset and hygiene gates (`tests/check_assets.py`, `tests/check_hygiene.py`) remain part of the documented gate set; their rule catalog is described in `docs/VERIFICATION.md`.

## Platform support matrix

| Capability | Linux | Windows | macOS | OpenBSD | Android | iOS |
|---|---|---|---|---|---|---|
| Configure + compile (Qt 6.12, C++23, strict warnings) | Verified (Linux) | Coded, unverified | Coded, unverified | Coded, unverified | Coded, unverified | Coded, unverified |
| Platform adapter macros (`OMEGAMORPH_PLATFORM_*`) | Verified | Coded | Coded | Coded | Coded | Coded |
| Unknown-target policy (CMake `FATAL_ERROR`) | Static | Static | Static | Static | Static | Static |
| Qt/QML deployment into install tree | Static (guarded script) | Static | Static | Static | None (native flow) | None (native flow) |
| Secure storage backend | Verified (`aes-256-gcm-vault`) | Coded (`windows-dpapi`) | Coded (`keychain`) | Coded, unverified (file vault) | Coded when OpenSSL is available; **Keystore pending** | Coded (`keychain`) |
| Realtime SDK runtime + license staging in packages | Static | Static | Static | Static | None (native layout) | None (native layout) |
| Payment deep-link parsing + in-app routing | Verified (Linux) | Linux shared-code tests only; target unverified | Linux shared-code tests only; target unverified | Linux shared-code tests only; target unverified | Linux shared-code tests only; target unverified | Linux shared-code tests only; target unverified |
| OS-level incoming deep-link delivery | **Pending** | **Pending** | **Pending** | **Pending** | **Pending** | **Pending** |
| Safe-area insets API | Verified (bounds/observable) | n/a | n/a | n/a | Coded, unverified | Coded, unverified |
| Application lifecycle suspension hook | Verified (signal path) | Coded | Coded | Coded | Coded, unverified | Coded, unverified |
| Microphone/camera permission flow | Verified (media suite) | Coded, unverified | Coded, unverified | Coded, unverified | Coded, unverified | Coded, unverified |
| External URL / host allowlist / clipboard / reveal | Verified (core logic) | Coded (Explorer branch) | Coded (`open -R` branch) | Coded (directory branch) | Coded | Coded |
| Accessibility tree (QML `Accessible.*`) | Verified (QML suite) | Unverified | Unverified | Unverified | Unverified | Unverified |
| Embedded fonts + per-OS fallback chains | Verified (Linux chain) | Coded (Segoe UI chain) | Coded (Helvetica chain) | Coded (Noto/DejaVu chain) | Coded (Roboto chain) | Coded (Helvetica chain) |
| i18n catalog (1,876 texts, English) | Verified | Unverified | Unverified | Unverified | Unverified | Unverified |
| Desktop packaging helper | Static + self-tested | Static + self-tested | Static + self-tested | Static + self-tested (host-gated) | Metadata only | None |
| Tests executed on the target | Verified | None | None | None | None | None |

## Platform adapters in code

`CMakeLists.txt` selects exactly one adapter and fails configuration for unknown systems:

- **Windows** — `OMEGAMORPH_PLATFORM_WINDOWS=1 OMEGAMORPH_PLATFORM_DESKTOP=1`; links `Crypt32`; MSVC `/W4 /permissive- /EHsc /Zc:__cplusplus` (+`/WX` under `OMEGAMORPH_WARNINGS_AS_ERRORS`) and Release link options `/DYNAMICBASE /NXCOMPAT`. Never compiled.
- **macOS** — `OMEGAMORPH_PLATFORM_MACOS=1 OMEGAMORPH_PLATFORM_DESKTOP=1`; app bundle properties with `MACOSX_BUNDLE_INFO_PLIST` pointing at a configured build-tree plist generated from `packaging/macos/Info.plist` and bundle id `com.omegarevelation.omegamorph`; links the Security framework. `packaging/macos/README.md` documents the applied integration. Never compiled.
- **OpenBSD** — `OMEGAMORPH_PLATFORM_OPENBSD=1 OMEGAMORPH_PLATFORM_DESKTOP=1`; generic `Q_OS_UNIX` paths apply. Never compiled.
- **Linux** — `OMEGAMORPH_PLATFORM_LINUX=1 OMEGAMORPH_PLATFORM_DESKTOP=1`; optional `OpenSSL::Crypto` (`OMEGAMORPH_HAVE_OPENSSL`); Release/RelWithDebInfo hardening: `-fstack-protector-strong -D_FORTIFY_SOURCE=3 -fPIE`, link `-pie -Wl,-z,relro,-z,now`, and an `$ORIGIN`-relative install RPATH. This is the only verified target.
- **Other UNIX** — `OMEGAMORPH_PLATFORM_UNIX=1 OMEGAMORPH_PLATFORM_DESKTOP=1`; anything else is a configure-time `FATAL_ERROR`.
- **Android** — `OMEGAMORPH_PLATFORM_ANDROID=1`; Qt Widgets is required by `QApplication`; `OMEGAMORPH_ENABLE_STREAM_SERVER` defaults OFF; `QT_ANDROID_PACKAGE_SOURCE_DIR` uses a configured build-tree overlay generated from `packaging/android`. OpenSSL enables the authenticated file vault when available; otherwise configure warns that secure storage is unavailable. libsecret is not wired for Android. Never compiled.
- **iOS** — `OMEGAMORPH_PLATFORM_IOS=1`; Qt Widgets is required by `QApplication`; bundle name/version properties and `packaging/ios/Assets.xcassets` are wired with configure-time validation; stream server defaults OFF. Never compiled.

Runtime capability reporting is honest by construction: `PlatformServices::capabilities()` reports `system_browser`, `deep_links`, `clipboard`, `reveal_files`, `native_file_pickers`, `safe_area`, and `background_suspension` from compile-time facts (`QT_NO_DESKTOPSERVICES`, `QT_NO_CLIPBOARD`, desktop/mobile), and `Settings` mirrors `OMEGAMORPH_ENABLE_STREAM_SERVER` (ON on desktop, OFF on mobile), `OMEGAMORPH_ENABLE_RECORDING` (OFF), and `OMEGAMORPH_ENABLE_GLOBAL_SHORTCUTS` (OFF) as build-enabled flags instead of faking success.

Realtime SDK gating is strict and platform-aware: Decart v0.3.3 is pinned to an immutable commit and its generated version header is re-validated; the local LiveKit prefix must report exactly 1.13.1; per-target runtime file names (`livekit.dll`/`livekit_ffi.dll`, `liblivekit*.dylib`, `liblivekit*.so`) must exist in the prefix, with a `FATAL_ERROR` for platforms without a validated runtime layout.

## Secure storage by platform

`src/core/SecureStore.cpp` selects one backend per platform and reports it via `backendName()`:

| Backend | Platforms | Status |
|---|---|---|
| `windows-dpapi` (CryptProtectData/CryptUnprotectData) | Windows | Coded, unverified |
| `keychain` (SecItem generic passwords, `WhenUnlockedThisDeviceOnly`) | macOS, iOS | Coded, unverified |
| `libsecret` | Linux/UNIX | Coded but **disabled**: `OMEGAMORPH_HAVE_LIBSECRET` is never defined by the build system |
| `aes-256-gcm-vault` (OpenSSL) | Linux/UNIX, and Android when OpenSSL is available | Verified (Linux); coded and unverified on Android |
| `unavailable` | Android today | **Pending**: Android Keystore backend not implemented |

Verified Linux behavior: 256 KiB value cap, atomic `QSaveFile` writes, `0700` vault directory, `O_NOFOLLOW`/owner-checked 32-byte install key, 8,192-round SHA-256 key derivation bound to the key as AAD context, `ReadStatus` taxonomy (`Ok/NotFound/InvalidKey/Unavailable/Corrupt`), and native-outage fallback with migration back to the native store. Native-outage and migration paths are covered by `tests/settings_securestore_integration.cpp`, which also asserts the Linux backend is the vault (or `libsecret` if ever enabled) and that `isOsBacked()` is false for the vault.

**Android consequence:** when native OpenSSL is available, Android can use the authenticated file vault; otherwise `SecureStore` reports `unavailable` and configuration warns. A Keystore backend remains pending. Device identity still works there through `QSysInfo::machineUniqueId()` (hashed, `OmegaMorph/device-v1:` domain) with QSettings persistence as the secondary store.

## Accessibility

- 96 of 117 production QML files declare `Accessible.*` properties (~900 declarations at documentation time), including roles for dialogs, panes, headings, toolbars, groupings, tab lists/tabs, switches, checkboxes, scroll bars, and alert messages, plus 8 `Accessible.announce` live-region calls.
- Keyboard semantics are implemented in the custom controls themselves: `SegmentedControl` documents and handles arrow-key/Home/End selection, `StyledScrollBar` exposes `Accessible.onIncreaseAction`/`onDecreaseAction`, and `Switch` exposes press/toggle actions.
- Escape routing distinguishes five mandatory dialogs (`deepfake-disclosure`, `watermark-disclosure`, `idle-disconnect`, `contact`, `enterprise`) that ignore the global escape, emit `AppController::dialogEscapeRequested`, and stay open; ordinary dialogs close. This is asserted by the Stage 5 native suite (6/6).
- `tests/qml/tst_accessibility.qml` (part of the 147/147 QML run) instantiates the custom button, switch, segmented control, slider, composer, preset grid, account menu, confirm dialog, mobile drawer, and maintenance view and locates them by accessible name.
- Unverified everywhere: actual screen-reader output (NVDA/Orca, VoiceOver, TalkBack), focus order under real window managers, and mobile accessibility services. The tree is verified against Qt's accessibility API, not against assistive technology on the target platforms.

## Packaging

### CPack (desktop install-tree packages)

`OMEGAMORPH_ENABLE_CPACK` (OFF by default, ON via the `package` preset or `build.sh PACKAGE=1`) produces ZIP (Windows), DragNDrop (macOS), or TGZ (other desktop) archives with a SHA-256 checksum, `CPACK_THREADS 1`, and system/processor-tagged file names. Static guards refuse CPack on Android/iOS, on unknown systems, with absolute (non-relocatable) install dirs, and without automatic Qt/QML deployment (shared Qt, non-cross Unix, prefix-relative dirs); outside CPack the same conditions degrade to a warning. Install rules place the LiveKit runtime per target (Windows `bin/`, macOS `Contents/Frameworks`, Linux libdir) with symlink-chain-following installs, and install the Decart and LiveKit license notices — installing a realtime tree without notices is a hard error at install time, while build/test-only SDK prefixes without notices still build and test.

### Per-target helpers (`packaging/`)

| Target | Contents | Status |
|---|---|---|
| `packaging/linux/` | `package.sh` (versioned dir + reproducible `.tar.gz` from an existing build; qmake-driven Qt deployment; `REQUIRE_LIVEKIT=auto` policy; staged LiveKit libs + notices; package-copy RUNPATH scrub), `validate-runtime.sh` (Qt plugins/QML modules/OpenSSL, unresolved deps, WebEngine absence, isolated `--verify-qml` with fresh HOME/XDG), configured `omegamorph.desktop` + product scheme, `omegamorph.svg`, per-user `install-desktop.sh`, `qt.conf`, `package-README.md` | Static and package/runtime validated on the Linux host; not clean-machine evidence |
| `packaging/macos/` | `package.sh` (staging, `macdeployqt`, LiveKit `@rpath` rewriting, inside-out ad-hoc signing, DMG with `/Applications` link, `--verify-qml` from staged app and mounted DMG, optional Developer ID + notarization that fails closed), `validate_bundle.py`, `Info.plist`, `entitlements.plist` (empty by default), `sign_bundle.py`, notices | README states: **"implemented but not verified on macOS"**; authored on Linux, never run |
| `packaging/windows/` | `package.ps1` (x64 ZIP from an existing `OmegaMorph.exe`; `windeployqt`; LiveKit DLLs + notices; rejects browser-runtime content; validates in place and after relocation), `validate-package.ps1`; `-SkipVerify` writes `UNVERIFIED.txt` | README states no Windows build, package run, signing, or device verification has been performed |
| `packaging/openbsd/` | `pkg_create`-based unsigned local helper (`.tgz`, `/usr/local` prefix, PLIST/DESCR/MESSAGE); refuses non-OpenBSD hosts and non-native ELF by design; no RTC-disabled mode, no ports integration, no `pkg_add` test | Static only; cannot run on this host by design |
| `packaging/android/` | Configured `AndroidManifest.xml`: `org.omegamorph.app`, minSdk 28/target 37, CAMERA/RECORD_AUDIO/INTERNET, cleartext off, `singleTop`, legacy `omegamorph://payment` plus backend `omegamorph://payments/return` and valid configured-product VIEW filters, Qt activity bindings | Metadata and `aapt2` statically validated; no application build/signing/device run |
| `packaging/ios/` | Camera/microphone usage descriptions, strict ATS, `CFBundleURLTypes` with `omegamorph` plus valid configured product schemes, opaque AppIcon asset catalog, validation/prepare/package helpers | Static/configure validated; dedicated flow exists but no Xcode build/signing/device run |

The Linux packaging README states the dependency-copy limits honestly: glibc, desktop base libraries, and GStreamer multimedia elements remain host dependencies; same-host relocation is not clean-machine evidence; Qt/dependency redistribution obligations must be reviewed before publishing.

The Linux package preset and `build.sh` are the supported entry points; `build.sh` keeps the one-CPU/2 GB `systemd-run` scope on Linux and runs uncapped elsewhere without claiming those hosts as verified build paths.

## Implemented during Stage 5 (present in the tree)

- Safe-area insets: `PlatformServices.safeAreaInsets` property (top/right/bottom/left, bounded 0–32768 in tests), screen tracking with change notifications; asserted by the Stage 5 native suite.
- Application lifecycle hook: `applicationStateChanged` → `SessionController::setApplicationActive`.
- Microphone permission flow (media suite 16/16).
- Accessibility suite (`tst_accessibility.qml`) plus the escape-policy split for mandatory dialogs and preset-dialog routing.
- Mobile/desktop packaging metadata and the four desktop package helpers with their validators and self-tests.
- CPack wiring, package preset, SDK version gates, per-platform LiveKit runtime staging, and third-party license installation.

## Pending (named gaps, not in the tree)

1. **Android Keystore secure-storage backend.** Android currently reports `unavailable` from `SecureStore` (see above); no JNI/Keystore integration exists.
2. **Native incoming mobile URL forwarding.** Android intent forwarding and iOS open-URL delivery are not implemented. Desktop single-instance forwarding and process-local handlers exist, and package metadata declares `omegamorph` plus valid configured product schemes. Real browser-to-app delivery remains unverified, and arbitrary canonical schemes learned only at runtime still require a matching product build. `PlatformServices::parseDeepLink`/`handleDeepLink`, the `paymentReturnReceived` signal, and `BillingModel::handlePaymentReturn` are covered by Linux in-process tests, not target-OS delivery evidence.
3. **libsecret wiring.** The Linux native keyring backend exists in code but is compiled out because no build path defines `OMEGAMORPH_HAVE_LIBSECRET`.
4. **iOS packaging flow.** Only generic bundle properties plus the shared plist exist; no asset catalog or dedicated iOS target.

## Unverified (no runtime evidence)

- All non-Linux compiles and binaries: Windows (MSVC), macOS, OpenBSD, Android, iOS.
- All packaging artifact production (tar.gz, DMG, ZIP, OpenBSD tgz, APK/AAB): helpers and validators exist and the gate plus five self-test groups pass on the Linux host; no artifact-producing run is claimed. The OpenBSD helper cannot run on this host by design.
- Real Decart/LiveKit provider sessions on any platform (tests use fake drivers and loopback servers, as in Stage 4).
- Camera/microphone hardware access, OS permission prompts, native file pickers and file-manager reveals, screen readers, touch input, real safe-area rendering, mobile background suspension, DMG Gatekeeper/notarization behavior, Windows SmartScreen/reputation, OS-level deep-link delivery, and clean-machine package installation.
- Host dependency closure of any produced package (glibc/desktop base libraries, GStreamer backends, codecs).

## Stage ownership

Stage 6 owns comprehensive functional/visual/memory testing. Stage 7 owns final auditing, optimization, repair, and production-readiness verification. Claims about non-Linux platforms must remain at "Coded, unverified"/"Static" until a target-host run produces evidence; per the packaging READMEs, a successful same-host packaging run is packaging evidence, never clean-machine or hardware compatibility proof.
