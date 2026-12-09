# Streaming, realtime proxy and session-slot specification

Status: **accepted after owner spot-verification** (the `answer` omission, admission predicate, I/W row split and billing watermark formula were re-read directly against `backend/src`).

Scope: `routes/{streaming,realtime,webrtc,stream,recording}.rs`, `services/streaming.rs`, `realtime/{proxy,balance_ws,mod}.rs`, plus the shared `config.rs`/`error.rs`/`product.rs`/`auth/*`/`db/mod.rs`/`services/billing.rs` surface they depend on.

Audience: implementers of `backend-ts/`.

Reimplementation contract for the Rust backend surfaces that implement session lifecycle, admission, the Decart signaling proxy, and the balance socket. Every claim below cites `file.rs:line` in `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/backend/src/`. A TypeScript port must reproduce the Mongo predicates, update pipelines, ordering, and wire strings byte-for-byte; the Rust sources are the normative definition.

## 1. Files and line counts in scope

| File | Lines | Role |
|---|---|---|
| `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/backend/src/routes/streaming.rs` | 1320 | REST intent lifecycle, slot claim/commit/release, stop barriers, reapers, reconcilers, background selections |
| `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/backend/src/services/streaming.rs` | 45 | Operator kill switch + availability reason |
| `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/backend/src/realtime/proxy.rs` | 3292 | WebSocket handshake, gates, upstream dial, signaling relay, billing, teardown, `ProxyTasks` |
| `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/backend/src/realtime/balance_ws.rs` | 250 | Balance push socket at `/api/v1/ws` |
| `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/backend/src/realtime/mod.rs` | 12 | Module exports |
| `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/backend/src/routes/realtime.rs` | 10 | Route registration for `/realtime`, `/realtime/v1/stream`, `/ws` |
| `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/backend/src/routes/webrtc.rs` | 39 | `GET /webrtc/ice-servers` |
| `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/backend/src/routes/stream.rs` | 90 | Local MJPEG / virtual-camera intent endpoints |
| `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/backend/src/routes/recording.rs` | 81 | Recording intent + directory endpoints |
| **Total** | **5139** | |

Exports from `realtime/mod.rs:7-12`:

```rust
mod proxy;
pub use proxy::{claim_livekit_handshake, note_upstream_generation, realtime_ws, ProxyTasks}; // :9
mod balance_ws;
pub use balance_ws::balance_ws; // :11
```

All routes are mounted once under `web::scope("/api/v1")` (`main.rs:491`), registration order at `main.rs:497`, `main.rs:501-502`, `main.rs:504`, `main.rs:507`. `ProxyTasks` is installed as app data at `main.rs:300` and `main.rs:547`.

Read the following as normative dependencies (not in line-count scope but required for behaviour): `src/config.rs`, `src/error.rs`, `src/product.rs`, `src/auth/jwt.rs`, `src/auth/middleware.rs`, `src/auth/ratelimit.rs`, `src/db/mod.rs`, `src/models/user.rs`, `src/models/session.rs`, `src/main.rs`, `src/lib.rs:24` (`INSTANCE_ID`), `src/services/billing.rs:2113` (`debit_decart_budget`), `src/routes/auth.rs:1375` (`hash_token`).

## 2. Session rows: the two shapes (I and W)

One logical session produces up to two Mongo documents in the **same product collection** (`morph_sessions` for LiveMorph, `sessions` for Secondary — `db/mod.rs:115-116`, `db/mod.rs:73-75`).

### 2.1 The intent row `I`

Created only by `POST /api/v1/streaming/session-start` (`streaming.rs:1034-1048`):

```rust
doc! {
    "_id": &sid,
    "user_id": &auth.user_id,
    "model": &model,
    "character_id": character_id,
    "tier": &tier,
    "status": "live",
    "product": product_id.as_str(),
    "instance_id": crate::INSTANCE_ID.as_str(),
    "handshake_token_hash": &handshake_token_hash,
    "handshake_expires_at": bson::DateTime::from_chrono(handshake_expires_at),
    "started_at": Utc::now(),
    "last_activity_at": bson::DateTime::from_chrono(Utc::now()),
    "credits_burned": 0.0,
}
```

Invariants of `I`:
- `status` is `"live"` and never anything else while the intent is usable (`streaming.rs:1040`).
- It **never owns a slot**: it has no `slot_claimed`, no `tier_multiplier`, no `intent_id`, and `admission` counting explicitly excludes `"live"` (`proxy.rs:690-694`).
- `_id` is the client-visible session id returned as `session_id` (`streaming.rs:1097`).
- `handshake_token_hash` is the HMAC-SHA256 of the plaintext token (`streaming.rs:1016`, `routes/auth.rs:1375-1385`); the plaintext is returned once as `api_key` (`streaming.rs:1101`) and never stored.
- `handshake_expires_at` = now + 300 s (`streaming.rs:1017`).
- `credits_burned: 0.0` is initialized and never written by this surface again (`streaming.rs:1047`).

Reconnect/re-key variant (`streaming.rs:1049-1074`): when the body carries `session_id`, no insert happens. Instead:

```rust
filter = doc! { "_id": &sid, "user_id": &auth.user_id, "status": "live",
                "model": &model, "tier": &tier };                    // :1050-1056
update  = doc! { "$set": { "handshake_token_hash": …,
                           "handshake_expires_at": …,
                           "last_activity_at": … },
                 "$unset": { "handshake_consumed_at": true } };       // :1057-1064
```

`matched_count == 0` → `400 bad_request` / `"unknown or mismatched session intent"` (`streaming.rs:1072-1074`). So a re-key requires the same `_id`, `user_id`, `status: "live"`, `model`, and `tier`, and always un-consumes the credential.

### 2.2 The WebSocket row `W`

Created only by `realtime_ws` on a valid upgrade (`proxy.rs:697-719`):

```rust
doc! {
    "_id": &session_id,                          // fresh uuid, never the intent id
    "user_id": &claims.sub,
    "model": &model,
    "intent_id": intent_session_id.clone(),      // Option<String>: None for legacy clients
    "decart_session_id": None::<String>,
    "status": "connecting",
    "slot_claimed": false,
    "started_at": Utc::now(),
    "last_activity_at": bson::DateTime::from_chrono(Utc::now()),
    "ended_at": None::<bson::DateTime>,
    "generation_seconds": 0.0_f64,
    "credits_charged": 0.0_f64,
    "end_reason": None::<String>,
    "prompt": None::<String>,
    "character_id": None::<String>,
    "tier": tier,
    "tier_multiplier": tier_multiplier,
    "product": product.as_str(),
    "instance_id": crate::INSTANCE_ID.as_str(),
}
```

Invariants of `W`:
- `_id` is a fresh `new_id()` (`proxy.rs:695`); `intent_id` links back to `I` (`proxy.rs:701`).
- `slot_claimed` starts `false` and becomes `true` only via `commit_connecting_slot` (`streaming.rs:173-185`).
- `status` state machine: `connecting` → `generating` → `ended`. `note_upstream_generation` is the only promoter and only from `{connecting, generating}` (`proxy.rs:1144-1152`).
- Fields written later by the proxy: `decart_session_id`, `generation_seconds`, `billed_watermark`, `credits_charged`, `billing_tail_error`, `stop_pending`, `stop_pending_at`, `stopped_at`, `ended_at`, `end_reason`, `last_activity_at`.
- Legacy rows predate `slot_claimed`; absence is treated as **claimed** (`=true`) on release (`proxy.rs:2430`) but as **not-yet-claimed** in slot aggregation via `{$ne: ["$slot_claimed", false]}` (`streaming.rs:890`), which is equivalent.

### 2.3 Table of fields by row type

| Field | `I` | `W` | Written by |
|---|---|---|---|
| `_id` | client session id | proxy uuid | `streaming.rs:1035`, `proxy.rs:698` |
| `status` | `live` | `connecting`/`generating`/`ended` | `streaming.rs:1040`, `proxy.rs:703` |
| `slot_claimed` | absent | `false`→`true` | `proxy.rs:706`, `streaming.rs:181` |
| `intent_id` | absent | intent id or null | `proxy.rs:701` |
| `handshake_token_hash` | set | absent | `streaming.rs:1043` |
| `handshake_expires_at` | set | absent | `streaming.rs:1044` |
| `handshake_consumed_at` | set on claim, unset on re-key | absent | `proxy.rs:345`, `streaming.rs:1063` |
| `tier` / `tier_multiplier` | `tier` only | both | `streaming.rs:1039`, `proxy.rs:715-716` |
| `decart_session_id` | absent | set on `session_id` event | `proxy.rs:1142` |
| `generation_seconds` / `billed_watermark` | absent | tick/final commit | `proxy.rs:1601-1604`, `1700-1703` |
| `credits_charged` | absent | `$inc` per charge | `proxy.rs:1605`, `1704` |
| `stop_pending` / `stop_pending_at` / `stopped_at` | absent | barrier | `streaming.rs:465-466`, `675-676` |
| `ended_at` / `end_reason` | absent | terminal | `streaming.rs:463-464`, `proxy.rs:2419-2423` |
| `last_activity_at` | set | set + touched | `streaming.rs:1046`, `streaming.rs:134/144` |
| `instance_id` | set | set | `streaming.rs:1042`, `proxy.rs:718` |

### 2.4 Activity touch

`touch_linked_session_activity` (`streaming.rs:115-148`) is the only heartbeat path. It writes the `W` row first:

```rust
filter = doc! { "_id": ws_session_id, "user_id": user_id,
                "status": { "$in": ["connecting", "generating"] } };   // :129-133
update = doc! { "$set": { "last_activity_at": now } };                 // :134
```

If `matched_count == 0` it returns immediately **without** touching `I` (`streaming.rs:137-139`). Otherwise, when `intent_id` is `Some`, it touches the intent:

```rust
filter = doc! { "_id": intent_id, "user_id": user_id, "status": "live" }; // :143
```

Consequence: an ended or reused intent id can never be resurrected by a stray touch (`streaming.rs:112-114`).

## 3. Admission: MAX_CONCURRENT_SESSIONS and slot claiming

### 3.1 Who claims

Only `realtime_ws` claims a slot, and only when `cfg.max_concurrent_sessions > 0` (`proxy.rs:733`). `session_start` deliberately does **not** claim (`streaming.rs:1007-1012`): the intent row would double-count against its own WS row.

### 3.2 The credit gate (pre-admission)

```rust
pub fn required_credits_to_start(cfg: &Config, tier: &str) -> f64 {          // streaming.rs:37
    let multiplier = if tier == "hd" { cfg.hd_credit_multiplier } else { 1.0 }; // :38
    cfg.min_credits_to_start.max(cfg.credits_per_second * multiplier)        // :39
}
pub fn admission_credits_sufficient(balance: f64, cfg: &Config, tier: &str) -> bool {
    balance >= required_credits_to_start(cfg, tier)                          // :43
}
```

So the threshold is `max(MIN_CREDITS_TO_START, CREDITS_PER_SECOND * tierMultiplier)` — one full billing second, floored at the operator minimum. Both REST (`streaming.rs:1031`) and WS (`proxy.rs:677-685`) call the same function; WS failure maps to `402` with `"insufficient credits for first billing tick"` (`proxy.rs:682-684`), REST failure maps to `AppError::InsufficientCredits` → `402 / insufficient_credits` (`streaming.rs:1032`, `error.rs:45`, `error.rs:59`).

### 3.3 The exact claim predicate

`claim_session_slot` (`streaming.rs:151-168`) — one conditional `$inc`:

```rust
filter = doc! {
    "_id": user_id,
    "$expr": { "$and": [
        { "$lt": [ { "$ifNull": ["$active_sessions", 0] }, max_concurrent ] },
        { "$eq": [ { "$size": { "$ifNull": ["$stopping_session_ids", []] } }, 0 ] },
    ] },
};
update = doc! { "$inc": { "active_sessions": 1, "session_claim_epoch": 1 } };
```

Two conditions, both required:
1. `active_sessions < max_concurrent` (`$ifNull` default `0`).
2. **The stopping-session gate**: `stopping_session_ids` must be **empty**. Any acknowledged-pending stop blocks every new admission for that user, regardless of the counter.

`session_claim_epoch` is incremented on every claim and exists purely as an ABA guard for the healer (`streaming.rs:850-853`).

### 3.4 Commit

`commit_connecting_slot` (`streaming.rs:173-185`):

```rust
filter = doc! { "_id": ws_session_id, "user_id": user_id, "status": "connecting" }; // :180
update = doc! { "$set": { "slot_claimed": true } };                                 // :181
```

Returns `matched_count > 0`. A REST end that won the race makes this match zero rows; the caller **must** roll back the counter increment (`proxy.rs:825-856`).

### 3.5 The full WS admission sequence, in order

1. Insert `W` row **before** claiming (`proxy.rs:720-728`). Rationale at `proxy.rs:720-723`: a concurrent connect's liveness probe must see the row.
2. `claim_session_slot` (`proxy.rs:738-747`).
3. If `matched_count == 0` (`proxy.rs:748`), probe for other slot-owning rows:
   ```rust
   doc! { "user_id": &claims.sub, "_id": { "$ne": &session_id },
          "status": { "$in": ["connecting", "generating"] } }            // :756-760
   ```
   - Probe error → the `W` row is set `{status:"ended", ended_at, end_reason:"probe_error"}` (`proxy.rs:766-771`) and the request is rejected `429 "maximum concurrent morph sessions reached"` (`proxy.rs:772-774`). Fail closed.
   - `live_rows == 0` → the counter is provably stale. Retry the **conditional** claim 5 times, backoff `50ms << attempt` for attempts 0..3, no sleep before the first retry (`proxy.rs:788-806`, sleep at `:803` with guard `if attempt < 4` at `:802`). Never `$set: 0` (rationale `proxy.rs:778-787`).
4. Still unclaimed → mark the row `{status:"ended", end_reason:"concurrent_limit"}` **without** a slot release (`proxy.rs:812-817`) and reject `429 "maximum concurrent morph sessions reached"` (`proxy.rs:818-820`).
5. Commit (`proxy.rs:825-830`). If not `Ok(true)`: roll the counter back with `$set: {active_sessions: {$max: [$subtract[$ifNull[active_sessions,0],1],0]}}` (`proxy.rs:836-843`), mark row `{status:"ended", end_reason:"claim_commit_failed"}` guarded by `status:"connecting"` (`proxy.rs:844-849`), then return `500 "internal error"` on a write error or `409 "session ended before realtime registration"` on a lost row (`proxy.rs:850-855`).
6. Only after that does the one-time credential get consumed (`proxy.rs:859-881`).

### 3.6 Release

`mark_session_ended` (`proxy.rs:2406-2486`) is the **only** release path during normal operation besides the reaper.

```rust
filter = doc! { "_id": session_id, "status": { "$in": ["connecting", "generating"] } }; // :2418
update = doc! { "$set": { "status": "ended", "ended_at": now, "end_reason": reason } }; // :2419-2423
```

