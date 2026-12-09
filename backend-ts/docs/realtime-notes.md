# realtime proxy + balance WS — port notes (impl-realtime)

Source of truth read in full before any code:
- `backend/src/realtime/proxy.rs` (3292 lines; 1-2486 production, 2488-3292 tests)
- `backend/src/realtime/balance_ws.rs` (250 lines)
- `docs/PARITY-SPEC.md`, `docs/specs/streaming.md` (§6, §7, §8, §9, §10, §11, §14)

## Ownership constraint that shapes the port

`/api/v1/streaming/*` (slot claim, barriers, reapers) and `services/billing.rs`
(platform wallet) are NOT mine. `src/routes/` and `src/services/` are still empty
directories, so `proxy.ts` cannot import them without breaking the build. The
proxy therefore **re-implements locally, in proxy.ts, exactly the Rust functions
it calls from those files**:

| Rust location | Local name in proxy.ts |
|---|---|
| `routes/streaming.rs:151` `claim_session_slot` | `claimSessionSlot` |
| `routes/streaming.rs:173` `commit_connecting_slot` | `commitConnectingSlot` |
| `routes/streaming.rs:115` `touch_linked_session_activity` | `touchLinkedSessionActivity` |
| `routes/streaming.rs:190` `registration_is_live` | `registrationIsLive` |
| `routes/streaming.rs:288` `check_session_revocation` | `checkSessionRevocation` |
| `routes/streaming.rs:255` `check_live_intent_revocation` | `checkLiveIntentRevocation` |
| `routes/streaming.rs:232` `revocation_lookup_with_retry` | `revocationLookupWithRetry` |
| `routes/streaming.rs:37` `required_credits_to_start` / `admission_credits_sufficient` | `requiredCreditsToStart` / `admissionCreditsSufficient` |
| `routes/streaming.rs:623` `finish_pending_session_stop` | `finishPendingSessionStop` |
| `services/streaming.rs:9` `streaming_disabled_by_operator` | `streamingDisabledByOperator` |
| `services/billing.rs:2113` `debit_decart_budget` | `debitDecartBudget` |
| `routes/auth.rs:1375` `hash_token` | imported from frozen `lib/crypto.ts` |

When the streaming agent lands `routes/streaming.ts`, these locals must be
deleted in favour of the shared ones (behaviour is line-identical either way).

## Transport boundary (no `actix_ws` in Node)

- Route/upgrade layer (not my file) owns `server.on('upgrade')`. My
  `realtimeWs(req, { cfg, db, tasks, upgrade })` receives a **deferred**
  `upgrade.accept()` and calls it at `proxy.rs:499`, i.e. AFTER the origin gate,
  kill switch and IP rate limit, so those rejections stay plain HTTP responses
  on the upgrade request.
- `proxy.rs:891-898` writes only the marker into `Sec-WebSocket-Protocol` of the
  101. Node's `ws.handleUpgrade` writes the 101 itself, so the caller must echo
  the returned `subprotocol` into the handshake response. `realtimeWs` returns it
  in `{ kind:'handled', subprotocol }` for exactly that purpose.
- Frame caps: `ws`'s `maxPayload` = `cfg.max_body_bytes` (§14.3); the caller
  constructs the socket that way. `ByteBudget` (`4 * max_body_bytes` per
  direction, `proxy.rs:1266-1267`) is ported explicitly.
- The Rust ping/pong/silence ladder (`next_client_frame`, `proxy.rs:266-296`)
  is rebuilt: an interruptible frame queue + a ping timer + a silence timer
  raced in a biased loop. Every inbound frame, including the pong, resets
  `last_activity` (`proxy.rs:284`). A failed ping write is terminal immediately
  (`proxy.rs:288-290`), it does NOT wait for the 90s silence deadline.

## Select ordering (`proxy.rs:1798-1806`) — biased, first match wins

`wait_for_stop` → `client_to_up` → `upstream_to_client` → `client_writer` →
`up_writer` → `revocation`. Ported as a race over six interruptible branches;
losing branches are disposed (which is what `select!` dropping them does).

## Message state machine (client → server)

Inbound allowlist is EXACTLY `prompt, set_image, offer, ice-candidate,
livekit_join, ping`. `answer` is not in it and lands in the `other` arm
(`proxy.rs:1444-1457`) → `{"type":"validation_ack","success":false,
"error":"unknown_message_type"}` and is never relayed upstream.

1. Text frame: `Buffer.byteLength(t) > cfg.max_body_bytes` → parse JSON just for
   `type`/`prompt`, reply `nonfatal_validation_event(type, prompt,
   "frame_too_large")`, `continue` — session survives (`proxy.rs:1347-1366`).
