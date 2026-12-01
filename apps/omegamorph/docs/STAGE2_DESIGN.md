# OmegaMorph Stage 2 design system and shared-component contract

Status: factual description of the Stage 2 design-system implementation in the current working tree (as of 2026-11-24). Evidence for every claim is the named source file; nothing here is claimed verified beyond what the cited files and commands show. Stage 1 evidence is recorded in `docs/STAGE1_RESULTS.md`; the analysis that fixes these token values is `docs/ANALYSIS.md`; the execution plan and gate list is `docs/ARCHITECTURE.md`.

Stage 2 scope per `docs/ARCHITECTURE.md`: design tokens, icons, fonts, media, shared controls, sidebar/header, navigation, localization, and responsive shells. This document records what of that scope exists today.

## 1. Token files and access rules

Three singletons live under `qml/theme/` and are the only sanctioned source of visual constants:

| File | Singleton | Contents |
|---|---|---|
| `apps/omegamorph/qml/theme/Colors.qml` | `Colors` | color tokens |
| `apps/omegamorph/qml/theme/Theme.qml` | `Theme` | fonts, opacities, contrast minimums, z-order |
| `apps/omegamorph/qml/theme/Metrics.qml` | `Metrics` | spacing, radii, sizes, breakpoints |

All three declare `pragma Singleton`, are registered with `QT_QML_SINGLETON_TYPE TRUE` in `apps/omegamorph/CMakeLists.txt`, and have `singleton ... 1.0` entries in `apps/omegamorph/qml/qmldir`. QML code imports the versionless module `OmegaMorph` and references tokens as `Colors.x`, `Theme.x`, `Metrics.x`. All token properties are `readonly`. Components never hardcode colors, pixel sizes, or breakpoint numbers outside these singletons; the only literals allowed are effects (opacity/RGBA overlays such as `Qt.rgba(Colors.accent.r, ...)` in `PrimaryButton.qml`).

## 2. Exact token values

### 2.1 Colors with literal values (`Colors.qml`)

| Token | Value |
|---|---|
| `background` | `#171719` |
| `foreground` | `#ffffff` |
| `card`, `popover`, `sidebar` | `#1f2225` |
| `primary` | `#e5e5e5` |
| `primaryForeground` (and `textOnPrimary`) | `#171717` |
| `primaryHover` | `#f0f0f0` |
| `primaryPressed` | `#cccccc` |
| `primaryMuted` | `#33e5e5e5` |
| `secondary`, `muted`, `mutedSurface` | `#262a2e` |
| `mutedForeground` | `#78838e` |
| `accent` | `#0037ff` |
| `accentHover` | `#2548f6` |
| `accentPressed` | `#0030dd` |
| `accentMuted` | `#330037ff` |
| `destructive` (`error`, `danger`) | `#ff6568` |
| `destructiveForeground` | `#171717` |
| `destructiveMuted` (`errorMuted`) | `#33ff6568` |
| `border` | `#32373b` |
| `borderSubtle`, `hairline`, `divider` | `#2a2a2a` |
| `borderStrong`, `input`, `inputBorder` | `#4d565f` |
| `textCloud` | `#fafafc` |
| `textDim` (`textDisabled`) | `#6f6f6f` |
| `textSecondary` | `#9aa0a6` |
| `chart1` … `chart5` | `#92c5ff`, `#3a81f6`, `#2563ef`, `#1a4eda`, `#1f3fad` |
| `success` | `#00c758` |
| `successStrong` | `#00bb7f` |
| `successMuted` | `#3300c758` |
| `warning` | `#fcbb00` |
| `warningStrong` | `#dd7400` |
| `warningMuted` | `#33fcbb00` |
| `errorStrong` | `#fb2c36` |
| `info` (`link`) | `#5a9cf4` |
| `infoMuted` | `#335a9cf4` |
| `surfaceHover` | `#2d2e30` |
| `surfaceActive` | `#3d3e40` |
| `surfaceFocus` | `#121212` |
| `surfaceDisabled` (`disabledSurface`) | `#1a1a1a` |
| `sidebarAccent` | `#26000000` |
| `hoverOverlay` | `#0dffffff` |
| `pressedOverlay` | `#1affffff` |
| `selectionBackground` | `#800037ff` |
| `scrim` | `#bf000000` |
| `scrimSoft` | `#80000000` |
| `white` / `black` / `transparent` | `#ffffff` / `#000000` / `#00000000` |