- `Ok(Some(row))` and `row.slot_claimed` is absent-or-`true` → proceed to release. Explicitly `false` → return without decrementing (`proxy.rs:2430-2432`).
- `Ok(None)` (someone already ended it) → call `finish_pending_session_stop` to pay the acknowledgement this proxy owes, then return (`proxy.rs:2437-2452`).
- `Err(e)` → log and return; **the slot is not released** (`proxy.rs:2453-2459`).

Release itself, retried up to 3 times (`proxy.rs:2469-2485`):

```rust
doc! { "$set": { "active_sessions": { "$max": [
    { "$subtract": [{ "$ifNull": ["$active_sessions", 0] }, 1] }, 0 ] } } }
```

Sleep between attempts: `100ms << attempt` (`proxy.rs:2482`). Clamped at 0 so a double release cannot drive the counter negative.

## 4. Route by route contract

All paths are relative to the `/api/v1` scope (`main.rs:491`).

| Method | Path | Auth | Rate limit | Handler |
|---|---|---|---|---|
| POST | `/streaming/session-start` | `require_user` (`streaming.rs:988`) | `session-start` 10/60 per IP (`:999`) | `streaming.rs:980` |
| POST | `/streaming/end` | `require_user` (`streaming.rs:1122`) | none | `streaming.rs:1115` |
| GET | `/streaming/background-presets` | **none** (`streaming.rs:1208`) | none | `streaming.rs:1207` |
| POST | `/streaming/background-select` | `require_user` (`streaming.rs:1278`) | none | `streaming.rs:1271` |
| GET | `/realtime` | WS handshake (see §6) | `ws-realtime-ip` 40/60; `ws-realtime` 20/60 | `proxy.rs:462` |
| GET | `/realtime/v1/stream` | WS handshake, subprotocol/`?api_key=` path | same | `proxy.rs:462` via `routes/realtime.rs:9` |
| GET | `/ws` | WS handshake (see §9) | `ws-balance` 10/60; `ws-balance-ip` 30/60 | `balance_ws.rs:24` |
| GET | `/webrtc/ice-servers` | `require_user` (`webrtc.rs:17`) | none | `webrtc.rs:14-15` |
| POST | `/stream/start` | `require_user` (`stream.rs:22`) | none | `stream.rs:20` |
| POST | `/stream/stop` | `require_user` (`stream.rs:33`) | none | `stream.rs:31` |
| POST | `/stream/toggle` | `require_user` (`stream.rs:39`) | none | `stream.rs:37` |
| POST | `/stream/frame` | `require_user` (`stream.rs:51`) | none | `stream.rs:49` |
| GET | `/stream/status` | `require_user` (`stream.rs:57`) | none | `stream.rs:55` |
| GET | `/stream/url` | `require_user` (`stream.rs:63`) | none | `stream.rs:61` |
| POST | `/vc/start` | `require_user` (`stream.rs:72`) | none | `stream.rs:70` |
| POST | `/vc/stop` | `require_user` (`stream.rs:82`) | none | `stream.rs:80` |
| GET | `/vc/status` | `require_user` (`stream.rs:88`) | none | `stream.rs:86` |
| POST | `/recording/start` | `require_user` (`recording.rs:32`) | none | `recording.rs:30` |
| POST | `/recording/stop` | `require_user` (`recording.rs:54`) | none | `recording.rs:52` |
| POST | `/recording/finalize` | `require_user` (`recording.rs:65`) | none | `recording.rs:63` |
| GET | `/recordings/directory` | `require_user` (`recording.rs:71`) | none | `recording.rs:69` |

Auth semantics: `JwtAuth` middleware is optional-auth — it populates `AuthUser` in request extensions only when a valid `Authorization: Bearer` token carries `aud == ProductId::from_request(req).as_str()` and the user is active with matching `token_version` (`middleware.rs:139-214`). `require_user` returns `AppError::Unauthorized("not authenticated")` when the extension is absent (`middleware.rs:221-226`), i.e. `401 unauthorized` / message `"unauthorized: not authenticated"` (`error.rs:9`, `error.rs:38`, `error.rs:52`).

### 4.1 `POST /streaming/session-start`

Request body (`streaming.rs:972-978`), all optional:

| Field | Type | Cap / default |
|---|---|---|
| `model` | string | trimmed, `chars().take(64)`, default `cfg.decart_default_model` (`:1018-1019`) |
| `character_id` | string | `chars().take(64)`, default `""` (`:1023`) |
| `tier` | string | `"hd"` or `"standard"`; anything else → `"standard"` (`:1024-1025`) |
| `session_id` | string | `chars().take(128)`, triggers re-key path (`:1013`) |

Handler order, with the exact failure each step can produce:

1. `product(&req)` = `ProductId::from_request` (`streaming.rs:23-25` → `product.rs:115-117`).
2. `require_user` → 401 (`streaming.rs:988`).
3. **Operator kill switch** — `streaming_disabled_by_operator()` (`streaming.rs:991` → `services/streaming.rs:9-13`) → `503` with body `{"error":"streaming_unavailable","message":"streaming is temporarily unavailable"}` (`streaming.rs:992-995`). This is a hand-rolled JSON body, **not** the `AppError` envelope.
4. Rate limit `check_rate_limit(ip, "session-start", 10, 60)` → `AppError::RateLimited("too many session starts", None)` → `429 rate_limited`, `Retry-After: 60`, `X-RateLimit-Reset: 60` (`streaming.rs:999-1001`, `error.rs:63-67`).
5. Load user from the product store → `404 not_found` / `"not found: user"` if missing (`streaming.rs:1003-1006`).
6. Build `sid`, `handshake_token = new_id() + new_id()` (64 hex chars), hash, expiry +300 s (`streaming.rs:1014-1017`).
7. Model validation: `model.is_empty() || cfg.resolve_model(Some(&model)).is_err()` → `400 "unknown model"` (`streaming.rs:1020-1022`). `resolve_model` aliases `lucy-latest`→`lucy-2.6`, enforces `DECART_ALLOWED_MODELS` or the fallback list `["lucy-2.1","lucy-2.5","lucy-2.6","lucy-restyle-2"]` (`config.rs:753-785`).
8. HD entitlement: `tier == "hd" && !user.hd_entitled()` → `403 "HD tier requires an eligible paid plan"` (`streaming.rs:1026-1030`). `hd_entitled()` = tier or plan in `["starter","pro","mid","creator","premium","elite"]` (`models/user.rs:97-105`).
9. Credit gate (§3.2) → `402 insufficient_credits` (`streaming.rs:1031-1033`).
10. Insert `I` or re-key it (§2.1).
11. Build the WS base URL from `cfg.public_base_url` (`streaming.rs:1088-1095`): `https://`→`wss://`, `http://`→`ws://`, otherwise `ws://{base}`; `base` has trailing `/` stripped at `:1088`.

Response `200` (`streaming.rs:1096-1106`):

```json
{
  "session_id": "<sid>",
  "model": "<model>",
  "realtime_url": "wss://host/api/v1/realtime",
  "realtime_base_url": "wss://host/api/v1/realtime",
  "api_key": "<64-hex handshake token>",
  "handshake_expires_at": "<RFC3339>",
  "credits": {"total": <total_credits>, "remaining": <total_credits>},
  "credits_per_second": <cfg.credits_per_second>,
  "product": "livemorph" | "<secondary_id>"
}
```

`realtime_url` and `realtime_base_url` are identical strings (`:1099-1100`); both append the literal `"/api/v1/realtime"`. `credits.total` and `credits.remaining` are both `user.total_credits()` (`:1103`).

### 4.2 `POST /streaming/end`

Request body (`streaming.rs:1109-1113`), both optional: `session_id` (`chars().take(128)` at `:1126`), `reason` (`chars().take(256)` at `:1125`).

Target filter (`streaming.rs:1132-1147`):

- With `session_id`:
  ```rust
  doc! { "user_id": &auth.user_id, "$or": [{ "_id": sid }, { "intent_id": sid }] }
  ```
  This selects the intent `I` **and** every linked `W`, including reconnects (`:1133-1135`).
- Without `session_id`:
  ```rust
  doc! { "user_id": &auth.user_id,
         "status": { "$in": ["live", "connecting", "generating"] } }
  ```

Per matched row (`streaming.rs:1163-1193`):

- Projection `{_id: 1, status: 1}` (`:1156-1158`).
- `is_ws = status ∈ {connecting, generating}` (`:1167`).
- If `status == "ended"`, the transition is skipped entirely (`SessionEndOutcome::default()`, `:1171-1173`) — an ended row is never re-released.
- Otherwise `end_session_row_and_release(sessions, users, user_id, id, status, body.reason.unwrap_or("client"))` (`:1174-1182`). Default `end_reason` literal is `"client"` (`:1180`).
- **Then unconditionally** wake the proxy registry when `is_ws || body.session_id.is_some()`: `t.close_session(id).await` (`:1188-1192`). Comment at `:1184-1187` states the wake must happen even when the user-side barrier write failed.
- `outcome?` is propagated **after** the wake (`:1193`).

Response always `200 {"ok": true}` (`streaming.rs:1195`). No body describing how many rows ended.

### 4.3 `GET /streaming/background-presets`

No auth (`streaming.rs:1208`). Preset table (`streaming.rs:1198-1205`):

```rust
&[("none","None",""),
  ("studio","Studio","clean studio backdrop"),
  ("cyber","Cyber City","neon cyberpunk city night"),
  ("forest","Forest","misty forest morning"),
  ("city","City","modern city skyline at dusk"),
  ("ocean","Ocean","calm ocean horizon with soft light")]
```

Response `200` (`streaming.rs:1210-1219`):

```json
{"presets": [{"id":"none","name":"None","prompt":"","premium":false}, …],
 "product": "livemorph"}
```

`premium` is always `false` (`:1216`). `product` is echoed but has no effect on the payload.

### 4.4 `POST /streaming/background-select`

Request (`streaming.rs:1222-1226`): `preset_id: String` (required by serde), `prompt: Option<String>`.

Validation:
- `preset_id.trim()` longer than 64 chars, or not in `BACKGROUND_PRESETS` → `400 "unknown preset_id"` (`streaming.rs:1279-1284`).
- Prompt resolution: trimmed body prompt if non-empty, else the preset's built-in prompt, else `""` (`:1285-1296`).
- Prompt longer than 4000 chars → `400 "prompt too long (max 4000 chars)"` (`:1297-1299`).

Persistence `save_background_selection` (`streaming.rs:1228-1269`) against `background_selections` in the product DB (`:1303-1306`):

```rust
filter = doc! { "user_id": user_id };                                    // :1235
update = doc! { "$set": { "user_id": user_id, "preset_id": preset_id,
                          "prompt": prompt, "product": product_id.as_str(),
                          "selected_at": Utc::now() } };                 // :1236-1244
```

Retry loop, exactly 4 attempts (`:1248`), `upsert = attempt % 2 == 0` (attempts 0 and 2 upsert; 1 and 3 do not) (`:1249`):
- `Ok(result)` and `!upsert && matched_count == 0` → `continue` (`:1255`).
- Any other `Ok` → success (`:1256`).
- `Err` whose `to_string()` contains `"E11000"` or `"duplicate key"` → `continue` (`:1257-1262`).
- Other `Err` → `AppError::Internal` via `?` (`:1263`).
- Exhausted → `AppError::Conflict("background selection changed concurrently; retry")` → `409 conflict` (`:1266-1268`).

Response `200` (`:1315-1320`): `{"ok": true, "preset_id": <trimmed>, "prompt": <resolved>, "product": <as_str>}`.

### 4.5 `GET /webrtc/ice-servers`

`require_user` (`webrtc.rs:16-17`). Fallback list (`webrtc.rs:18-21`):

```json
[{"urls":"stun:stun.l.google.com:19302"},
 {"urls":"stun:stun1.l.google.com:19302"}]
```

If `cfg.ice_servers_json` is `Some(s)` and `!s.trim().is_empty()`, parse it; a parse failure silently falls back to the STUN list (`webrtc.rs:23-28`). Response shaping (`webrtc.rs:30-38`):
- parsed value is an array → `{"iceServers": <array>}`
- parsed value has an `iceServers` key → echo the whole object unchanged
- otherwise → `{"iceServers": <fallback>}`

Always `200`. `ice_servers_json` is validated at boot to be a JSON array or an object containing `iceServers` (`config.rs:738-748`, test `logic_regressions.rs:120`).

### 4.6 `src/routes/stream.rs` (all intent-only, no server-side media)

| Method | Path | Body | Response (`200`) |
|---|---|---|---|
| POST | `/stream/start` | none | `{"ok":true,"port":<port>,"url":"http://127.0.0.1:<port>/stream","status":"running"}` (`stream.rs:23-28`) |
| POST | `/stream/stop` | none | `{"ok":true,"status":"stopped"}` (`stream.rs:34`) |
| POST | `/stream/toggle` | none | `{"ok":true,"port":<port>,"url":"http://127.0.0.1:<port>/stream","status":"toggled"}` (`stream.rs:40-45`) |
| POST | `/stream/frame` | ignored | `{"ok":true}` (`stream.rs:52`) |
| GET | `/stream/status` | — | `{"status":"idle"}` (`stream.rs:58`) |
| GET | `/stream/url` | — | `{"url":"http://127.0.0.1:<port>/stream"}` (`stream.rs:64-66`) |
| POST | `/vc/start` | none | `{"ok":true,"status":"requested","message":"Start local virtual-camera helper if installed"}` (`stream.rs:73-77`) |
| POST | `/vc/stop` | none | `{"ok":true,"status":"stopped"}` (`stream.rs:83`) |
| GET | `/vc/status` | — | `{"status":"unavailable","active":false}` (`stream.rs:89`) |

`<port>` is `cfg.stream_default_port` (`config.rs:79`, default `4789` at `config.rs:281-283`). No handler reads the database; the doc comment at `stream.rs:19` and `stream.rs:69` marks these as pure intent records.

### 4.7 `src/routes/recording.rs`

`StartBody` (`recording.rs:15-28`) — all five fields `Option<String>` with `#[serde(default)]`: `path`, `source`, `output_dir`, `extension`, `character`.

| Method | Path | Response (`200`) |
|---|---|---|
| POST | `/recording/start` | `{"ok":true,"status":"recording","path":<path|null>,"source":<source or "local_camera">,"output_dir":<…>,"extension":<…>,"character":<…>}` (`recording.rs:33-41`; default literal at `:37`) |
| POST | `/recording/stop` | `{"ok":true,"status":"stopped","path":<path|null>,"reason":<reason|null>}` with `StopBody{reason,path}` (`recording.rs:44-61`) |
| POST | `/recording/finalize` | `{"ok":true}` (`recording.rs:66`) |
| GET | `/recordings/directory` | `{"directory":"Videos/<app_name>"}` (`recording.rs:78-80`) |

`app_name` = `"LiveMorph"` for `LiveMorph` and `ProductId::Secondary.as_str()` for Secondary (`recording.rs:74-77`). Note the route path is `/recordings/directory` (plural) while the mount names are singular (`recording.rs:69`, `:8-13`). Nothing persists; every field is echoed.

