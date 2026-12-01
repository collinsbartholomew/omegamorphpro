# OmegaMorph

Native Qt 6.12/C++23 QML client for the existing Rust backend. The application is independent from LiveMorph and contains no browser runtime, web bundle, analytics, or original-site resources.

## Build prerequisites

- Linux with systemd user scopes for the resource-capped build helper
- CMake 4.5+
- Qt 6.12 with Core, Gui, Qml, Quick, QuickControls2, QuickLayouts, Multimedia, Network, WebSockets, Concurrent, Svg, Test, QuickTest, LinguistTools
- Decart C++ SDK v0.3.3 (fetched at configure time) and a compatibility-tested LiveKit C++ SDK v1.13.1 prefix for realtime builds
- C++23 compiler

## Configure and verify

```bash
cp .env.example .env
DECART_LIVEKIT_LOCAL_DIR=/absolute/livekit/prefix BUILD_TYPE=Debug ./build.sh
```

The Linux build helper uses one CPU and enforces a hard 2 GB memory limit with `systemd-run --user --scope`. Set `VERIFY=0` to skip tests or `BUILD_TYPE=Release` for the release preset.

Equivalent manual commands:

```bash
systemd-run --user --scope --quiet -p MemoryMax=2G -p MemorySwapMax=0 -p CPUQuota=100% nice -n 10 ionice -c3 cmake --preset debug -DDECART_LIVEKIT_LOCAL_DIR=/absolute/livekit/prefix
systemd-run --user --scope --quiet -p MemoryMax=2G -p MemorySwapMax=0 -p CPUQuota=100% nice -n 10 ionice -c3 cmake --build build --parallel 1
systemd-run --user --scope --quiet -p MemoryMax=2G -p MemorySwapMax=0 -p CPUQuota=100% nice -n 10 ionice -c3 ctest --test-dir build --output-on-failure --parallel 1
python3 tests/check_assets.py --root .
python3 tests/check_hygiene.py --root .
```

`OMEGAMORPH_API_URL` and `DECART_LIVEKIT_LOCAL_DIR` are required at configure time for realtime builds. The default product wire id is `secondary` and can be changed only through the build setting to match the backend’s configured secondary product id. No backend secret is read by this frontend. Both LiveKit runtime libraries and the Decart/LiveKit license notices are required in packaged realtime builds.

See `docs/ANALYSIS.md`, `docs/API_MAPPING.md`, `docs/ARCHITECTURE.md`, `docs/PARITY_MATRIX.md`, and `docs/VERIFICATION.md` for the source inventory, contract substitutions, ownership model, and complete verification gates.