Remaining tokens are aliases to the values above: `cardForeground`/`popoverForeground`/`sidebarForeground`/`secondaryForeground`/`inputForeground`/`accentForeground`/`textOnAccent`/`selectionForeground`/`sidebarAccentForeground` → `foreground`; `textPrimary` → `foreground`; `inputBackground` → `card`; `ring`/`focusRing` → `mutedForeground`; `focusRingStrong`/`sidebarPrimary` → `accent`; `sidebarBorder` → `border`; `sidebarRing` → `ring`; `textMuted`/`placeholder` → `mutedForeground`; `textInverse` → `primaryForeground`; `surfaceBase` → `background`; `surfaceRaised` → `card`; `surfaceOverlay` → `popover`; `surfaceElevated`/`surfaceSelected` → `secondary`; `disabledForeground` → `textDisabled`; `disabledBorder` → `border`; `statusSuccess`/`statusSuccessMuted`/`statusWarning`/`statusWarningMuted`/`statusError`/`statusErrorMuted`/`statusInfo`/`statusInfoMuted` → the corresponding semantic colors; `linkHover` → `chart1`.

### 2.2 Typography and layering (`Theme.qml`)

- Families: body `Roobert` (`fontFamilyBody`), mono `Fira Code Light` (`fontFamilyMono`). Weights: `Font.Normal`, `Font.Medium`, `Font.DemiBold`, `Font.Bold`.
- Pixel sizes: hero 60, heroCompact 40, display 32, headline 24, heading 20, title 18, bodyLarge 16, body 14, small 12, caption 11, micro 10, mono 13, monoSmall 11.
- Line heights (px): hero 60, heroCompact 48, display 38, headline 32, heading 28, title 28, bodyLarge 24, body 20, small 16, caption 16, micro 14, mono 20, monoSmall 16. Ratios: leadingTight 1.25, leadingSnug 1.375, leadingNormal 1.5, leadingRelaxed 1.625.
- Letter spacing (px): display −1.0, tight −0.4, wide 0.4, wider 0.8, caption 1.0, widest 1.6.
- Precomposed `font` properties: `fontHero`, `fontHeroCompact`, `fontDisplay`, `fontHeadline`, `fontHeading`, `fontTitle`, `fontBodyLarge`, `fontBody`, `fontStrong`, `fontButton`, `fontLabel`, `fontSmall`, `fontCaption`, `fontMicro`, `fontMono`, `fontMonoLarge`, `fontMonoSmall`, `fontMonoTiny`.
- Opacities: disabled 0.5, inactive 0.64, hover 0.08, pressed 0.12, focus 1.0.
- Contrast minimums (values, not enforcement): body text 4.5, large text 3.0, UI 3.0.
- Z-order scale: base 0, raised 1, sticky 20, header 30, sidebar 40, drawer 100, scrim 150, popover 200, sheet 250, dialog 300, toast 400, tooltip 500, lock 960.

### 2.3 Layout metrics (`Metrics.qml`)

- Spacing scale: none 0, 2xs 2, xs 4, sm 8, md 12, lg 16, xl 24, 2xl 32, 3xl 48, 4xl 64, 5xl 80, 6xl 96.
- Radii: none 0, xs 2, sm 4, md 8, base 12, field 14 (`inputRadius`), lg 16, xl 24, full 999 (`radiusPill`).
- Borders and focus: borderWidth 1, strong 2, focusRingWidth 2, focusRingOffset 2, dividerHeight 1, scrollBarSize 8, scrollBarMinSize 32.
- Icons: xs 12, sm 16, md 20, lg 24, xl 32; stroke 1.5 (strong 2.0).
- Controls: heights xs 24, sm 32, md 40 (`controlHeight`), lg 48 (`controlHeightTouch`); input compact 36, standard 44; row compact 36, standard 44; tab 40; chip 28; badge 20; avatar 24/32/40; switch 40×24; checkbox and radio 20.
- Padding: control compact 12, standard 16, touch 20; field horizontal 16; card compact 16, standard 24; page mobile 16, standard 24, wide 32; sectionGap 32, contentGap 24.
- Chrome: header 48, toolbar 48, footer 40, sidebar 198 expanded / 48 collapsed, drawer 384 (wide 480), dialogs 384/448/672, toast 384, tooltip max 320.
- Breakpoints: sm 640, mobile 768 (`breakpointMd`, `narrowBreakpoint`), tablet 1024 (`breakpointLg`), desktop 1280 (`breakpointXl`), wide 1536 (`breakpoint2xl`).
- Content widths: narrow 448, standard 768, wide 1152, max 1280. Video frame 1280×720 (16:9).
- Window: 1280×800 default, minimum 1024×640; mobile minimums 320×568.
- Targets: minimumTargetSize 24, minimumTouchTarget 44 (`touchTargetMin`), touchTargetSize 48, desktopTargetMin 32, keyboardFocusWidth/Offset mirror the focus-ring values.

