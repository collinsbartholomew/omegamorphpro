# Frontend API contract map

All REST account and product access goes through `ApiClient`. The client sends `X-Frontend-Id` and `X-Client-Product` with the configured secondary-slot wire id (default `secondary`), `X-Device-Id`, `X-App-Version`, JSON content type where relevant, and `Authorization: Bearer <access-token>`. Realtime control and media use the official Decart/LiveKit native SDK with backend-issued endpoints and short-lived credentials. The configured Rust API origin is the only application-configured remote origin; a session additionally connects to its backend-issued LiveKit room. REST prefix: `/api/v1`. No original web host, direct upstream key, analytics endpoint, or permanent engine credential is shipped.

## Bootstrap and configuration

| Frontend operation | Rust route | Notes |
|---|---|---|
| Load startup contract | `GET /bootstrap` | Product metadata, endpoints, credits, providers, features, model list, maintenance and revision |
| Health/reachability | `GET /health` | No auth required |
| Platform settings | `GET /settings/platform-settings` | Maintenance, support email, minimum app version |
| Payment settings | `GET /settings/payment-gateway`, `GET /settings/crypto` | Provider and currency/coin availability |
| Streaming availability | `GET /settings/streaming-availability` | Disable session CTAs with operator reason |
| Engine readiness | `GET /settings/engine-key` | Boolean proxy readiness only, never a raw key |
| Dashboard notification | `GET /settings/dashboard-notification` | Optional operator notice |
| Update check | `POST /update/check` | Client version/platform; artifact URL/digest only from trusted host |
| Realtime control credential | Issued by `POST /streaming/session-start` | Single-use Decart control credential and expiry remain in C++; the separate LiveKit room URL/token arrives later inside the SDK and is never exposed to QML |
| Plans | `GET /settings/plans`, `GET /settings/activation-plans` | Credit and activation plan cards |

## Authentication and account

| Operation | Route and body |
|---|---|
| Register | `POST /auth/register` `{email,password,display_name,accepted_terms:true,device_id,referral_code?}`; 201 + tokens/user |
| Sign in | `POST /auth/login` `{email,password,device_id}` |
| Restore/rotate | `POST /auth/refresh` `{refresh_token}`; single-flight, atomic replacement of stored pair |
| Current user | `GET /auth/me` |
| Password reset request | `POST /auth/password-reset-request` `{email}` |
| Password reset complete | `POST /auth/password-reset` `{token,password,email?}` |
| Logout current device | `POST /auth/logout` `{refresh_token}`; local credentials are always cleared even if network fails |
| Logout all devices | `POST /auth/logout_all` with access token |
| Export/delete account | `POST /auth/export`, `POST /auth/delete_account` with required confirmation data |
| Live balance | `BalanceWebSocketClient` connects to WS `/ws?product=<secondary-id>&frontend_id=<secondary-id>` with bearer header; handles hello, balance_update, config_update, force_disconnect, JSON/protocol ping/pong, reconnect and bearer rotation |

Secondary bootstrap advertises password auth and license keys, not OTP or Google OAuth. Registration requires explicit terms acceptance and an 8–72 byte password. Access tokens are short-lived; refresh tokens are rotated and stored only through `SecureStore`. User access/refresh tokens, permanent engine credentials, and plaintext license keys never appear in QML properties, logs, URLs, screenshots, or test fixtures. Decart SDK 0.3.3 has one narrow exception: its single-use realtime control `api_key` is carried in the SDK-generated WebSocket query, never in REST URLs, QML, persistent storage, or application logs.

## Access/license keys

| Operation | Route |
|---|---|
| Current license reconciliation | `POST /keys/status` `{key?,device_id}` (preferred to query-string form) |
| License lookup | `POST /keys/lookup` `{key?,device_id?}` |
| Activate/bind license | `POST /keys/validate` `{key,device_id}`; returns plan, expiry and current credits |
| Development-only issue | `POST /keys/dev-issue` is not a production UI capability and must never embed an admin secret |

The generic source API-key list/create/edit/delete API has no Rust equivalent. The page is therefore an honest license-management view: current plan, masked local key when supplied by the user, activation/expiry/device state, activate/revalidate actions, and credit data. Generic delete, quota editing, management keys, and revocation controls are not enabled. No invented local revocation is presented as a server change.

## Credits, plans, and billing

| Operation | Route |
|---|---|
| Balance | `GET /credits/balance`; fields `credit_balance`, `bonus_balance`, `total`, `credits`, `plan` |
| Usage/history | `GET /credits/ledger`; latest 50 entries with delta, balance_after, kind, ref_id, note, created_at |
| Packages | `GET /payments/packages`; packages and providers are never hardcoded |
| Create order | `POST /payments/orders` `{package_key,provider,currency?,pay_currency?,device_id}` |
| Verify order | `POST /payments/orders/verify` `{order_id,reference?}` |
| Poll order | `GET /payments/orders/{id}`; pending/provisioned, authorization/crypto fields, optional balance |
| Cancel pending | `POST /payments/orders/cancel` `{order_id}` |
| Refund | `POST /payments/orders/refund` is admin-gated and not exposed as self-service UI |
| Plan purchase | `/credits/purchase`, `/credits/purchase-flutterwave`, `/credits/pay-crypto` with plan/provider fields |
| Activation/starter/upgrade | `/activation/*`, `/starter-pack/*`, `/upgrade/*`, `/renew` only when the relevant plan flow is enabled |