## 5. Reapers and reconciliation

### 5.1 Cadence

`main.rs:388-460`: a spawned loop sleeps **60 s** (`main.rs:391`), computes `cutoff = Utc::now() - 10 minutes` (`main.rs:392`), then per run:

1. `reap_stale_sessions(morph_sessions, users, tasks, cutoff)` (`main.rs:396-409`).
2. `reap_stale_sessions(sessions_secondary, users_secondary, tasks, cutoff)` (`main.rs:413-426`).
3. `reconcile_stopping_session_ids_with_tasks(coll, users, tasks, Utc::now())` for each pair (`main.rs:434-446`).
4. `reconcile_session_slot_claims(coll, users)` for each pair (`main.rs:451-460`).

Ordering is load-bearing: reaper transitions → barrier reconciliation → counter healing. A heal that ran before the barrier reconstruct would zero a counter that still has a live `ended/stop_pending` row.

### 5.2 Startup sequence (inline, before `HttpServer::run()`)

`main.rs:303-372`, `now = Utc::now()` (`main.rs:314`), `single_instance` from `SINGLE_INSTANCE` ∈ {`"1"`, case-insensitive `"true"`} (`main.rs:317-319`). Per product pair, in this exact order:

1. `cleanup_startup_orphans(coll, users, tasks, now, instance_id, single_instance)` (`main.rs:324-340`).
2. If `single_instance`: `acknowledge_single_instance_startup_stops(coll, users)` (`main.rs:341-350`).
3. `reconcile_stopping_session_ids_with_tasks(coll, users, tasks, now)` (`main.rs:354-363`).
4. `reconcile_session_slot_claims(coll, users)` (`main.rs:367-369`).

### 5.3 Staleness predicates

`activity_stale_filter(cutoff)` (`streaming.rs:46-53`):

```rust
doc! { "$or": [
    { "last_activity_at": { "$lt": cutoff } },
    { "last_activity_at": { "$exists": false }, "started_at": { "$lt": cutoff } },
] }
```

`stale_session_filter(cutoff)` (`streaming.rs:55-60`):

```rust
doc! { "status": { "$in": ["connecting", "generating", "live"] }, "$or": <activity_stale_filter> }
```

`startup_orphan_session_filter(now, instance_id, single_instance)` (`streaming.rs:67-110`). Two cutoffs: `ws_inactive = now - 90 s` (`:72`), `intent_stale = now - 300 s` (`:73`).

- `ws_orphans` = `[{instance_id: <this>}, activity_stale_filter(ws_inactive)]`, plus, only when `single_instance`, `{started_at: {$lt: now}}` (`:78-84`).
- `ws_filter` = `{status: {$in: ["connecting","generating"]}, $or: ws_orphans}` (`:85-88`).
- `expired_unconnected` = `{status:"live", handshake_consumed_at: {$exists:false}, handshake_expires_at: {$lte: now}, $or: activity_stale_filter(ws_inactive)}` (`:92-97`).
- `legacy_unconnected` = `{status:"live", handshake_consumed_at: {$exists:false}, handshake_expires_at: {$exists:false}, $or: activity_stale_filter(intent_stale)}` (`:98-103`).
- `inactive_connected` = `{status:"live", handshake_consumed_at: {$exists:true}, $or: activity_stale_filter(intent_stale)}` (`:104-108`).
- Final: `{"$or": [ws_filter, expired_unconnected, legacy_unconnected, inactive_connected]}` (`:109`).

### 5.4 The transition: `end_session_row_and_release_inner`

`streaming.rs:437-516`. This is the single atomic primitive used by REST end, the reaper, and startup cleanup.

```rust
now = bson::DateTime::from_chrono(Utc::now());                       // :447
owns_slot = doc! { "$and": [
    { "$in": ["$status", ["connecting", "generating"]] },
    { "$ne": ["$slot_claimed", false] },
] };                                                                  // :448-451
base_filter = doc! { "_id": session_id, "user_id": user_id,
                     "status": expected_status };                     // :452-453
transition_filter = matching.map(|m| doc! {"$and": [base_filter, m]})
                            .unwrap_or(base_filter);                  // :454-457
```

`find_one_and_update` with a **pipeline** update and `ReturnDocument::After` (`:458-474`):

```rust
vec![doc! { "$set": {
    "status": "ended",
    "ended_at": now,
    "end_reason": reason,
    "stop_pending": { "$cond": [owns_slot.clone(), true, false] },
    "stop_pending_at": { "$cond": [owns_slot, now, null] },
} }]
```

- `None` result → `SessionEndOutcome::default()` = `{transitioned:false, slot_released:false}` (`:475-477`).
- `slot_released = row.get_bool("stop_pending").unwrap_or(false)` — read back from the post-image (`:478`).
- If `slot_released`, the user document is updated with one pipeline update (`:486-499`):
  ```rust
  vec![doc! { "$set": {
      "active_sessions": { "$max": [
          { "$subtract": [{ "$ifNull": ["$active_sessions", 0] }, 1] }, 0 ] },
      "stopping_session_ids": { "$setUnion": [
          { "$ifNull": ["$stopping_session_ids", [] ] }, [session_id] ] },
  } }]
  ```
- Then an acknowledgement re-read (`:503-507`): `find_one({_id, user_id})`; `acknowledged = !row.stop_pending`. If acknowledged → `finish_pending_session_stop(...)` (`:508-510`). This closes the "ack landed before our late add" race (`:500-502`).
- Returns `SessionEndOutcome { transitioned: true, slot_released }` (`:512-515`).

`rest_end_status_filter(expected_status)` (`streaming.rs:356-364`) widens `connecting`/`generating` to `{"$in": ["connecting","generating"]}` so a snapshot race between `connecting` and `generating` cannot turn a real end into a no-op. All other statuses are compared as a plain string.

### 5.5 Stop-barrier acknowledgement

`finish_pending_session_stop_inner` (`streaming.rs:651-691`). Session write first, user pull second — the comment at `:658-665` enumerates the three interleavings and why the reverse order strands ids.

```rust
cleared = find_one_and_update(
    doc! { "_id": session_id, "user_id": user_id,
           "status": "ended", "stop_pending": true },                  // :668-673
    doc! { "$set": { "stop_pending": false, "stopped_at": Utc::now() },
           "$unset": { "stop_pending_at": true } })                    // :674-677
pulled = users.update_one(doc!{"_id": user_id},
                          doc!{"$pull": {"stopping_session_ids": session_id}}) // :684-689
return pulled.modified_count > 0 || cleared.is_some();                  // :690
```

Note this is a **document** update, not a pipeline (`:674-677`), and it does **not** touch `active_sessions`.

### 5.6 `stop_matching_sessions`

`streaming.rs:518-584`. Candidate scan with projection `{_id, user_id, status}` (`:527-529`), then per row:

- Parse `_id`, `user_id`, `status` as strings; rows failing to parse are skipped (`:536-542`).
- `end_session_row_and_release_matching(..., status, reason, matching.clone())` (`:543-552`).
- `is_ws = status ∈ {connecting, generating}` (`:553`).
- On `Err`: if `is_ws`, `tasks.close_session(session_id)` then return the error (`:556-569`). The comment at `:557-562` explains fail-closed intent: an ended-but-unacknowledged upstream must still be interrupted.
- On `Ok` with `transitioned`: increment the counter, and if `is_ws` call `tasks.close_session(session_id)` — **after** the durable barrier exists (`:571-581`).

`reap_stale_sessions` = `stop_matching_sessions(candidates: stale_session_filter, matching: activity_stale_filter, reason: "reaper_timeout")` (`streaming.rs:586-601`). `cleanup_startup_orphans` = candidates and matching both `startup_orphan_session_filter(...)`, reason `"server_restart"` (`streaming.rs:603-621`).

### 5.7 `reconcile_stopping_session_ids_inner`

`streaming.rs:743-830`. `_stale_before` is accepted and **deliberately ignored** (`:721-723`, `:747`). Candidate discovery is dual-sided:

1. Users with a non-empty set: `raw_users.find({"stopping_session_ids.0": {"$exists": true}})` (`:752-754`), collecting `(user_id, session_id)` pairs (`:755-764`).
2. Ended pending rows: `sessions.find({status: "ended", stop_pending: true}, projection {_id,user_id})` (`:769-780`).

Per candidate (`:783-828`), keyed by `BTreeSet<(String,String)>`:
- `find_one({_id: session_id, user_id})`; missing → skip, fail closed (`:784-791`).
- `status != "ended"` → skip (`:792-794`).
- If `stop_pending == true`:
  - `$addToSet {stopping_session_ids: session_id}` restores the barrier only; **no** counter decrement (`:795-804`, comment `:796-798`). Counted as repaired if `modified_count > 0` (`:805-807`).
  - Re-read to detect a concurrent ack (`:812-819`); if acknowledged → `finish_pending_session_stop` (`:820-821`), else re-signal the local proxy: `tasks.close_session(&session_id)` (`:822-824`).
- If `stop_pending == false` (false marker leftover) → `finish_pending_session_stop` immediately; counted if it changed anything (`:825-827`).

Returns `repaired` count (`:829`).

`reconcile_stopping_session_ids` (`streaming.rs:724-730`) is the same with `tasks = None`; `_with_tasks` (`:734-741`) passes them through.

### 5.8 `acknowledge_single_instance_startup_stops`

`streaming.rs:693-714`. Scans `{status:"ended", stop_pending: true}` with projection `{_id, user_id}` (`:698-704`) and calls `finish_pending_session_stop` on each, counting successes. Only invoked when `SINGLE_INSTANCE` is truthy (`main.rs:341`), because in a multi-replica deployment a pending stop may belong to a live peer.

### 5.9 Slot healer

`reconcile_session_slot_claim` (`streaming.rs:855-938`):

1. Read the user **before** aggregation and capture `observed = active_sessions`, `observed_epoch = session_claim_epoch` as integers (`:860-872`; `integer()` coerces Int32/Int64, everything else → 0, `:864-870`).
2. Aggregation (`:877-906`):
   ```rust
   $match: { "user_id": user_id, "$or": [
       { "status": { "$in": ["connecting","generating"] } },
       { "status": "ended", "stop_pending": true } ] }
   $group: { _id: null,
     claimed:   $sum{$cond:[{$and:[{$in:[status,active]},{$ne:[slot_claimed,false]}]},1,0]},
     pending:   $sum{$cond:[{$and:[{$in:[status,active]},{$eq:[slot_claimed,false]}]},1,0]},
     unacknowledged_stops: $sum{$cond:[{$and:[{$eq:[status,"ended"]},{$eq:[stop_pending,true]}]},1,0]} }
   ```
3. Bail (return `false`) if `pending > 0 || unacknowledged_stops > 0 || claimed == observed` (`:925-930`). Comment `:926-928` forbids zeroing the last slot while an ended row awaits teardown.
4. CAS write (`:931-937`):
   ```rust
   doc! { "_id": user_id, "$expr": { "$and": [
       { "$eq": [{ "$ifNull": ["$active_sessions", 0] }, observed] },
       { "$eq": [{ "$ifNull": ["$session_claim_epoch", 0] }, observed_epoch] } ] } }   // :838-844
   doc! { "$set": { "active_sessions": claimed } }
   ```
   Returns `matched_count > 0`.

`reconcile_session_slot_claims` (`streaming.rs:943-970`) builds candidates from `distinct("user_id", f)` for `f ∈ {status ∈ [connecting,generating], {status:"ended", stop_pending:true}}` (`:949-958`) plus `users.find({"active_sessions": {"$gt": 0}})` (`:959-962`), then heals each.

### 5.10 Revocation lookups

`revocation_lookup_with_retry` (`streaming.rs:232-253`): `REVOCATION_LOOKUP_ATTEMPTS = 3` (`:226`), per-attempt timeout `750 ms` (`:227`), inter-attempt sleep `50 ms * (attempt + 1)` (`:248`). Every failure mode (error or timeout) is accumulated and finally returned as `anyhow::Error`; there is no partial-success shortcut.

`check_live_intent_revocation` (`streaming.rs:255-283`): `count_documents({_id: intent_id, user_id, status:"live"})`; `Ok(0)` → `End("intent_ended")`, any error → `Continue` (`:275-282`).

`check_session_revocation` (`streaming.rs:288-344`):
1. `count_documents({_id: ws_session_id, user_id, status: {$in:["connecting","generating"]}})` → `Ok(0)` = `End("session_ended")`; error = `Continue` (`:301-318`).
2. `!check_identity` → `Continue` (`:319-321`).
3. Load user; `is_active && token_version == token_version` passes, anything else (including a missing user) → `End("session_revoked")`; storage error → `Continue` (`:323-335`).
4. If `intent_id` is `Some`, delegate to `check_live_intent_revocation` (`:337-342`).

The load-bearing rule (`streaming.rs:285-287`): **only a successful zero-row count or a successfully loaded bad user can end a session**; storage failures are retryable and never terminal.

### 5.11 Idempotency keys

| Operation | Idempotency mechanism |
|---|---|
| Session end | `find_one_and_update` filtered on `status` + optional `matching`; second writer gets `None` (`streaming.rs:458-477`) |
| Barrier ack | `{status:"ended", stop_pending:true}` filter; `$pull` returns `modified_count == 0` on repeat (`streaming.rs:666-690`) |
| Slot claim | single conditional `$inc` with `$expr` (`streaming.rs:158-165`) |
| Slot commit | filter `status:"connecting"` (`streaming.rs:180`) |
| Slot release | `$max(sub 1, 0)` clamp (`streaming.rs:490-492`, `proxy.rs:2469-2470`) |
| Healer | `(active_sessions, session_claim_epoch)` CAS (`streaming.rs:838-844`) |
| Handshake claim | `handshake_consumed_at: {$exists: false}` in the `find_one_and_update` filter (`proxy.rs:331-346`) |
| Charge | `billed_charges` + `charge_operations._id` + per-second `charge_id` (`proxy.rs:2217-2230`) |
| Refund | `refunded_charges $ne charge_id` (`proxy.rs:2078-2082`) |

## 6. Realtime proxy protocol

### 6.1 Handshake gates, in exact order

`realtime_ws` (`proxy.rs:462-1003`):