## 3. Component registration requirements

Registration is enforced by `apps/omegamorph/tests/check_hygiene.py`, which fails the tree when violated:

1. Every `.qml` file under `qml/` must be registered in `apps/omegamorph/qml/qmldir` and covered by the `qt_add_qml_module(QML_FILES ...)` list in `CMakeLists.txt`. The CMake side globs `qml/*.qml` recursively with `CONFIGURE_DEPENDS` and rewrites each file's `QT_RESOURCE_ALIAS`, so a new file must be added to `qmldir` manually; it is picked up by CMake automatically.
2. Singleton files must carry all three registration pieces: `pragma Singleton` in the file, `QT_QML_SINGLETON_TYPE TRUE` in CMake, and a `singleton` entry in `qmldir` — checked in both directions.
3. The module URI is `OmegaMorph`; QML imports are versionless (`import OmegaMorph`). Individual `qmldir` entries still declare `1.0`.
4. New C++ sources and headers must be listed explicitly in `OMEGAMORPH_CORE_SOURCES` / `OMEGAMORPH_CORE_HEADERS`; there is no glob for sources.
5. Forbidden in production QML (hygiene-checked): `Behavior`, `*Animation`, `Transition`, `*Animator`, `PropertyAction`, `ScriptAction`. State changes are instant bindings; media playback driven by real video state is the only permitted motion.

## 4. Shared component inventory and API conventions

46 controls exist under `apps/omegamorph/qml/components/` plus `Main` (`qml/main.qml`). Conventions observed across them:

- Components subclass Qt Quick Controls primitives rather than raw items where a control exists (e.g. `PrimaryButton.qml` extends `Controls.Button`); they set `font`, padding, background, and content item from tokens.
- Public surface is declared as `property` (typed), `readonly property`, `alias`, and `signal`; behavior helpers are `function`. Consumers bind properties and handle signals; components do not call services.
- Every interactive control exposes `accessibleName` / `accessibleDescription` strings (or `Accessible.name` directly) with a fallback to visible text, e.g. `PrimaryButton` falls back `accessibleName` → `text` → `icon.name`.
- Common flags: `busy`, `compact`, `selected`, `readOnly`, `variant` (string discriminator, e.g. `Badge.variant` `default|secondary|destructive|outline`).
- Signal naming: intent-revealing past/request forms — `submitted()`, `cancelled()`, `confirmed()`, `referenceSelected()`, `createRequested()`, `editRequested()`, `deleteRequested()`, `testRequested()`, `navigateRequested()`, `actionInvoked()`.
- Dialogs are coordinated through `App.activeDialog` (an `AppController` string id) and local `syncLocalDialogs()` wiring in `main.qml`; they expose `dialogId`, `compact`, and `acknowledged` state where applicable, and persist acknowledgement via the application state, not QML storage.
- Focus: interactive controls use `focusPolicy: Qt.StrongFocus`; focus indication is drawn with the token ring (`Colors.ring` / `Metrics.focusRingWidth`), e.g. the `visualFocus` ring rectangles in `PrimaryButton.qml`.

Inventory by role (public API highlights):

