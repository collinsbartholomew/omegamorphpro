# Stage 1 verification evidence

Completed foundation: independent Qt 6.12/C++23 OmegaMorph target, strict validated build configuration, application lifecycle, typed REST and realtime signaling, secure credentials, settings/device/platform services, model registry and 51 built-in presets, usage aggregation, billing and order state, media/RTC lifecycle, base QML theme, local resources, and initial tests.

Verified locally:

- `cmake --preset debug && cmake --build build --parallel 4`: full application and smoke targets compile and link with warnings treated as errors.
- `ctest --test-dir build --output-on-failure`: `omegamorph_smoke` and `omegamorph_qml_runtime` pass (2/2).
- Native smoke fixture: 16/16 assertions pass.
- `python3 apps/omegamorph/tests/check_hygiene.py --root apps/omegamorph`: zero violations across 51 text files and 144 binary assets.
- Hygiene self-test: 13 violation classes pass.
- Resource manifest: 144 files, 45,968,824 bytes, compiled by Qt RCC.
- `src/main.cpp`: full application lifecycle syntax check passes.
- `src/models/BuiltinPresets.cpp`: dataset syntax check passes.
- `src/models/BillingModel.cpp`, `BillingLedger.cpp`, `BillingOrders.cpp`, `BillingPolling.cpp`: all compile cleanly.
- Existing backend and LiveMorph sources were not edited. An unauthorized agent commit was undone with all file contents preserved. No commit was made by this run.
