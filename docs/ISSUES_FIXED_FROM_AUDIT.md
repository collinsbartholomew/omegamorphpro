# Historical audit closure notes

The dated sections below record the 2026-08-27 and 2026-08-29 audit work; they are not a current test report or a release assessment. The current LiveMorph morph path is `DecartLiveKitSession` + `DecartCppDriver` (Decart C++ SDK/LiveKit), using a short-lived session-start handshake credential. It does not use Qt WebEngine or GStreamer `webrtcbin` for morph media. `apps/livemorph/` and `apps/omegamorph/` are the current desktop app paths.

## Closed in the 2026-08-27 audit pass

### Backend
| ID | Fix |
|----|-----|
| B1 | Single `debit_decart_budget` per charge tick |
| B2 | NOWPayments IPN HMAC (`NOWPAYMENTS_IPN_SECRET` / `x-nowpayments-sig`) |
| B3 | OAuth tickets: user_id only; JWT on exchange |
| B5 | OTP failed attempts use `$inc` (atomic) |
| B6/B8 | `le_credits_add` always needs admin secret; positive capped amount |
| B7 | `keys/lookup` requires auth; returns only found/active |
| B11 | `/auth/export` returns real ledger + sessions (capped) |
| B10 | Paystack HMAC already constant-time fold compare |
| B12 | Password reset uses the product-specific user and reset-token stores for LiveMorph and Secondary |

### LiveMorph
| ID | Fix |
|----|-----|
| F1 | Legacy JWT WebSocket connections prefer `Authorization: Bearer`; current Decart/LiveKit session setup instead uses the single-use session-start credential, carried in `Sec-WebSocket-Protocol` (query credentials are rejected in production mode) |
| F2 | Linux SecureStore now writes `v5` AES-256-GCM blobs using a stretched key from a per-install 0600 key file; legacy `v3`/`v4` blobs remain readable |
| F3 | Non-loopback API URLs upgraded to `https://` |
| F4 | Camera frames marshalled via `Qt::QueuedConnection` |
| F5/F14 | Version 1.8.0 aligned |
| F7 | `Camera.currentDeviceName` instead of missing `deviceLabel` |
| F8 | `overlayTopPad` / `overlayBottomPad` defined on StageFrame |
| F9 | OTP length driven by `Auth.otpCodeLength` |

### Secondary
| ID | Fix |
|----|-----|
| L1 | ApiClient members declared |
| L2 | Historical WebSocketClient connect issue; current OmegaMorph realtime control is adapted through `RealtimeSignaling` to `DecartLiveKitSession` |
| L4 | Balance REST/WS authentication uses Bearer tokens where applicable; current Decart/LiveKit control uses the separate session-start handshake credential |
| L5 | Theme properties filled |
| L6 | `payFlutterwaveEnabled` / `payCryptoEnabled` Q_PROPERTY |
| L7 | `reachable` + `ping()` |
| L8 | `Mjpeg` context alias → Stream |
| L9 | Tour ends at step 5 (not 13) |
| L10 | Current prompt flow calls `RealtimeSignaling`/`DecartLiveKitSession::sendPrompt`; the old `DecartSignalingClient` name is not the current transport |
| L17 | SecureStore in CMake + synced implementation |

### Docker / repository automation
| ID | Fix |
|----|-----|
| D1 | `.gitignore` blocks `.env` |
| D2 | Mongo bound to 127.0.0.1 |
| D3 | No root CI workflow exists (`.github/workflows/` is absent); run `cargo test` manually from `backend/` |
| D6 | Dockerfile no longer swallows `cargo build` errors |

## Remaining (explicitly deferred)
| Item | Reason |
|------|--------|
| Linux libsecret/keyring integration | Not present in the current LiveMorph build; Linux uses the OpenSSL-backed `v5` file vault rather than a desktop keyring |
| Live-provider and clean-target E2E evidence | Unit, loopback, integration, and packaging checks exist, but this note does not assert a live Decart session or a clean-machine package result |
| Docker base image digest pins | Operator policy / registry-specific |
| `cargo fmt` full tree | Non-functional; run locally before PR |


## Second-pass audit (2026-08-29)

| Priority | Fix |
|----------|-----|
| Credit double-spend | Atomic `$expr` + `$inc` on `/credits/burn`, `/credits/adjust`, `le_credits_burn` |
| Admin secret timing | `constant_time_eq` for admin secret |
| is_active | OTP, Google OAuth, secondary login |
| JWT in balance WS | LiveMorph AuthManager uses Bearer header |
| secondary tokens in QSettings | Session/access key via SecureStore + migrate |
| OAuth ticket JWT at rest | Re-applied user_id-only tickets |
| Checkout createQmlObject | URL scheme gate; offTheRecord; no remote local access |
| secondary HTTPS | Non-loopback forced to https |
| openExternal | http/https/mailto only |
| le_credits_add | `$inc` + ledger audit entry |