| Group | Components | Key public API |
|---|---|---|
| Buttons | `PrimaryButton`, `SecondaryButton`, `GhostButton`, `IconButton` | `busy`, `compact`, `iconText`, `iconSize`, `accessibleName/Description`, `selected` (alias of `checked`), background/foreground color overrides |
| Inputs | `TextField`, `SearchField`, `FormField`, `ProductMultiSelect`, `Switch`, `SegmentedControl`, `InputSelector`, `PromptComposer` | `accessibleName/Description`; `FormField`: `label`, `errorText`, `value`, `options`, `multiline`, `selection`, `emailInput`, `accepted()/edited()`; `SegmentedControl`: `model`, `currentIndex`, `activated(index)`, `variant`, `equalWidths`; `Switch`: `checked`, `toggled()`, `accessibleName`; `PromptComposer`: `draft`, `submitted()`, `showFastHd`, `showImageReference`, `maxReferenceDimension`, reference signals; `SearchField`: `cleared()` |
| Navigation / shell | `Sidebar`, `MobileDrawer`, `NavigationItem`, `Breadcrumbs`, `AppHeader`, `AccountMenu`, `CreditBalance` | `Sidebar`: `currentRoute`, `collapsed`, `mobile`, `navigate()`, `closeRequested()`; `MobileDrawer`: `open`, `mobile`; `AppHeader`: `route`, `compact`, `authenticated`, `authPending`, `credits`, `profile`; `Breadcrumbs`: `route`, `currentLabel`, `navigateRequested()`; `AccountMenu`: `profile`, `credits`, sign-out and page-open functions; `CreditBalance`: `credits`, `showIcon`, `showLabel` |
| Display / media | `Card`, `Badge`, `StatusPill`, `SectionHeader`, `Avatar`, `BrandMark`, `Icon`, `Tooltip`, `StyledScrollBar`, `BusyIndicator`, `BeforeAfterSlider`, `VideoSurface`, `InputPip`, `ConnectionPill`, `StageControls` | `Card`: default `contentData` alias, `contentPadding`; `Badge`: `text`, `variant`, `maxWidth`; `Icon`: `name`, `size`, `color`, `strokeWidth`; `BeforeAfterSlider`: `beforeSource`/`afterSource`, `dividerPosition`, `keyboardStep`, `comparisonChanged()`; `VideoSurface`: `surface`/`output` aliases, `kind`, `bindSink()`, `fullscreenRequested()`; `ConnectionPill`: `connectionState`, `quality`, `reconnecting`; `StageControls`: layout/fullscreen/stop/download signals |
| Feedback | `ToastHost`, `ConfirmDialog`, `ContactDialog`, `EnterpriseDialog`, `DeepfakeDialog`, `WatermarkDialog`, `IdleDisconnectDialog`, `EmptyState`, `ErrorState` | `ToastHost`: `show(message, type)`, `dismiss()`, `maxToasts`, `defaultDuration`, `actionInvoked()`/`dismissed()`; `ConfirmDialog`: `message`, `confirmText`, `cancelText`, `destructive`, `busy`, `confirmed()`/`cancelled()`; contact/enterprise forms expose field errors, `submit()`, `submissionSucceeded()`/`submissionFailed()`, `supportClient`; disclosure dialogs: `acknowledge()`, `autoPresent`, `dialogId`; `EmptyState`/`ErrorState`: `title`, `body`, `action()`/`retry()` |
| Presets | `PresetGrid`, `PresetTile`, `PresetFolderSections` | `PresetGrid`: `model`, `searchText`, `activeTab`, `modelFilter`, `maximumColumns`, `minimumTileWidth`, create/edit/delete/open/test signals; `PresetTile`: `preset`, `builtIn`, `selected`, `canEdit`/`canDelete`/`canTest`, activation/edit/delete/test signals; `PresetFolderSections`: `folders`, `family`, collapsible sections with the same signal set |

## 5. Responsive behavior

- The single shell is `Main` (`qml/main.qml`): `mobileLayout: width < Metrics.mobileBreakpoint` (768 px). There are no platform-specific QML forks.
- Desktop (≥768 px): fixed `Sidebar` on the left (198 px, collapsible to 48 px via `App.sidebarCollapsed`); `AppHeader` (48 px) and the content surface anchor to the sidebar's right edge.
- Mobile (<768 px): `Sidebar` hidden; `AppHeader` runs in `compact` mode; navigation happens through `MobileDrawer` (opened via `App.mobileSidebarOpen`), which presents a scrim and closes on Escape (`Keys.onEscapePressed`). Switching to desktop layout closes the mobile drawer.
- Keyboard shortcuts: `Ctrl+B` toggles the desktop sidebar or mobile drawer; `Escape` calls `App.requestEscape()` (both application shortcuts in `main.qml`).
- Files that branch on breakpoints today: `main.qml`, `AppHeader.qml`, `SegmentedControl.qml`, `ToastHost.qml` (plus `Metrics.qml` itself). `AppHeader.compact` is currently driven only by the 768 px mobile breakpoint; tablet/desktop/wide breakpoint values are defined in `Metrics.qml` but not yet consumed by shell code.
- `Main` instantiates pages through a `Loader` on `contentSource`; with no registered page source it shows the current route string as centered muted text (placeholder state — see §9).

