# LiveMorph Backend

Rust/Actix-web API for authentication, MongoDB-backed accounts and credit ledgers, payments, catalog data, and Decart realtime control. The current desktop transport uses the Decart C++ SDK with LiveKit; the backend issues session credentials and proxies the Decart control WebSocket.

**Toolchain:** Rust 1.88, pinned in `rust-toolchain.toml` and matched by `rust-version = "1.88"` in `Cargo.toml`. See [the deployment guide](../docs/DEPLOYMENT.md) for container and deployment configuration.

## Credits and provider usage

```text
User purchases a credit pack
        │
        ▼
Backend creates and later verifies/settles the payment order
        │
        ▼
Credits are provisioned to the user's MongoDB ledger
        │
        ▼
User starts a Decart/LiveKit morph session
        │
        ▼
Each upstream generation_tick debits credits for newly billed seconds
        │
        ▼
Insufficient credits or a confirmed platform-budget failure ends the session
```

- User-facing credits are represented by the account's `credit_balance` and `bonus_balance`; ledger entries record changes.
- `DECART_API_KEY` remains server-side and funds the platform's Decart account. The desktop receives a short-lived session-start handshake credential, not this platform key.
- Payment and Decart budget settings are described in `.env.example` and `docs/ECONOMICS.md`.
- Authentication supports email OTP, passwords, JWT access/refresh tokens, and optional Google OAuth. There is no Supabase/Auth0 dependency.

## Quick start

Run these commands from `backend/` with MongoDB available:

```bash
cp .env.example .env
# Required: MONGODB_URI, JWT_SECRET, DECART_API_KEY
# Optional payment/provider settings are documented in .env.example.

# Build and validate configuration without connecting to MongoDB.
bash scripts/check-config.sh release

# Run the release binary. The example HOST/PORT are 127.0.0.1:3874.
./run.sh release
```

To select a named environment file for both preflight and runtime:

```bash
ENV_FILE=.env.production bash scripts/check-config.sh release
LIVEMORPH_ENV_FILE=.env.production ./run.sh release
```

The crate and binary are named `livemorph-backend`. `run.sh` performs a locked build only when the selected binary is absent; `check-config.sh` always builds the selected profile before invoking `--check-config`.

## Payment API

| Method | Path | Authentication | Purpose |
|--------|------|----------------|---------|
| GET | `/api/v1/payments/packages` | Not required by the handler | List Spark/Creator/Studio/Stage packs (`basic`/`starter`/`mid`/`pro`) and enabled providers |
| POST | `/api/v1/payments/orders` | JWT | Create an order for Paystack, NOWPayments, Flutterwave, or the development-only manual provider |
| POST | `/api/v1/payments/orders/verify` | JWT | Verify/settle an order and provision credits when paid |
| GET | `/api/v1/payments/orders/{id}` | JWT | Read order status |
| POST | `/api/v1/payments/orders/cancel` | JWT | Cancel an eligible order |
| POST | `/api/v1/payments/webhook/paystack` | Provider signature | Paystack webhook |
| POST | `/api/v1/payments/webhook/nowpayments` | Provider signature | NOWPayments IPN webhook |

For a Paystack desktop checkout, the client posts `package_key` and `provider`, opens the returned `authorization_url` with `Backend.openExternal`, and can poll order status or call the verify endpoint. NOWPayments and Flutterwave use the same order surface with their provider-specific responses. `provider: "manual"` is available only when manual payments are enabled for local development and is rejected by production configuration validation.

## Decart/LiveKit realtime flow

1. The authenticated desktop calls `POST /api/v1/streaming/session-start` with the requested model, character, and tier. The response contains `session_id`, `realtime_base_url`, and a short-lived, single-use `api_key` handshake credential. That `api_key` is **not** the user's JWT or the platform `DECART_API_KEY`.
2. `DecartLiveKitSession` passes the realtime base URL and credential to `DecartCppDriver`. The Decart SDK's control connection reaches the backend's `/api/v1/realtime/v1/stream` WebSocket endpoint and supplies the credential using `Sec-WebSocket-Protocol`. Development mode also accepts the legacy `api_key` query form; production mode rejects it.
3. The backend consumes the session credential once, applies model/tier/credit/session checks, and proxies Decart control messages to `DECART_SIGNALING_URL`. This includes the LiveKit join/room-info flow, prompts/images, and generation events. The older `/api/v1/realtime` JWT WebSocket path remains in the proxy for legacy signaling clients; it is not the path wired into the current LiveMorph desktop session.
4. The native Decart/LiveKit SDK owns LiveKit room negotiation and video publication/subscription. The Rust process proxies control messages, not LiveKit media frames, and GStreamer is not the desktop morph transport.
5. Upstream `generation_tick` events drive server-side credit and platform-budget accounting. `POST /api/v1/streaming/end` and proxy teardown close the corresponding session state.

`GET /api/v1/ws` is the separate balance-update WebSocket, not the morph control or media endpoint.

## Configuration and manual checks

The main server, database, authentication, realtime, payment, and operator settings are documented in `.env.example`. Configuration is loaded through the environment/dotenv flow; keep secrets out of the desktop application.

The shipped `CREDITS_PER_SECOND=6.0` example is sustainable for every catalog entry with `DECART_USD_PER_SECOND=0.02`, `PLATFORM_MARGIN_RATIO=0.35`, and `USD_NGN_RATE=1600`. Production startup rejects any configuration that sells more seconds than a pack funds; development only warns. See [`docs/ECONOMICS.md`](docs/ECONOMICS.md) for the exact formula, fixed-NGN revenue handling, and the production fail-closed behavior.

Available manual entry points include:

```bash
cargo check
cargo test
bash tests/integration_tests.sh       # requires a running backend and mutates its test database
bash scripts/endpoint_smoke.sh       # requires a running backend
```

No build, test, live-provider, or deployment result is asserted by this document.
