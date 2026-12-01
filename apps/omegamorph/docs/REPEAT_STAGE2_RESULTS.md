# Repeat Stage 2 results: UI_PARITY_DONE

Repeat Stage 2 used exactly 16 agents across four NVIDIA providers (four per
provider). Complex parity work was assigned to Kimi. Model set: 8
`moonshotai/kimi-k3.1-pro`, 2 `mistralai/mistral-large-4-1t-a52b`, 2
`stepfun-ai/step-5-preview`, 2 `z-ai/glm-5.3-flash`, and 2
`minimaxai/minimax-m3.1-flash`.

## Final acceptance

Both independent visual reviewers reported **UI_PARITY_DONE** on the completed
candidate. All earlier blockers were closed with source and current-tree visual
evidence:

- Word-boundary dialog wrapping and one native dialog title (`header: null`).
- InputPip full label and width-based `Split`/`Side by side` labels.
- Reserved scrollbar space without detached control fragments.
- Update dialog has one title and only the relevant actions; the no-download
  state has only `Not now`.
- Model filter chips are 44 px at mobile widths and 40 px at desktop widths.
- Empty filters clear the previous preset selection and no longer contradict the
  visible result hierarchy.
- Accessible chart palette and focus/input borders meet explicit contrast
  contracts on background, card, and secondary surfaces.
- Real UsageChart render evidence includes stacked bars, legend, totals, and a
  bounded Y axis (`r2-usage-chart.png`).

## Reproduced verification

- Complete CTest suite: **27/27 pass** at
  `/home/omega/tmp-build/r2-stage2-complete-ctest.log`.
- Full QML suite: **223/223 pass** at
  `/home/omega/tmp-build/om-livekit/Testing/Temporary/LastTest.log`.
- Screenshot matrix: **30/30 real PNG captures** at
  `/home/omega/tmp-build/r2-stage2-shots-complete`.
- UsageChart visual suite: **3/3 pass**; render is 720x418 with 325 colors and
  SHA-256 `3c02cc36fc2f9464ea9e07f0a6087dcb76d67ff547f87b51184fca21938633c0`.
- Theme suite including chart contrast: **18/18 pass**.
- Dialog suite: **11/11 pass**; functional suite: **8/8 pass**.
- Asset, hygiene, token-usage, QRC-reference, localization, and `git diff --check`
  gates: all pass. Localization is stable at 1,867 texts with zero new on repeat.
- Full-tree lint no longer reports the 13 real `Quick.layout-positioning`
  warnings from the prior audit. Remaining messages are harness/type-resolution
  and style analyses, not syntax failures.

The historical `STAGE2_DESIGN.md` baseline now has a current addendum recording
intentional contrast repairs, new shared dialogs, width-based responsive rules,
and closed verification gaps. `REPEAT_UI_PARITY.md` contains the full audit
history and reviewer verdicts.

## Scope limits

Later-stage product work remains outside this UI/UX verdict: production video
recording, real target-OS builds/devices, physical accessibility sessions,
clean-machine packaging, and real provider/network/media verification. These are
tracked separately rather than hidden behind the UI parity result. No Rust
backend files were edited and no commit was created.