1. Parse query into a `HashMap<String,String>`; failure → `400 "bad query"` (`proxy.rs:469-470`).
2. `model = cfg.resolve_model(q.get("model"))`; failure → `400` with the resolver's message (`proxy.rs:472-475`).
3. `livekit_sdk_path = req.path().ends_with("/realtime/v1/stream")` (`proxy.rs:476`). Only this path accepts the subprotocol/`?api_key=` credential form.
4. **Origin check** `ws_origin_ok(&req, &cfg)` → `403 "cross-origin websocket rejected"` (`proxy.rs:480-484`). Semantics (`ratelimit.rs:83-123`): absent `Origin` → allow; unparsable or host-less → deny; same scheme+host+port as `cfg.public_base_url` (with `ws`→`http`, `wss`→`https` normalization) → allow; exact case-insensitive match in `CORS_ORIGINS` → allow; `Host` header is never consulted (`ratelimit.rs:108-111`).
5. **Operator kill switch** → `503 "streaming is temporarily unavailable"` (`proxy.rs:485-489`).
6. **IP rate limit** `ws-realtime-ip` 40/60 → `429 "too many realtime connections"` (`proxy.rs:490-495`).
7. **Upgrade the socket** `actix_ws::handle` — before any Mongo touch or credential consumption (`proxy.rs:497-499`).
8. Branch on `livekit_sdk_path`:

   **Subprotocol path** (`proxy.rs:503-529`)
   - `parse_livekit_protocols(SEC_WEBSOCKET_PROTOCOL)` (`proxy.rs:504-509`).
   - `negotiated_protocol = parsed.negotiate` (`proxy.rs:510`).
   - Credential resolution order: subprotocol credential, else `?api_key=` (`proxy.rs:511-521`), else `401 "missing realtime credential"` (`proxy.rs:522-524`).
   - `preview_livekit_handshake(&db, &credential, model_req)` — a **read-only** lookup that does not consume (`proxy.rs:525-527`, `:315-321`).
   - Synthetic claims via `livekit_claims` (`proxy.rs:528`, `:391-403`): `sub` from the row, `email: ""`, `typ: "access"`, `iss: cfg.jwt_issuer`, `exp: now+300`, `iat: now`, `jti: new_id()`, `aud: product.as_str()`, `ver: token_version`.

   **JWT path** (`proxy.rs:530-566`)
   - Token from `Authorization: Bearer` first (`proxy.rs:532-537`); `?token=` **only when `!cfg.is_production()`** (`proxy.rs:538-544`); missing → `401 "missing token"` (`proxy.rs:545`).
   - `decode_access` failure → `401 "invalid token"` (`proxy.rs:546-549`).
   - `product = ProductId::from_request(&req)` (`proxy.rs:553`).
   - `claims.aud` absent → `401 "token missing product binding"` (`proxy.rs:554-558`).
   - `aud != product.as_str()` → warn + `401 "token bound to another product"` (`proxy.rs:559-564`).
   - `intent_session_id = q.get("session_id")` (`proxy.rs:565`).
9. **Per-user rate limit** `"{sub}:{ip}"` action `ws-realtime` 20/60 → `429 "too many realtime connections"` (`proxy.rs:571-576`). Deliberately after the preview so a throttled retry can reuse the credential (`proxy.rs:568-570`).
10. **Tier request**: `?tier=hd` recognized, everything else coerced to `"standard"` (`proxy.rs:584-591`).
11. **Load user** from the product store; error → `500 "database error"`, missing → `401 "user not found"` (`proxy.rs:597-616`).
12. **Revocation**: `!user.is_active || user.token_version != claims.ver` → `401 "token revoked"` (`proxy.rs:618-620`).
13. **Intent-tier binding** (`proxy.rs:624-657`):
    - With `session_id`: `find_one({_id: intent_id, user_id, status:"live"})`; error → `500 "database error"`, missing → `400 "unknown session intent"` (`proxy.rs:625-636`). Tier read from that row (`:637`).
    - Without: newest `"live"` row with `started_at >= now-60s`, sorted `started_at: -1` (`proxy.rs:639-657`). This fallback exists only for older clients.
14. `requested_tier = intent_tier.unwrap_or(tier)`; if `hd` and `!user.hd_entitled()` → `403 "HD tier requires an eligible paid plan"` (`proxy.rs:658-666`).
15. `tier_multiplier = hd ? cfg.hd_credit_multiplier : 1.0` (`proxy.rs:672-676`).
16. **Credit gate** via `admission_credits_sufficient` → `402 "insufficient credits for first billing tick"` (`proxy.rs:677-685`).
17. Slot admission (§3.5).
18. **Consume the credential** (`proxy.rs:863-881`):
    - `claim_livekit_handshake` failure → `mark_session_ended(..., "handshake_claim_failed")` then return the error (`proxy.rs:864-869`).
    - Identity drift — `user_id`, `product`, `intent_id`, or `token_version` mismatched — → `mark_session_ended(..., "handshake_identity_changed")` + `401 "realtime credential changed during handshake; retry"` (`proxy.rs:871-880`).
19. **Subprotocol echo**: only the marker (`"livekit"` or `"livemorph.realtime"`) is written to the `SEC_WEBSOCKET_PROTOCOL` response header, never the credential (`proxy.rs:891-898`).
20. **Frame caps**: `max_frame_size(cfg.max_body_bytes)`, `aggregate_continuations()`, `max_continuation_size(cfg.max_body_bytes)` (`proxy.rs:899-906`).
21. **Registry registration** (`proxy.rs:916-930`): `tasks.register(...)` returns `false` when the registry is full → `mark_session_ended(..., "server_capacity")` + close `1008 "server session capacity reached"` bounded at 250 ms, then `return Ok(res)` (socket already upgraded).
22. **Post-registration liveness** `registration_is_live` (`proxy.rs:932-939`, `streaming.rs:190-218`): requires `W` in `{_id, user_id, status:"connecting"}` **and**, when `intent_id` is `Some`, `I` in `{_id, user_id, status:"live"}`. On failure: `tasks.close_session`, `mark_session_ended(..., "registration_ended")`, close `1008 "session ended during registration"` with a 250 ms bound (`proxy.rs:940-954`).
23. **Spawn** the proxy task and return `res` (`proxy.rs:956-1002`).

`parse_livekit_protocols` (`proxy.rs:415-459`): splits on `,`, trims, skips empties. Bare `"livekit"` sets `negotiate = "livekit"` and continues (`:423-426`); `"livemorph.realtime"` sets `negotiate` only if unset (`:427-432`). Every other token is stripped of `livemorph-auth.`, `api_key.`, or `bearer.` (`:435-439`); the residue must be non-empty, `len() <= 512`, and all bytes in `33..=126` else `Err("invalid realtime subprotocol credential")` (`:440-447`); two different residues → `Err("ambiguous realtime subprotocol credentials")` (`:448-455`).

`livekit_handshake` (`proxy.rs:323-389`) iterates `[LiveMorph, Secondary]` and, per product, uses:

```rust
doc! { "handshake_token_hash": token_hash,
       "handshake_expires_at": { "$gt": Utc::now() },
       "handshake_consumed_at": { "$exists": false },
       "status": "live" }                                              // :331-336
```

plus `"model": model` when a model was requested (`:337-339`). Consuming mode does `find_one_and_update(filter, {$set:{handshake_consumed_at: now}})` (`:341-347`); preview mode does `find_one` (`:348-350`). A row that is found but lacks `user_id` or `_id` → `401 "invalid session intent"` (`:358-365`); a missing user row → `401 "user not found"` (`:370-378`). No match in either product → `401 "invalid, expired, or already-used realtime credential"` (`:386-388`).

### 6.2 Upstream dial

`run_proxy` (`proxy.rs:1199-1833`):

```rust
upstream_url = format!("{}?api_key={}&model={}",
    cfg.decart_signaling_url.trim_end_matches('/'),
    urlencoding::encode(&cfg.decart_api_key),
    urlencoding::encode(model));                                       // :1221-1226
upstream_log = upstream_url.split('?').next().unwrap_or(&upstream_url); // :1229-1233
```

The dial is bounded and cancellable (`proxy.rs:1239-1246`):

```rust
tokio::select! {
    biased;
    _ = wait_for_stop(&mut stop) => return Ok(()),
    result = tokio::time::timeout(Duration::from_secs(15), connect_async(&upstream_url)) => result,
}
```

Timeout → `error!(... "decart upstream connect timed out after 15s")` + `io::ErrorKind::TimedOut` (`proxy.rs:1247-1251`). Connect error → log the error **kind** and the query-stripped URL only, never the raw `Display` (`proxy.rs:1252-1260`).

`wait_for_stop` (`proxy.rs:1186-1197`) returns immediately if the watch value is already `true`, otherwise loops on `changed()`. A dropped control channel returns without signalling — the comment at `:1195-1196` calls this fail-closed-on-drop.

### 6.3 Buffers and writers

- `budget_up = ByteBudget::new(cfg.max_body_bytes * 4)` and `budget_client = ByteBudget::new(cfg.max_body_bytes * 4)` (`proxy.rs:1266-1267`).
- `mpsc::channel::<String>(256)` for each direction (`proxy.rs:1268-1269`).
- `ByteBudget` (`proxy.rs:32-118`) is a CAS-bounded byte counter: `reserve` rejects on overflow or `> cap` (`:46-65`); `try_send_text` refunds on a failed `try_send` (`:67-80`); `send_text` holds a `BudgetReservation` that refunds on drop unless committed (`:15-30`, `:82-103`); `recv_text`/`try_recv_text` subtract the received length (`:105-117`).
- Upstream writer task: per-write timeout **10 s**, breaks on timeout (`proxy.rs:1273-1290`).
- `forward_signaling_frame` returns `true` only for `Ok(Ok(()))` of `timeout(wait, send_text)` (`proxy.rs:123-133`); `false` is terminal for the loop.

### 6.4 Client → upstream message table

Entry point `next_client_frame` (`proxy.rs:266-296`): biased `select!` where a frame wins, then the scheduled ping, then the silence deadline; any inbound frame — **including a Pong** — resets `last_activity` (`:283-286`).

| Direction | `type` | Required fields | Behaviour | Forwarded upstream? |
|---|---|---|---|---|
| C→S | `prompt` | `prompt` (string) | prompt-length check, ack tracking, then forward | yes, verbatim |
| C→S | `set_image` | `prompt` (optional, same length rule) | prompt-length check, then forward | yes, verbatim |
| C→S | `offer` | none enforced | forward | yes, verbatim |
| C→S | `ice-candidate` | none enforced | forward | yes, verbatim |
| C→S | `livekit_join` | none enforced | forward | yes, verbatim |
| C→S | `ping` | none | reply `{"type":"pong"}` on the client channel | **no** |
| C→S | anything else | — | `validation_ack`/`prompt_ack`/`set_image_ack` with `error:"unknown_message_type"` | **no** |
| C→S | non-JSON text | — | `{"type":"validation_ack","success":false,"error":"invalid_json"}` | **no** |
| C→S | `answer` | — | **falls into the `other` branch** → `unknown_message_type` | **no** |
| C→S | WS `Close` | — | break the loop | — |
| C→S | WS `Ping` | — | reply `Pong` with the same payload; a failed write breaks | — |
| C→S | WS `Pong` | — | ignored | — |

Dispatch is at `proxy.rs:1343-1479`:

- Text larger than `cfg.max_body_bytes`: parse the JSON purely to extract `type`/`prompt`, reply with `nonfatal_validation_event(type, prompt, "frame_too_large")`, then `continue` — the session survives (`proxy.rs:1347-1366`).
- `"prompt" | "set_image"` (`:1370`): if `prompt` is a string longer than **4000 chars** → `nonfatal_validation_event(Some(typ), Some(p), "prompt_too_long")` and `continue` (`:1373-1386`). If `typ == "prompt"`, `prompt_acks_client.track(prompt)`; a `false` result means the correlation deque is full (`MAX_PENDING_PROMPT_ACKS = 256`, `:196`) → `{"type":"error","error":"too_many_pending_prompts"}` and **break** (`:1391-1408`). Then forward with a 5 s bound; on failure → `{"type":"error","error":"upstream_backpressure"}` and break (`:1411-1422`).
- `"offer" | "ice-candidate" | "livekit_join"` (`:1424`): forward with the same 5 s bound, same `upstream_backpressure` failure (`:1425-1437`).
- `"ping"` (`:1438`): queue `{"type":"pong"}` (`:1439-1442`).
- Other types (`:1444-1457`): warn, then `nonfatal_validation_event(Some(other), None, "unknown_message_type")`.
- Non-JSON (`:1459-1466`): `nonfatal_validation_event(None, None, "invalid_json")`.

`nonfatal_validation_event` (`proxy.rs:244-264`) shape:

```rust
Some("prompt")    => {"type":"prompt_ack","success":false,"error":code}
Some("set_image") => {"type":"set_image_ack","success":false,"error":code}
_                 => {"type":"validation_ack","success":false,"error":code}
```

and for `prompt` it additionally inserts `"prompt": <prompt>` when supplied (`:258-262`).

**The deliberate omission of `answer`.** `proxy.rs` never matches `"answer"` anywhere; the string appears only in comments (`:226`, `:250`, `:1469`). The allowlist is exactly `prompt`, `set_image`, `offer`, `ice-candidate`, `livekit_join`, `ping` (`:1370`, `:1424`, `:1438`). A client `answer` therefore receives `{"type":"validation_ack","success":false,"error":"unknown_message_type"}` and is not relayed. This is a spec-level decision, not an oversight: Decart 0.3.3 clients do not send a remote-answer frame through this control channel.

### 6.5 Upstream → client message table

Loop at `proxy.rs:1497-1746`. Every inbound `Text` frame is forwarded to the client channel **after** the billing hooks run; nothing is filtered out.

| Direction | `type` | Fields read | Behaviour | Forwarded downstream? |
|---|---|---|---|---|
| S→C | `session_id` | `session_id` (or `room_name`) | set `billing_epoch`, recover watermark, `note_upstream_generation(Some(dsid))`; `Ok(false)` breaks | yes |
| S→C | `livekit_room_info` | `room_name` (or `session_id`) | identical to above | yes |
| S→C | `generation_started` | — | `note_upstream_generation(None)`; `Ok(false)` breaks | yes |
| S→C | `generation_tick` | `seconds` (f64, default 0.0) | charge complete seconds, commit telemetry+watermark | yes |
| S→C | `generation_ended` | `seconds` (f64, default `last_billed_seconds`) | terminal charge incl. fractional tail | yes |
| S→C | `prompt_ack` | `prompt` (optional) | `PromptAckCorrelator::correlate` may inject `prompt` | yes (rewritten) |
| S→C | any other | — | none | yes |
| S→C | WS `Close` | — | break | — |

Forwarding itself (`proxy.rs:1728-1740`): `timeout(10s, budget_client.send_text(&tx_client, text_str))`; timeout → warn and break. `text_str` is the possibly-correlated JSON re-serialization (`:1514-1523`).

`PromptAckCorrelator` (`proxy.rs:190-242`): `track` appends to a `Mutex<VecDeque<String>>`, rejecting at `>= 256` (`:195-206`). `correlate` only rewrites `type == "prompt_ack"` (`:213`): a supplied `prompt` that matches a pending entry removes it and returns `false` (`:224-231`); no supplied `prompt` pops the front and inserts it as `"prompt"`, returning `true` (`:232-240`).

`note_upstream_generation` (`proxy.rs:1134-1154`):

```rust
set = doc! { "status": "generating" } (+ "decart_session_id" when provided)  // :1140-1143
filter = doc! { "_id": session_id, "status": { "$in": ["connecting", "generating"] } } // :1146-1149
```

