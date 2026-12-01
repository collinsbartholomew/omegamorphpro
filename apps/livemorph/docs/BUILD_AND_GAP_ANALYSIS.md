# LiveMorph build and integration notes

This replaces the dated WebEngine-era build report. The commands below describe available entry points; they are not a record of commands executed for this documentation update.

## Current build definition

`apps/livemorph/CMakeLists.txt` defines LiveMorph 1.8.0 as a C++20 Qt 6 application with a minimum Qt version of 6.5. `BUILD_TESTING` defaults to `ON` through CTest and is required by the current configure logic. The default morph build also requires `DECART_LIVEKIT_LOCAL_DIR` because `LIVEMORPH_ENABLE_DECART_SDK` defaults to `ON`.

The required Qt components are listed in `find_package(Qt6 ...)`: Core, Gui, Widgets, Qml, Quick, QuickControls2, QuickDialogs2, QuickLayouts, QuickShapes, QuickTemplates2, OpenGL, Multimedia, Network, WebSockets, Concurrent, Svg, and Test. LinguistTools is optional for application configuration but is needed for translation-catalog maintenance and the repository's catalog-sync check. Qt WebEngine, WebChannel, and Chromium are not components of this build.

The shared `GstRtcPeer` target requires the GStreamer core, WebRTC, SDP, app, and video development modules. LiveMorph's current `SessionManager` uses `DecartLiveKitSession`, not `GstRtcPeer`, for morph media; `MorphRecorder` uses GStreamer for MP4/WebM output. Linux configuration also requires OpenSSL.

## Configure and build

Run from `apps/livemorph` after copying `.env.example` to `.env` and setting exactly one valid `LIVEMORPH_API_URL`:

```bash
cmake -S . -B build \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_PREFIX_PATH=/path/to/Qt \
  -DDECART_LIVEKIT_LOCAL_DIR=/path/to/livekit-sdk
cmake --build build --parallel
```

CMake fetches Decart C++ SDK v0.3.3. The path supplied above is a compatible **LiveKit C++ SDK prefix**. Disabling the Decart SDK does not select another morph transport; the unavailable driver reports `decart_sdk_unavailable`.

`./build.sh` is another entry point for the `build/` directory and runs CTest plus `--verify-qml` by default. Its CMake invocation preserves an already configured `DECART_LIVEKIT_LOCAL_DIR` cache value. When using the CMake presets, the shared preset reads that value from the environment and uses `build/`, `build-release/`, or `build-relwithdeb/` for debug, release, and relwithdebinfo respectively.

## Available manual checks

```bash
ctest --test-dir build --output-on-failure
QT_QPA_PLATFORM=offscreen ./build/bin/LiveMorph_smoke_test
QT_QPA_PLATFORM=offscreen ./build/bin/LiveMorph_frontend_integration_test
./build/bin/LiveMorph --verify-qml
```

The CMake file registers smoke and frontend-integration CTest targets and also defines a LiveKit probe in SDK-enabled builds. Test source presence is not a claim that those tests or a live provider session passed. There is no `.github/workflows/` directory supplying CI execution.

From the repository root, `verify.sh` supplies a broader manual gate with backend, frontend, and hygiene steps. It has its own environment, database, process, and build prerequisites.

## Media/output behavior to distinguish

- **Morph transport:** Decart C++ SDK and LiveKit via `DecartLiveKitSession` + `DecartCppDriver`; camera frames enter a `livekit::VideoSource`, and decoded remote frames reach Qt video sinks.
- **Stage/popout/preview:** Qt `QVideoSink` outputs can all receive decoded morph frames; they are not camera-only browser placeholders.
- **Recording:** `MorphRecorder` uses GStreamer `appsrc` and selects MP4 when `x264enc` + `mp4mux` are available, otherwise a VP8/WebM pipeline. Codec availability is a target-runtime concern.
- **OBS/virtual-camera output:** `StreamServer` and the helper consume decoded morph frames for local MJPEG output. This is separate from the Decart/LiveKit transport and is not a kernel virtual-camera driver.
- **Legacy signaling:** `WebRtcSignalingClient` remains compiled but is not the transport wired into `SessionManager`.

## Packaging boundaries

`packaging/deploy-linux.sh`, `deploy-macos.sh`, and `deploy-windows.ps1` stage platform-specific Qt/LiveKit resources and run loader or QML checks as described in `apps/livemorph/packaging/README.md`.

Those scripts do not establish a live Decart/LiveKit connection, camera capture, codec-specific recording, payment settlement, signing/notarization, or clean-machine coverage. macOS leaves GStreamer to the target system; Linux retains non-allowlisted system-library dependencies; Windows can either stage GStreamer or explicitly rely on a system installation. These are packaging limitations, not alternative morph transports.
