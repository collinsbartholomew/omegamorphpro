# Decart C++ and LiveKit Migration

## Research conclusion

The attachment's raw-WebSocket-video diagnosis was not correct for this repository. The previous implementation used JSON WebSocket signaling plus GStreamer WebRTC media, not WebSocket video. Decart now provides two distinct realtime dialects:

- Raw SDP/ICE WebRTC, which the existing `GstRtcPeer` used successfully.
- LiveKit-backed sessions used by the current first-party SDKs, with `livekit_join`, `livekit_room_info`, room credentials, and track publication.

The official `DecartAI/decart-cpp` v0.3.3 SDK wraps the official LiveKit C++ SDK and implements the required Decart control protocol. This migration uses that SDK rather than reimplementing LiveKit or treating its room signaling as Decart's older SDP JSON protocol.

Authoritative references:

- Decart C++ SDK: https://github.com/DecartAI/decart-cpp/tree/v0.3.3
- Decart realtime session orchestration: https://github.com/DecartAI/decart-cpp/blob/v0.3.3/src/realtime/session.cpp
- Decart signaling messages: https://github.com/DecartAI/decart-cpp/blob/v0.3.3/src/realtime/messages.cpp
- LiveKit C++ SDK: https://github.com/livekit/client-sdk-cpp/tree/v1.13.1
- LiveKit deployment guide: https://github.com/livekit/client-sdk-cpp/blob/v1.13.1/docs/building.md

## Architecture

The new path is:

```text
QCamera / QVideoFrame
  -> DecartLiveKitSession latest-wins frame queue
  -> DecartCppDriver RGBA conversion
  -> livekit::VideoSource
  -> Decart realtime signaling
  -> livekit_room_info room credentials
  -> LiveKit room publication/subscription
  -> RGBA remote frame
  -> QVideoSink / QImage consumers
```

`DecartLiveKitSession` owns one signaling and media lifecycle. It does not emit raw SDP offers or trickle ICE. The SDK owns LiveKit room negotiation and output-track subscription.

The adapter:

- Marshals callbacks to the Qt thread.
- Uses bounded latest-wins camera delivery rather than unbounded queues.
- Converts input to the model's exact dimensions and `QImage::Format_RGBA8888`.
- Deep-copies remote RGBA frames before delivery to QML, recording, OBS, and auxiliary sinks.
- Keeps first-frame, prompt/image acknowledgment, generation, revocation, and shutdown behavior.
- Suppresses stale-generation callbacks and transport signals during final Qt teardown.

The GStreamer implementation remains available for other applications. OmegaMorph is not forced through this migration.

## Credential and billing boundary

The permanent Decart API key remains exclusively in Rust. It is not returned to Qt and is not written into the SDK configuration.

1. `POST /api/v1/streaming/session-start` keeps the existing REST intent, entitlement, model, tier, and credit checks.
2. The server returns a high-entropy, single-use `api_key` credential, `realtime_base_url`, and expiry. Only its SHA-256 hash and expiry are stored in MongoDB.
3. The Qt SDK appends `/v1/stream` to that base and presents the credential as the control-channel `api_key`.
4. `GET /api/v1/realtime/v1/stream` atomically validates and consumes the credential before any concurrency claim. Model, expiry, user, product, intent, and token version are enforced.
5. Rust forwards `livekit_join`, `livekit_room_info`, prompts, and images upstream with the permanent key only on the server.
6. `livekit_room_info.session_id` anchors the same billing watermark used by raw SDP sessions. Generation ticks and final events continue through the existing ledger, concurrency, revocation, and compensation paths.

A reconnect calls `session-start` with the existing `session_id`. The server rotates the credential on that same intent and clears only the previous consumption marker. It does not create a duplicate intent or bypass billing.

The client-visible room URL and room token are different credentials from the one-time control credential and from the user's application JWT. They are not interchangeable.

Raw SDP `/api/v1/realtime` remains supported for compatibility. The SDK-specific `/api/v1/realtime/v1/stream` alias is additive.