2. Unparsable JSON → `nonfatal_validation_event(None, None, "invalid_json")`,
   `continue` (`proxy.rs:1459-1466`).
3. `prompt`/`set_image`: prompt `[...p].length > 4000` (chars, not bytes —
   `proxy.rs:1374`) → `prompt_too_long`, `continue`.
   `prompt` only: `promptAcks.track(prompt)` BEFORE the forward (`proxy.rs:1391`).
   Full deque (256) → `{"type":"error","error":"too_many_pending_prompts"}` +
   BREAK. Forward with a 5s bound; failure → `{"type":"error","error":
   "upstream_backpressure"}` + BREAK (`proxy.rs:1411-1422`).
4. `offer`/`ice-candidate`/`livekit_join`: same 5s forward, same terminal
   backpressure error (`proxy.rs:1424-1437`).
5. `ping` → queue `{"type":"pong"}` (`proxy.rs:1438-1443`).
6. anything else → `unknown_message_type` validation ack (`proxy.rs:1444`).
7. WS Close → break. WS Ping → `client_pong` (2s), failure breaks
   (`proxy.rs:1471-1475`). WS Pong → ignored.

`nonfatal_validation_event` (`proxy.rs:244-264`) key sets, verbatim:
- `Some("prompt")` → `{"type":"prompt_ack","success":false,"error":code}` plus
  `"prompt"` when supplied.
- `Some("set_image")` → `{"type":"set_image_ack","success":false,"error":code}`.
- anything else → `{"type":"validation_ack","success":false,"error":code}`.

## Upstream → client + billing (`proxy.rs:1497-1746`)

Every Text frame is forwarded to the client channel AFTER the billing hooks;
nothing is filtered. `prompt_ack` correlator may rewrite the JSON
(`proxy.rs:1521-1523`).

- `session_id` | `livekit_room_info`: `session_id` or `room_name` →
  `billing_epoch = dsid`, recover watermark (`previous_billing_watermark`),
  `note_upstream_generation(Some(dsid))`; `Ok(false)` BREAKS the loop.
- `generation_started`: `note_upstream_generation(None)`; `Ok(false)` BREAKS.
- `generation_tick` (`seconds` default 0.0): if `secs > last_billed_seconds` →
  charge (terminal=false) → commit telemetry+watermark in ONE update
  (`$set generation_seconds, billed_watermark` + `$inc credits_charged`); the
  local watermark advances ONLY on `Ok` of that write (`proxy.rs:1610-1612`).
  Error classification is by exact string: `insufficient_credits` → terminal,
  `starts_with("platform_budget_exhausted")` → terminal, anything else →
  `billing_error` non-terminal and the same delta replays next tick.
- `generation_ended` (`seconds` default `last_billed_seconds`): terminal charge
  including the fractional tail; `Err` or a telemetry write failure sets
  `billing_tail_error: true`.
- other types: nothing, forwarded verbatim.
- Forwarding is `timeout(10s, budget_client.send_text(...))`; timeout → break.

## Billing identity and the charge plan

- `billing_epoch` starts as the WS row `_id` and becomes Decart's id
  (`proxy.rs:1486`, `:1531`) so a reconnect cannot re-bill.
- `effective_cps = cfg.credits_per_second * tier_multiplier`.
- `operation_id = "{user_id}:{billing_epoch}:{charge_id}"`
  (`proxy.rs:1965`); `ledger_ref = "{billing_epoch}:{charge_id}"` (`:1969`).
- `generation_charge_plan` (`proxy.rs:1860-1895`): non-finite inputs → empty
  plan echoing the input watermark; watermark = `floor(max(reported,0))` for
  ticks and `max(reported,0)` for the terminal event; loop from
  `max(recorded,0)`, `end = min(watermark, floor(start)+1)`, break on a
  non-finite/`<=0` delta, `charge_id = "{billing_epoch}:second:{end}"`.
- `charge_user` (`proxy.rs:2162-2404`): amount `<= 0` → Ok; refunded marker
  check → repair audit row then `bail platform_budget_exhausted: charge was
  already refunded`; `billed_charges` marker; exactly-once debit is a pipeline
  `find_one_and_update` with `ReturnDocument::Before`; a miss with a zero
  `billed_charges` count → `bail insufficient_credits`; split recovered from
  `charge_operations` when already billed; the second refund-marker check closes
  the retry window; `debit_decart_budget` failure that is NOT
  `AppError::PaymentRequired` → `bail platform_budget_error: …` (retryable,
  user debit retained); a confirmed exhaustion → up to 3 refund attempts with
  `50ms << attempt` sleeps, then `bail platform_budget_exhausted: …`.
