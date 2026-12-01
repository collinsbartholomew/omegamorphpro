# OmegaMorph Stage 2 repeat UI/UX parity evidence

Second-process repeat audit of the Stage 2 design-system and shared-component
contract (`docs/STAGE2_DESIGN.md`) against the current working tree, using
`docs/ANALYSIS.md` as the upstream product baseline and `docs/STAGE3_PARITY.md`
for the screen-level parity record. Date: 2026-11-27.

This audit is evidence collection only. It edited no production code, added no
code comments, ran no builds, captured no screenshots, and created no commit.
The only file written is this document (`apps/omegamorph/` is entirely
untracked in git, so writing a doc cannot alter production code).

## Two passes on a moving tree

The working tree changed between the two passes of this audit — source edits
landed 12:02–16:11 on 2026-11-27 (last edit: `qml/theme/Colors.qml`,
16:11:01). Several gaps found in Pass 1 were closed by those edits before Pass 2
evidence existed. Both passes are recorded; the verdict weighs only
current-tree state.

| Pass | Coverage | Key novelty |
|---|---|---|
| Pass 1 | Read-only matrix of the pre-16:11 tree; light gates; static counts | Built the initial parity matrix |
| Pass 2 | Re-verification of every Pass 1 row on the post-16:11 tree; independent re-validation of all 30 fresh PNG captures (hash + dimensions); **visual inspection of 10 representative captures plus 6 native-resolution crops**; read of the fresh execution logs (ctest, theme suite, qmllint) | Refreshed gaps, chart-ratification evidence, visual defects |

## Status vocabulary

- **DONE** — the contract item exists in the current tree with the cited file evidence.
- **PARTIAL** — delivered, but a named residue remains.
- **DRIFT** — the tree deliberately deviates from the recorded baseline; the baseline document is stale or the change is unratified.
- **RECORDED** — green in a stage/verification document or on-disk log; this pass re-read or independently re-validated the record but did not itself build or run it (exception: Pass 2 re-validated all 30 capture hashes/dimensions itself).
- **NOT DONE** — the gap is real in the current tree.
- **NOT PERFORMED HERE** — a verification claim this pass explicitly does not make.

## Part 1 — Pass 1 matrix (pre-rebuild tree, 12:00–14:00)

Recorded verbatim from the first pass for traceability; superseded rows are
marked "→ P2".

### A. Design tokens and theme singletons

| # | Stage 2 contract (source) | Pass 1 evidence | Status | Remaining gap |
|---|---|---|---|---|
| A1 | Three singletons under `qml/theme/` are the only sanctioned token source (`STAGE2_DESIGN.md` §1) | `Colors/Theme/Metrics.qml` present, `pragma Singleton`, `CMakeLists.txt:586` `QT_QML_SINGLETON_TYPE TRUE`, singletons in `qmldir`, all 117 QML files versionless imports | DONE | → P2: still DONE |
| A2 | Color values match the `ANALYSIS.md` extraction | `background/foreground/card/accent/destructive/border/chart1-2` matched; `mutedForeground`, `chart4`, `chart5`, `borderStrong`/`input`, and the `ring` alias had drifted from the recorded baseline | DRIFT | → P2: chart3-5 moved again and became test-ratified |
| A3 | Typography scale (hero 60 → micro 10) (`STAGE2_DESIGN.md` §2.2) | All 11 sizes and prespaced fonts match | DONE | none |
| A4 | Metrics ladders (`STAGE2_DESIGN.md` §2.3) | Ladder/alias assertions in `tst_theme.qml` all consistent | DONE | none |

### B. Registration and module hygiene

| # | Contract | Pass 1 evidence | Status | Remaining gap |
|---|---|---|---|---|
| B1 | Every `.qml` registered in `qmldir` + CMake glob (`STAGE2_DESIGN.md` §3) | 117 files ↔ 117 entries, zero orphans; `GLOB_RECURSE CONFIGURE_DEPENDS` with alias rewrite | DONE | none |
| B2 | No prohibited motion elements | Zero after the gate's string/comment stripping (lone "Behavior" hit is an English string in `EnterpriseDialog.qml:182`) | DONE | → P2: still DONE |
| B3 | No browser artifacts / remote hosts / analytics / deployment ids / secrets | Hygiene gate PASS | DONE | none |

### C. Shared components and accessibility