Checkout opens the provider authorization URL in the system browser and polls order status with bounded single-flight backoff. Native returns accept the backend `{product}://payments/return?reference=<reference>&order_id=<id>` form and legacy `omegamorph://payment/{orderId}` links after strict scheme, host, path, query, identifier, and reference validation. A known `creating` order never exposes server cancellation; cancellation remains available only for the backend-supported pending/return states. No card data is collected. Automatic top-up, Stripe-specific portal/receipts, hosted invoices, and self-serve refunds are not emulated. Transaction history is derived from the credit ledger and pending orders known to the client; unsupported receipt/portal controls are omitted or explicitly disabled with an explanation.

Usage aggregation is local: negative deltas are consumed credits; positive deltas are purchases/bonuses; timestamps determine day/week/month buckets. Model and key filters are shown only if `note`/`ref_id` contains verifiable attribution. No synthetic model usage is generated.

## Realtime sessions

| Step | Contract |
|---|---|
| Declare intent or rotate credential | `POST /streaming/session-start` `{model,character_id,tier,session_id?}`; returns `session_id`, `realtime_base_url`, single-use `api_key`, expiry, balance and credits/sec. Reconnect supplies the existing `session_id` and does not create another intent |
| Connect control channel | Official Decart SDK appends `/v1/stream` to the validated backend-issued `realtime_base_url`; the SDK-specific route is `/realtime/v1/stream`. SDK 0.3.3 places the single-use `api_key` in this WebSocket query because it has no header hook; it is never the user JWT and is not reused |
| Join LiveKit room | SDK sends `livekit_join`, receives `livekit_room_info`, then uses the separate room URL/token for native track publication and subscription. No raw SDP or trickle-ICE JSON is implemented by OmegaMorph |
| Prompt | SDK prompt update with prompt enhancement; 3500-char client cap after the room is connected |
| Reference | SDK image update with raw base64, a 6 MiB encoded-payload cap, prompt/enhancement options, and clear-image support |
| Telemetry | LiveKit room session id, generation start/tick/end, queue position, prompt/image acknowledgments, and structured errors |
| End | Disconnect the unified Decart/LiveKit session, stop media/recordings, then `POST /streaming/end` `{session_id,reason}`; idempotent cleanup |

Fast/HD is presented as an HD billing tier, not as an undocumented upstream speed flag. The server binds entitlement and rate. Model ids come from bootstrap and registry intersection, never arbitrary text. Batch job submission is not routed through realtime: the Batch tab remains a complete editor with a clear disabled reason until a supported backend contract exists.

`DecartLiveKitSession` owns one native control and media lifecycle; `RealtimeSignaling` is only a thin compatibility adapter. LiveKit owns room negotiation, so OmegaMorph never emits raw SDP offers or trickle ICE. The send path uses a bounded latest-wins frame queue and a dedicated capture thread; remote RGBA frames are deep-copied before binding independent stage/PiP sinks. Session, capture, camera, and recording teardown is idempotent and stale-generation callbacks are suppressed.

## Presets and characters

| Operation | Route |
|---|---|
| List server characters | `GET /characters/mine` |
| Create | `POST /characters/mine` `{name,prompt,image_url?}`; prompt required, server truncates at 4000 chars (`backend/src/routes/user_characters.rs:85`) |
| Read | `GET /characters/mine/{id}` |
| Update | `PUT /characters/mine/{id}` with changed name/prompt/favorite/image_url |
| Delete | `DELETE /characters/mine/{id}` |

Built-in text-only style names map to Restyle `prompt`. Character/garment references map to Lucy/Try-On `image` with a short prompt. Server image URLs must be HTTPS or loopback HTTP. Local images are sent directly as bounded base64 over realtime and are not uploaded to an invented blob endpoint. Folders, versions, publishing state, generated thumbnails, and UI-only notes use versioned local storage with atomic writes. Server characters and local metadata reconcile by stable id without duplicating or deleting user data silently.

## Support, downloads, and referrals

| Operation | Route |
|---|---|
| Contact/support | `POST /support/tickets` `{subject,message}`; sender email comes from authenticated user |
| Downloads | `GET /downloads/list` |
| Referral code | `GET /referral/my-code`, `POST /referral/attach` |
| Backgrounds | `GET /streaming/background-presets`, `POST /streaming/background-select` |
| Recording bookkeeping if enabled | `/recording/start`, `/recording/stop`, `/recording/finalize`, `GET /recordings/directory` |

Documentation and contact open native pages/dialogs. External links are restricted to backend-issued payment/update/download URLs after scheme/host validation. All example media and documentation text needed for ordinary use is local.

This map covers the typed operations exposed by `ApiClient`; it does not claim that every optional operation has a production UI caller. Currently callerless typed operations include payment-gateway/crypto settings, engine readiness, dashboard notification, plan/content catalogs, character-by-id read, downloads, referrals, background selection, recording bookkeeping, and ping. They remain unused until their product flow is enabled. Production recording currently has native frame fanout and lifecycle coverage but no production video writer or server-bookkeeping claim.

## Error and transport policy

- Parse content type and JSON shape defensively with size caps; reject non-object success payloads except documented array routes.
- Treat 401 as one refresh-and-retry operation per request; never loop refresh attempts.
- Preserve server `error`, `message`, HTTP status and a local operation id; map stable codes to translatable messages.
- Timeouts, cancellation and stale-response generation ids prevent old requests overwriting newer state.
- Plaintext HTTP/WS is allowed only for loopback development; remote transport requires HTTPS/WSS. User access/refresh tokens are never accepted in query strings.
- No user JWT, refresh token, permanent engine credential, or plaintext license key is placed in logs, query strings, QML, telemetry, or exception text. The only query credential is Decart SDK 0.3.3's short-lived single-use realtime control `api_key`; intermediaries must use path-only access logs and never record that query. No analytics are implemented.
