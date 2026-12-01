# Functional parity

**Policy:** Morph transport = Decart LiveKit SDK (`DecartLiveKitSession` + `DecartCppDriver`: `decart::Client` + `livekit::VideoSource`). `StreamServer` is an active local MJPEG output (OBS + virtual-camera modes), fed decoded morph frames; it is **not** part of the morph transport and is maintained parity-wise. No Qt WebEngine, `MorphBridge`, `morph.js`, or application-owned browser `RTCPeerConnection` morph path.

## Closed in this pass

| Area | Change |
|------|--------|
| Credits purchase | `CreditService` no longer stubs failure — routes to `BackendClient` Paystack APIs |
| Session credits | Start requires **credit + bonus ≥ `minCreditsToStart`** (server bootstrap `min_credits_to_start`, or `credits_per_second×60` — whichever is higher). **No optimistic local burn** — billing is server-side via `generation_tick`, a proxy 402 fails the start, and the profile is refreshed from the server after stop. HD burns at the server `hd_multiplier` (bootstrap), not at a hardcoded rate. |
| Character on connect | `pushActiveTargetsToProvider()` on signaling connected + on character change while live |
| Identity lock default | Applied from `Config.identityLockDefault` on session start |
| Auto-record | `Config.autoRecord` starts/stops recording with morph session |
| DecartLiveKitSession ↔ SessionManager | Start/stop, camera `pushFrame` capture (30fps), prompt/set_image/clear_image, latest-wins remote frames; media path intact |
| Payment → balance | `paymentOrderVerified` applies balance or `refreshProfile` |
| Config surface | mirror, builtins, camera-before-swap, identity lock default, product notifs, auto-record, recording extension, violet accent |
| Settings UI | Toggles + check updates + refresh profile |
| Camera mirror | Bound to `Config.mirrorCamera` |
| Recording | Extension from config; local state + backend; orphans retained |
| Auth errors | Surfaces as notifications |
| No Qt WebEngine | No WebEngine component appears in the app CMake configuration; Linux staging explicitly rejects QtWebEngine artifacts |
| Catalog | `hideStarters` when builtins disabled |

## Closed in 100% parity pass

| Area | Change |
|------|--------|
| Crypto USDT | NOWPayments create + poll + auto-provision; BuyCredits drawer invoice UI |
| Stream pause/resume | StreamServer holds TCP server; frames gated while paused |
| Virtual camera | StreamServer mode `virtual-camera` (MJPEG) matching original Electron helper |
| Orphan recovery UI | Settings list with Recover / Dismiss / List recent |
| Deep links | AppController.handleDeepLink + argv protocol URLs |
| OS notifications | QSystemTrayIcon showMessage |
| Order status API | BackendClient.fetchOrderStatus + paymentOrderStatusReceived |

## Intentionally out of scope

- This historical parity checklist does not assess the current optional Google OAuth flow; OTP/password and Google authentication code are present
- System kernel virtual-camera driver (MJPEG StreamServer is the supported path, as in original Electron)
- Application-owned libwebrtc/libdatachannel peer — not wired; the Decart LiveKit SDK is the transport
- Electron auto-updater UX (backend check/install only)

## Runtime requirements

1. Decart C++ SDK v0.3.3 and a compatible LiveKit C++ SDK prefix (`DECART_LIVEKIT_LOCAL_DIR`; `LIVEMORPH_ENABLE_DECART_SDK` defaults ON) — the morph transport
2. GStreamer development/runtime libraries and plugins required by the linked shared target and packaging scripts; recording uses x264/mp4mux or the vp8/webmmux fallback — not the morph transport
3. Rust backend on the API origin configured in the frontend `.env` before compilation
4. A valid JWT for `session-start` and other authenticated REST calls, followed by the short-lived realtime handshake credential for Decart/LiveKit control