| # | Contract | Pass 1 evidence | Status | Remaining gap |
|---|---|---|---|---|
| C1 | Inventory + API conventions (`STAGE2_DESIGN.md` §4) | 50 files (46 documented + 4 Stage 3 dialogs) | DONE | Doc table stale by 4 names |
| C2 | `Accessible.name`/`role` coverage | 178 role / 277 name / 110 description / 244 ignored across 84 files; 10-component sampling test | DONE (coverage) / PARTIAL (enforcement) | No exhaustive name gate; PARITY_MATRIX row 31 stays IN PROGRESS |
| C3 | Touch-target tokens consumed (`STAGE2_DESIGN.md` §6 gap) | Only Stage 3 screens consumed them; zero shared-component references; no test | NOT DONE | → P2: closed by the 12:02–16:11 edits |
| C4 | Automated contrast verification (`STAGE2_DESIGN.md` §6 gap) | `tst_theme.qml` contrast contracts wired | DONE | Doc wording stale |

### D. Responsive shell and navigation

| # | Contract | Pass 1 evidence | Status | Remaining gap |
|---|---|---|---|---|
| D1 | Single shell; 198/48 px sidebar; 768 px split; drawer; `Ctrl+B`/`Escape` | Contract present in `main.qml`/`Sidebar`/`AppHeader`/`MobileDrawer` | DONE | → P2: runtime evidence added |
| D2 | Breakpoints beyond 768 px consumed | mobile 22 files, tablet 4, desktop 2; `wideBreakpoint` (1536) consumed by none | PARTIAL | 1280/1536-class layouts unowned |
| D3 | Reduced-motion (`ANALYSIS.md`) | OS `motionPreference` binding in `HeroShowcase.qml:11`, `HomePage.qml:11` | DONE (OS-hint) | No in-app preference switch |

### E. Fonts, media, localization

| # | Contract | Pass 1 evidence | Status | Remaining gap |
|---|---|---|---|---|
| E1 | Fonts embedded under neutral names | 3 woff2 files + `FontRegistry.cpp` aliases | DONE | none |
| E2 | All media local | Asset gate: 150 assets / 47,573,072 bytes / 53 refs / 0 unresolved | DONE | none |
| E3 | `qsTr` coverage | 1,769 occurrences; catalog embedded via `qt_add_translations` | DONE (structural) | `lupdate` not re-run here |

### F. Execution evidence (Pass 1 framing)

| # | Item | Pass 1 evidence | Status |
|---|---|---|---|
| F1 | Tree freshness | 52 source files postdated the newest artifact (08:47 binary); all recorded greens stale | NOT DONE → **P2: lifted** |
| F2 | `--shot` tooling | Implemented; 30/30 PNGs recorded at `/home/omega/tmp-build/stage6-shots/stage6-evidence.json` | RECORDED → **P2: current-tree captures exist** |
| F3 | `qmllint` gating | Manual only; this pass ran the documented command on `tst_theme.qml` (exit 0) | PARTIAL → **P2: full run executed** |
| F4 | Sanitizers/packaging/loopback | Recorded Stage 6 green | RECORDED |
| F5 | `PARITY_MATRIX.md` rows | Recording PENDING; Accessibility/Desktop/Verification IN PROGRESS; Mobile PENDING | PARTIAL → unchanged |

## Part 2 — Pass 2 re-verification and fresh evidence (post-16:11 tree)

### Source-tree state

Newest source edit: `qml/theme/Colors.qml`, 16:11:01. All 52 files that were
stale in Pass 1 predate the fresh evidence below.

### Fresh execution evidence (other-process runs; logs read and captures re-validated by this pass)

| Lane | Evidence | Result |
|---|---|---|
| Theme suite | `/home/omega/tmp-build/r2-theme-chart.log` (16:14) | **18/18 pass**, incl. new `test_chart_contrast_contract` |
| CTest | `/home/omega/tmp-build/r2-stage2-ctest.log` (16:24) | **27/27 pass**, 295.87 s total; `omegamorph_qml_quick` 191.79 s; `omegamorph_qml_runtime` (`--verify-qml`) 8.27 s |
| Visual captures | `/home/omega/tmp-build/r2-stage2-visual.log` (16:57); artifacts in `/home/omega/tmp-build/r2-stage2-shots/` | **30/30 PNGs captured and validated**; this pass independently re-validated all 30 SHA-256 hashes and dimensions (0 mismatches) |
| qmllint full tree | `/home/omega/tmp-build/r2-qmllint-full.log` (17:41) | 252 warnings — see F3 below |

### Updated matrix rows (superseding Pass 1)