`matched_count == 0` is the terminal signal used to break a late-event resurrection (`proxy.rs:1129-1132`).

### 6.6 Keepalive

`ClientControlLiveness` (`proxy.rs:163-187`): `last_activity` + `next_ping` initialized to `now + 30 s` (`:169-174`); `frame_received` resets activity (`:176-178`); `ping_sent` pushes `next_ping` forward 30 s (`:180-182`); `silence_deadline = last_activity + 90 s` (`:184-186`). The originated ping payload is the literal bytes `b"livemorph-rtc"` (`proxy.rs:1310`), written with a 2 s bound (`proxy.rs:150-155`).

Upstream traffic separately refreshes activity through `touch_linked_session_activity` at most once per second (`proxy.rs:1498-1511`); client traffic does the same (`proxy.rs:1306`, `:1331-1342`).

### 6.7 Revocation polling

`proxy.rs:1748-1787`: a 1 s interval (`:1758`), calling `check_session_revocation(..., identity_tick % 10 == 0)` (`:1765-1774`) so identity/user revalidation runs every 10 s while the row-liveness check runs every 1 s. A terminal verdict queues `{"type":"error","error":<code>}` where `<code> ∈ {session_ended, session_revoked, intent_ended}` (`:1777-1782`) and breaks. `identity_tick` wraps (`:1785`).

### 6.8 Teardown ordering

`proxy.rs:1798-1832`:

```rust
tokio::select! { biased;
    _ = wait_for_stop(&mut stop) => "rest_or_server_stop",
    _ = client_to_up           => "client_to_up",
    _ = upstream_to_client     => "upstream_to_client",
    _ = client_writer          => "client_writer",
    _ = &mut up_writer         => "up_writer",
    _ = revocation             => "revocation",
}
```

Then, in order:
1. `up_writer.abort(); let _ = up_writer.await;` (`proxy.rs:1810-1811`).
2. Drain the client-bound queue within `CLIENT_DRAIN_TIMEOUT` (500 ms), each write bounded by `CLIENT_CLOSE_TIMEOUT` (250 ms) (`proxy.rs:1817-1824`).
3. **Do not** mark the row ended here (`proxy.rs:1826-1830`); the spawned handler task does that at `proxy.rs:984` right after `run_proxy` returns.

The outer task then (`proxy.rs:969-999`):
- `reason = "client_or_upstream_closed"` on `Ok(())`, else send `{"type":"error","error":"proxy_error"}` bounded at 250 ms and use `"error"` (`:971-983`).
- `mark_session_ended(&db, &user_id, &session_id, reason, product)` (`:984`).
- `tasks.unregister(&session_id)` (`:987-989`).
- Close with code `1000` and description `reason` bounded at 250 ms (`:991-998`).

### 6.9 `ProxyTasks`

`proxy.rs:1019-1119`.

| Method | Behaviour | Line |
|---|---|---|
| `register(session_id, session, stop) -> bool` | `MAX_PROXY_SESSIONS = 1024`; pushes `RegisteredProxy` or returns `false`; poisoned mutex → `false` | `:1031-1052` |
| `register_stop_only(session_id, stop)` | test-only, no socket | `:1057-1063` |
| `close_session(session_id)` | removes the entry, `stop.send(true)`, then `session.close(1000, "session ended")` bounded at 250 ms | `:1068-1089` |
| `unregister(session_id)` | `retain` by id | `:1093-1097` |
| `close_all()` | `mem::take` the vec, send all stops first, then close each with `1001 "server shutdown"` bounded at 250 ms | `:1098-1118` |

Graceful shutdown (`main.rs:559-575`): on signal, `timeout(5s, tasks.close_all())` (`:565-569`), then `server_handle.stop(true)` (`:571`), then a 3 s sleep to let each task run its billing tail (`:573`). `HttpServer::shutdown_timeout(30)` (`main.rs:550`) and `client_request_timeout(30s)` (`main.rs:554`).

## 7. Billing during a live session

### 7.1 Identity

- `billing_epoch` starts as the `W` row `_id` (`proxy.rs:1486`) and is replaced by Decart's id from `session_id`/`room_name` (`proxy.rs:1525-1531`).
- `effective_cps = cfg.credits_per_second * tier_multiplier` (`proxy.rs:1487-1488`).
- Charge operation id: `"{user_id}:{billing_epoch}:{charge_id}"` (`proxy.rs:1965-1967`); ledger ref: `"{billing_epoch}:{charge_id}"` (`proxy.rs:1969-1971`).

### 7.2 Charge plan formula

`generation_charge_plan` (`proxy.rs:1860-1895`):

```
watermark = terminal ? max(reported, 0) : floor(max(reported, 0))     // :1873-1877
start     = max(recorded_watermark, 0)                                // :1879
while start < watermark:
    end   = min(watermark, floor(start) + 1)                          // :1883
    delta = end - start
    if !finite(delta) or delta <= 0: break                            // :1885-1887
    charge_id = "{billing_epoch}:second:{end}"                        // :1889
    emit (charge_id, delta)
    start = end
```

Non-finite inputs → empty plan with the input watermark echoed (`proxy.rs:1866-1871`).

Consequences to preserve:
- Ticks only ever bill to an integer boundary (`floor`), so a fractional `10.5` tick bills `[10,11)` never partially.
- `generation_ended` is the only event that bills a fractional tail, and the tail's `charge_id` uses the exact fractional `end` — repeating the event reproduces the same id (`proxy.rs:1853-1859`).
- Full-second ids are shared between tick and final paths.

Per-second charge: `second_charge = delta_secs * effective_cps`; `charge_user(...)`; accumulate `charge` (`proxy.rs:1916-1933`).

### 7.3 Tick commit (reporting + watermark are one write)

`proxy.rs:1571-1656`:

1. Gate: only when `secs > last_billed_seconds` (`:1577`).
2. `charge_generation_seconds(..., terminal=false, effective_cps, product)` (`:1578-1589`).
3. On `Ok(billed)`: `billed_watermark = max(last_billed_seconds, billed.watermark)` (`:1592-1593`), then a single update (`:1597-1608`):
   ```rust
   filter = doc! { "_id": &sid };
   update = doc! { "$set": { "generation_seconds": secs,
                             "billed_watermark": billed_watermark },
                   "$inc": { "credits_charged": billed.charge } };
   ```
   Only on `Ok(_)` does `last_billed_seconds = billed_watermark` (`:1610-1612`). A write error logs `"billing telemetry failed — watermark not advanced"` and leaves the local watermark untouched so the same seconds replay (`:1613-1615`).
4. On `Err`: classify by exact machine-readable prefix (`proxy.rs:1622-1636`):
   - `err_msg == "insufficient_credits"` → `("insufficient_credits", terminal = true)`
   - `err_msg.starts_with("platform_budget_exhausted")` → `("platform_budget_exhausted", terminal = true)`
   - otherwise → `("billing_error", terminal = false)`; the session continues and retries the same delta next tick.
5. Terminal → `timeout(2s, budget_client.send_text(...))` of `{"type":"error","error":code,"code":code}` (the code is duplicated into both fields, `:1643-1647`) then break (`:1652`).

### 7.4 Terminal charge

`proxy.rs:1658-1724`: `secs = v["seconds"]` or `last_billed_seconds` when absent (`:1659-1662`). Charge with `terminal = true` (`:1666-1676`).

- `Err` → `error!("final generation charge failed — tail unbilled")` and `$set {billing_tail_error: true}` (`:1679-1689`).
- `Ok` → same combined commit as the tick (`:1690-1707`); write error → `billing_tail_error: true` (`:1712-1720`).

### 7.5 Watermark recovery on reconnect

`previous_billing_watermark` (`proxy.rs:1156-1184`):

```rust
filter = doc! { "decart_session_id": decart_session_id,
                "user_id": user_id,
                "_id": { "$ne": current_session_id } }        // :1166-1170
sort   = doc! { "started_at": -1 }                            // :1173
value  = row.billed_watermark or row.generation_seconds, filtered finite  // :1180-1183
```

Applied as `last_billed_seconds = max(last_billed_seconds, previous_secs)` (`proxy.rs:1544-1546`). The `user_id` predicate is mandatory — a Decart room id is not a user identity (`proxy.rs:1163-1164`).

### 7.6 `charge_user`

`proxy.rs:2162-2404`. Steps:

1. `amount <= 0.0` → `Ok(())` (`:2172-2174`).
2. `operation_id`, `ledger_ref` built (`:2183-2184`).
3. Already-refunded short-circuit: `count_documents({_id, refunded_charges: charge_id}) > 0` → attempt `write_stored_refund_ledger` (best effort, warn on failure) then `bail!("platform_budget_exhausted: charge was already refunded")` (`:2185-2205`).
4. `already_billed` = `count_documents({_id, billed_charges: charge_id}) > 0` (`:2207-2210`).
5. If not billed, exactly-once debit (`:2217-2276`):
   ```rust
   filter = doc! {
       "_id": user_id,
       "billed_charges": { "$ne": charge_id },
       "charge_operations._id": { "$ne": &operation_id },
       "$expr": { "$gte": [ { "$add": [
           { "$ifNull": ["$credit_balance", 0] },
           { "$ifNull": ["$bonus_balance", 0] } ] }, amount ] } }
   ```
   Pipeline:
   ```rust
   bonus_debit  = {"$min": [{"$ifNull": ["$bonus_balance", 0.0]}, amount]}          // :2232-2234
   credit_debit = {"$subtract": [amount, bonus_debit]}                             // :2235
   $set: bonus_balance  = {"$max": [{"$subtract": [bonus, amount]}, 0.0]}          // :2238-2240
         credit_balance = {"$max": [{"$subtract": [credit, credit_debit]}, 0.0]}   // :2241-2245
         billed_charges = {"$slice": [{"$concatArrays":[...,[charge_id]]}, -10_000]} // :2246-2249
         charge_operations = {"$slice":[{"$concatArrays":[...,[{
             "_id": operation_id, "charge_id": charge_id, "session_id": session_id,
             "status": "debited", "amount": amount, "bonus_debit": bonus_debit,
             "credit_debit": credit_debit, "created_at": now }]]}, -10_000]}        // :2250-2265
         updated_at = now                                                           // :2266
   ```
   `ReturnDocument::Before` (`:2273`). A post-image success yields `split = ChargeSplit::bonus_first(before.bonus_balance, amount)` (`:2277-2278`). A miss **and** `billed_charges` count `== 0` → `bail!("insufficient_credits")` (`:2279-2285`).
6. If `split` is still unset (already billed), recover it from the durable operation: `stored_charge_split(&user, &operation_id)` (`:2288-2295`, `:1981-1996`) which validates `bonus_debit`/`credit_debit` exist, are finite, and `>= 0`.
7. Re-check the refund marker to close the retry window (`:2297-2316`) — same repair-then-bail on `platform_budget_exhausted`.
8. Platform budget: `debit_decart_budget(db, cfg, delta_secs, charge_id)` (`:2320-2321`, `billing.rs:2113-2168`).
   - Non-`PaymentRequired` error → `bail!("platform_budget_error: {e}")`; the user debit is retained and retryable (`:2323-2330`).
   - `PaymentRequired` (confirmed exhaustion, `:2154-2159`) → up to 3 refund attempts with `50ms << attempt` sleeps (`:2336-2364`), each = `refund_user_charge` then `insert_refund_ledger`; a fully-failed compensation is logged at `error!` but the charge still bails `platform_budget_exhausted` (`:2365-2373`).
9. On success, insert the usage ledger row (`:2376-2402`): `CreditLedgerEntry{ id: new_id(), user_id, delta: -amount, balance_after: <post-debit total>, kind: "usage", ref_id: Some(ledger_ref), note: "decart generation_tick", created_at }`. Insert errors containing `E11000` are swallowed as duplicates; other errors log only (`:2398-2402`).

`refund_user_charge` (`proxy.rs:2065-2152`) — one atomic `find_one_and_update` filtered by `{_id, refunded_charges: {$ne: charge_id}, charge_operations._id: operation_id}` (`:2078-2082`), pipeline sets:
- `bonus_balance += split.bonus`, `credit_balance += split.credit` (`:2085-2090`)
- `refunded_charges` = `$slice[$concatArrays[...,[charge_id]], -10_000]` (`:2091-2094`)
- `charge_operations` mapped: matching `_id` becomes `{status:"refunded", refunded_at: now, refund_balance_after: credit_balance+split.credit+bonus_balance+split.bonus}` (`:2095-2119`)
- `updated_at: now` (`:2120`)

Then a fallback read verifies the `refunded_charges` marker exists; if it does not, `bail!("durable charge operation {operation_id} was not refunded")` (`:2137-2147`). `balance_after` comes from `refund_balance_after` or the document total (`:2148-2151`).

`refund_ledger_entry` (`proxy.rs:2002-2021`): deterministic `id = "{operation_id}:refund"`, `delta = split.amount()`, `kind = "refund"`, `ref_id = ledger_ref`, `note = "decart budget failure: original bonus/credit split restored"`. `insert_refund_ledger` (`:2023-2043`) swallows duplicate-key errors.

`write_stored_refund_ledger` (`proxy.rs:2045-2063`) rebuilds a missing audit row from the durable operation without re-applying the balance change.

### 7.7 HD multiplier

`tier_multiplier = cfg.hd_credit_multiplier` when the bound tier is `hd`, else `1.0` (`proxy.rs:672-676`). Config default `1.5` (`config.rs:266-268`), validated `>= 1.0` (`config.rs:433-435`). The billed tier is never taken from the query string without intent binding (`proxy.rs:621-623`, `:658-671`).

## 8. Close codes and failure taxonomy

| Code | Reason string | Where |
|---|---|---|
| 1000 Normal | `"session ended"` | `ProxyTasks::close_session` (`proxy.rs:1082-1083`) |
| 1000 Normal | `reason` (`"client_or_upstream_closed"` or `"error"`) | spawned task after `run_proxy` (`proxy.rs:994-995`) |
| 1000 Normal | `"credits_depleted"` | `balance_ws` (`balance_ws.rs:198-199`) |
| 1001 Away | `"server shutdown"` | `ProxyTasks::close_all` (`proxy.rs:1111-1112`) |
| 1008 Policy | `"server session capacity reached"` | registry full (`proxy.rs:923-924`) |
| 1008 Policy | `"session ended during registration"` | `registration_is_live` failed (`proxy.rs:948-949`) |
| 1008 Policy | `"session revoked"` | `balance_ws` revocation (`balance_ws.rs:159-162`) |

Pre-upgrade failures are HTTP responses on the upgrade request (never WS closes): `400 "bad query"`, `400` model resolver message, `403 "cross-origin websocket rejected"`, `503 "streaming is temporarily unavailable"`, `429 "too many realtime connections"`, `401 "missing token"`, `401 "invalid token"`, `401 "token missing product binding"`, `401 "token bound to another product"`, `401 "user not found"`, `401 "token revoked"`, `400 "unknown session intent"`, `403 "HD tier requires an eligible paid plan"`, `402 "insufficient credits for first billing tick"`, `429 "maximum concurrent morph sessions reached"`, `500 "database error"`, `500 "internal error"`, `409 "session ended before realtime registration"`, `401 "missing realtime credential"`, `400 "invalid realtime subprotocol credential"`, `400 "ambiguous realtime subprotocol credentials"`, `401 "invalid, expired, or already-used realtime credential"`, `401 "invalid session intent"`, `401 "realtime credential changed during handshake; retry"`.

