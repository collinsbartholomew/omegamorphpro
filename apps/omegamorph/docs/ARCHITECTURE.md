# OmegaMorph native architecture

## Target and constraints

OmegaMorph is a new independent Qt 6.12/C++23 application under `apps/omegamorph`. The existing LiveMorph target and all backend files remain unchanged. Production source must contain no HTML, Next.js, browser engine, remote script, telemetry, original-site branding, original deployment identifiers, or runtime links to the captured site. Models named by the backend remain protocol values, not branding.

Required platforms are desktop (Windows, macOS, Linux, OpenBSD) and mobile (Android, iOS). CMake selects capabilities without platform-specific QML forks. Desktop adds native window integration and richer camera controls. Mobile adds safe-area handling, touch targets, permission flows, native file pickers, background/idle suspension, and platform secure storage. OBS/MJPEG and global shortcuts are not advertised because no production implementation exists. Unsupported capabilities fail with an explicit native explanation, never a stub that reports success.

## Directory contract

```text
apps/omegamorph/
  CMakeLists.txt
  CMakePresets.json
  build.sh
  .env.example
  qml/
    main.qml
    qmldir
    theme/Colors.qml Theme.qml Metrics.qml
    components/ shared controls
    pages/ HomePage ModelWorkspace PresetLibraryPage AccessKeysPage UsagePage BillingPage AuthPage
    workspace/ realtime, batch, API and about panels
    models/ static local registry/content
  src/
    main.cpp
    core/ application state, authentication, settings, secure storage, device identity, camera, platform integration
    services/ ApiClient DecartLiveKitSession DecartCppDriver RealtimeSignaling BalanceWebSocketClient
    models/ registry, presets, usage, payments
  resources/ local fonts, images, video, icons, resources.qrc
  tests/ Qt Test + QML Test + loopback API
  docs/ analysis, architecture, API mapping, parity, verification
  packaging/ desktop/mobile metadata and deployment scripts
```

Every QML file is registered both in `qt_add_qml_module(QML_FILES)` and source `qml/qmldir`. Singletons have `pragma Singleton`, `QT_QML_SINGLETON_TYPE TRUE`, and `singleton` qmldir entries. C++ sources and headers are listed explicitly. The module URI is `OmegaMorph`, the binary `OmegaMorph`, and QML imports are versionless.

## State boundaries

- `AppController`: route, authentication gate, sidebar/header state, dialog coordinator, maintenance and update state. No network parsing.
- `ApiClient`: only class that constructs REST requests. Typed methods return signals with operation id and normalized `ApiResult`. Response generation ids reject stale responses.
- `AuthSession`: secure credential lifecycle, registration/login/reset/refresh/logout, single-flight refresh, account state. QML sees a `ready` flag and non-secret profile, never raw tokens.
- `AppController` plus `qml/pages/PageRouter.qml`: route selection and history, deep-link validation, selected model/version/surface.
- `PresetModel`: built-ins, user characters, folders/version metadata, filtering and selected preset. No QML JavaScript datastore.
- `SessionController`: session state machine, model/tier/prompt/reference state, start/stop/reconnect, idle watchdog, and billing telemetry.
- `RealtimeSignaling`: thin adapter over `DecartLiveKitSession`; the official Decart/LiveKit SDK owns control-channel framing, room negotiation, track publication, and subscription. No raw SDP/ICE protocol exists in this target.
- `BalanceWebSocketClient`: authenticated `/api/v1/ws` balance/configuration channel with hello validation, live balance updates, ping/pong, reconnect and forced-disconnect handling. It is separate from the Decart control channel and carries no media.
- `MediaController`: camera/upload/example sources, the shared LiveKit session, independent sinks, stats, permissions, capture lifecycle, and the native recording writer/output lifecycle. It never creates a second transport or deletes the externally owned session.
- `BillingModel`: balance, packages, orders, ledger aggregation, payment state machine.
- `UsageModel`: filterable day/week/month/model/key aggregation and chart model.
- `PresetModel` plus `PresetSyncController`: server character reconciliation plus local version/folder/thumbnail metadata with atomic persistence.

## Ownership and threading

Application services are allocated with `std::unique_ptr` and parented to the application or engine in a defined order: settings/secure storage → API/auth → models/media → QML registration → engine load. QML receives singleton instances only after every signal is connected. QObject cross-thread references use `QPointer`; native resource handles use RAII; network replies use `deleteLater`; no detached lambda captures of `this` without a context connection.