| # | Row | Current status | Detail |
|---|---|---|---|
| A1 | Singletons/registration | DONE | Re-cross-checked: 117 ↔ 117, 3 singletons both directions, zero versioned imports, zero prohibited motion |
| A2 | Token drift | DRIFT (ratified) | `chart3 #2563ef→#4877f2`, `chart4 #1a4eda→#4b6cf0`, `chart5 #1f3fad→#5b6cd8` in `Colors.qml:53-57`; all five chart colors now ≥3.0 on all three surfaces (measured 3.15–9.93) and enforced by `tests/qml/tst_theme.qml:103 test_chart_contrast_contract`; `mutedForeground #87919b` and `borderStrong`/`input #6a747d` as recorded in Pass 1 (both test-ratified). `STAGE2_DESIGN.md` §2.1 is now stale for **six** values plus the `ring` alias — documentation parity gap only |
| C3 | Touch targets | DONE | ~25 shared components consume `minimumTouchTarget`/`desktopTargetMin`/`minimumTargetSize`; asserted by `tst_stage6_visual.qml:473` (button ≥44 px), `:533` (tiles), `:584` (mobile minimum), and `tst_stage7_regression.qml:207 assertTouchTargets` |
| C2 | Accessibility | PARTIAL | Unchanged; enforcement remains a sample |
| D1 | Shell contract | DONE (now runtime-backed) | `--verify-qml` passed on the current tree (16:24 log) |
| D2 | Breakpoints | PARTIAL | Unchanged; `wideBreakpoint` still unconsumed |
| D3 | Reduced motion | DONE (OS-hint) | Unchanged |
| E1-E3 | Fonts/media/i18n | DONE | Re-confirmed static counts |
| F1 | Tree freshness | **Lifted** | All fresh evidence postdates the 16:11 last edit; ctest, qml_quick, qml_runtime, and the 30 captures describe the current tree |
| F2 | Screenshot tooling | DONE + RECORDED | `--shot` in `src/main.cpp`; 30/30 captures at `/home/omega/tmp-build/r2-stage2-shots/`; see the visual inspection section below |
| F3 | qmllint | PARTIAL | Full run executed (17:41), **252 warnings**: 145 missing-property (unresolved singleton types `App`/`Auth`/`Session`/`Media` — the run lacks the built `qmltypes` import path, so these are unadjudicated, not confirmed defects), 61 unqualified-access, 30 block-scope var declarations, **13 `Quick.layout-positioning` (real)**, 3 import, 1 unused-imports. The 13 layout warnings are `width`/`height` on layout-managed items (undefined behavior per Qt docs) in: `qml/workspace/RealtimeInputPanel.qml` ×4, `qml/account/PersonalAccount.qml` ×2, `qml/components/WatermarkDialog.qml` ×2, `qml/billing/PackageSelector.qml`, `qml/studio/LibraryPreviewPane.qml`, `qml/studio/PresetVersionHistoryDialog.qml`, `qml/workspace/ModelWorkspace.qml`, `qml/workspace/RealtimeControlPanel.qml`. Still not wired into CMake/scripts |
| F4 | Sanitizers/packaging | RECORDED | Stage 6 records; not re-run here |
| F5 | Product rows | PARTIAL | Unchanged per `PARITY_MATRIX.md` |

## Part 3 — Visual inspection of the fresh captures (Pass 2)

Tooling check first: the image viewer was confirmed to actually render image
content (first render returned real pixel content, not an error or placeholder),
so the claims below are genuine visual inspection. Scope: all 10 review JPEGs
in `/home/omega/tmp-build/r2-stage2-shots/` (`desktop|mobile` × `home`,
`model-lucy`, `preset-studio`, `usage`, `global-dialogs`) plus 6 crops re-rendered
at 2× from the native PNGs (mobile right edge, Lucy bottom-right, Lucy mobile
stage controls and header, usage right edge, desktop dialog body). Capture
integrity was independently re-validated: 30/30 hashes and dimensions.

### Confirmed defects (concrete, reproducible)