In-band error frames (server → client, all on the client channel):

| Frame | Meaning |
|---|---|
| `{"type":"error","error":"frame_too_large"}` | client WS frame-level error before parse (`proxy.rs:1324-1327`) |
| `{"type":"error","error":"too_many_pending_prompts"}` | prompt correlator full (`proxy.rs:1399-1404`) |
| `{"type":"error","error":"upstream_backpressure"}` | signaling forward failed (`proxy.rs:1420`, `:1434`) |
| `{"type":"pong"}` | reply to client JSON `{"type":"ping"}` (`proxy.rs:1441`) |
| `{"type":"validation_ack","success":false,"error":"invalid_json"}` | non-JSON text (`proxy.rs:1464`) |
| `{"type":"error","error":"insufficient_credits","code":"insufficient_credits"}` | terminal billing (`proxy.rs:1643-1647`) |
| `{"type":"error","error":"platform_budget_exhausted","code":"platform_budget_exhausted"}` | terminal billing (`proxy.rs:1643-1647`) |
| `{"type":"error","error":"session_ended"}` | row vanished (`proxy.rs:1777-1781`) |
| `{"type":"error","error":"session_revoked"}` | user inactive / token version bumped (§5.10) |
| `{"type":"error","error":"intent_ended"}` | linked intent gone (§5.10) |
| `{"type":"error","error":"proxy_error"}` | `run_proxy` returned `Err` (`proxy.rs:977`) |

`end_reason` values written to `W`: `"client"` (REST default, `streaming.rs:1180`), `"proxy_error"`-free `"error"` / `"client_or_upstream_closed"` (`proxy.rs:972`, `:981`), `"reaper_timeout"` (`streaming.rs:598`), `"server_restart"` (`streaming.rs:618`), `"probe_error"` (`proxy.rs:769`), `"concurrent_limit"` (`proxy.rs:815`), `"claim_commit_failed"` (`proxy.rs:847`), `"server_capacity"` (`proxy.rs:919`), `"registration_ended"` (`proxy.rs:944`), `"handshake_claim_failed"` (`proxy.rs:867`), `"handshake_identity_changed"` (`proxy.rs:876`).

## 9. Balance WebSocket

`balance_ws` (`balance_ws.rs:24-250`), mounted at `GET /api/v1/ws` (`routes/realtime.rs:10`).

### 9.1 Handshake

1. Parse query map; failure → `ErrorBadRequest("bad query")` (`balance_ws.rs:30-31`).
2. Token from `Authorization: Bearer` first, else `?token=` **only when `!cfg.is_production()`** (`:33-38`), else `ErrorUnauthorized("missing token")` (`:39`).
3. `decode_access` → `ErrorUnauthorized("invalid token")` (`:41-42`).
4. **Rate limits** before any DB write: `"{sub}:{ip}"` action `ws-balance` 10/60 and `ip` action `ws-balance-ip` 30/60; either failing → `ErrorTooManyRequests("too many balance connections")` (`:44-53`).
5. Product: `q["product"]` or `q["frontend_id"]` parsed, else `ProductId::from_request` (`:55-59`).
6. `claims.aud` absent → `ErrorUnauthorized("token missing product binding")` (`:63-65`); mismatch → `ErrorUnauthorized("token bound to another product")` (`:66-68`).
7. User lookup in the product store; DB error → `ErrorInternalServerError("database error")` (`:70-92`); the predicate is `is_active && token_version == claims.ver` (`:80`, `:90`); failure → `ErrorUnauthorized("user not found for product")` (`:93-97`).
8. `ws_origin_ok` → `ErrorForbidden("cross-origin websocket rejected")` (`:101-103`).
9. Global socket semaphore, `Semaphore::new(1024)` (`:106-107`); `try_acquire` failure → `ErrorTooManyRequests("too many balance sockets")` (`:108-110`). The permit is moved into the spawned task so it releases on any exit (`:122-123`).
10. `actix_ws::handle` (`:112`).

### 9.2 Server → client messages

First frame (`balance_ws.rs:124-139`), `config_revision` captured once at task start (`:124-125`, `:133`):

```json
{"type":"hello","product":"<product>","user_id":"<sub>",
 "config_revision":"<CONFIG_REVISION>",
 "hint":"poll GET /api/v1/bootstrap when config_revision changes",
 "public_base_url":"<cfg.public_base_url>"}
```

Tick: `tokio::time::interval(Duration::from_secs(10))` (`:141`).

Per tick (`:148-218`):
1. Reload the user from the product store; a missing user breaks the loop (`:149-157`).
2. `!is_active || token_version != expected_ver` → close `1008 "session revoked"` and break (`:158-164`).
3. State tuple `(total, credit_balance, plan, token_version, is_active)` (`:165-166`); `changed = last_state != Some(state)` (`:169`). Rationale at `:167-168`: equal totals can hide a bonus purchase, a burn, or a plan change.
4. If changed, send (`:172-181`):
   ```json
   {"type":"balance_update","product":"<p>","user_id":"<sub>",
    "credit_balance":<f64>,"bonus_balance":<f64>,
    "total":<f64>,"credits":<f64>,"plan":<plan|null>}
   ```
   A write error breaks (`:182-184`).
5. `total < min_credits` (strict less-than, `min_credits = cfg.min_credits_to_start`, `:116`) → send (`:189-194`):
   ```json
   {"type":"force_disconnect","product":"<p>","user_id":"<sub>","reason":"credits_depleted"}
   ```
   then close `1000 "credits_depleted"` and break (`:196-202`).
6. `n += 1`; when `n.is_multiple_of(3)` (every 30 s) recompute `config_revision()` and, only on an actual change, send (`:204-218`):
   ```json
   {"type":"config_update","product":"<p>","user_id":"<sub>",
    "config_revision":"<rev>","action":"refetch_bootstrap"}
   ```

`config_revision()` is a process-constant `LazyLock<String>` from `CONFIG_REVISION` or `CARGO_PKG_VERSION` (`config.rs:210-215`). It is read at task start and every 3rd tick, never per message.

### 9.3 Client → server handling

Inside the same `select!` (`balance_ws.rs:225-243`), bounded by `timeout(120s, msg_stream.next())`:

| Input | Action |
|---|---|
| timeout or `None` | break (`:227`) |
| `Close` | break (`:228`) |
| `Ping(p)` | `session.pong(&p)` (`:229-231`) |
| `Pong` | ignored (`:232`) |
| `Text(t)` where `t.contains("ping")` | reply `{"type":"pong","product":…,"user_id":…}` (`:234-240`) |
| anything else | ignored (`:241`) |

The text match is a plain substring test, not JSON parsing (`:234`).

## 10. Constants table

| Constant | Value | Source |
|---|---|---|
| Intent handshake TTL | 300 s | `streaming.rs:1017` |
| `session_id` length cap | 128 chars | `streaming.rs:1013`, `:1126` |
| `model` length cap | 64 chars | `streaming.rs:1019` |
| `character_id` length cap | 64 chars | `streaming.rs:1023` |
| `end.reason` length cap | 256 chars | `streaming.rs:1125` |
| Background `preset_id` cap | 64 chars | `streaming.rs:1280` |
| Background `prompt` cap | 4000 chars | `streaming.rs:1297` |
| Background upsert attempts | 4 (`upsert` on even attempts) | `streaming.rs:1248-1249` |
| Preset count | 6 | `streaming.rs:1198-1205` |
| `session-start` rate limit | 10 per 60 s per IP | `streaming.rs:999` |
| Revocation lookup attempts | 3 | `streaming.rs:226` |
| Revocation per-attempt timeout | 750 ms | `streaming.rs:227` |
| Revocation retry backoff | `50 ms * (attempt+1)` | `streaming.rs:248` |
| Reaper interval | 60 s | `main.rs:391` |
| Reaper staleness cutoff | 10 min | `main.rs:392` |
| Startup WS inactivity cutoff | 90 s | `streaming.rs:72` |
| Startup intent staleness cutoff | 300 s | `streaming.rs:73` |
| Shutdown drain (close_all) | 5 s | `main.rs:566` |
| Post-shutdown billing window | 3 s | `main.rs:573` |
| `HttpServer::shutdown_timeout` | 30 s | `main.rs:550` |
| `client_request_timeout` | 30 s | `main.rs:554` |
| Mongo connect retry | 60 s | `main.rs:269` |
| `CLIENT_WRITE_TIMEOUT` | 2 s | `proxy.rs:135` |
| `CLIENT_CLOSE_TIMEOUT` | 250 ms | `proxy.rs:136` |
| `CLIENT_DRAIN_TIMEOUT` | 500 ms | `proxy.rs:137` |
| `CLIENT_PING_INTERVAL` | 30 s | `proxy.rs:157` |
| `CLIENT_SILENCE_TIMEOUT` | 90 s | `proxy.rs:158` |
| Originated ping payload | `b"livemorph-rtc"` | `proxy.rs:1310` |
| `MAX_PENDING_PROMPT_ACKS` | 256 | `proxy.rs:196` |
| `MAX_PROXY_SESSIONS` | 1024 | `proxy.rs:1037` |
| mpsc channel capacity (each way) | 256 | `proxy.rs:1268-1269` |
| Byte budget cap (each way) | `max_body_bytes * 4` | `proxy.rs:1266-1267` |
| Upstream connect timeout | 15 s | `proxy.rs:1243` |
| Upstream write timeout | 10 s | `proxy.rs:1280` |
| Signaling forward timeout | 5 s | `proxy.rs:1415`, `:1429` |
| Client channel send timeout (upstream→client) | 10 s | `proxy.rs:1732` |
| Billing terminal-error send timeout | 2 s | `proxy.rs:1640` |
| Activity touch throttle | 1 s | `proxy.rs:1331`, `:1500` |
| Revocation poll interval | 1 s | `proxy.rs:1758` |
| Identity revalidation cadence | every 10 polls (10 s) | `proxy.rs:1772` |
| Slot reclaim retries / backoff | 5 attempts, `50ms << attempt` | `proxy.rs:788`, `:803` |
| Recent-intent fallback window | 60 s | `proxy.rs:639` |
| Prompt char cap | 4000 | `proxy.rs:1374` |
| Subprotocol credential cap | 512 bytes, chars `33..=126` | `proxy.rs:441-444` |
| `billed_charges` / `refunded_charges` / `charge_operations` array cap | 10 000 (keep last) | `proxy.rs:2093`, `:2248`, `:2264` |
| Refund attempts / backoff | 3, `50ms << attempt` | `proxy.rs:2336`, `:2363` |
| Slot release retries / backoff | 3, `100ms << attempt` | `proxy.rs:2471`, `:2482` |
| Balance socket tick | 10 s | `balance_ws.rs:141` |
| Balance config check cadence | every 3rd tick (30 s) | `balance_ws.rs:205` |
| Balance silence timeout | 120 s | `balance_ws.rs:225` |
| Balance semaphore | 1024 | `balance_ws.rs:107` |
| Balance rate limits | 10/60 per `{sub}:{ip}`, 30/60 per IP | `balance_ws.rs:48-49` |
| `ws-realtime-ip` limit | 40/60 | `proxy.rs:491` |
| `ws-realtime` per-user limit | 20/60 | `proxy.rs:572` |
| Max body bytes default | 8 MiB (`8 * 1024 * 1024`) | `config.rs:199-201`, `config.rs:838` |
| Max body bytes bounds | `> 0` and `<= 64 MiB` | `config.rs:459-465` |
| `max_concurrent_sessions` | default 1, validated `>= 1` | `config.rs:173`, `config.rs:176`, `config.rs:453-457` |
| `credits_per_second` default | 6.0 | `config.rs:255-259`, `:811` |
| `min_credits_to_start` default | 5.0 | `config.rs:263-265`, `:816` |
| `hd_credit_multiplier` default | 1.5, validated `>= 1.0` | `config.rs:266-268`, `:433-435`, `:817` |
| `decart_usd_per_second` default | 0.02 | `config.rs:272-274`, `:812` |
| `decart_signaling_url` default | `wss://api.decart.ai/v1/stream` | `config.rs:269-271` |
| Default model | `lucy-2.1` | `config.rs:278-280` |
| `lucy-latest` alias | `lucy-2.6` | `config.rs:755-761` |
| Fallback model allowlist | `lucy-2.1`, `lucy-2.5`, `lucy-2.6`, `lucy-restyle-2` | `config.rs:779` |
| `stream_default_port` default | 4789 | `config.rs:281-283` |
| `default_port` | 3874 | `config.rs:216-218` |
| Session TTL (ended rows) | 30 days on `ended_at` | `db/mod.rs:649-658` |
| `MAX_BUCKETS` (rate-limit map) | 65 536 | `ratelimit.rs:13` |
| Access token TTL default | 900 s | `config.rs:234-236` |

## 11. Implementation traps

