# LiveMorph implementation architecture

This page describes the current frontend/backend split in `apps/livemorph/` and `backend/`. It supersedes the earlier browser-stage plan and does not assert a release assessment or a verification run.

## 1. Current media and control architecture

```text
┌────────────────────────── Desktop: apps/livemorph ──────────────────────────┐
│ QML authentication, catalog, workshop, settings, and payments               │
│ Qt Multimedia camera                                                        │
│ SessionManager                                                              │
│   ├─ POST /api/v1/streaming/session-start                                  │
│   └─ DecartLiveKitSession → DecartCppDriver                                │
│        ├─ decart::Client control session                                   │
│        └─ livekit::VideoSource camera publication                          │
│ Remote LiveKit frames → QVideoSink stage/popout/preview outputs             │
│   ├─ MorphRecorder (GStreamer MP4/WebM)                                    │
│   └─ StreamServer / virtual-camera helper (local MJPEG)                    │
└──────────────────────────────────┬──────────────────────────────────────────┘
                                   │ HTTPS and Decart control WebSocket
                                   ▼
┌──────────────────────────── Backend: backend/ ──────────────────────────────┐
│ OTP/password/optional Google OAuth and JWT access/refresh tokens            │
│ MongoDB account, catalog, order, credit-ledger, and session state           │
│ POST /streaming/session-start → short-lived, single-use handshake credential│
│ /realtime/v1/stream → Decart control proxy                                  │
│ Server-side generation_tick billing and session teardown                    │
│ DECART_API_KEY and payment-provider secrets remain server-side              │
└──────────────────────────────────┬──────────────────────────────────────────┘
                                   │ upstream Decart control connection
                                   ▼
                            Decart / LiveKit service
```

The native Decart/LiveKit SDK owns LiveKit room negotiation and video tracks. The Rust backend proxies Decart control messages and accounts for generation time; it is not a GStreamer media relay. The `api_key` returned by `session-start` is a backend-issued handshake credential, not the platform Decart key and not the user's JWT.

`WebRtcSignalingClient` and the shared `GstRtcPeer` source remain in the build, but `SessionManager` is wired to `DecartLiveKitSession`. There is no Qt WebEngine, `morph.js`, `MorphBridge`, or QWebChannel morph path.

## 2. Responsibility matrix

| Concern | Desktop frontend | Rust backend |
|---------|------------------|--------------|
| Authentication | OTP/password UI and optional Google OAuth flow; stores credentials with `SecureStore` | Issues/verifies challenges and JWTs; stores account state |
| Credit display | Displays balances and rates supplied by the API | Owns MongoDB ledger and balance calculations |
| Credit usage | Does not authoritatively burn credits on UI ticks | Applies `generation_tick` deltas and rejects exhausted sessions |
| Payments | Creates orders and opens provider checkout/invoice flows | Creates, verifies/settles, cancels, and records orders; handles provider webhooks |
| Platform Decart key | Never configured in the frontend `.env` | Reads `DECART_API_KEY` from server configuration |
| Realtime credential | Requests and uses the short-lived `session-start` credential | Issues, expires, and consumes the single-use credential |
| Realtime control | `DecartLiveKitSession` + `DecartCppDriver` | Validates session/tier/credit state and proxies Decart control |
| Morph media | Native Decart/LiveKit SDK capture and decoded-frame sinks | Does not proxy LiveKit media frames |
| Local recording | `MorphRecorder` writes MP4 or WebM through GStreamer | Stores recording metadata only |
| OBS/virtual-camera output | Local MJPEG `StreamServer` and helper | Does not receive the local frames |
| Translation | Embedded English catalog, online translation requests, JSON cache, `JsonTranslator` | No translation service endpoint in the Rust API |

## 3. Build and runtime dependencies

| Need | Current dependency |
|------|--------------------|
| UI and application logic | Qt 6.5+ Qml/Quick and the other components listed in `apps/livemorph/CMakeLists.txt`; C++20 |
| Camera and video sinks | Qt Multimedia |
| REST, OAuth, and translation downloads | Qt Network |
| Legacy/balance WebSocket code still compiled into the app | Qt WebSockets |
| Morph control and media | Decart C++ SDK v0.3.3, fetched by CMake, plus a compatible LiveKit C++ SDK prefix |
| SDK configuration | `LIVEMORPH_ENABLE_DECART_SDK=ON` by default and `DECART_LIVEKIT_LOCAL_DIR=/path/to/livekit-sdk` |
| Recording and linked shared-library support | GStreamer development/runtime libraries and plugins listed in `apps/livemorph/packaging/README.md` |
| Linux credential vault | OpenSSL development/runtime support |
| Source-string catalog | `lupdate qml src -ts i18n/livemorph_en.ts -no-obsolete` from `apps/livemorph` |
| Packaging | `packaging/deploy-linux.sh`, `deploy-macos.sh`, or `deploy-windows.ps1` as appropriate |

A build configured with `LIVEMORPH_ENABLE_DECART_SDK=OFF` reports `decart_sdk_unavailable` when morph is started. It does not fall back to a browser or GStreamer morph session.

## 4. Packaging and integration boundaries

The deployment scripts stage the Qt and LiveKit runtime components and handle GStreamer differently by platform:

- Linux stages a directory and checks loader/QML behavior, including a same-host relocation check. Its dependency allowlist does not establish independence from every target-system library.
- macOS uses `macdeployqt` and copies LiveKit dylibs, but requires GStreamer to be installed separately and does not sign or notarize the bundle.
- Windows uses `windeployqt`, copies LiveKit DLLs, and either stages GStreamer or requires the explicit system-GStreamer option.

These checks do not by themselves exercise authentication against a deployed API, camera permission/capture, a real Decart/LiveKit room, recording codec availability, payment settlement, protocol-handler registration, or a clean target machine. Those remain explicit integration cases rather than claims in this document.

## 5. Manual development entry points

```bash
# Backend, from backend/:
cargo check
cargo test

# Frontend, from apps/livemorph/, after creating .env:
cmake -S . -B build \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_PREFIX_PATH=/path/to/Qt \
  -DDECART_LIVEKIT_LOCAL_DIR=/path/to/livekit-sdk
cmake --build build --parallel
ctest --test-dir build --output-on-failure
./build/bin/LiveMorph --verify-qml
```

The repository has no `.github/workflows/` directory. These commands are manual options, not CI jobs and not results asserted by this page.
