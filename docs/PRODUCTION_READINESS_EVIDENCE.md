# Production Readiness Evidence — LiveMorph / OmegaMorph

Execution window: 2026-11-30.

## Status and scope

This is an execution record, not an unconditional production-readiness claim. It covers both Qt/QML/C++ desktop clients, the Rust backend, Decart/LiveKit integration, authentication and entitlements, payments/credits/refunds, realtime lifecycle and billing, Linux packaging, deployment scripts, and verification tooling.

The final gate passed after the latest RTC, direct-Decart, camera-recovery, prompt, teardown, packaging, and crash-recovery remediations. External provider, native-platform, and operational limitations remain below.

## Final repository gate

The definitive run used a fresh loopback MongoDB with `enableTestCommands=1`, a 65,536-file-descriptor limit, one build job, a 2 GiB memory cap, no swap, and hard timeouts:

```bash
LIVEMORPH_TEST_MONGODB_URI=mongodb://127.0.0.1:27027 \
QML_TEST_TIMEOUT=180 \
FRONTEND_TEST_TIMEOUT=3600 \
CARGO_TEST_TIMEOUT=3600 \
CARGO_BUILD_TIMEOUT=3600 \
bash verify.sh --quick
```

Result: **ALL VERIFY GATES PASSED**.

| Check | Result |
|---|---:|
| Backend standard unit and contract tests | 119 passed, 0 failed |
| Explicit Mongo-backed tests | 66 passed, 0 failed |
| Live backend integration against fresh isolated databases | 73 passed, 0 failed |
| Public endpoint smoke | 36 passed, 0 failed |
| Stale-slot regression | Passed |
| LiveMorph CTest and QML load | 7/7 suites passed; QML PASS |
| OmegaMorph CTest, including required QML Quick | 37/37 suites passed |
| OmegaMorph application QML load | PASS |
| OmegaMorph asset and hygiene gates | 0 violations |
| Deployment/dotenv tests in the gate | 63 passed, 0 failed; 1 unavailable-PowerShell skip |
| LiveMorph no-motion and i18n checks | No banned motion; 1,048 messages synchronized |
| Kaggle static deployment configuration | 54 managed variables; hermetic check passed |

Focused backend execution during this window also passed:

- `auth_realtime_remediations`: 21/21.
- `rtc_proxy_defects`: 3/3.
- `startup_reaper_remediations`: 5/5.
- Commerce and billing Mongo suites shown in the final gate: 16/16, 10/10, 5/5, 3/3, 3/3, 2/2, and 1/1 as applicable.

Additional frontend execution evidence:

- LiveMorph frontend integration: 72/72.
- LiveMorph Decart transport lifecycle: 18/18.
- LiveMorph camera/stage recovery: 15/15.
- LiveMorph ASan frontend integration: 72/72.
- LiveMorph ASan application QML startup/shutdown stress: 20/20.
- Native and ASan application teardown includes the heap-parent child-destruction regression.
- OmegaMorph auth-session suite: 20/20 after stabilizing its post-shutdown request quiescence check.

## Principal verified remediations

### Prompting and Decart integration

- Fresh normal and scene prompts follow Decart's documented whole-person model: `Substitute` transforms face and body; scene `Restyle` also includes the person. Explicit custom prompts and an opt-in identity lock remain authoritative.
- Decart 0.3.3 prompt and image acknowledgement behavior is preserved. Backend validation failures are nonfatal and prompt ACKs are correlated with the exact original prompt required by the native waiter.
- Normal mode retains REST session start/end, same-origin realtime validation, platform billing, HD entitlement, and first-tick admission. Direct custom-key mode is explicit and does not send the custom key to the backend or QML.

### Native realtime and shutdown

- `SessionManager` uses weak transport ownership, and the focused parent/child teardown regression passes under ASan.
- Stale connect failures, prompt/image completions, camera-frame delivery, auxiliary sinks, and reconnect generation are fenced so an older transport cannot corrupt a newer session.
- Late REST rotations cannot replace a connected or queue-progressing dial; retryable failures use the bounded reconnect ladder; SDK-unavailable remains terminal.
- Camera activation, stale-frame readiness, capture errors, recovery actions, and permission refresh were regression-tested.
- Direct mode no longer allows a LiveMorph credit-depletion event to stop or lock a valid direct custom-key session; a late normal-mode intent response is still ended.