## SDK provisioning

Decart's default `latest` LiveKit downloader currently requests a Linux asset name that current LiveKit releases no longer publish. Do not use that default.

This migration pins:

- Decart `v0.3.3`
- LiveKit `v1.13.1`
- `livekit-sdk-ubuntu-24.04-x64-1.13.1.tar.gz`

The archive's official SHA-256 was verified before use. Production configuration requires an explicit, compatibility-tested prefix:

```bash
cmake -S apps/livemorph -B apps/livemorph/build-livekit-real \
  -DLIVEMORPH_ENABLE_DECART_SDK=ON \
  -DDECART_LIVEKIT_LOCAL_DIR=/absolute/livekit/prefix
```

A stub is available only for fake-transport tests with `LIVEMORPH_ENABLE_DECART_SDK=OFF`. It is not a production fallback.

Both `liblivekit.so` and `liblivekit_ffi.so` are required at runtime. Decart's runtime-copy helper alone is insufficient on Linux/macOS. Packaging stages both libraries and Decart/LiveKit license notices.

The selected Ubuntu artifact needs `libcurl`, `libssl.so.3`, and `libcrypto.so.3`. Its other dependencies were audited with `ldd`. Target distributions must provide compatible glibc, libstdc++, and OpenSSL versions; an artifact name alone is not a portability guarantee.

## Verification completed locally

- Real Decart/LiveKit application and integration builds succeeded.
- 49 frontend integration results pass with real LiveKit linkage, including RGBA normalization, camera preview/capture fan-out, and capture continuing during a blocked prompt.
- QML verification passes, including clean shutdown.
- The staged and relocated Linux package passes three QML verification runs and contains both LiveKit libraries and notices.
- The LiveKit handshake regression passes single-use consumption, model binding, expiry, same-intent rotation, and secondary-product isolation.
- The default backend suite passes 89 tests. The explicit handshake and previously ignored billing/product suites were run separately.
- Live integration passes 71 checks and endpoint smoke passes 36 checks.
- The unified `verify.sh --quick` gate passes all stages after a fresh real-SDK build, including QML, frontend CTest, Kaggle regressions, and i18n synchronization at 1012 messages.

## Actual realtime session evidence

Two real Decart LiveKit sessions were completed with the Kaggle-configured credential and short-lived client tokens. Both reached `connected` and `generating`, returned 1280×720 transformed frames, and shut down cleanly. The latest session ID was `dd6d30d6-c9e6-45f1-b898-c09f73621d86`.

The output is saved at `apps/livemorph/build-audit/livekit-actual-frame.png`. Against the synthetic input, the latest transformed frame had a mean absolute channel difference of 119.266 and 99.64% of pixels differing by more than 10 intensity levels. The probe is `apps/livemorph/tests/livekit_probe.cpp`.

The backend `.env` credential was rejected as invalid/expired, while the separate Kaggle-configured credential succeeded. No credential was printed or changed.

Follow-up hardening fixed Qt preview binding replacing the capture sink, separated paced camera capture from blocking prompt/image calls, made remote delivery latest-wins, bypassed the internal platform wallet only for the existing development credit-adjustment mode, and stopped platform-capacity errors from opening the purchase UI. A 60-second backend-proxied session with the admin account produced 1,305 1280×720 transformed frames, reached generation second 50, changed output after a prompt update at five seconds, and remained active. Its session ID was `49acae9b-32f0-4e34-81f0-830f690a2848`. A separate ten-second run exited cleanly with no SDK shutdown warning.

## Remaining limits

- No physical camera or real TURN/CGNAT path was exercised. Those require external media infrastructure.
- No native Windows or macOS build was performed. Their packaging rules are explicit but remain unverified.
- OpenSSL 3 and 4 coexist on the development host, but this is not proof that the same combination is safe on every distribution. Package and test against the actual deployment image.
- LiveKit and Decart protocol support can change independently of the raw SDP dialect. Pin versions and test the exact service account/model before rollout.