1. **Never count the intent row for admission.** Only `connecting`/`generating` rows with `slot_claimed != false` own a slot. Counting `"live"` makes every session collide with its own intent (`proxy.rs:690-694`, `streaming.rs:1007-1012`).
2. **Claim only blocks on an empty `stopping_session_ids`.** The predicate is `$size == 0`, not "no ids older than X". A single stranded id blocks all admission for that user until the proxy acknowledges (`streaming.rs:162`).
3. **`stale_before` is ignored on purpose.** `reconcile_stopping_session_ids_inner` accepts the parameter and never reads it (`streaming.rs:747`). Registry loss is not evidence that a remote upstream closed; only the proxy's post-teardown acknowledgement clears the barrier (`streaming.rs:716-723`).
4. **Insert the `W` row before claiming the slot.** Reversing this opens a window where another connection's liveness probe mistakes an in-flight claim for a stale counter (`proxy.rs:720-723`).
5. **Never `$set: 0` on `active_sessions` during the reclaim path.** Only retry the conditional claim (`proxy.rs:778-806`). A `$set: 0` clobbers a pending release and later double-decrements, over-admitting.
6. **Roll back the increment when `commit_connecting_slot` fails.** Otherwise an unowned slot leaks and a later release double-counts (`proxy.rs:822-856`).
7. **`mark_session_ended` is the only normal release path.** `run_proxy` must not end the row (`proxy.rs:1826-1830`); duplicating the transition makes the outer call a no-op and leaks the slot.
8. **Ack writes the session row first, pulls the user set second** (`streaming.rs:658-690`). The reverse order has a third interleaving that strands an acknowledged id until the next reconciler pass.
9. **REST late-add after ack must self-clean.** `end_session_row_and_release_inner` re-reads `stop_pending` after the `$setUnion` and calls `finish_pending_session_stop` when already acknowledged (`streaming.rs:500-510`). The symmetric case (ack before the add) is handled by that read; the add-after-pull case is handled because the adder observes `stop_pending == false`.
10. **`rest_end_status_filter` widens `connecting`/`generating`.** A REST snapshot of `connecting` must still end a row that a first provider event promoted to `generating` (`streaming.rs:352-364`).
11. **All request-level gates run before the one-time credential is consumed.** Order is: origin → kill switch → IP limit → upgrade → credential parse → user limit → tier → credit → admission → claim consume (`proxy.rs:478-479`, `:859-862`). Consuming earlier makes a throttled retry reuse-fail — covered by `credit_and_capacity_gate_retries_reuse_the_same_credential` (`tests/auth_realtime_remediations.rs:1849`).
12. **The subprotocol echo must contain only the marker.** Writing back `livemorph-auth.<secret>` reflects the credential into response logs (`proxy.rs:891-898`).
13. **`answer` is intentionally not in the allowlist.** Unknown types get a non-fatal `validation_ack`, not a terminal `type:error`, because Decart 0.3.3 treats every `type:error` as fatal (`proxy.rs:244-257`).
14. **`type:error` is terminal in the pinned SDK.** Prompt/set_image validation therefore answers on the ack channel (`prompt_ack`/`set_image_ack`), never `type:error`.
15. **Prompt correlation must register before forwarding.** A fast provider ACK can otherwise overtake the correlation state (`proxy.rs:1387-1390`).
16. **An oversized client frame drops the frame, not the session** (`proxy.rs:1347-1366`). A prompt over 4000 chars likewise `continue`s (`:1373-1386`). Only a full correlator (`too_many_pending_prompts`) or an upstream backpressure failure breaks the loop.
17. **Forwarding failure is terminal.** `forward_signaling_frame == false` means SDP/ICE state was lost; continuing would bill a broken session (`proxy.rs:120-122`).
18. **Watermark advances only on a successful row write.** A telemetry failure leaves `last_billed_seconds` unchanged so the identical per-second charge ids replay (`proxy.rs:1594-1615`, `:1693-1720`).
19. **The watermark must be recovered with a `user_id` predicate.** A Decart room id is not a user identity (`proxy.rs:1163-1170`, test `watermark_recovery_cannot_read_another_users_session` at `proxy.rs:3020`).
20. **Only `generation_ended` bills a fractional tail.** Ticks `floor()` their watermark, so charging `10.5` then `11` cannot replace `[10,10.5]` with `[10,11]` (`proxy.rs:1853-1887`).
21. **Charge split must be read from `charge_operations`, never recomputed.** A replay of an already-billed second recovers the persisted `bonus_debit`/`credit_debit` (`proxy.rs:2288-2295`).
22. **A refunded charge must never re-debit.** The refund check runs at the top *and* again just before the wallet burn (`proxy.rs:2185-2205`, `:2297-2316`).
23. **A wallet storage error is not budget exhaustion.** Only `AppError::PaymentRequired` is treated as confirmed exhaustion; other outcomes bail `platform_budget_error` and stay retryable (`proxy.rs:2154-2159`, `:2323-2330`, test at `proxy.rs:2961`).
24. **`billing_epoch` switches from the WS row id to the Decart id** (`proxy.rs:1486`, `:1531`). Reconnect with a new `W` must reuse the same charge namespace or every reconnect re-bills.
25. **`note_upstream_generation` returning `false` is terminal.** A late provider event must not resurrect an ended row (`proxy.rs:1129-1132`, `:1556-1560`, `:1566-1569`).
26. **Revocation lookups may only end a session on a successful result.** Timeouts and Mongo errors are `Continue` (`streaming.rs:285-287`).
27. **`identity_tick % 10 == 0` runs the identity check on the first tick** (tick 0), then every 10 s (`proxy.rs:1759`, `:1772`, `:1785`).
28. **`close_session` signals the watch channel before closing the socket**, and both are bounded at 250 ms, so a stalled peer cannot hold a REST response open (`proxy.rs:1065-1089`).
29. **`session_end` wakes the proxy even when the transition errored**, and only for WS rows or when a `session_id` was supplied (`streaming.rs:1184-1193`).
30. **`session_end` never re-releases an already-ended row** but still re-signals the registry (`streaming.rs:1168-1173`). Covered by `streaming_end_stops_ws_owner_even_when_row_was_already_ended` (`tests/auth_realtime_remediations.rs:1133`).
31. **The healer must bail while any `pending` claim or `unacknowledged_stops` exists** (`streaming.rs:925-930`). Zeroing the last slot behind a live ended row reopens admission while the old upstream runs.
32. **`session_claim_epoch` closes the counter ABA case** (claim → release restoring the old value) (`streaming.rs:850-853`).
33. **`stop_matching_sessions` signals `close_session` only after a durable transition**, but also on a transition *error*, so an ended-but-unacknowledged upstream is never left running (`streaming.rs:556-581`).
34. **`current_transition` in `stop_matching_sessions` re-applies the candidate predicate** (`matching`) inside the atomic update, so a heartbeat between cursor read and update cannot end a fresh row (`streaming.rs:387-389`, `:454-457`).
35. **`balance_ws` `force_sent` is never set to `true`** (`balance_ws.rs:145`) — the "send once" contract is satisfied only because the low-balance branch closes the socket and `break`s (`:196-202`). Reformatting that branch into a `continue` would spam `force_disconnect` every 10 s. Behaviourally correct as written; see §13.
36. **`balance_ws` compares the full visible state, not just the total** (`balance_ws.rs:166-169`). Comparing `total` alone misses a bonus purchase, a burn, or a plan change with an unchanged sum.
37. **`balance_ws` uses `cfg.min_credits_to_start`, not `required_credits_to_start`** (`balance_ws.rs:116`). The push socket fires on the operator floor; the admission gate uses the max-of-first-tick rule. Do not "unify" these.
38. **`/streaming/background-presets` is unauthenticated** (`streaming.rs:1208`). Adding `require_user` breaks the pre-login dashboard banner.
39. **`background_select` retries must alternate `upsert`.** A pure-upsert retry loop surfaces spurious E11000; a pure-update loop never creates the row (`streaming.rs:1248-1265`).
40. **`recording.rs` `/recordings/directory` is plural while every other path is singular** (`recording.rs:69`). This is the shipped wire contract.
41. **`stream.rs` and `recording.rs` are echo endpoints.** None of them persist; adding persistence changes observable behaviour for the Qt client.
42. **`webrtc.rs` returns the parsed object verbatim when it already contains `iceServers`** (`webrtc.rs:32-34`), including any extra keys the operator put there.
43. **`INSTANCE_ID` is per process** (`lib.rs:24-25`). Startup cleanup only ends rows stamped with this process's id or with none (`streaming.rs:78-84`, `:74-77`), which is what makes multi-replica startup safe.
44. **`SINGLE_INSTANCE` gates dead-owner acknowledgement** (`main.rs:341`, `streaming.rs:693`). Running it in a multi-replica deployment acknowledges a live peer's pending stop.
45. **`end_session_row_and_release_inner`'s user update is a pipeline**, not a document update, because it needs `$max`/`$setUnion` (`streaming.rs:486-499`). The ack path uses a plain document update (`streaming.rs:666-689`). Mixing these up silently changes semantics.

## 12. Test obligations

The Rust regression suite is the executable definition of this spec. Only *some* integration-test files bear on this surface: `tests/auth_realtime_remediations.rs`, `tests/rtc_proxy_defects.rs`, `tests/startup_reaper_remediations.rs`, `tests/livekit_handshake.rs`, and the two unit-only assertions inside `tests/security_hardening.rs` and `tests/logic_regressions.rs`. Those five plus the in-file unit tests under `src/realtime/proxy.rs` and `src/services/streaming.rs` are the whole obligation set. Every row below must have a TypeScript equivalent that asserts the same observable state, not merely the same HTTP status.

### 12.1 `tests/auth_realtime_remediations.rs` (2341 lines)

| Test function | Line | What it pins |
|---|---|---|
| `concurrent_background_first_upserts_all_succeed_and_leave_one_row` | :539 | Parallel first-write `background_select` calls all return 200 and converge on one document; the alternating upsert/update retry in `streaming.rs:1248-1265` never surfaces E11000 to the client |
| `operator_and_rate_limit_preflights_do_not_create_or_consume_credentials` | :583 | An operator kill-switch rejection and an IP throttle rejection happen *before* the one-time realtime credential is minted/consumed, so a retry after the window still succeeds |
| `decart_033_query_and_subprotocol_complete_real_websocket_upgrades` | :704 | Both `?credential=` query and `Sec-WebSocket-Protocol` carry paths complete a real 101 upgrade against a real listener |
| `realtime_operator_and_ip_throttle_leave_one_time_credential_reusable` | :789 | Throttle rejections do not burn the credential; the next attempt with the same token upgrades |
| `production_accepts_decart_033_query_and_subprotocol_without_logging_secrets` | :829 | `is_production()` does not change the accepted transport, and the credential never reaches logs |
| `linked_activity_keeps_intent_and_ws_alive_beyond_ten_minutes` | :885 | Heartbeat propagation keeps both the `I` row and every linked `W` row alive past the 10-minute intent timeout |
| `ending_parent_intent_stops_every_linked_ws_and_preserves_legacy_end_paths` | :967 | `POST /streaming/session-end` on an intent stops all linked WS rows *and* still honours the legacy direct-WS end path |
| `stalled_client_cannot_block_proxy_cleanup_or_slot_release` | :1066 | A peer that stops reading cannot hold teardown past the 250 ms close bound; the slot is released regardless |
| `streaming_end_stops_ws_owner_even_when_row_was_already_ended` | :1133 | Ending an already-`ended` row still re-signals the registry so a running upstream is stopped (`streaming.rs:1168-1173`) |
| `rest_read_commit_transition_uses_actual_owner_and_admission_waits_for_stop_ack` | :1244 | Commit requires the *actual* current row owner, and a new admission blocks until the old upstream's stop ack lands |
| `direct_ws_end_covers_stale_active_status_and_late_provider_events_cannot_resurrect` | :1364 | A WS-initiated end repairs a stale `active` status; a later `generation_*` event cannot reopen the row (`proxy.rs:1129-1132`) |
| `ack_before_rest_user_update_converges_and_admits` | :1510 | Ack-first ordering converges the counter and admits the next session |
| `ack_first_write_before_rest_late_add_cannot_strand_stopping_id` | :1631 | A late `stopping_session_ids` add after the ack write must not strand the id — the guard order in `streaming.rs:666-689` is what prevents it |
| `ack_user_mutation_failure_keeps_durable_id_and_retry_admits` | :1736 | If the user-counter mutation fails after the durable end, the id survives and a retry still admits |
| `credit_and_capacity_gate_retries_reuse_the_same_credential` | :1849 | Retrying after a credit or capacity rejection reuses the same credential byte string rather than minting a second one |
| `replica_b_direct_w_end_stops_replica_a_linked_and_legacy_proxies` | :1952 | Cross-replica stop propagation via the shared Mongo row |
| `rest_end_before_registration_blocks_commit_and_proxy_start` | :2058 | Ending before the WS registers prevents both the commit transition and the upstream dial |
| `slot_healer_preserves_pending_claims_and_repairs_quiescent_counters` | :2150 | The healer bails while `pending > 0`, and only rewrites counters when the row is quiescent (`streaming.rs:925-930`) |

Helpers in this file (names and lines are part of the harness contract):

| Helper | Line |
|---|---|
| `peer` | :165 |
| `start_wire_server` | :192 |
| `spawn_strict_upstream` | :224 |
| `numeric_field` | :285 |
| `websocket_handshake_error` | :293 |
| `wait_for_stop_ack` | :303 |
| `join_and_read_room_info` | :335 |
| `realtime_response` | :660 |

Out of scope in this file (do not port as streaming obligations): `google_updates_preserve_unowned_fields_and_duplicate_emails_do_not_merge_accounts` :357, `concurrent_google_first_login_has_one_winner_without_duplicate_key_500` :422, `secondary_account_deletion_purges_only_owned_access_keys` :476 — Google/OAuth and account-deletion surfaces.

### 12.2 `tests/rtc_proxy_defects.rs` (720 lines)

| Test function | Line | What it pins |
|---|---|---|
| `shared_admission_threshold_is_max_of_minimum_and_effective_first_tick` | :338 | The admission threshold is `max(min_credits_to_start, first-tick cost)` and REST and WS share exactly one formula |
| `rest_and_ws_enforce_standard_and_hd_first_tick_boundaries` | :375 | Standard and HD tiers admit/reject at the exact boundary second; off-by-one in either direction fails |
| `mongo_failcommand_lookup_errors_do_not_revoke_healthy_realtime_sessions` | :467 | A `failCommand`-injected lookup error must map to `Continue`, never to a revocation (`streaming.rs:285-287`) |
| `decart_033_prompt_validation_failures_are_nonfatal_wire_acks` | :641 | An invalid prompt produces a `validation_ack` with `success:false` and the session survives |

Helpers: `spawn_upstream` :186, `sdk_stream_uri` :244, `connect_sdk` :251, `join_and_read_room_info` :270, `next_json` :290, `websocket_handshake_error` :303, `rest_start` :319, `configure_failpoint` :442, `disable_failpoint` :459.

### 12.3 `tests/startup_reaper_remediations.rs` (760 lines)

| Test function | Line | What it pins |
|---|---|---|
| `startup_uses_credential_and_intent_timeouts_and_preserves_heartbeats` | :138 | Startup cleanup uses the credential (90 s) and intent (300 s) timeouts, and a fresh heartbeat exempts a row |
| `reaper_stop_ack_blocks_replacement_until_old_upstream_ack` | :330 | A reaped row's slot is not reusable until the old upstream acknowledges the stop |
| `startup_bulk_path_releases_each_slot_once_behind_stop_barriers` | :404 | The bulk startup path releases each slot exactly once, behind per-row stop barriers — no double decrement |
| `interrupted_stop_tail_signals_and_recovers_without_opening_unacknowledged_upstream` | :536 | A stop interrupted mid-tail re-signals on the next pass and never opens an upstream it cannot account for |
| `single_instance_restart_acknowledges_dead_owner_and_admits_replacement` | :681 | With `SINGLE_INSTANCE` set, a restart acknowledges a dead owner's pending stop and admits a replacement |

Helpers: `integer` :102, `stopping_ids` :110, `activity_fields` :120, `assert_admission_blocked` :125.

### 12.4 `tests/livekit_handshake.rs` (181 lines)

| Test function | Line | What it pins |
|---|---|---|
| `livekit_handshake_is_single_use_scoped_and_expiring` | :130 | The saved LiveKit handshake is single-use, scoped to the owning credential, and expires |

### 12.5 `tests/security_hardening.rs` (204 lines) — streaming-relevant assertions only

