# OmegaMorph stage-2 visual harness

Screenshot state descriptors plus the runnable headless layout verification for
the shared stage-2 components.

## Descriptors

`states.json` lists every visual state (shell, sidebar collapse, mobile drawer,
account menu, breadcrumbs, dialogs, preset grids, segmented control, toasts,
empty/error states, status/connection pills) with its component, setup
properties, and layout assertions, and the three form factors:

| id | width | height | class |
|----|-------|--------|-------|
| desktop | 1280 | 800 | >= Metrics.desktopBreakpoint |
| tablet | 834 | 1112 | between mobileBreakpoint and desktopBreakpoint |
| mobile | 390 | 844 | below Metrics.mobileBreakpoint |

Output naming convention: `<formFactor>-<state>.png` (for example
`mobile-dialog-confirm.png`).

## Runnable verification (headless, no network)

The descriptors are exercised by `../qml/tst_visual.qml`, which instantiates the
real shell (`main.qml`) at each form factor and asserts the invariants listed
in `states.json` (sidebar/header geometry, account-menu popup inside window
bounds, dialog width fits, preset grid columns/tiles fit, mobile drawer panel
position). Run it with the Qt 6.12 qmltestrunner:

```sh
cd apps/omegamorph
QT_QPA_PLATFORM=offscreen QT_QUICK_CONTROLS_STYLE=Basic \
  /usr/lib/qt6/bin/qmltestrunner -platform offscreen \
  -input tests/qml/tst_visual.qml -import tests/qml/imports
```

Or via CTest:

```sh
cd apps/omegamorph/build
ctest -R omegamorph_qml_quick --output-on-failure
```

Keep `formFactors` in `states.json` and `tst_visual.qml` in sync when
breakpoints or canonical sizes change.

## Stage 6 real PNG evidence

`stage6-states.json` defines 30 native application captures across desktop,
tablet, and mobile form factors. Build OmegaMorph, then run:

```sh
cd apps/omegamorph
tests/visual/capture.sh /absolute/path/to/OmegaMorph /absolute/path/to/stage6-shots
```

The runner uses the native `--shot` mode with isolated settings and no network or
provider requirement. `verify_visual.py` validates every PNG's chunk structure,
CRC32s, dimensions, and SHA-256 hash and writes `stage6-evidence.json` with a
`verifiedAt` timestamp and each capture's mtime. Run its negative self-tests with
`python3 tests/visual/verify_visual.py --selftest`.

Additional capture guards (all on by default when captures are validated):

* **Duplicate detection** — two state files with identical bytes are rejected;
  identical captures indicate a routing or settle failure.
* **Blank-frame detection** — a capture with fewer than 8 distinct colors is
  rejected as an unrendered frame.
* **Stale detection** — `--max-age <seconds>` rejects captures older than the
  given age (`capture.sh` defaults to `OMEGAMORPH_SHOT_MAX_AGE`, 24h).
* **Baseline drift** — `--baseline <previous stage6-evidence.json>` reports
  `NEW`, `CHANGED`, and `REMOVED` captures relative to the previous run;
  `--strict-drift` turns drift into a failure. `capture.sh <binary> <dir>
  [baseline-evidence.json]` wires this in.

## Machine-checkable state expectations

`stage6-states.json` carries a structured `expect` block per state (route, page
file, page root objectName, dialog, required object names) alongside the prose
assertions. `check_state_expectations.py` proves those expectations agree with
the four sources that must stay in lockstep — the manifest, the production
`--shot` matrix in `src/main.cpp`, the route mapping in
`qml/pages/PageRouter.qml`, and the `stage6Routes` table the QML suite actually
asserts at runtime:

```sh
python3 tests/visual/check_state_expectations.py --root apps/omegamorph
python3 tests/visual/check_state_expectations.py --root apps/omegamorph --selftest
```

`capture.sh` runs it after every capture, so a manifest that promises one state
while the runner, the router, or the QML suite delivers another fails the run
instead of silently drifting.

## Approved-defect and drift register

`approved-defects.json` records known, reviewed production defects so the QML
suite can tell them apart from new regressions. `tst_stage6_visual.qml` mirrors
the register and audits it in two directions:

* `test_zzz_approved_defect_register_is_truthful` re-probes each open entry against
  live geometry; an entry that no longer reproduces fails, because it must be
  re-reviewed and removed by hand.
* `test_zzz_no_unregistered_visual_regressions` classifies every recorded failure
  against the register by explicit key or `matchPattern`; a failure with no
  entry is an unregistered regression and fails.

Both audit functions are named `test_zzz_*` because **QtTest runs QML test
functions in alphabetical order, not declaration order** — without the prefix
the register audit would run before the tests that record failures and would
report an empty ledger.

Assertions are never weakened to accommodate the register: `verifyTracked()`
still calls the real `verify()`, so a registered defect still fails its own
assertion and is still visible in the QtTest output. Removal of an entry
requires the production fix, a passing assertion, and a fresh 30-state capture
reviewed by a human.

Two entries were recorded during the stage-6 audit and have since been resolved:

| id | outcome |
|----|---------|
| `ACCESS_KEYS_ACTION_ROW_ZERO_WIDTH` | fixed in `qml/pages/AccessKeysPage.qml` (action-row Flow gained `Layout.preferredWidth`); status `fixed` with a dated note |
| `SEGMENTED_PILLS_BELOW_MOBILE_TOUCH_MINIMUM` | withdrawn: the 36 px reading came from a harness run without `Platform.mobile` set; on mobile the pills measure 44 px and no form factor was ever sub-minimum |

The preserved capture set `r2-stage5-shots-final` (and its evidence JSON) still
records the pre-fix `desktop-access-keys.png`. A refresh capture of the fixed UI
is blocked while `src/services/BalanceWebSocketClient.cpp` does not compile
(`-Werror=shadow`), which is outside this harness lane.

These hashes identify the captured artifacts; they are not golden-image visual
approvals. Offscreen software rendering does not verify GPU output or a physical
display server. Final acceptance of any capture set remains a human decision.
