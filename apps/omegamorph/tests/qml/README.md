# OmegaMorph stage-2 QML test harness

Qt Quick Test (`qmltestrunner`) cases for the shared stage-2 design system in
`apps/omegamorph/qml/`. Runs headless; no network, no backend.

## Layout

- `tst_theme.qml` — Colors/Metrics/Theme token contracts (formats, alias
  consistency, contrast thresholds, spacing/radius/size/breakpoint/font/z
  ladders).
- `tst_buttons.qml` — PrimaryButton, SecondaryButton, GhostButton, IconButton.
- `tst_navigation.qml` — NavigationItem, Sidebar, Breadcrumbs, SegmentedControl,
  MobileDrawer, AppHeader.
- `tst_accountmenu.qml` — AccountMenu trigger, popup structure, profile
  resolution, menu actions routed through the App singleton.
- `tst_dialogs.qml` — ConfirmDialog, ContactDialog, EnterpriseDialog,
  DeepfakeDialog, WatermarkDialog, IdleDisconnectDialog.
- `tst_presets.qml` — PresetGrid geometry/helpers/signals, PresetTile field
  resolution, PresetFolderSections grouping/expansion.
- `tst_components.qml` — media-independent components: Badge, BusyIndicator,
  Card, EmptyState, ErrorState, FormField, ProductMultiSelect, SearchField,
  SectionHeader, StatusPill, StyledScrollBar, Switch, TextField, ToastHost,
  Tooltip, Avatar, CreditBalance, ConnectionPill.
- `tst_shell.qml` — main.qml window shell: breakpoints, sidebar/header wiring.
- `tst_stage3.qml` — Stage 3 route/screen parity: every PageRouter route loads its
  recovered page (source, identity, disposal, containment), all three model
  workspaces across realtime/batch/api/about surfaces, and per-form-factor touch
  target minimums on every page.
- `tst_navigation.qml` — NavigationItem, Sidebar, Breadcrumbs, SegmentedControl,
  MobileDrawer, AppHeader, including route-title uniqueness and sidebar/header
  destination consistency.
- `tst_stage4_services.qml` — AccountMenu, CreditBalance, ConnectionPill and the
  support/contact dialog transport contracts.
- `tst_stage6_functional.qml` — billing checkout/license lifecycle plus empty
  studio and usage filter states and their recovery.
- `tst_stage6_visual.qml` — per-route and per-dialog responsive layout matrix
  (form factors × routes × dialogs, drawer, preset grids, touch targets).
- `tst_stage7_regression.qml` — dialog laziness, route/workspace disposal,
  compact control and overflow contracts.
- `tst_deferred_lifecycle.qml` — deferred timers/callLater cancellation on
  destruction across routes, dialogs, and account pages.
- `tst_accessibility.qml` — keyboard activation, focus return, and overlay
  containment for shared controls and dialogs.
- `tst_visual.qml` — per-form-factor layout harness (desktop 1280x800, tablet
  834x1112, mobile 390x844); see `../visual/states.json`.
- `imports/OmegaMorph/` — test-local module: registers the production singletons
  and components by relative path plus stub singletons (`stubs/App.qml`,
  `Auth.qml`, `Session.qml`, `Config.qml`, `Api.qml`, `Billing.qml`,
  `Media.qml`) that stand in for the C++ context singletons so components load
  without the app binary. The `Auth` stub mirrors the `AuthSession` property,
  signal, and invokable surface so the recovered account pages load and bind
  without unresolved references.

## Exact commands

Use the Qt 6.12 tools explicitly (the `/usr/bin` wrappers are older and reject
versionless imports/pragma):

```sh
cd apps/omegamorph
QT_QPA_PLATFORM=offscreen QT_QUICK_CONTROLS_STYLE=Basic \
  /usr/lib/qt6/bin/qmltestrunner -platform offscreen \
  -input tests/qml -import tests/qml/imports
```

Single file:

```sh
QT_QPA_PLATFORM=offscreen QT_QUICK_CONTROLS_STYLE=Basic \
  /usr/lib/qt6/bin/qmltestrunner -platform offscreen \
  -input tests/qml/tst_buttons.qml -import tests/qml/imports
```

Via CTest (registered as `omegamorph_qml_quick`, env
`QT_QPA_PLATFORM=offscreen` and `QT_QUICK_CONTROLS_STYLE=Basic` set by the
test properties):

```sh
cd apps/omegamorph/build
cmake .. && ctest -R omegamorph_qml_quick --output-on-failure
```

Lint a test file:

```sh
QT_QPA_PLATFORM=offscreen /usr/lib/qt6/bin/qmllint \
  -I tests/qml/imports tests/qml/tst_theme.qml
```

`QT_QUICK_CONTROLS_STYLE=Basic` matches the style the app runs with; other
styles (e.g. Fusion) emit placeholder paint loops that are not app behavior.
