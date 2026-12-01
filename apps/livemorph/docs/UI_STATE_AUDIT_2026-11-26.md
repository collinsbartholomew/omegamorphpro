# LiveMorph UI/UX handoff — 2026-11-26

## Completed amendments

- Corrected engine-rate displays, combined credit/bonus balances, HD preference restoration, and bootstrap-driven HD entitlement. Pending HD preferences remain disabled until eligible instead of being discarded at startup.
- Added a distinct service-capacity lock with appropriate copy, iconography, accessible descriptions, and one guarded retry. Credit and security locks no longer share the capacity path.
- Made payment success use the settled order's authoritative credit grant rather than inferred balance movement. Update actions now accurately open the downloaded update folder.
- Restored retry overlay visibility and fixed the crypto invoice layout's circular height binding by using `ColumnLayout.implicitHeight`.
- Preserved profile metadata notifications, credit-only balance recovery, and safe numeric thresholds. Non-credit force-disconnects no longer reopen automatically.
- Hardened secure credential storage: fail closed on unavailable keys, avoid empty-key decryption crashes, and retain legacy credentials unless each replacement write succeeds.
- Kept frame conversion off the GUI thread and outside the capture producer mutex. Realtime endpoint validation enforces same host, scheme, path, and port.
- Completed presentation regressions and the English source catalog.

## UI/UX verification

- `./build-livekit-real/bin/LiveMorph --dev --verify-qml`: PASS.
- Screenshot pass over 18 application states: completed with no binding-loop warning and no layout regressions found.
- `ctest --test-dir build-livekit-real --output-on-failure --parallel 1`: **7/7 passed**:
  - `lm_smoke`
  - `lm_frontend_integration`
  - `lm_security_remediation`
  - `lm_i18n_endpoint`
  - `lm_binary_qml_path_audit`
  - `lm_dev_mode_probe`
  - `lm_native_package`
- Translation loopback: **4/4 passed**, with no skipped network path.
- English catalog: **1,022 messages**, synchronized with QML/C++ sources.
- No-motion audit: **0 animation elements**.
- DEB audit: metadata, bundled LiveKit libraries, runtime linkage, and headless packaged execution all passed.

Backend verification and ownership are intentionally outside this UI/UX record.