All GUI objects stay on the GUI thread. Decart/LiveKit owns its native worker and room transport; a separate capture thread keeps paced camera publication running while prompt or image calls block. Camera-to-LiveKit uses one bounded latest-wins mailbox; stale frames are dropped, not queued. RGBA conversion and frame publication are off the GUI thread. Each `VideoOutput` owns its sink; stage and PiP never share one sink. Async jobs carry monotonically increasing generation ids and cancellation. Shutdown order is UI stop → LiveKit disconnect → camera/source stop → recorder close → capture/worker join → API cancel → engine destruction.

## Network and secret security

The configured Rust API origin, backend-issued LiveKit room endpoints, and explicitly approved payment/update URLs are the only remote endpoints. TLS is required outside loopback. Request and frame sizes are capped; URL schemes, credentials, redirects, host suffixes, and paths are validated. Session-start returns a single-use Decart control credential and expiry; the separate LiveKit room URL/token arrives later inside the SDK. Neither credential is the user JWT or persisted. Decart SDK 0.3.3 places the one-time control `api_key` in its WebSocket query because it lacks a header hook; user JWTs, refresh tokens, permanent engine keys, and plaintext license keys are never placed in query strings. Access logging must be path-only. `SecureStore` uses OS credential stores where available and an authenticated encrypted per-install vault elsewhere with restrictive permissions. License keys are write-only to the UI after entry and masked in tables. No user tokens, admin secrets, engine keys, or permanent upstream keys enter QML, logs, test artifacts, resources, or version control.

## Performance rules

No per-frame allocations in hot paths, no unbounded timers/models, no synchronous network or disk work on GUI, no repeated full-image conversions unless a consumer is active. Lazy model creation and media playback pause offscreen. Image decode dimensions are bounded, and API JSON response sizes/depths are capped. Arbitrary image downloads are not represented as bounded API payloads. Built-in media is loaded on demand, not preloaded as a 60 MB memory block. Static presets and models use implicit sharing and const references.

Project motion restrictions apply: no `Behavior`, `*Animation`, `Transition`, or `*Animator` QML elements. State changes are instant bindings. Actual media playback and data-driven progress are allowed. No gradients, glows, shadows, blur, or backdrop effects are added; source layout, colors, borders, radii, typography, and spacing remain the visual reference.

## Verification gates

Every stage ends with all available relevant checks green:

1. CMake configure and full build with warnings treated as errors for new code.
2. `ctest --output-on-failure`: core, models, API contracts, state machines, persistence, security and migration tests.
3. `OmegaMorph --verify-qml`: headless instantiate every route/dialog/control and fail on QML runtime errors.
4. `OmegaMorph --shot <dir>`: fixed desktop/tablet/mobile screenshot matrix, plus narrow and safe-area states.
5. `qmllint` and translation catalog sync with `lupdate qml src -ts i18n/omegamorph_en.ts -no-obsolete`.
6. Loopback auth/payment/session/API/websocket contracts, including 401 refresh, malformed responses, timeout, stale response, disconnect and cleanup.
7. ASan/UBSan/LSan and separate ThreadSanitizer runs where supported, static analysis, repeated start/stop leak checks, and external-reference grep.
8. Packaging validation for every configured target; untested platforms are reported explicitly rather than claimed verified.

## Seven-stage execution plan

Each repeat stage uses exactly 16 agents: 8 `moonshotai/kimi-k3.1-pro`, 2 `mistralai/mistral-large-4-1t-a52b`, 2 `stepfun-ai/step-5-preview`, 2 `z-ai/glm-5.3-flash`, and 2 `minimaxai/minimax-m3.1-flash`, distributed 4 agents per NVIDIA provider. Heavy architecture, services, RTC, integration, and debugging use Kimi. Write scopes do not overlap.

1. Foundation: CMake/env/presets, application state, API/auth primitives, settings/secure store, model registry, resource manifest, base QML and tests.
2. Design system: tokens/icons/fonts/media, shared controls, sidebar/header, navigation, localization and responsive shells.
3. Feature screens: home, realtime workspace, batch/API/about, preset studio, access keys, usage, billing, account/contact/disclosures.
4. Services: full REST/auth/billing/usage/preset mapping, realtime signaling/RTC, recording, persistence and error paths.
5. Platforms: Android/iOS/Windows/macOS/Linux/OpenBSD adapters, accessibility, secure storage, safe areas, deployment and packaging.
6. Verification: loopback integration, QML/runtime/visual tests, failure injection, performance, memory and concurrency coverage.
7. Production: complete parity audit, sanitizers, leak/reconnect stress, localization, reference removal, packaging and final evidence.