## 6. Accessibility rules in force

- Every interactive component sets `Accessible.role` and `Accessible.name` (often via `accessibleName` override with fallback), and most set `Accessible.description`; decorative wrappers and duplicated text set `Accessible.ignored: true`. Survey of the current tree: 45 `Accessible.role` assignments, 100 `Accessible.name`, 31 `Accessible.description`, 58 `Accessible.ignored`, plus roles `Button`, `Dialog`, `ComboBox`, `EditableText`, `ScrollBar`, `Switch`, `ProgressBar`, `PageTab`/`PageTabList`, `List`, `Grouping`, `Heading`, `StatusBar`, `ToolTip`, `Notification`, `passwordEdit`.
- Focus visibility: `visualFocus` draws a ring using `Colors.ring` at `Metrics.focusRingWidth` (2 px) with offset 2; the shell registers `Escape` and `Ctrl+B` shortcuts; `MobileDrawer` handles Escape locally.
- Dialogs implement focus capture and return (`ConfirmDialog` exposes `focusReturnItem`/`previousFocusItem`; contact/enterprise forms call `focusFirstInvalid()` on validation failure).
- Touch targets: `Metrics.minimumTouchTarget` 44 px, `touchTargetSize` 48 px, `desktopTargetMin` 32 px, `minimumTargetSize` 24 px are defined as tokens. No component currently consumes them (grep over `qml/components/` finds no references), so touch-target sizing is not yet enforced — recorded as remaining work in §9.
- Motion: no animation elements exist anywhere in production QML (hygiene gate), so all state changes are already instant; there is no separate reduced-motion switch because there is no motion to reduce.
- Contrast minimums (4.5 body / 3.0 large / 3.0 UI) are defined as `Theme` values; no automated contrast verification is wired yet.

## 7. Media, fonts, and localization constraints

- Fonts are embedded locally: `resources/fonts/Roobert-Regular.woff2`, `Roobert-Medium.woff2`, `FiraCode-Regular.woff2`, registered at startup by `src/core/FontRegistry.cpp` under neutral aliases (`Body-Regular`, `Body-Medium`, `Code-Regular`) plus their real family names. `Theme.fontFamilyBody` is `Roobert`; `Theme.fontFamilyMono` is `Fira Code Light`.
- `apps/omegamorph/resources/resources.qrc` declares 150 media/font/icon files (45,977,968 bytes): `fonts/`, `icons/models/v2/`, `homepage/hero/<use-case>/` for the six use cases `virtual-try-on`, `space-edit`, `ad-transcreation`, `social-engagement`, `product-replacement`, `live-shopping` (each `base.webm` + numbered `.webm` variations + `.avif` posters/thumbnails), `homepage/models/`, `models/about/{lucy,lucy-restyle,lucy-vton}`, `models/realtime/{lucy,lucy-restyle,lucy-vton}`, and `presets/` (character images, `garments/`, model cards). No runtime remote media dependency exists; components load only `qrc:` content.
- Hygiene rules enforced by `tests/check_hygiene.py`: no browser/HTML/Next.js artifacts, no remote original-site or third-party web hosts, no analytics/telemetry references, no captured deployment identifiers (deployment-platform build ids, font-kit account ids, captured build chunk hashes), no secrets; binary media is exempt from content rules but file names are still checked, so capture-named assets cannot be smuggled in. The recovered capture lives in the ignored `@OMEGA_MORPH` tree and is never scanned.
- Original logos, watermarks, social links, and domains are excluded; neutral native icons (`Icon`, `BrandMark`) replace them.
- Localization: user-visible QML strings are wrapped in `qsTr`; `src/core/LocaleController.h` subclasses `I18nManager` and is registered as the `I18n` singleton in `src/main.cpp`; the catalog is `apps/omegamorph/i18n/omegamorph_en.ts`, compiled via `qt_add_translations` (embedded under `/i18n`).

## 8. Verification commands (exactly as wired today)

Run from the repository root unless stated otherwise. Configuration requires `apps/omegamorph/.env` with a valid `OMEGAMORPH_API_URL` (CMake fails otherwise; the file must not use a `livemorph` product id).