- `refund_user_charge` (`proxy.rs:2065-2152`): atomic pipeline
  `find_one_and_update` filtered on `{_id, refunded_charges $ne charge_id,
  charge_operations._id: operation_id}`, `ReturnDocument::After`, restoring the
  stored split, recording `refunded_charges` (capped 10 000) and rewriting the
  matching `charge_operations` row; then a fallback read that bails
  `durable charge operation {operation_id} was not refunded` when no marker.
- Ledger audit row: `kind: "usage"`, `ref_id: Some(ledger_ref)`,
  `note: Some("decart generation_tick")`. Duplicate-key errors swallowed.
- Refund ledger row: `id = "{operation_id}:refund"`, `kind: "refund"`,
  `ref_id = ledger_ref`, `note = "decart budget failure: original bonus/credit
  split restored"`.

## Session row + admission

`W` row insert (`proxy.rs:697-719`) BEFORE the claim, `slot_claimed: false`,
`status: "connecting"`, `generation_seconds: 0.0_f64`, `credits_charged: 0.0_f64`.
Claim (`streaming.rs:151-168`) is one conditional `$inc` guarded by
`active_sessions < max` AND `$size(stopping_session_ids) == 0`. On a miss, probe
for other slot-owning rows excluding our own; a probe error ends the row
`probe_error` and returns 429; `live_rows == 0` retries the conditional claim 5
times with `50ms << attempt` (no sleep before the first retry) and NEVER
`$set: 0`. Still unclaimed → row `concurrent_limit` + 429. Then
`commit_connecting_slot` (filter `status: "connecting"`); on failure roll the
counter back with `$max[$subtract[$ifNull,1],0]`, mark the row
`claim_commit_failed`, and return 500 `internal error` / 409
`session ended before realtime registration`.

`mark_session_ended` (`proxy.rs:2406-2486`): `find_one_and_update`
`{_id, status $in [connecting, generating]}` → `$set {status: ended, ended_at,
end_reason}`. `slot_claimed` absent-or-true → release; explicit false → return.
`Ok(None)` → `finish_pending_session_stop` then return. `Err` → log, no release.
Release is `$max[$subtract[$ifNull,1],0]`, 3 attempts, `100ms << attempt`.

## Registry (`ProxyTasks`, `proxy.rs:1019-1119`)

- `register`: `MAX_PROXY_SESSIONS = 1024`, push or false (poisoned lock → false).
- `close_session`: remove, `stop.send(true)`, then `close(1000, "session ended")`
  bounded at 250 ms. Signal FIRST (`proxy.rs:1077`).
- `unregister`: retain by id.
- `close_all`: `mem::take`, send every stop first, then `close(1001,
  "server shutdown")` bounded at 250 ms each.

## Close codes

| Code | Reason | Trigger |
|---|---|---|
| 1000 | `session ended` | `ProxyTasks::close_session` |
| 1000 | `client_or_upstream_closed` | `run_proxy` returned Ok |
| 1000 | `error` | `run_proxy` returned Err (after `{"type":"error","error":"proxy_error"}`) |
| 1000 | `credits_depleted` | balance WS low-balance branch |
| 1001 | `server shutdown` | `ProxyTasks::close_all` |
| 1008 | `server session capacity reached` | registry full |
| 1008 | `session ended during registration` | `registration_is_live` false |
| 1008 | `session revoked` | balance WS identity change |

## Pre-upgrade rejections (plain actix `Error*` bodies, NOT the AppError envelope)

400 `bad query`; 400 `<resolve_model message>`; 403 `cross-origin websocket
rejected`; 503 `streaming is temporarily unavailable`; 429 `too many realtime
connections`; 401 `missing token`; 401 `invalid token`; 401 `token missing
product binding`; 401 `token bound to another product`; 401 `user not found`;
401 `token revoked`; 400 `unknown session intent`; 403 `HD tier requires an
eligible paid plan`; 402 `insufficient credits for first billing tick`; 429
`maximum concurrent morph sessions reached`; 500 `database error`; 500
`internal error`; 409 `session ended before realtime registration`; 401
`missing realtime credential`; 400 `invalid realtime subprotocol credential`;
400 `ambiguous realtime subprotocol credentials`; 401 `invalid, expired, or
already-used realtime credential`; 401 `invalid session intent`; 401 `realtime
credential changed during handshake; retry`.