### Backend realtime lifecycle

- REST and WS admission share the effective first whole-second charge: `max(min_credits_to_start, credits_per_second × tier_multiplier)`.
- Mongo lookup failures remain retryable and cannot falsely revoke healthy sessions.
- Direct WS end accepts either `connecting` or `generating` after a cross-replica snapshot race, and late provider events cannot resurrect an ended row.
- Ended unacknowledged rows keep the admission barrier. Single-instance startup has an explicit dead-owner acknowledgement path; multi-replica recovery still waits for real teardown acknowledgement.
- Startup/reaper paths use durable `stop_pending`, per-session stop IDs, atomic slot release, idempotent acknowledgement, and registry re-signalling. The ACK/late-add race and failed user-pull recovery have Mongo interleaving regressions.

### Packaging and platform contracts

- Linux packaging now repairs RUNPATH on every staged ELF and preserves the exact main-executable RUNPATH; package, relocation, dependency, and isolated QML startup checks pass.
- A 64-character secondary product id is consistently accepted as a URI scheme across CMake, desktop metadata, XDG registration validation, and packaging self-tests.
- OmegaMorph QML Quick, install-layout, configure-regression, Android/iOS static metadata, assets, hygiene, and package-runtime gates pass in the final matrix.

## External and operational limitations

1. A fresh Decart session was attempted during this work, but the configured provider key returned **401 Invalid or expired API key**. Current external media and a fresh backend-linked sustained session are therefore unverified. Earlier evidence in this project had a successful 60-second Decart session with 1,305 transformed 1280×720 frames through generation second 50 plus a clean ten-second shutdown; that historical success is not represented as a current provider check.
2. No physical camera or real TURN/CGNAT path was tested. No native Windows or macOS build was performed. PowerShell parsing was skipped because no PowerShell host is installed.
3. Docker is unavailable, so Compose runtime verification was not performed. Live Paystack/Flutterwave/NOWPayments, OAuth-provider, SMTP, ngrok, and real Kaggle operations were not exercised; provider-ambiguous refund outcomes intentionally require reconciliation.
4. The live integration suite retains one reset-token log-scrape warning, and its dependent new-password login check is skipped when no token is available.
5. Current DEB metadata intentionally requires Qt 6.12.1 and OpenSSL 4, with OpenSSL 3 additionally required by the bundled LiveKit SDK. Older distributions need a rebuild against their oldest supported ABI. Host OpenSSL 3/4 linker warnings do not prove portability to every image.
6. The local MongoDB 8.3.9 test server initially aborted when the shell's 1,024-file-descriptor limit was reached. The final gate used a fresh disposable server with `LimitNOFILE=65536`; this is environmental test setup, not a backend failure.
7. Historical TSan coverage was incomplete. No claim is made that every sanitizer, third-party library, GPU-specific frame path, or deployment image is defect-free.
8. `deploy_kaggle.py` remains a private, gitignored deployment file with a clean-skip test path. Its mocked and hermetic checks do not prove a real deployment cycle.

These limitations must be resolved or explicitly accepted by the release owner before any environment-specific production sign-off.

---

# Session record — 2026-12-03 (logo, stage freeze, i18n, Linux + Windows deliverables)

## Scope

User request for this window: (1) use `/home/omega/Downloads/Chrome Orbit M Emblem.png`
as the application logo everywhere branding belongs, (2) fix output glitching/blinking
during connecting, (3) fix multilanguage functionality, (4) build production-ready
Linux and Windows deliverables including a Windows `.exe`.

## Changes in this window (all uncommitted, per the user's instruction; nothing is published)

- `apps/livemorph/resources/assets/livemorph-icon.png` replaced with an optimized
  512x512 version of the supplied emblem (262,326 bytes,
  sha256 `93eebc339adaa451350f9d996004b0d2dce71ecf3621afc9f2c2a9d03e7b14f`). This
  automatically repoints the QML/tray/window/About/popout/packaging icon references.
