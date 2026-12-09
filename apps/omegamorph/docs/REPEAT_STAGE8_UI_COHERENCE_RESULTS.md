# Repeat Stage 8: UI coherence repair result

This stage repaired the user-visible disconnected/glitchy layout behavior after the parallel agent passes. The work was intentionally structured as an information-gathering pass followed by a coordinated repair pass, then re-verified on a frozen UI tree.

## Verdict

**DONE for Linux UI coherence.** The current tree builds, the full registered native suite passes, the full QML suite passes, localization/static gates pass, and the independent visual reviewer returned `UI_PARITY_DONE` for all 30 captures.

The review is offline/Qt-only. It is not a physical-device, screen-reader, GPU, or interactive display certification. It also does not certify real provider, camera, or payment flows.

## What was wrong

The parallel implementation had no single shell density/layout owner. Several components independently interpreted `Platform.mobile`, window width, and local width:

- the header used window `mobileLayout`, while workspace/siblings used their own available width;
- mobile drawer/separation and breadcrumb anchoring moved with compact density;
- the realtime workspace was destroyed when a user moved to a sibling surface, stopping a live session or clearing media and recreating transient UI state on return;
- side-by-side video reserved aspect ratio for a full-width stage instead of half-width panes;
- page loading failures looked like missing content rather than an explicit retryable error;
- the mobile drawer could take input focus while the page stayed focus-enabled behind it;
- dialogs could steal focus from a newer dialog in the same event turn;
- a cached permission denial could disable production camera recovery;
- billing had two dialog owners that could stack from one open request;
- the idle banner duplicated the mandatory idle modal;
- some dialogs still inherited Basic-style header furniture or used raw font literals;
- Escape could not reliably exit fullscreen video;
- qmllint was documented but not registered as a gate.

## Repairs implemented

### Shell and workspace state
- `AppHeader` now separates two concepts: `compact` controls responsive size/typography, `mobileLayout` controls the mobile trigger/separation/anchor. The shell passes explicit mobile modality from the actual window layout.
- `ModelWorkspace` keeps each surface alive after first activation and controls visibility through `StackLayout`, so switching about/API/batch does not destroy realtime media while the workspace remains alive. Leaving the model route still destroys it.
- `Sidebar.openLocalDialog()` no longer closes the mobile drawer before `App.openDialog`; the central coordinator establishes dialog state and closes the drawer afterward.
- `PageRouter` distinguishes available routes, loading, ready, and error; the shell shows a localized loading message or a retry action instead of only a raw route string.
- `MobileDrawer`/content modality now prevents background keyboard interaction behind the drawer.

### Realtime and dialogs
- `RealtimeStage` computes side-by-side pane aspect ratio from the actual selected pane width, not full stage width.
- `ConfirmDialog`, `PresetEditorDialog`, `SavePresetDialog`, `AddCreditsDialog`, `ContactDialog`, and disclosure dialogs now avoid focus-stealing when another dialog is active.
- `IdleDisconnectDialog` is suppressed from the duplicated realtime banner.
- `VideoSurface` listens for application Escape and exits fullscreen only when it owns the fullscreen state.
- `LibraryFolderDialog` disables Basic-style header furniture.
- `RealtimeInputPanel` preserves cached-denial retry behavior instead of disabling the camera action.
- `BillingPage` uses the shell-owned add-credits dialog loader only.

### Accessibility/token hardening
- Mobile drawer modality now uses mobile layout, not compact width alone.
- Dialog title fonts use theme tokens.
- `qmllint` is now a registered CTest gate over both `qml/` and `tests/qml`.
- New regressions lock the split workspace branch, parent-to-child model propagation, dialog stack restoration, native Escape precedence, workspace retention, and available-width header density.

## Reproduced final evidence

- Fresh/reconfigured offline build:`/home/omega/tmp-build/r2-stage6-integrated/build`
- Final native suite: **39/39 CTest pass** (`omegamorph_qmllint` is the new 30th registered test), total **1050.10 s**; evidence `r2-stage8-final-ctest.log`, `build/Testing/Temporary/LastTest.log`
- Full QML suite: **298 Qt Quick Test checks pass**; evidence `r2-stage8-qml-full-final2.log`
- Focused UI/layout coherence suites: **9/9** and **7/7** pass; evidence in `r2-stage8-*-test*.log`
- Native UI runtime: `[qml-verify] PASS`; evidence `r2-stage8-final-verify-qml.log`
- Fresh native screenshot matrix: **30/30 captures at `r2-stage8-ui-final2`**, validated by `verify_visual.py` and `check_state_expectations.py`; evidence hash `d6b22728...`
- Independent visual verdict: `r2-stage8-ui-final2/visual-review.json`, `UI_PARITY_DONE`
- Localization: **1,958 source texts**; first `lupdate` found 5 new strings, second reported **0 new**; evidence `r2-stage8-lupdate-first.log`, `r2-stage8-lupdate-second.log`
- Asset gate: **0 violations**, 150 QRC aliases, 47,573,072 bytes, 137 production references; evidence `r2-stage8-assets.log`
- Hygiene gate: **0 violations**, 542 text files; evidence `r2-stage8-hygiene.log`
- Packaging metadata gate: PASS with schemes `omegamorph, secondary`; evidence `r2-stage8-packaging.log`
- Non-English production UI gate: **36/36 checks pass** plus negative control detected; evidence `r2-stage8-i18n-production.log`

## Remaining Stage 8 limitations

- These are Linux/Qt-only results; Android/iOS/mobile forward paths remain coded/static and device-unverified.
- Offscreen rendering is not a display/GPU test.
- No physical human review is claimed.
- A golden/perceptual visual baseline is still not maintained.
- Backend production integration and the frozen-tree final ASan/TSan rerun remain under the next task.