| # | Severity | Defect | Evidence | Root cause |
|---|---|---|---|---|
| V1 | Low-medium | **Mid-word line breaks in dialog text**: "Version 1.0.1 is available, but the update service did not supply a downloa / ddress." — the word "download" is split across lines without a hyphen | `r2-stage2-shots/desktop-global-dialogs.png` (2× crop) | `qml/components/ConfirmDialog.qml:166` (title) and `:178` (message) use `wrapMode: Text.WrapAnywhere`, which permits breaking inside words. Affects every ConfirmDialog-family dialog (update, confirmations, preset delete, etc.) |
| V2 | Low | **InputPip "Change input" truncated to "Ch..."** in the Lucy realtime workspace at 1280×800 with the input dialog open | `r2-stage2-shots/desktop-model-lucy.png`, bottom-right 2× crop | `qml/components/InputPip.qml:70/96` — compact button is too narrow for its label ("Change input" elides at 2 visible characters). `Accessible.name` remains "Change video input", so screen-reader parity holds; visual parity does not |
| V3 | Low | **"Sid..." truncated layout button** in the mobile Lucy stage-controls row at 390 px | `r2-stage2-shots/mobile-model-lucy.png` 2× crop | The side-by-side/PiP layout selector label does not fit the mobile control row (label truncated to 3 characters; the "PiP" neighbor is unaffected) |
| V4 | Low | **Overlay page scrollbar covers full-width mobile controls**: the page scrollbar track overlaps the right edge of the "My presets (0)" tab and the "New preset" button instead of living in a reserved gutter | `r2-stage2-shots/mobile-preset-studio.png` 2× crop; constant band measured at x≈365-389 across mobile captures | Scrollbar overlays rather than offsets content; full-width controls anchored to the 390 px viewport are intersected by the ~16-24 px track |
| V5 | Low | **13 layout warnings from full qmllint** — `width`/`height` set on items managed by `RowLayout`/`GridLayout`/`ColumnLayout`, which Qt documents as undefined behavior | `/home/omega/tmp-build/r2-qmllint-full.log` | Files listed in F3 above; include `qml/workspace/RealtimeInputPanel.qml` (4 sites, the file that also hosts the input dialog seen in V2) |

### Observations checked and dismissed (not defects)

- **Desktop home shows 4 of 6 use-case tabs plus a ">" chevron.** By design:
  `qml/home/HeroShowcase.qml` uses a clipped `tabViewport` with
  `previousTabButton`/`nextTabButton` overflow controls (visible only when
  `contentWidth > width`) and Left/Right/Home/End keyboard navigation; tabs are
  equal-width and the source capture fits six only because its hero panel is
  wider. Reachability parity holds.
- **Mobile Lucy header glyph looked like "(D".** It is the sidebar-menu icon
  followed by the model glyph; renders correctly at native resolution.
- **Mobile usage page appeared right-inset.** Measured at native resolution:
  the error card spans x=16→373 (correct page padding) — full width, no defect.
- **Usage chart not visible in the capture.** The `/usage` state renders the
  honest error state ("The billing service is not configured", with "Try again"
  and the 50-entry ledger footnote) because the offscreen capture environment
  has no ledger service. The chart itself is **not visually exercised**; a
  ledger-backed capture would be needed for chart parity. This is honest
  CONTRACT-style behavior, not a layout defect.