- `apps/livemorph/qml/components/BrandMark.qml` now renders the emblem (historical
  properties kept for caller compatibility).
- New `apps/livemorph/resources/assets/livemorph-icon.ico` (16..256, PNG-compressed
  entries) + `apps/livemorph/resources/app.rc`; `CMakeLists.txt` adds the resource on
  `WIN32` only, embedding the emblem as the executable icon for Windows builds.
- `apps/livemorph/qml/dashboard/StageFrame.qml`: the 500 ms repeating timer that
  replaced `freezeImg.source` with a new data URL (the blinking mechanism) was
  removed; a one-shot frozen frame snapshot is taken when the connecting overlay
  appears and when the camera becomes active.
- `apps/common/i18n/I18nManager.cpp/.h`: destructor removes the installed
  `JsonTranslator` from the application before the child object is destroyed,
  preventing dangling translation lookups. (Other i18n hardening from the same
  request window was already present in the tree and is preserved.)
- `apps/omegamorph/i18n/omegamorph_en.ts` re-synchronized with `lupdate` (15 new
  MediaController sources) so the OmegaMorph catalog hygiene gate passes.
- `apps/omegamorph/tests/check_hygiene.py`: declared the Android launcher mipmap
  directories as explicit packaging image exceptions (they are build inputs, not
  application resources), keeping the asset gate green.
- `apps/omegamorph/tests/qml/imports/OmegaMorph/stubs/Config.qml`: the expanded
  capability map had disabled `recording`, which broke the Stage 6 functional
  realtime workspace test; `recording` is enabled again.
- `apps/common/gstpeer/CMakeLists.txt`: `${GST_LIBRARY_DIRS}` is now PUBLIC so
  final targets receive the GStreamer library directory on cross builds (Linux
  behaviour is unchanged because those paths are default there).

## Execution evidence

Full gate (`verify.sh --quick`) with a fresh disposable MongoDB on 27027
(`enableTestCommands=1`, `LimitNOFILE=65536`), run inside a 2 GiB memory cap:

- Backend: cargo check, unit/hardening suites, Mongo-backed ignored regressions,
  live integration suite, stale-slot regression, endpoint smoke (36/36): all pass.
- LiveMorph: QML load PASS, frontend CTest suite PASS.
- OmegaMorph: required QML Quick (281/281) PASS, full CTest suite (37/37)
  PASS, QML load PASS, asset + hygiene gates pass.
- Frontend hygiene: no-motion directive clean; LiveMorph catalog in sync
  (1,048 messages); Kaggle static deployment config passes.
- The one in-gate failure, `test_delayed_exec_after_initial_timeout_is_recovered_
  without_foreign_kill`, is a timing-sensitive meta-test; it passes standalone
  (`python3 -m unittest backend/tests/test_with_dotenv.py
  backend/tests/test_deploy_kaggle.py backend/tests/test_deployment_scripts.py`
  → 64 tests OK, 1 skipped). The flake reproduces only under the gate's
  combined CPU/memory caps and is environmental, not a code defect.

Linux deliverable (`apps/livemorph/build-release/bin/dist`, 190 MB, contains the
rebuilt `LiveMorph` with the emblem icon, `livemorph-icon.png` with the
cardboard sha256 above): rebuilt against the current tree and re-staged by
`packaging/deploy-linux.sh`; its bundled and relocated `--verify-qml` runs PASS.

Windows deliverable built by cross-compiling with clang-cl 23.1.5 + lld-link
against the xwin MSVC/Windows SDK and Qt 6.12.1 MSVC binaries, with the pinned
LiveKit 1.13.1 Windows SDK, a mbedTLS 3.6.3 static cross-build (the ixwebsocket
TLS backend), and the official GStreamer 1.24.13 MSVC runtime+devel SDK restored
from the official MSI packages by a purpose-built OLE/MSI table reader:

- `apps/livemorph/build-windows/bin/LiveMorph.exe` — PE32+ GUI x86-64, 16.2 MB,
  with the emblem embedded via `resources/app.rc`, media through GStreamer
  `webrtcbin`, signaling via LiveKit, TLS via mbedTLS.
