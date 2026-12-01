# Repeat Stage 5 Android packaging/behavior audit

Recorded 2026-11-29. Scope was `packaging/android/**` plus Android-specific
fixtures and this evidence document. Backend and C++ sources were inspected
read-only. No Git operation was used.

## Findings and repairs

1. **Backend returns were not declared in Android.** The old manifest contained
   only `omegamorph` with host `payment`. The generated manifest now contains an
   exported, BROWSABLE VIEW filter for legacy
   `omegamorph://payment/{orderId}`, the application/backend form
   `omegamorph://payments/return?reference=...&order_id=...`, and the configured
   product/backend form
   `{product}://payments/return?reference=...&order_id=...`.
   `AndroidManifest.xml.in` and `ConfigureManifest.cmake` generate the concrete
   file from the same `.env` product ID used by the app. The current configured
   schemes are `omegamorph` and `secondary`; `Renamed-Slot` generation was also
   tested and normalizes to `renamed-slot`. An `omegamorph` product is
   de-duplicated. Product-ID and URI-scheme validation are separate: valid
   1-64 character product IDs may contain underscores, while product URI
   schemes are lowercase, at most 63 characters, and exclude underscores.
   URI-incompatible but otherwise valid products intentionally generate only
   the `omegamorph` handlers, with explicit configured-ID, empty-scheme, and
   `omegamorph-only-product-uri-invalid` application metadata. Malformed,
   primary/foreign, and over-64 IDs still fail generation.

   Android cannot add schemes after installation. Runtime bootstrap allowlists
   and `QDesktopServices::setUrlHandler` are not OS registration. If the
   backend's canonical ID differs from the configured ID, a matching product
   build is required for that canonical scheme when the canonical ID has a
   valid URI scheme. A URI-incompatible product remains omegamorph-only by
   design and cannot acquire a product handler through runtime discovery.
   Arbitrary runtime scheme registration is not claimed.