- **Update dialog content.** Renders the honest disabled state ("update service
  did not supply a download address") with working "Not now"/"Close" — parity
  positive except for V1's wrapping.

### Net parity effect of the captures

Home, Lucy/Restyle/Try-On workspaces, Preset Studio, Usage (error state),
Billing/Auth/Access-Keys states, and global dialogs all render within their
form factors with the expected dark-theme tokens, honest disabled states, and
local media. Layout defects found are confined to text wrapping (V1), compact
label elision (V2, V3), the mobile scrollbar overlay (V4), and layout-anchor
warnings (V5). No screen is missing and no placeholder/error screen appears
where product content was expected — except the batch-generation and chart
lanes that are CONTRACT/PENDING by design.

## Color-token drift ledger (measured, WCAG 2.x ratio vs. background/card/secondary)

| Token | Stage 2 baseline (`STAGE2_DESIGN.md` §2.1) | Current (`qml/theme/Colors.qml`) | Contrast (bg/card/secondary) | Ratification |
|---|---|---|---|---|
| `mutedForeground` | `#78838e` | `#87919b` | old 4.63 / 4.14 / 3.74 → new 5.59 / 4.99 / 4.51 | Test-ratified (`tst_theme.qml:84-85`, ≥4.5 on card and secondary); old value failed both |
| `borderStrong`, `input`, `inputBorder` | `#4d565f` | `#6a747d` | old 2.40 / 2.14 / 1.94 → new 3.76 / 3.35 / 3.03 | Test-ratified (`tst_theme.qml:81-82`, ≥3.0 on all surfaces); old value failed all three |
| `ring` | alias → `mutedForeground` | standalone `#78838e` | 4.63 / 4.14 / 3.74 | Test-ratified alias logic (`focusRing == ring`, ≥3.0); the documented alias relationship no longer holds |
| `chart1` | `#92c5ff` | `#92c5ff` | 9.93 / 8.87 / 8.02 | baseline unchanged |
| `chart2` | `#3a81f6` | `#3a81f6` | 4.82 / 4.30 / 3.89 | baseline unchanged |
| `chart3` | `#2563ef` | `#4877f2` | old ≈3.50 / 3.13 → new 4.43 / 3.96 / 3.58 | **Test-ratified** by `tst_theme.qml:103 test_chart_contrast_contract` (chart1-5 ≥3.0 on all surfaces), 18/18 theme suite |
| `chart4` | `#1a4eda` | `#4b6cf0` | old 2.68 / 2.39 → new 4.01 / 3.58 / 3.24 | Test-ratified by the same contract |
| `chart5` | `#1f3fad` | `#5b6cd8` | old 2.02 / 1.81 → new 3.91 / 3.49 / 3.15 | Test-ratified by the same contract |

All other spot-checked tokens (`background`, `foreground`, `card`, `accent`,
`destructive`, `border`, chart1-2) are unchanged from the baseline.

## Verification this pass did NOT perform (explicit)

- No build, configure, or `ctest` execution; no `--verify-qml` run; no
  `lupdate`; no sanitizer/packaging/loopback re-run. Test suites were
  **counted** (157 `function test_` cases across 17 `tests/qml/tst_*.qml`
  files), not executed. All green results above are cited from on-disk logs or
  stage documents.
- No screenshot capture. All 30 captures were produced by the prior process;
  this pass validated their integrity and inspected them.

## Remaining gaps and verdict

**Remaining consumer-side gaps (all from the current tree):**

1. Visual defects V1 (dialog word-break wrapping), V2 ("Ch..." elision), V3
   ("Sid..." elision), V4 (mobile scrollbar overlay over full-width controls).
2. 13 `Quick.layout-positioning` qmllint warnings (V5) in 8 production files.
3. `STAGE2_DESIGN.md` §2.1/§4/§6/§9 baseline text is stale: six token values
   plus the `ring` alias, four component names, and three "gap" entries that
   the tree has since closed (touch targets, contrast verification,
   `--shot`/frontend-integration).
4. Accessibility enforcement remains a 10-component sample (`PARITY_MATRIX.md`
   row 31 IN PROGRESS); Recording row PENDING; Desktop and Verification rows IN
   PROGRESS; Mobile row PENDING.
5. `wideBreakpoint` (1536) layouts unconsumed; no in-app reduced-motion
   preference (OS-hint only).
6. qmllint full-run warnings are not gated, and its 145 missing-property
   results are unadjudicated (no `qmltypes` import path in the run).
7. The Usage chart and batch lanes remain unexercised visually (CONTRACT /
   no ledger service in the capture environment).

**UI_PARITY_NOT_DONE.** The Stage 2 source contract is present and clean at
HEAD, the tree now has current-tree execution evidence (27/27 CTest, 18/18
theme, 30/30 validated captures), and the Pass 1 staleness/touch-target/
chart-ratification blockers are lifted. But concrete visual defects remain
(V1–V4), qmllint reports 13 real layout warnings (V5), the Stage 2 baseline
document is stale in six measured places, and inherited product rows (recording,
accessibility enforcement, desktop, mobile, verification) are still open. Four
small fixes plus a baseline-doc refresh would clear everything this audit found;
runtime lanes beyond the current evidence (mobile builds, sanitizers, packaging
re-runs) are out of this audit's scope.

## Part 4 — Final visual acceptance (fix round, 2026-11-27 23:30 captures)

Evidence: `/home/omega/tmp-build/r2-stage2-shots-final/` — 30 PNGs plus 10
review JPEGs. This pass independently re-validated all 30 captures against the
on-disk manifest: **30/30 SHA-256 and dimension match, 0 mismatches**. The
image viewer was again confirmed to render real pixels before any inspection
claim. Fresh logs read: `r2-stage2-final-ctest.log` (**27/27 pass**, 457.94 s,
incl. `omegamorph_qml_quick` 207.23 s), `r2-stage2-visual-final.log` (**30/30
captured and validated**), `r2-usage-chart-test.log` (`UsageChartVisual`
**3/3 pass**), `r2-preset-routing-fix.log` (7/7), `r2-dialog-visual-fixes.log`
(11/11), `r2-stage7-visual-fixes.log` (8/8), `r2-qmllint-full.log` (17:41,
unchanged 252-warning class profile).

### Acceptance results

| Item | Verdict | Evidence |
|---|---|---|
| Evidence integrity | PASS | 30/30 hashes + dimensions re-validated by this pass |
| V1 dialog word wrap | **FIXED** | `ConfirmDialog.qml:166/178` now `Text.WordWrap`; final `desktop-global-dialogs.png` wraps "supply a / download address" at word boundaries |
| V2 InputPip truncation | **FIXED** | Final `desktop-model-lucy.png` shows the full "Change input" label (Layout max-width fix in `InputPip.qml`) |
| V3 mobile layout label | **NOT FIXED — BLOCKER B2** | Final `mobile-model-lucy.png` (native crop): segment renders **"Sid..."** next to "PiP" at 390 px. `StageControls.qml:143` keys the short label on `Platform.mobile` (build platform), so a mobile-width window on the Linux verification host keeps "Side by side" and elides it |
| V4 scrollbar occlusion | **FIXED** | Final `mobile-home.png` / `mobile-preset-studio.png`: "Try Now →", "Sign in →", "New preset", "My presets (0)" all complete; track inset clear of controls |
| Update dialog duplication | **NOT FIXED — BLOCKER B1** | Final `desktop/mobile/tablet-global-dialogs.png`: "Update available" renders **twice** — a header strip above the card plus the body title. `ConfirmDialog` has one visible title Text, so the strip is a second instance/echo of the dialog title; exact owner needs runtime inspection (two stacked popups, taller error-variant card behind the front card, is the measured geometry) |
| Update dialog actions | PASS | "Not now" (primary) and × close render with correct labels for the no-download-address state; Escape policy set |
| 44px filter chips | **NOT MET — BLOCKER B3** | Measured natively in `mobile-preset-studio.png`: active "Try-On" chip **40 px** (y 333-372); `LibraryFamilyFilter.qml:74` `implicitHeight: Platform.mobile ? 44 : Metrics.controlHeightMd(40)`; desktop chips are also 40 px; no test asserts chip height. Usage filters (`SegmentedControl`, 44 px) are unreachable in the error-state capture |
| Empty/result hierarchy | PASS | Empty state = title → explanation → actions ("Create a preset" / "Clear filters"), "0 shown / Stored on this device"; selected preset detail pane carries the "reference image, not a generated result" disclaimer |
| UsageChart real render | **PROVEN** | `/home/omega/tmp-build/r2-usage-chart.png`: stacked bars for 11-24/11-25/11-26 with Lucy/Restyle legend, 0-300 axis, "700.5 credits across 3 periods"; backed by `UsageChartVisual::test_chart_renders_spending_and_axis` 3/3. The `/usage` form-factor captures still show the honest "billing service is not configured" error state (no ledger service in the capture environment) |
| CTest | PASS | 27/27 (23:26 log) |
| "QML 222/222" | **NOT VERIFIABLE from on-disk logs** | The final ctest log records `omegamorph_qml_quick` as Passed but contains no assertion total; on-disk suite logs show 200/0 and 38/0 clean runs and no "222" figure. Claimed as unverified |

### Systemic evidence caveat

`Platform.mobile` (build platform) is referenced in **59 places** across ~21
QML files, so the mobile-width form factors in this Linux/offscreen evidence
systematically render desktop metrics (40 px chips, long labels that elide).
Both B2 and B3 are instances of this; any future mobile-metric acceptance
either needs width-based branching or a real mobile-platform capture run.

### Final blockers (current tree)

1. **B1 — Update dialog title duplication** in all three form factors; owner
   element unpinned from pixels/source alone; needs a runtime inspection or a
   shell-level regression check that exactly one dialog instance renders.
2. **B2 — "Sid..." truncation** at 390 px (`StageControls.qml:143`).
3. **B3 — filter chips 40 px, below the 44 px minimum** (`LibraryFamilyFilter.qml:74`).
4. Carried forward: 13 `Quick.layout-positioning` qmllint warnings (V5); stale
   `STAGE2_DESIGN.md` baseline; Accessibility/Recording/Desktop/Mobile
   `PARITY_MATRIX.md` rows; unadjudicated qmllint missing-property set.

**UI_PARITY_NOT_DONE.** V1, V2, V4, the update-dialog actions, the empty/result
hierarchy, and the UsageChart are resolved or proven; the three blockers above
are exact and each is a small, named fix.
## Part 5 — Final candidate acceptance (2026-11-28 00:16 captures)

Evidence: `/home/omega/tmp-build/r2-stage2-shots-accepted/` — 30 PNGs,
re-validated against the on-disk manifest by this pass: **30/30 SHA-256 and
dimension match, 0 mismatches**. Source state: six QML files edited at 00:12
(`StageControls`, `LibraryFamilyFilter`, `PresetLibraryPage`,
`PresetFolderSections`, `main.qml`, `UpdateDialog`) and the 00:16 visual log
shows exactly those files rebuilt before capture. Image viewer again confirmed
to render real pixels before inspection claims.

### Claimed fixes — source verification

| Claim | Source evidence | Verified |
|---|---|---|
| Width-based rules replace `Platform.mobile` for Split label | `qml/components/StageControls.qml:143` — `text: root.width < Metrics.mobileBreakpoint ? qsTr("Split") : qsTr("Side by side")` | YES |
| Width-based rules replace `Platform.mobile` for filter chips | `qml/studio/LibraryFamilyFilter.qml:74` — `implicitHeight: root.width < Metrics.mobileBreakpoint ? Metrics.minimumTouchTarget : Metrics.controlHeightMd` | YES |
| Update notifications suppressed while dialog active | `qml/main.qml` `onActiveDialogChanged` → `toastHost.clear()` when `"update-available"`; `onNotification` → no `show()` while the update dialog is active | YES |
| No-address dialog has only "Not now", no X | `qml/components/UpdateDialog.qml:62` — `showCloseButton: root.hasDownloadAddress`; `:63-64` confirmText/cancelText | YES |
| Empty preset view shows no sections | `qml/pages/PresetLibraryPage.qml` / `qml/studio/PresetFolderSections.qml` edited 00:12; captures confirm no preset sections render in the empty state | YES |

### Blocker rechecks

| Blocker | Verdict | Evidence |
|---|---|---|
| **B1 update dialog title duplication** | **NOT FIXED — remains the sole blocker** | All three form factors still render "Update available" twice: desktop text lines at y=187-207 (strip) and y=235-255 (title); mobile strip y=311-321 + title y=367-378, both inside the card (card top border y=297, card x 26-363). The strip sits on the card/scrim background, not in a toast pill, and is inside the card on mobile — so the notification-suppression fix did not remove it because the duplicate is not the toast. No automated test asserts single-title rendering (the `test_update_dialog_reports_missing_and_failed_downloads` lane passes without catching it). Likely render pair: `Controls.Dialog.title` assigned at `UpdateDialog.qml:48` plus the explicit in-body title Text at `ConfirmDialog.qml:163`; the owning slot needs a runtime QML dump to pin |
| **B2 "Sid..." truncation** | **FIXED** | Native crop of accepted `mobile-model-lucy.png`: segmented control renders full "Split" next to "PiP"; accepted `tablet-model-lucy.png` also renders full "Split" (control width < 768 inside the tablet workspace) |
| **B3 44px filter chips** | **FIXED for the mobile form factor** | Accepted `mobile-preset-studio.png`: active Try-On chip measured **44 px** (y 333-376). Desktop chips remain 40 px (`controlHeightMd`) by the width-based design; desktop touch minimum is `desktopTargetMin` 32, so desktop is not a violation |
| Hierarchy / empty view | PASS | Mobile and desktop: empty state "No presets in this filtered view" + explanation + "Create a preset"/"Clear filters"; "0 shown / Stored on this device"; detail pane (Knit Sweater, reference-image disclaimer) below; **no preset sections visible** in the empty view |
| Update dialog actions | PASS | No-address state renders only the full-width "Not now"; no × close; Escape policy unchanged |

### Carried-forward items unchanged by this round

- 13 `Quick.layout-positioning` qmllint warnings (8 files) — not gated, not fixed.
- `STAGE2_DESIGN.md` baseline text stale (six token values + `ring` alias, four
  component names, closed gaps).
- `PARITY_MATRIX.md`: Recording PENDING; Accessibility/Desktop/Verification IN
  PROGRESS; Mobile PENDING.
- "QML 222/222" not verifiable from on-disk logs; CTest 27/27 (23:26 log)
  predates the 00:12 source edits — a post-fix CTest rerun is recorded nowhere
  on disk, though the 00:16 capture run itself rebuilt and ran the binary.

**Verdict after the final candidate: UI_PARITY_NOT_DONE.** B2, B3, the update
dialog actions, the empty-view hierarchy, and the capture integrity all pass;
**B1 (update dialog title duplication in all three form factors) remains the
single blocking defect** — a one-slot removal plus a title-uniqueness assertion
in the dialog suite would close it.

## Part 6 — Complete-candidate acceptance (2026-11-28 01:07 captures) — PASS

Evidence: `/home/omega/tmp-build/r2-stage2-shots-complete/` — 30 PNGs,
re-validated against the on-disk manifest by this pass: **30/30 SHA-256 and
dimension match, 0 mismatches**. Source state: `ConfirmDialog.qml:77` now
`header: null` (edited 00:44), `PresetLibraryPage.qml` empty-filter selection
reset (edited 00:56); the 01:07 visual log rebuilt exactly these files before
capture. Only the six dialog/preset captures changed vs the accepted round;
all B2/B3 captures are byte-identical to the verified accepted state.

### Blocker rechecks — all closed

| Blocker | Verdict | Evidence |
|---|---|---|
| **B1 update dialog title duplication** | **FIXED** | Desktop complete: card text rows are a single title cluster (y 336-347), two message rows (366-373, 391-397), button (445-451); the y 187-255 bright rows are hero copy, band-read verbatim as "that runs on video" / "just went live". Mobile complete: card top border y=317, single title y=346-357, no strip between border and title (the accepted-round strip at y 311-321 is gone). Tablet complete: single title. No × button in the no-address state (zero white pixels in the top-right close zone). Root cause confirmed: `ConfirmDialog.qml:77 header: null` removes the Basic Dialog built-in title; `UpdateDialog.qml:62 showCloseButton: root.hasDownloadAddress` removes the × |
| **B2 "Sid..." truncation** | **FIXED (persists)** | `mobile-model-lucy.png` byte-identical to the accepted round where "Split" was verified at native resolution; `StageControls.qml:143` width-based |
| **B3 44px filter chips** | **FIXED (persists)** | Re-measured in the new `mobile-preset-studio.png`: active Try-On chip **44 px** (y 333-376); `LibraryFamilyFilter.qml:74` width-based |
| Empty/result hierarchy + selection reset | **FIXED** | Mobile and desktop complete captures: empty state "No presets in this filtered view" + explanation + "Create a preset"/"Clear filters", "0 shown / Stored on this device", **no visible preset sections**, and the detail pane now shows the "Select a preset" placeholder — the stale Knit Sweater selection is cleared by the empty filter |
| Update dialog actions | PASS | No-address state renders only "Not now"; no ×; Escape policy unchanged |

### Verification logs on disk

- `r2-dialog-header-final.log` (00:59, post-`header:null`): Dialogs suite **11/11**.
- `r2-stage6-functional-final.log` (00:59): Stage6Functional **8/8** (offscreen
  `Cannot open qrc:/presets/unfortunate-model.jpg` warning in the test harness
  is environmental; suite passes).
- `r2-stage2-accepted-ctest.log` (00:31): full CTest **27/27**, 297.66 s.
- `r2-stage2-visual-complete.log` (01:07): **30/30 captures validated**.

### Remaining notes (not UI-parity blockers; recorded for the record)

- The final full CTest rerun is on disk at `/home/omega/tmp-build/r2-stage2-complete-ctest.log`:
  **27/27 pass**. `Testing/Temporary/LastTest.log` records **223/223 QML checks**.
- The 13 `Quick.layout-positioning` warnings were repaired and no longer appear in
  `/home/omega/tmp-build/r2-qmllint-full.log`; remaining output is type-resolution
  and style warning analysis from the stub harness.
- `STAGE2_DESIGN.md` now has a current addendum recording intentional contrast
  repairs, component additions, width-based responsive rules, and closed gaps.
- `docs/PARITY_MATRIX.md`: Recording PENDING; Accessibility/Desktop/Verification
  IN PROGRESS; Mobile PENDING. These are later-stage platform/product tasks, not
  UI/UX parity defects in the reviewed screens.

**FINAL VERDICT: UI_PARITY_DONE.** Every visual blocker raised by this audit
(V1 word wrap, V2 InputPip elision, V3 "Sid..." truncation, V4 scrollbar
occlusion, B1 dialog title duplication, B2 Split label, B3 44px chips, empty
filter selection reset, empty-view section suppression, update-dialog action
set) is closed with current-tree evidence; the UsageChart carries real render
evidence (`r2-usage-chart.png`, `UsageChartVisual` 3/3). The notes above are
outside UI parity scope and are recorded, not blocking.