For `/api/v1/ws`: 400 `bad query`; 401 `missing token`; 401 `invalid token`;
429 `too many balance connections`; 401 `token missing product binding`; 401
`token bound to another product`; 500 `database error`; 401 `user not found for
product`; 403 `cross-origin websocket rejected`; 429 `too many balance sockets`.

## Token auth trap

`Authorization: Bearer <jwt>` is preferred; `?token=` only when
`!is_production` (`proxy.rs:538-544`, `balance_ws.rs:38`). On
`/realtime/v1/stream` the credential comes from the subprotocol first, then
`?api_key=` — that path is the Decart C++ SDK 0.3.3 one, and it is allowed in
production because the access logger is `%U` (path only) and this handler never
logs the URI (`proxy.rs:511-521`).

`ws_origin_ok` (frozen `lib/net.ts`): no Origin → allow; else scheme+host+port vs
`public_base_url` (ws→http, wss→https); else the CORS list case-insensitively;
the `Host` header is NEVER trusted.

## Model resolution

`resolveModel(cfg, requested || null)` (frozen `lib/config.ts:1100`): trims,
`lucy-latest` → `lucy-2.6`, allowlist when `decart_allowed_models` is set and
non-empty (exclusive), else the hardcoded fallback list; anything else →
`model '<m>' is not allowed` (400).

## Balance socket (`balance_ws.rs`)

Gates in order: parse query → token (Bearer, then `?token=` outside production)
→ `decode_access` → per-(sub,ip) 10/60 `ws-balance` + per-ip 30/60
`ws-balance-ip` → product from `?product=`/`?frontend_id=` else
`ProductId::from_request` → `aud` present and equal → user lookup
(`is_active && token_version == claims.ver`) → `ws_origin_ok` → global
semaphore 1024 → upgrade → spawn.

Task: hello frame, then a 10 s interval racing a 120 s silence-bounded read.
Per tick: reload the user (missing → break), identity change → 1008
`session revoked`, compare the FULL state tuple `(total, credit_balance, plan,
token_version, is_active)` and only send `balance_update` when it changed,
`total < cfg.min_credits_to_start` → `force_disconnect` + 1000
`credits_depleted` + break, every 3rd tick recompute `config_revision()` and
send `config_update` only on an actual change.

`force_sent` (`balance_ws.rs:145`) is declared and never assigned — the
"send once" contract is satisfied only because the branch closes and breaks.
Port the behaviour, not the dead flag (§13.2).

## Rust bugs / oddities spotted (report, do not fix)

1. `balance_ws.rs:145` — `let force_sent = false;` is never `mut`, never
   assigned, and read at `:186`. Dead by construction; see §13.2.
2. `proxy.rs:1315` — the `next_client_frame` ping branch is the ONLY place a
   ping write failure ends the session; the 90 s silence timer still fires
   independently, so a client that keeps sending frames but never answers a
   ping keeps the session alive forever. Faithful port.
3. `proxy.rs:2279-2285` — when the conditional debit misses and
   `billed_charges` count is 0 the code bails `insufficient_credits`, but the
   same condition is reachable when the `$expr` balance guard fails for a user
   who has `billed_charges` non-empty for a DIFFERENT charge — the bail message
   then mislabels a concurrency loss. Faithful port.
4. `proxy.rs:1180-1183` — `get_f64("billed_watermark")` on an Int32 value fails
   in the Rust driver (it requires Double/Int32 conversion); the watermark
   written at `:1603` is a BSON Double so the normal path is fine, but a
   hand-seeded integer watermark reads as absent and silently re-bills.

## Contract corrections applied (owner, verified against `backend/src`)

1. **There is no 35 s first-frame watchdog.** A grep of `backend/src/realtime/`
   finds no such constant and no such test. The only liveness bound is
   `CLIENT_SILENCE_TIMEOUT` = 90 s, driven by `ClientControlLiveness`. Nothing in
   `src/realtime/*.ts` may add a first-frame timer.
2. **There is no jitter.** `proxy.rs:803` and `:2363` are a plain
   `50u64 << attempt` sleep. The reclaimed ladder is
   `SLOT_RECLAIM_BACKOFF_MS << attempt` (50, 100, 200, 400) and the refund ladder
   is `REFUND_BACKOFF_MS << attempt` — no randomization anywhere.