1. Configure, build, and verify on Linux with `./build.sh` inside `apps/omegamorph`. The helper uses one CPU and enforces a hard 2 GB memory cap through a systemd user scope; warnings as errors remain on by default via `OMEGAMORPH_WARNINGS_AS_ERRORS`.
2. Complete tests: `ctest --test-dir build --output-on-failure --parallel 1` — registered tests are `omegamorph_smoke`, `omegamorph_qml_runtime`, and `omegamorph_qml_quick` (3 tests, including 113 QML assertions). `omegamorph_frontend_integration` remains conditional on a future `tests/frontend_integration.cpp`.
3. Headless QML runtime verification: `QT_QPA_PLATFORM=offscreen build/bin/OmegaMorph --verify-qml` (also covered by CTest).
4. Asset integrity: `python3 tests/check_assets.py --root .` and `python3 tests/check_assets.py --selftest` from `apps/omegamorph`; regenerate with `--generate` only after intentional asset changes.
5. Hygiene gate: `python3 tests/check_hygiene.py --root .` and `python3 tests/check_hygiene.py --selftest` from `apps/omegamorph`.
6. Direct Qt 6.12 QML tests: `/usr/lib/qt6/bin/qmltestrunner -input tests/qml -import tests/qml/imports` with `QT_QPA_PLATFORM=offscreen` and `QT_QUICK_CONTROLS_STYLE=Basic`.
7. Translation synchronization: `/usr/lib/qt6/bin/lupdate qml src -ts i18n/omegamorph_en.ts -no-obsolete` from `apps/omegamorph`; a repeated run must report zero new texts. Exact capped commands are in `docs/VERIFICATION.md`.

Not wired yet (see §9): the `--shot` screenshot matrix, `qmllint`, sanitizer runs, loopback integration tests, and packaging checks from the `docs/ARCHITECTURE.md` gate list.

## 9. Remaining Stage 3+ work (honest gaps)

Verified absent in the current tree:

- Feature screens: `qml/pages/` and `qml/workspace/` do not exist; `Main.contentSource` has no page sources registered, so route content is a centered route-name placeholder. The full home, workspace, preset-studio, access-keys, usage, billing, and auth screens are Stage 3+.
- Screenshot matrix: `OmegaMorph` accepts only `--verify-qml` in `src/main.cpp`; the `--shot <dir>` desktop/tablet/mobile matrix from the architecture gate list is not implemented.
- `qmllint` is not invoked by CMake or any script in the app.
- Touch-target and contrast coverage must be extended to the new feature screens; shared-token contracts are already tested.
- Tablet/desktop/wide breakpoints (1024/1280/1536) are defined but no shell code branches on them beyond the 768 px mobile split.
- `tests/frontend_integration.cpp` (loopback API/session contracts) is not present, so the corresponding ctest is not registered.
- `tests/visual/` contains descriptors and runnable layout checks; PNG screenshot capture is still pending.
- Per `docs/PARITY_MATRIX.md`, every parity row is still `PENDING`; no row in that file has been marked done.
- Reduced-motion is inherent (no animation elements) rather than implemented as a user-facing preference; a preference switch is not present.
- Sanitizer (ASan/UBSan) builds, repeated start/stop leak tests, static analysis, and packaging validation are not yet configured for this target.

## Current repeat-parity addendum (2026-11-27)

The original Stage 2 document above is a point-in-time design record. Current
implementation and verification have moved beyond its listed gaps:

- `mutedForeground` is `#87919b`; `borderStrong`/`input` are `#6a747d`;
  `focusRingStrong` aliases `info`; `ring` remains the independent `#78838e`
  token. These values are intentional contrast repairs, not accidental drift.
- `chart3` is `#4877f2`, `chart4` is `#4b6cf0`, and `chart5` is `#5b6cd8`.
  `tests/qml/tst_theme.qml::test_chart_contrast_contract` requires all chart
  tokens to reach at least 3:1 on background, card, and secondary surfaces.
- The shared component inventory includes `DocumentationDialog`,
  `InsufficientCreditsDialog`, `MaintenanceView`, and `UpdateDialog` in addition
  to the original 46 shared components.
- Shared and feature controls now enforce 44 px mobile-width touch targets and
  32 px desktop targets. Responsive widths, not the host OS name, select compact
  layout and labels so offscreen mobile-width evidence exercises those rules.
- `tests/frontend_integration.cpp`, real `--shot` PNG capture, sanitizer runs,
  packaging validation, and current parity matrices now exist. `REPEAT_UI_PARITY.md`
  and `STAGE7_RESULTS.md` contain the reproduced evidence and remaining platform
  limitations. The historical `PENDING` notes above are not a current status claim.