2. **The old SDK floor was unusable with Qt 6.12.** `minSdkVersion=26` was below
   the Qt 6.12 API-28 floor (Qt's deployment tool rejects lower values). The
   manifest now declares API 28 minimum and API 37 target, matching the Qt 6.12
   supported Android range. Package `org.omegamorph.app`, version code 1, and
   version name 1.0.0 are unchanged.

3. **Camera permission implied a required camera.** An initial `aapt2` badging
   run showed required `android.hardware.camera` despite optional `camera.any`.
   The manifest now explicitly marks legacy camera, camera-any, autofocus, and
   microphone features `required=false`. Final badging reports all four as not
   required. CAMERA, RECORD_AUDIO, and INTERNET are the only source-manifest
   permissions. Runtime Qt camera/microphone permission requests remain in the
   read-only native implementation.

4. **Qt deployment metadata was incomplete.** The template restores the Qt
   permission/feature merge markers and current `configChanges`, retains
   `QtApplication`/`QtActivity`, `android.app.lib_name=OmegaMorph`, `singleTop`,
   `extractNativeLibs=true`, and disables background running and cleartext
   traffic. `android.app.extract_android_style=minimal` matches Qt Quick
   Controls 2. No `autoVerify` claim is made for custom schemes.

5. **ABI and local-resource packaging are explicit.** The configure helper
   accepts only Qt 6.12's `arm64-v8a`, `armeabi-v7a`, `x86`, and `x86_64` ABIs,
   requires `c++_shared` when `ANDROID_STL` is supplied, and rejects platform
   levels below 28. ABI selection remains with the Qt for Android kit; the
   manifest does not fabricate ABI support. All 150 local media/font/preset/icon
   resources remain compiled through `resources/resources.qrc`, with QML through
   `qt_add_qml_module`; no duplicate Android assets tree or remote asset source
   was added.

## Files

- `packaging/android/AndroidManifest.xml.in` — configurable source template.
- `packaging/android/AndroidManifest.xml` — concrete `secondary` product manifest
  consumed by the existing Qt package-source overlay.
- `packaging/android/ConfigureManifest.cmake` — configure/package-time product,
  ABI, STL, and API validation plus manifest generation.
- `packaging/android/README.md` — required generation step, supported forms,
  toolchain contract, and non-registration/non-device limitations.
- `tests/check_android_packaging.py` — focused static/configure checker and
  negative fixtures.
- `docs/REPEAT_STAGE5_ANDROID.md` — this evidence.

## Reproduced checks

All test commands ran through `systemd-run --user --scope` with `CPUQuota=100%`,
`MemoryMax=2G`, and `MemorySwapMax=0`. Fixtures and outputs are under
`/home/omega/tmp-build`. The final passing aggregate ran sequentially in one
shared scope with `TMPDIR=/home/omega/tmp-build`; its consolidated evidence is
`/home/omega/tmp-build/r2-stage5-android-sequential.log`.

| Check | Result | Evidence |
|---|---|---|
| Default `.env` manifest generation | PASS; schemes `omegamorph, secondary` | `/home/omega/tmp-build/r2-stage5-android-configure-default.log` |
| Initial focused checker with self-tests | **PASS, 10 classes**: current/stale generation, static wiring, renamed product, de-duplication, default product, valid ABI/API settings, invalid IDs, duplicate env, invalid ABI/STL/API, and negative XML mutations | `/home/omega/tmp-build/r2-stage5-android-focused-final.log` |
| Uniform URI-policy follow-up | **PASS, 12 classes** plus default-secondary shared packaging, **20 shared self-tests**, and compiled `aapt2` checks: accepted underscore/64-character omegamorph-only fixtures, valid 63-character boundary, explicit URI-policy metadata, all-uppercase `RENAMED-SLOT` normalization, reserved-primary/malformed rejection, and URI-metadata mutation detection | `/home/omega/tmp-build/r2-stage5-android-uri-policy-final-sequential.log` |
| `aapt2 link` against installed Android 36.1 `android.jar` | PASS for the generated manifest | `/home/omega/tmp-build/r2-stage5-android-aapt-link-final.log` |
| `aapt2 dump badging` | PASS: package/version, API 28/37, exact permissions, all camera/microphone features optional | `/home/omega/tmp-build/r2-stage5-android-aapt-badging-final.log` |
| `aapt2 dump xmltree` | PASS: compiled exported activity and both VIEW filters/schemes inspected | `/home/omega/tmp-build/r2-stage5-android-aapt-xmltree-final.log` |
| Existing native focused functions | **4/4 PASS** including init/cleanup: backend return validation and mobile metadata | `/home/omega/tmp-build/r2-stage5-android-native-focused.log` |
| Local asset gate | PASS: 150 qrc aliases/files, 47,573,072 bytes, 53 production references, zero violations | `/home/omega/tmp-build/r2-stage5-android-assets.log` |
| Shared packaging gate | PASS: metadata/safeguards and `omegamorph,secondary`; static host-side evidence only | `/home/omega/tmp-build/r2-stage5-android-shared-packaging-final.log` |
| Shared packaging negative self-tests | PASS: 16 validation classes | `/home/omega/tmp-build/r2-stage5-android-shared-packaging-selftest.log` |
| Registered CTest follow-up | Host CMake configure PASS; `omegamorph_android_packaging_static` **1/1 PASS** | `/home/omega/tmp-build/r2-stage5-android-uri-policy-registered-ctest.log` and `/home/omega/tmp-build/r2-stage5-android-uri-policy-final-sequential.log` |
| Hygiene gate | PASS: zero violations across 526 text files; 162 binary files skipped | `/home/omega/tmp-build/r2-stage5-android-uri-policy-final-sequential.log` |

The Linux packager, runtime-package tester, and shared checkers are outside this
lane and were not edited.

The `manifest-final.apk` used for `aapt2` inspection is a **manifest-only static
validation artifact**, not an OmegaMorph application package. It contains no
built OmegaMorph/QML/native runtime, was not signed or installed, and is not
evidence of ABI packaging or runtime behavior.

## Blockers and non-claims

- The top-level `CMakeLists.txt` now includes `ConfigureManifest.cmake` in its
  Android branch, emits a build-tree package overlay, and registers
  `omegamorph_android_packaging_static`. The registered configure/CTest follow-up
  passes. A product change still requires CMake reconfiguration and a matching
  package build; it cannot alter an installed package's schemes.
- No Qt for Android kit was identified in the inspected host installation. The
  installed SDK has only Android 36.1 and NDK 29.0.14206865; Qt 6.12 documents
  API 37 and NDK r30/JDK 21 for its supported stack. A real Android CMake
  configure, APK/AAB application build, ABI inspection, and signing were not
  possible with the verified inputs available here.
- Native Android VIEW/`onNewIntent` forwarding remains explicitly unimplemented
  in the read-only C++ sources. Manifest registration is not proof that a cold or
  warm browser return reaches `PlatformServices`.
- No emulator or physical device was launched. Camera/microphone hardware,
  Android permission prompts, cold/warm deep links, external payment-provider
  returns, cleartext-loopback behavior, lifecycle handling, and installation were
  not verified. No arbitrary runtime scheme registration or physical-device
  verification is claimed.
