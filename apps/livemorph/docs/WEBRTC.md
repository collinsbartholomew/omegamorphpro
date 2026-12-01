# Decart media — native LiveKit SDK transport

## Product architecture

```
Desktop app                          Your Rust API (:3874)              Decart / LiveKit
───────────                          ────────────────────              ─────────────────
Auth OTP ─────────────────────────────► JWT / session
Credits balance ◄─────────────────────── ledger / burn (server authority)
                                         holds DECART_API_KEY (never in client)
Start Morph
  ├─ credit gate: credit + bonus ≥ minCreditsToStart
  │        (server bootstrap min_credits_to_start, or credits_per_second×60 —
  │         whichever is higher; the proxy's 402 is final)
  ├─ POST /api/v1/streaming/session-start (JWT)
  │      → short-lived api_key + realtime_base_url + session_id
  │      → reconnect re-calls session-start to rotate credentials
  └─ DecartLiveKitSession → DecartCppDriver
       decart::Client + livekit::VideoSource (LIVEMORPH_WITH_DECART)
       camera QVideoFrame @30fps capture → normalized to model resolution
       remote frames: latest-wins mailbox, stale generations dropped
       QML VideoOutput sinks (stage / popout / preview) fed via QVideoSink
```

- **No platform Decart API key in the desktop client.** `/api/v1/streaming/session-start` requires the user's JWT and returns `session_id`, `realtime_base_url`, and a separate short-lived, single-use `api_key` handshake credential. That credential is neither the user JWT nor the platform `DECART_API_KEY`. Reconnects call `session-start` again to rotate the credential before re-dialing; the realtime base URL names the Rust backend's Decart control endpoint.
- **Transport is `DecartLiveKitSession` (QML singleton `Signaling`), driven by `SessionManager`.** It owns a worker thread and a `DecartDriver`; the default driver is `DecartCppDriver` — `decart::Client` + `livekit::VideoSource`. CMake fetches decart-cpp v0.3.3 by default with `LIVEMORPH_ENABLE_DECART_SDK=ON` and requires `DECART_LIVEKIT_LOCAL_DIR` to name a compatible LiveKit C++ SDK prefix. The Decart control connection passes through the Rust proxy; the native SDK owns LiveKit room media. Without SDK support the driver reports `decart_sdk_unavailable` and morph media cannot start.
- **Media is not browser WebRTC.** There is no Qt WebEngine, no `morph.js`, no `MorphBridge`/`QWebChannel`, and no application-owned browser `RTCPeerConnection` in the morph path. `WebRtcSignalingClient` (WS offer/answer/ICE framing toward `/api/v1/realtime`) exists in tree but is **not** the wired transport; SessionManager wires `DecartLiveKitSession` directly.
- **Capture — 30fps.** CameraManager emits camera `QVideoFrame`s (~30fps, stale frames dropped when a previous frame is still queued). `DecartLiveKitSession::pushFrame` feeds a capture thread running at 30fps (1000000/30µs interval), which normalizes each frame to the model resolution (lucy-2.1: 1088×624, restyle: 1280×704, default 1280×720) and pushes `livekit::VideoFrame` (RGBA) frames into `livekit::VideoSource`.
- **Remote frames — latest-wins.** Incoming decoded frames go through a generation-keyed mailbox (`deliverFrame`/`flushRemoteFrame`); frames from superseded generations are dropped and the latest frame wins. Frames land on the main `QVideoSink` plus every registered aux sink (stage/popout/preview `VideoOutput` sinks via `bind*VideoOutput`), and are re-emitted as `frameReady` for the StreamServer (OBS MJPEG / virtual camera) and recording tees.
- **Reconnect ladder (SessionManager owns it).** The Qt compatibility `setAutoReconnect` method is a no-op; `SessionManager` schedules reconnects itself. Ladder: at most 5 attempts per session, 3s × 2^(n−1) + 0–30% jitter capped at 30s; the per-session budget resets only in `startSession`. The connect watchdog is 15s and the no-output watchdog is 35s. Exhaustion stops with an error, and errors identified as terminal 429/rate-limit responses stop rather than retrying.
- **Balance — server is the sole authority.** There is no optimistic client burn: `tickFrame` (10Hz) only advances the elapsed display and a ~60s profile refresh; billing is server-side via `generation_tick`, and `session-start` returning 402 fails the start. Start requires `credit + bonus ≥ minCreditsToStart`; after stop the profile is refreshed from the server.
- **HD multiplier — server-driven.** `credits.hd_multiplier` comes from bootstrap. Effective display/start-gate rate = `credits_per_second × hd_multiplier` in HD; HD availability requires an eligible paid tier and a server multiplier greater than 1.0. The backend independently binds billed tier and multiplier to the session intent.

## Removed (orphaned)

- `WebRtcSignalingClient` as the media/signaling transport (class retained, compiled, unwired)
- Client-side Decart API key / direct `DecartClient` WebSocket

## Build

```bash
cmake -B build -DCMAKE_PREFIX_PATH=/path/to/Qt \
      -DLIVEMORPH_ENABLE_DECART_SDK=ON \
      -DDECART_LIVEKIT_LOCAL_DIR=/path/to/livekit-sdk
cmake --build build -j
```

Requires Qt 6.5+ with the components listed in `CMakeLists.txt`, a C++20 compiler, Decart C++ SDK v0.3.3, and a compatible LiveKit C++ SDK prefix. Qt WebEngine/WebChannel are not required. Linux staging rejects QtWebEngine artifacts and requires both LiveKit shared libraries.

GStreamer is **not** the morph transport. Its development modules remain mandatory through the linked `GstRtcPeer` target, and packaging checks retain WebRTC runtime requirements; `MorphRecorder` directly uses GStreamer for MP4 via x264/mp4mux or WebM via vp8/webmmux fallback. Without Decart SDK support, `DecartLiveKitSession` reports `decart_sdk_unavailable` and no morph media is produced.
