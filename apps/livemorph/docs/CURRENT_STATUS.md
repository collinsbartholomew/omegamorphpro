# LiveMorph Qt 1.8.0 — client architecture status

## Architecture (final)

```
Auth OTP + JWT  →  credit gate (credit + bonus ≥ server min)
Start Morph     →  POST /api/v1/streaming/session-start
                     → short-lived api_key + realtime_base_url + session_id
                     → DecartLiveKitSession → DecartCppDriver
                        (decart::Client + livekit::VideoSource)
Stage           →  QVideoSink outputs (stage / popout / preview);
                     frames tee to StreamServer (OBS MJPEG / vcam) + recording
```

No Decart API key in the desktop app. No WebEngine, no MorphBridge, no morph.js, no native WebRtcPeer path. `WebRtcSignalingClient` exists in tree but is not the wired transport.

## Build requirements

- Qt 6.5+ with the components listed in `CMakeLists.txt`, including Multimedia, WebSockets, Qml/Quick, and Test; WebChannel is not required
- A compatible LiveKit C++ SDK prefix in `DECART_LIVEKIT_LOCAL_DIR`; CMake fetches Decart C++ SDK v0.3.3 by default
- GStreamer development/runtime dependencies for the linked shared target and recording, plus OpenSSL on Linux
- From `apps/livemorph`, configure `.env` and then run `cmake -S . -B build -DCMAKE_PREFIX_PATH=/path/to/Qt -DDECART_LIVEKIT_LOCAL_DIR=/path/to/livekit-sdk && cmake --build build -j`
- Qt WebEngine and Chromium are not used; packaging stages LiveKit libraries instead

## Included

- Auth OTP, dashboard chrome, workshop, settings/buy drawers
- Spotlight tour, help, what’s new, tooltips, notifications
- Session lifecycle, server-side credit burn, recording + orphans
- Local MJPEG StreamServer — active OBS and virtual-camera output, fed decoded morph frames
- Packaging helpers under `packaging/`
- Smoke and frontend-integration test sources registered with CTest; no test result is asserted here

## Out of scope / server-side

- Rust API implementation (auth, credits, Decart proxy)
- Full native VCam driver
- Installer-grade auto-update UI
- Live Decart/provider and clean-target validation is not established by this status note

## Run

```bash
# Backend required for auth/morph
./bin/LiveMorph
```