| Test function | Line | What it pins |
|---|---|---|
| `concurrent_session_default_is_one` | :130 | `MAX_CONCURRENT_SESSIONS` unset defaults to 1 |
| `credit_gate_requires_positive_balance` | :136 | Admission requires a strictly positive balance, not merely non-negative |
| `credits_per_second_positive_policy` | :199 | `credits_per_second` must be positive for every tier |

### 12.6 `tests/logic_regressions.rs` (150 lines)

| Test function | Line | What it pins |
|---|---|---|
| `ice_servers_json_validated_at_boot` | :120 | `WEBRTC_ICE_SERVERS_JSON` is parsed at boot and a malformed value aborts startup, so `webrtc.rs:23-28` can never see garbage |

### 12.7 In-file unit tests, `src/realtime/proxy.rs`

`mod tests` at `proxy.rs:2489` — billing watermark, replay and refund arithmetic (in-memory stores, no network):

| Test | Line |
|---|---|
| `byte_budget_rejects_overfill_and_recovers_after_receive` | :2493 |
| `byte_budget_never_accepts_an_oversized_single_frame` | :2505 |
| `tick_telemetry_failure_replays_seconds_instead_of_cumulative_overcharge` | :2647 |
| `generation_ended_replays_orphaned_tick_and_final_charges_exactly_once` | :2681 |
| `reconnect_recovers_watermark_without_changing_charge_or_ledger_identity` | :2715 |
| `fractional_ticks_do_not_create_overlapping_retry_ranges` | :2754 |
| `mixed_balance_refund_restores_the_exact_original_split` | :2874 |
| `budget_failure_creates_only_one_refund_ledger_entry` | :2893 |
| `refunded_retry_repairs_audit_without_another_debit_refund_cycle` | :2912 |

`mod auth_realtime_remediation_tests` at `proxy.rs:2941`:

| Test | Line |
|---|---|
| `livekit_subprotocol_carries_credential_without_negotiating_the_secret` | :2945 |
| `wallet_storage_errors_are_not_confirmed_budget_exhaustion` | :2961 |
| `signaling_backpressure_returns_terminal_failure` | :2969 |
| `rest_close_signals_proxy_stop_promptly` | :3000 |
| `watermark_recovery_cannot_read_another_users_session` | :3020 |
| `production_billing_replay_persists_debit_wallet_and_ledger_only_once` | :3065 |

`mod verified_rtc_defect_tests` at `proxy.rs:3137` — the ping/pong/silence ladder:

| Test | Line |
|---|---|
| `quiet_native_sdk_pongs_keep_session_alive_beyond_ninety_seconds` | :3141 |
| `control_read_originates_due_ping_and_accepts_its_pong_without_sleeping` | :3175 |
| `failed_control_ping_is_terminal_without_waiting_for_silence_timeout` | :3218 |
| `decart_033_validation_failures_use_correlated_nonfatal_command_acks` | :3235 |
| `decart_033_prompt_correlator_repairs_success_and_error_acks` | :3267 |

### 12.8 In-file unit test, `src/services/streaming.rs`

| Test | Line |
|---|---|
| `respects_operator_flag` | :40 |

The port is spec-complete only when it can pass the equivalents of every row above, *and* it reproduces the byte-level assertions already listed in §8 and §11. The following files are deliberately excluded from this surface and must not be cited as coverage: `tests/product_isolation_loopback.rs`, `tests/billing_regressions.rs`, `tests/commerce_*.rs`, `tests/confirmed_defect_regressions.rs`, `tests/config_validation.rs`. They exercise adjacent surfaces (product routing, funding, catalogue, config parsing) that assert against different fixtures and would give false confidence here.

## 13. Corrections to my earlier report

Nine claims in the first delivery were wrong or imprecise. They are corrected here and the body above already carries the corrected form. An implementer reading a stale copy of the earlier report must apply all nine.

1. **`answer` is not handled anywhere in `proxy.rs`.** The string occurs only in three comments (`proxy.rs:226`, `:250`, `:1469`) — never in a `match` arm. The client-to-upstream allowlist is exactly `"prompt" | "set_image"` (`proxy.rs:1370`), `"offer" | "ice-candidate" | "livekit_join"` (`proxy.rs:1424`), and `"ping"` (`proxy.rs:1438`), which is answered locally with `{"type":"pong"}` (`:1439-1442`). Any client `answer` frame falls into the `other =>` arm (`:1444-1457`) and receives `{"type":"validation_ack","success":false,"error":"unknown_message_type"}`. It is never relayed upstream. A TypeScript port that forwards `answer` would break the Decart 0.33 flow in the opposite direction from the one I originally described.
2. **`balance_ws.rs`'s `force_sent` is dead code.** It is declared `let force_sent = false;` at `balance_ws.rs:145` and never assigned or made `mut`. The "send `force_disconnect` once" contract is satisfied only because that branch closes the socket and `break`s (`balance_ws.rs:196-202`). Port the *behaviour* (send, close, exit), not the flag.
3. **The `webrtc.rs` line numbers in the earlier report were offset by +10.** Correct values: `configure` at `:8`, handler at `:14-15`, `require_user` at `:17`, STUN fallback at `:18-21`, `ice_servers_json` parse at `:23-28`, response shaping at `:30-38`. The offset came from numbering a concatenated listing rather than the file itself.
4. **`stale_session_filter` includes `"live"` in its status set.** The periodic reaper's `$in` is `["connecting", "generating", "live"]` (`streaming.rs:57`), so it also expires abandoned REST intents. Startup is stricter and uses a different predicate with 90 s / 300 s horizons (`streaming.rs:72-73`, `:92-108`). The two must not be unified.
5. **`acknowledge_single_instance_startup_stops` is conditional on `SINGLE_INSTANCE`.** It is called inside `if single_instance { … }` at `main.rs:341-350`; it is not unconditional startup behaviour. Running it against a multi-replica deployment would acknowledge a live peer's pending stop.
6. **The healer's guard is wider than "pending claims".** It bails on `pending > 0 || unacknowledged_stops > 0 || claimed == observed` (`streaming.rs:925`). Zeroing the last slot while an ended row still awaits teardown acknowledgement is the exact bug this prevents.
7. **Billing terminal classification is by stable prefix/exact match, not prose.** The branches are `err_msg == "insufficient_credits"`, else `err_msg.starts_with("platform_budget_exhausted")`, else transient `("billing_error", false)` (`proxy.rs:1622-1636`). Nothing keys off human-readable text.
8. **`/recordings/directory` is plural while its siblings are singular.** The read route is `GET /recordings/directory` (`recording.rs:69`); the mutating routes are `/recording/start` (`:30`), `/recording/stop` (`:52`), `/recording/finalize` (`:63`). The asymmetry is the shipped contract, not a typo to "fix".
9. **`/streaming/background-presets` is unauthenticated.** `background_presets` (`streaming.rs:1207-1220`) never calls `require_user`, unlike `session-start` (`:988`), `end` (`:1122`) and `background-select` (`:1278`). The pre-login dashboard banner depends on this.

## 14. TypeScript porting hazards

Eleven mechanical traps that will silently change behaviour if the port is written idiomatically in Node rather than translated from the Rust. None of these are design decisions; all are fidelity requirements.

1. **The `ws` package has no `actix_ws` equivalent, so the ping/pong/silence ladder must be rebuilt by hand.** Rust keeps an explicit `ClientControlLiveness` struct (`proxy.rs:163-187`) holding `last_activity` and `next_ping`, advanced by `frame_received` (`:176-178`) and `ping_sent` (`:180-182`), with `silence_deadline = last_activity + CLIENT_SILENCE_TIMEOUT` (`:184-186`). A single `next_client_frame` future races `stream.next()` against a ping timer and a silence timer with `biased` select, and every inbound frame — *including the pong* — resets the deadline (`proxy.rs:266-296`); the loop is entered at `:1305-1316` with the ping payload `b"livemorph-rtc"` (`:1310`). `actix_ws` gives no ping callback, so the port must use `setInterval` for the outbound ping (`CLIENT_PING_INTERVAL` = 30 s, `proxy.rs:157`), a `pong` event listener plus a `message` listener that both refresh `lastActivity`, and a separate timer that fires at `lastActivity + 90_000` (`CLIENT_SILENCE_TIMEOUT`, `proxy.rs:158`). A failed ping write must terminate the session immediately rather than wait for the silence timeout (`:288-290`, `:1315`, `:150`).
2. **`ws`'s `close(code, reason)` rejects a reason longer than 123 bytes.** Rust's `CloseReason.description` is a `String` with no such limit, so the three literal descriptions port cleanly — `"session ended"` (`proxy.rs:1083`), `"server session capacity reached"` (`:924`), `"session ended during registration"` (`:949`), `"server shutdown"` (`:1112`) — but any new dynamic reason must be truncated to 123 bytes, not 123 characters. Truncation must be on a UTF-8 boundary or `ws` throws and the close frame is never sent, which leaves the socket to be reaped by the 90 s silence timer instead of the 250 ms bound (`CLIENT_CLOSE_TIMEOUT`, `proxy.rs:136`).
3. **`ws`'s `maxPayload` maps to `max_frame_size`, and the continuation limits map to nothing.** Rust sets `.max_frame_size(max_frame)` *and* `.aggregate_continuations().max_continuation_size(max_frame)` (`proxy.rs:902-906`) with `max_frame = cfg.max_body_bytes`. `ws`'s `maxPayload` covers the reassembled message, which is the composite behaviour, so set it to `max_body_bytes` and do not additionally cap individual fragments. Separately, the per-direction `ByteBudget` is `4 × max_body_bytes` for each of upstream and client (`proxy.rs:1266-1267`); `ws` has no send-side budget, so that accounting must be written explicitly or a slow peer will buffer without limit.
4. **Fastify's `server.on('upgrade')` replaces `actix_ws::handle`.** Rust calls `actix_ws::handle(&req, stream)?` once and gets back a response, a `Session`, and a message stream (`proxy.rs:499`). Under Fastify the upgrade arrives as a raw `(req, socket, head)` triple; the handler must perform the 101 handshake itself, and the `Sec-WebSocket-Protocol` negotiation that Rust does by appending a header at `:895-897` must be answered explicitly in the handshake response or the Decart 0.33 subprotocol path fails. Everything before `:499` — origin check, credential consumption, admission — runs identically on both, but a Fastify `preHandler` hook will not have the socket, so those gates must be called from inside the upgrade listener.
5. **`JSON.stringify` preserves insertion order, so no key may be dropped from the ack rewrite — but ordering itself is not wire-observable.** The `validation_ack` / prompt-ack path rebuilds frames field by field (`proxy.rs:250`-region; the correlator struct starts at `:190`), and the correlator matches on `type` arity rather than positional structure. The port must emit the same key *set* with the same values: `{"type":"validation_ack","success":false,"error":"…"}` and `{"type":"pong"}` (`proxy.rs:1441`). Dropping `success` or emitting `success` as the string `"false"` will fail the SDK's shape check even though the JSON is valid.
6. **`generation_seconds` and `credits_charged` are BSON `Double`, not `Int`.** Both are initialised as `0.0_f64` (`proxy.rs:710-711`), read back with `get_f64` (`:1182`), written as `secs` and `$inc`'d by `billed.charge` (`:1602`, `:1605`, `:1701`, `:1704`). Node's driver maps a JS `number` to `Double` only when it has a fractional part or is created via `Double`; an integral `number` serialises as `Int32`. That changes the stored BSON type and breaks the mixed-type comparison in the watermark recovery path (`:1182`). Always write these two fields as `new Double(value)` and read them with an explicit type check, never with a bare `row.generation_seconds` arithmetic coercion.
7. **`$expr`/aggregation-pipeline updates must go through `db.command`, not `updateOne` with a `$set` document.** Several writes are array-form pipeline updates: `end_session_row_and_release_inner`'s user decrement uses `$max`/`$setUnion` (`streaming.rs:486-499`), the slot CAS uses `$set` over a computed value (`:931-937`), the wallet debit uses `$min`/`$max`/`$slice`/`$concatArrays` (`proxy.rs:2236-2268`), and the refund uses `$map`/`$cond`/`$mergeObjects` with `$$operation` variables (`proxy.rs:2083-2122`). Under driver 7 an array second argument means "pipeline", but `updateOne` with `$set`-style *operator* documents and pipeline stages are distinguished by shape alone; a mistyped stage becomes a document update that errors at runtime, not at type-check time. Send these as `{ update: coll, updates: [{ q: filter, u: pipeline, ... }] }` via `db.command` and keep the pipeline as an array of stage objects.
8. **`findOneAndUpdate`'s `returnDocument` differs by call site and must not be normalised.** The end-session transition reads the row *after* the update (`ReturnDocument::After`, `streaming.rs:471`) because it needs the post-transition `stop_pending` flag (`:478`). The wallet debit reads the row *before* (`ReturnDocument::Before`, `proxy.rs:2273`) because the pre-debit `bonus_balance` is what determines the bonus/credit split (`:2277-2278`, `:2278`). Node's default is `'before'`, so a port that omits the option is right at one call site and wrong at the other. Pass it explicitly everywhere; a wrong choice here reads the already-debited balance and computes a negative split.
9. **`setTimeout`-based backoff must never be `await`-ed unbounded inside a request handler or a socket loop.** Rust wraps every close and every blocking send in `tokio::time::timeout(CLIENT_CLOSE_TIMEOUT, …)` — 250 ms (`proxy.rs:920-927`, `:945-952`, `:1079-1086`, `:1108-1115`, `:1819`). A Node port that writes `await new Promise(r => setTimeout(r, backoff))` inside the proxy loop stalls the event loop's timers for that connection and, because the registry holds the session, delays slot release behind the retry. Every delay must be bounded (`AbortSignal.timeout`) and racy with a stop signal, mirroring the 250 ms cap.
10. **`instanceId` must be process-level, not per-request or per-module-reload.** Rust declares `pub static INSTANCE_ID: LazyLock<String> = LazyLock::new(|| uuid::Uuid::new_v4().simple().to_string())` (`lib.rs:24-25`) — simple form, so 32 hex chars with no dashes. Startup cleanup ends only rows stamped with this id or with none (`streaming.rs:78-84`), which is the entire basis of multi-replica safety. Compute it once at module load with `crypto.randomUUID().replace(/-/g,'')`; a value computed per request would let one replica claim another's rows, and a dashed UUID would never match the stored `instance_id` written by the Rust era, so every legacy row would be treated as ownerless.
11. **String length is UTF-16 code units in JS, UTF-8 bytes in Rust — the two are not interchangeable here.** The prompt cap counts characters, `p.chars().count() > 4000` (`proxy.rs:1374`), while the frame cap counts bytes, `t.len() > cfg.max_body_bytes` (`:1347`). In JS `str.length` is UTF-16 code units and `Buffer.byteLength(str,'utf8')` is bytes; neither equals Rust's `chars().count()` for astral-plane input (an emoji is 2 code units, 4 bytes, 1 char). Use `[...str].length` for the prompt cap and `Buffer.byteLength` for the frame cap, and remember the `ByteBudget` is fed by bytes (`proxy.rs:1266-1267`), not by `length`.
