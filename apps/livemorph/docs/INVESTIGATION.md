# Investigation notes (blank screen / QML)

These are historical debugging notes, not a current verification report. The build and media references below reflect the current source layout and transport.

## Root cause of empty window

1. **PrimaryButton** invalid: `font:` + `font.weight:` on same Text → component failed
2. Cascading: AuthScreen uses PrimaryButton → Auth Loader empty → only TitleBar visible

## Additional issues found and fixed

| Issue | Fix |
|-------|-----|
| `TextField.qml` recursive type | `import QtQuick.Controls as Controls` + `Controls.TextField` |
| `Switch.qml` recursive type | same pattern with `Controls.Switch` |
| Buttons ambiguous Controls | `Controls.Button` alias |
| `Icon.qml` missing import | `import LiveMorph` |
| CMake linker vs QML dir clash | `CMAKE_RUNTIME_OUTPUT_DIRECTORY=.../bin` |
| `qml/qmldir` in QML_FILES | removed (should be module metadata only) |
| deprecated `_qs` | `QStringLiteral` |

## Still external / env

- VDPAU warning: no NVIDIA lib — cosmetic
- Morph media requires the default Decart/LiveKit SDK transport and backend-issued session credentials; there is no browser stage.
- The backend must be reachable at the HTTP(S) origin configured by `LIVEMORPH_API_URL`; the local example uses port 3874.

## Rebuild

Run from `apps/livemorph` after creating `.env` and setting `LIVEMORPH_API_URL`:

```bash
cmake -S . -B build -DCMAKE_BUILD_TYPE=Debug \
  -DCMAKE_PREFIX_PATH=/path/to/Qt \
  -DDECART_LIVEKIT_LOCAL_DIR=/path/to/livekit-sdk
cmake --build build -j1
./build/bin/LiveMorph
```