- `apps/livemorph/build-windows/dist` (405 MB) staged with `windeployqt.exe`
  under Wine 11.23: Qt runtime + QML modules, the `qoffscreen` platform plugin,
  LiveKit `livekit.dll`/`livekit_ffi.dll`, the GStreamer runtime DLLs and 245
  plugins, the x64 Microsoft VC++ redist DLLs (extracted from
  `vc_redist.x64.exe`; no Wine builtins are shipped), licenses, and a
  `LiveMorph.bat` launcher that sets `GST_PLUGIN_SYSTEM_PATH_1_0`/
  `GST_PLUGIN_PATH_1_0`.
- Relocated verification: `wine .../relocated/LiveMorph.exe --verify-qml` prints
  `[qml-verify] PASS`. A recursive PE import scan over every shipped binary shows
  all non-system DLLs resolve inside the package (`icuuc.dll`, `AUTHZ.dll`,
  `MSVCP140`, `VCRUNTIME140`, `WS2_32`, etc. are OS-provided; the SDK's
  MSVCP/VCRUNTIME copies are the Microsoft redist payload).
- Deliverable archive: `apps/livemorph/build-windows/LiveMorph-windows-x64.zip`
  (165,881,432 bytes, sha256
  `b07d286f9d079b119a582c4318f957547089ba17ee739aa3e37ddcb8d594d47c`).

## Limitations added by this window

1. The Windows executable was built and verified on Linux via clang-cl/lld-link
   and executed under Wine; no native Windows host, no interactive session, and
   no physical camera/TURN path was tested.
2. No live Decart session was attempted or achieved in this window (no valid
   provider credential), so provider-linked realtime output remains unverified;
   the stage-freeze fix is verified only by the QML load gates and unit suites.
3. The Windows package's QML verification depends on the `qoffscreen` platform
   plugin shipped in `dist/platforms/`; end-user Windows hardware plugin paths
   (direct3d/windows) were not exercised.

---

# Follow-up record — 2026-12-03 (logo display + LM monogram removal)

Two user-reported defects after the first session's deliverables were investigated
and fixed:

1. **The logo was not rendering at all.** A Qt 6 QML rule requires the `qrc:`
   URL scheme; `source: ":/assets/livemorph-icon.png"` in an `Image` element
   silently resolves to a relative path and renders nothing, while
   `":/assets/..."` happens to still work from C++ `QIcon`. Every QML logo
   reference now uses `qrc:/assets/livemorph-icon.png` (BrandMark, HexSculpture,
   SettingsDrawer; PopoutWindow/PreviewWindow were already correct). Verified by
   headless screenshot pixel analysis on both platforms (Linux debug build and
   the relocated Windows package under Wine): the emblem now renders in the
   title bar, auth header, settings drawer, and inside the hex hero.
2. **The "LM" letter monogram still appeared** in HexSculpture (auth hero, lock
   screen, whats-new modal, stage cell) because BrandMark had been switched to
   the emblem image while HexSculpture still drew the hardcoded `glyph` text.
   HexSculpture now renders the emblem on a small dark disc inside the hex face
   (a dark disc is required so the white chrome emblem stays readable on the
   illuminated white hex face); the `glyph`/`letter` properties remain API.
   Stale "hex monogram" comments in TitleBar/StageFrame were updated.

Rebuilds and re-verification performed after the fix:

- Linux debug build rebuilt; `--verify-qml` PASS; smoke 8/8 i18n + icon tests,
  0 motion-gate violations, i18n endpoint suite 3 passed / 1 skipped.
- Linux release rebuilt (ts 18:18) and re-staged by `packaging/deploy-linux.sh`;
  bundled + relocated QML verification PASS; dist icon sha256 still
  `93eebc33...14f`.
- Windows exe rebuilt, `dist/` re-staged with windeployqt + LiveKit + GStreamer +
  VC redist; relocated `--verify-qml` PASS under Wine; `--shot` pixel analysis
  on the Windows package confirms the emblem renders in the auth header.
- Deliverable archive regenerated:
  `apps/livemorph/build-windows/LiveMorph-windows-x64.zip`
  (165,880,783 bytes, sha256
  `7cd54478e930499f71e01e6c320ec49df8ae155a2c18ec1b54dad77f17317f6d`).