3. `new_id()` is a **dashed** UUID4 (`db/mod.rs:883-885`), so `new_id() + new_id()`
   is 72 chars, not 64 hex. Nothing in this module builds a handshake token
   (that is `streaming.ts`'s `session_start`); the note is here so nobody
   "fixes" `newId()` to the simple 32-hex form — `INSTANCE_ID` alone is the
   32-hex one (`lib.rs:24`).

## Final import list of `src/realtime/proxy.ts`

Frozen foundation only, plus the state machine and the kill switch:

| Module | Names |
|---|---|
| `mongodb` | `Double` |
| `ws` | `WebSocket` (default import) |
| `lib/config.js` | `isProductionConfig`, `resolveModel`, `type Config` |
| `lib/crypto.js` | `hashToken`, `instanceId`, `newId` |
| `lib/db.js` | `users`, `usersSecondary`, `type AnyCollection`, `type Db` |
| `lib/document.js` | `idFilter`, `readBool`, `readNumber`, `readString`, `upd`-style `updateDoc` (local), `type Document`, `type DocumentRow` |
| `lib/errors.js` | `fromMongoError`, `isAppError` |
| `lib/logger.js` | `debug`, `error`, `info`, `warn` |
| `lib/net.js` | `clientIp`, `wsOriginOk`, `type ForwardedRequest` |
| `lib/product.js` | `productAsStr`, `productFromRequest`, `type ProductId` |
| `lib/json.js` | `parseJsonStrict` |
| `lib/ratelimit.js` | `checkRateLimit` |
| `auth/jwt.js` | `decodeAccess`, `type Claims` |
| `auth/middleware.js` | `parseBearerToken` |
| `models/user.js` | `hdEntitled`, `totalCredits`, `userFromDocument`, `type User`, `type UserDocument` |
| `services/streaming.js` | `streamingDisabledByOperator` |
| `routes/streaming.js` | **lazy** (`await import(...)`): `admissionCreditsSufficient`, `chargeGenerationSeconds`, `claimSessionSlot`, `checkSessionRevocation`, `commitConnectingSlot`, `markSessionEnded`, `noteUpstreamGeneration`, `previousBillingWatermark`, `registrationIsLive`, `sessionsCollection`, `touchLinkedSessionActivity` |

### Why `routes/streaming.js` is a LAZY import

`routes/streaming.ts:75` imports the registry from `./realtime.js`, and
`routes/realtime.ts:69` evaluates `new ProxyTasks()` at module scope — a symbol
this module exports. A static import here closes that cycle, and ESM then dies
with `Cannot access 'ProxyTasks' before initialization` whenever this module is
reached before `routes/realtime.ts` (a unit test, or any module that imports the
proxy directly). Everything this file needs from the state machine is reached per
request, so the one-time dynamic import is not on a hot path.

The clean fix is one line in `routes/streaming.ts`:
`import { proxyTasks } from '../realtime/proxy.js'` — when that lands, this
indirection collapses back to a static import.

## `installProxyRegistry`

**No foundation re-export is needed.** `proxy.rs:1026` declares the struct and
`main.rs:300`/`:547` installs the *instance* as app data, so the registration
point belongs to whoever mounts the routes. This module exports the `ProxyTasks`
class and no instance (`src/routes/realtime.ts` owns the singleton and calls
`installProxyRegistry` through its existing dynamic `await import('../server.js')`,
which is the right cycle-avoidance shape and should stay).

## `debitDecartBudget`

The Rust function is `services/billing.rs:2113` (`pub async fn
debit_decart_budget`) and `proxy.rs` only calls it. `src/services/billing.ts`
exists but is a re-export module that does **not** export it; the single live TS
copy is `routes/streaming.ts:1357` (impl-streaming's). Nothing in
`src/realtime/*.ts` needs it — `chargeUser` owns the call — so no copy was
reintroduced here. It should move to `src/services/billing.ts` and be imported
from there by `routes/streaming.ts`.

## `ProxyTasks` is promise-shaped on purpose

`server.ts`'s `ProxyRegistry` is `SessionCloser` (`closeSession(sessionId):
Promise<void>`) plus `closeAll(): Promise<void>`. Both `ProxyTasks` methods are
`async` and the close is genuinely bounded: the adapter awaits the closing
handshake or `CLIENT_CLOSE_TIMEOUT_MS`, whichever lands first. `RealtimeSocket.closeFrame`
therefore returns `Promise<void>`.

Two follow-ups this exposes in files I do not own (report only):
- `src/routes/realtime.ts:82-91` — the `installRealtimeRegistry` adapter can now
  be `installProxyRegistry(proxyTasks)` verbatim; its two wrappers are
  `no-floating-promises` errors.
- `src/routes/streaming.ts:1975` — `proxyTasks.closeSession(id)` must become
  `await proxyTasks.closeSession(id)`.
