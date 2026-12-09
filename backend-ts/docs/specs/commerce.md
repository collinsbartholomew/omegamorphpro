# LIVE_MORPH backend — exhaustive behavioural spec (TS re-implementation)

> Superseded-in-part by `docs/PARITY-SPEC.md` where they disagree; corrections are listed in
> `docs/PARITY-SPEC.md` §"Analyst report corrections".

All paths are relative to `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/backend`. Everything below was verified against source; nothing is inferred.

---

## 0. Runtime / global primitives

### 0.1 Product identity — `src/product.rs`
- `ProductId::{LiveMorph, Secondary}`. Wire ids: `"livemorph"`, and `secondary_id()` (`SECONDARY_PRODUCT_ID`, default `"secondary"`).
- `ProductId::parse(raw)`: trim → lowercase; `livemorph|lm|morph|live-morph` → LiveMorph; `secondary|sec|second|product2|p2` or case-insensitive configured secondary id → Secondary; else `None`.
- `ProductId::from_headers_query(headers, query)`: first of `X-Frontend-Id`, `x-frontend-id`, `X-Client-Product`, `x-client-product` that parses wins; else query params `product` or `frontend_id` (split on `&`, `splitn(2,'=')`) that parse; else LiveMorph. Body is never consulted.
- DB mapping: LiveMorph → `cfg.mongodb_db` (`db.db`), Secondary → `cfg.mongodb_db_secondary` (`db.db_secondary`).

### 0.2 Hashing / key material
- `hash_token(token)` (`src/routes/auth.rs:1375`): `hex(HMAC-SHA256(key = OTP_PEPPER, msg = token bytes))`. Pepper from `OTP_PEPPER`, accepted only if `len >= 16`; otherwise dev constant `b"livemorph-dev-otp-pepper-not-for-production"` (`src/auth/otp.rs:14`). Same pepper used for all token/key hashing (OTP, refresh, license keys, credit keys).
- `random_key_part()` (`src/models/access_key.rs`): 16 chars, each `random_range(0..36)`; `<10` → `b'0'+c`, else `b'A'+(c-10)` ⇒ alphabet `0-9A-Z`.
- License key `gen_key()` = `SS-{p}-{p}-{p}` ⇒ 48 random chars ≈ 248 bits.
- Credit key (minted in `routes/credits.rs`) = `CK-{random_key_part()}-{random_key_part()}` (2 parts, ≈165 bits), stored as `key_hash`.
- Activation plaintext (`billing::activation_plaintext_for_order`): requires `order.kind == Some("activation")` else `BadRequest("activation secret requested for a non-activation order")`. `HMAC-SHA256(key = cfg.jwt_secret)`, message concatenation:
  `b"livemorph-secondary-activation-secret-v1\0"` + `ProductId::Secondary.as_str()` + `b"\0"` + `order.user_id` + `b"\0"` + `order.id`.
  `encoded = uppercase(hex(digest[..24]))` (48 hex chars) → `SS-{encoded[0..16]}-{encoded[16..32]}-{encoded[32..48]}`. Deterministic per (user, order).
- `AccessKey::new(plan, credits)`: `_id = uuid4`, `key = gen_key()`, `key_hash = hash_token(key)`, `user_id = ""`, `device_id = None`, `credits_granted = credits`, `credits_consumed = 0`, `active = true`, `created_at = now`, `activated_at = None`, `expires_at = now + 365 days`. `key` is `skip_serializing` (never persisted).

### 0.3 Error mapping — `src/error.rs`
Body always `{"error": <code>, "message": <msg>}`, header `Cache-Control: no-store`.

| variant | HTTP | `error` | message |
|---|---|---|---|
| `Unauthorized(m)` | 401 | `unauthorized` | `"unauthorized: {m}"` |
| `PaymentRequired(m)` | 402 | `payment_required` | `"payment required: {m}"` |
| `Forbidden(m)` | 403 | `forbidden` | `"forbidden: {m}"` |
| `NotFound(m)` | 404 | `not_found` | `"not found: {m}"` |
| `BadRequest(m)` | 400 | `bad_request` | `"bad request: {m}"` |
| `Conflict(m)` | 409 | `conflict` | `"conflict: {m}"` |
| `RateLimited(m, retry)` | 429 | `rate_limited` | `"rate limited: {m}"` + `Retry-After` and `X-RateLimit-Reset` = `retry ?? 60` |
| `InsufficientCredits` | 402 | `insufficient_credits` | `"insufficient credits"` |
| `Internal(detail)` | 500 | `internal` | always `"internal error"` (detail logged only) |

Conversions → `Internal`: `reqwest::Error`, `serde_json::Error`, `mongodb::error::Error`. `jsonwebtoken::Error` → `Unauthorized("invalid token")`.

### 0.4 Rate limiter — `src/auth/ratelimit.rs`
`check_rate_limit(key, action, max, window_secs) -> bool`: in-process sliding window, map keyed `(key.to_lowercase(), action)`; 65 536 max buckets with eviction. Not shared across instances.

`client_ip(req)`: `TRUSTED_PROXY_IPS` (comma list) parsed, unspecified IPs dropped, IPv4-mapped IPv6 normalized to IPv4. If empty (default) → peer IP only, `X-Forwarded-For` **ignored**. If peer ∈ trusted → walk `x-forwarded-for` **right→left**, first untrusted hop wins. Peer fallback `0.0.0.0`.

Note: some handlers key by `auth.user_id` (`credits/burn`), some by `"{user_id}:{ip}"` (order create/status), some by IP only.

### 0.5 Auth
`require_user(req)` reads `req.extensions().get::<AuthUser>()`, else `Unauthorized("not authenticated")`. Authentication is JWT middleware mounted globally; handlers only check presence. `User::total_credits() = credit_balance + bonus_balance`. `User::public_view()` = `{id, email, display_name, credit_balance, bonus_balance, tier, product, plan}`.

### 0.6 Outbound HTTP — `src/services/http_client.rs`
One shared `reqwest::Client`: `timeout(30s)`, `pool_max_idle_per_host(8)`, `redirect::Policy::none()`. Fallback rebuild keeps timeout + no-redirect.

### 0.7 Config (`src/config.rs`) values used here
`usd_ngn_rate=1600.0`, `credits_per_second=6.0`, `decart_usd_per_second=0.02`, `platform_margin_ratio=0.35` (clamped 0.0–0.9 on use), `signup_bonus_credits=100.0`, `referral_credits=None`, `paystack_currency="NGN"` (NGN|USD only), `nowpayments_default_pay_currency="usdttrc20"`, `admin_secret: Option<String>`, `allow_credits_adjust`, `allow_manual_payments`.
`is_production()` = `rust_env` not in `{development, dev, local, test}`.

### 0.8 Collections & indexes — `src/db/mod.rs`
Primary DB: `users`, `payment_orders`, `credit_ledger`, `platform_wallet`, `credit_keys`, `characters`, `morph_sessions`, `refresh_tokens`, `otp_challenges`, `admin_directives`, `creator_payouts`, `audit_log`, `support_tickets`.
Secondary DB: `users`, `access_keys`, `credit_ledger`, `payment_orders`, `sessions`, `refresh_tokens`, `otp_challenges`, `credit_keys`, `characters`, `admin_directives`, `creator_payouts`, `support_tickets`.

Indexes that carry behaviour:
- `users.email` unique (both DBs); `users.referral_code` unique, partial `{referral_code:{$type:"string"}}` (both DBs); `users.google_sub` unique sparse.
- `access_keys.key_hash` unique sparse (`key_hash_uq_sparse`); `access_keys.device_id`, `access_keys.user_id` non-unique.
- **`access_keys` unique partial `one_active_key_per_user`**: keys `{user_id:1}`, `partial_filter_expression {active:true, user_id:{$type:"string",$gt:""}}`. Pre-creation migration: `expires_at <= now` active rows → `active:false, deactivated_reason:"expired"`; then aggregate dedupe (`$match {active:true, user_id type string ≠ ""}` → `$sort {user_id:1, created_at:-1, _id:1}` → `$group push _id`) keeping the newest, retiring the rest with `deactivated_reason:"superseded_license"`.
- `credit_keys.key_hash` unique sparse (both DBs).
- `payment_orders` (secondary) `provider_ref` unique partial `{provider_ref:{$type:"string"}}`; both DBs `{user_id:1,created_at:-1}` and `{status:1,created_at:-1}`.
- `credit_ledger` `{user_id:1,created_at:-1}` (both); **unique partial `{ref_id:1,kind:1}` where `ref_id:{$type:"string"}`** (both) — the referral/purchase/credit-key idempotency anchor.
- `creator_payouts.user_id` unique (both DBs).
- `admin_directives` `{kind,product,consumed,expires_at}` + TTL on `expires_at` `expire_after=0` (both DBs).
- `characters.id` unique sparse.
- Legacy migrations: plaintext `key` → `key_hash=hash_token(key)`, `$unset key`; users/orders plaintext `access_key` → `access_key_hash`, `$unset access_key`.

---

## 1. Plan / pack catalog — `src/services/plans.rs`, `src/models/payment.rs`

```
ACTIVATION_PLANS: starter  $20 / 300cr
                  creator  $75 / 500cr   (popular)
                  pro     $120 / 2000cr
CREDIT_PLANS:     test    $0.5 / 50
                  starter $20 / 1000
                  pro     $60 / 5000      (popular)
                  premium $150 / 10000
                  elite   $550 / 50000
STARTER_PACK = (10.0, 500.0)
upgrade_pricing(from,to) [both lowercased]:
  starter→creator (50.0, 500.0); starter→pro (100.0, 2000.0); creator→pro (40.0, 2000.0); else None
activation_plan(id), credit_plan(id), resolve_plan(id)=activation.or(credit)
```

`TokenPackage::catalog()` (LiveMorph packs, `price_ngn_kobo`):
| key | name | credits | price_usd | price_ngn_kobo | popular |
|---|---|---|---|---|---|
| basic | Spark | 500 | 5.0 | 750_000 | false |
| starter | Creator | 1200 | 10.0 | 1_500_000 | false |
| mid | Studio | 3000 | 20.0 | 3_000_000 | true |
| pro | Stage | 8000 | 45.0 | 6_750_000 | false |

`TokenPackage::by_key(key)` = linear find on catalog.

---

## 2. Provider modules (pure functions first)

### 2.1 `src/services/paystack.rs`
`initialize_transaction(cfg, &InitRequest{email, amount_subunit, currency, reference, order_id, package_key, platform})`:
- POST `https://api.paystack.co/transaction/initialize`, `bearer_auth(paystack_secret_key)` (missing key → `Internal("PAYSTACK_SECRET_KEY not configured")`), JSON body:
  `{email, amount: amount_subunit (i64), currency, reference, callback_url: cfg.paystack_callback_url, metadata:{order_id, package_key, platform}}`.
- Parse `{status:bool, message:String, data?:{authorization_url:String, access_code:String, reference:String}}`.
- Fail if `!http.is_success() || !parsed.status` → `BadRequest("payment provider declined the request")`. Missing `data` → `Internal("paystack init missing data")`.

`verify_transaction(cfg, reference)`:
- Reference validation: non-empty and all chars in `[A-Za-z0-9-_.]` else `BadRequest("invalid reference")`.
- GET `https://api.paystack.co/transaction/verify/{urlencoding::encode(reference)}`, bearer.
- Non-2xx → `BadRequest("paystack verify http error")`; `!parsed.status` → `BadRequest("payment verification failed")`; `data.status != "success"` → `BadRequest("payment was not successful")`.
- Returns `{status, reference, amount:i64, currency}`.

**`pub fn verify_webhook_signature(secret:&str, body:&[u8], signature_hex:&str) -> bool`**: `HMAC-SHA512(secret, raw_body)` → lowercase hex; length-mismatch → false; then constant-time-ish `expected.bytes().zip(sig.bytes()).fold(0u8, |acc,(a,b)| acc | (a^b)) == 0`. Signed payload = **raw request body bytes**. Header `x-paystack-signature`.

### 2.2 `src/services/nowpayments.rs`
`API_BASE = "https://api.nowpayments.io/v1"`.
`create_invoice(cfg:&Arc<Config>, price_usd, order_id, description, pay_currency)`:
- POST `{API_BASE}/payment`, header `x-api-key: nowpayments_api_key` (missing/empty → `Internal("NOWPAYMENTS_API_KEY not configured")`), `Content-Type: application/json`, body:
  `{price_amount: price_usd, price_currency:"usd", pay_currency, order_id, order_description: description, ipn_callback_url: cfg.nowpayments_ipn_callback_url ?? cfg.paystack_callback_url, success_url (omitted if none), cancel_url (omitted if none)}`.
- Non-2xx → `BadRequest("payment provider rejected the request")`; JSON parse error → `Internal`.
`get_payment_status(cfg, payment_id)`: payment_id must match `[A-Za-z0-9-_]+` (no dots) else `BadRequest("invalid payment_id")`; GET `{API_BASE}/payment/{payment_id}`, `x-api-key`; non-2xx → `BadRequest("payment status check failed")`.

`CryptoInvoice` fields (all `Option` except `payment_id`, `payment_status`): `payment_id`, `payment_status`, `pay_address`, `pay_amount`, `pay_currency`, `actually_paid`, `price_amount`, `price_currency`, `order_id`, `purchase_id`, `outcome_amount`, `outcome_currency`, `network`, `expiration_estimate_date`.
`payment_id` deserializer: string of ASCII digits → strip leading zeros (`"0"` if all zeros; empty/non-digit → error); `u64` → decimal string; `i64 ≥ 0` → string; negative → error.

Purity functions:
- `is_paid(s)` → lowercase `== "finished"` only.
- `is_terminal_failure(s)` → `failed | expired | refunded`.
- `is_in_flight(s)` → `waiting | confirming | confirmed | sending | partially_paid`.
- `amount_covers(quoted_amount:Option<f64>, quoted_currency:Option<&str>, actually_paid:Option<f64>, outcome_amount:Option<f64>, outcome_currency:Option<&str>) -> bool`:
  if both `quoted` and `paid` → `paid + 1e-9 >= quoted`;
  else if `quoted` and `outcome` and both currencies present and `eq_ignore_ascii_case` → `outcome + 1e-9 >= quoted`;
  else `false`.
- **`verify_ipn_signature(secret:&str, body:&[u8], signature_hex:&str) -> bool`**: parse body as JSON → recursively **sort object keys** (`sort_json`, arrays recursed, scalars cloned) → `serde_json::to_vec` (compact, key-sorted) → `HMAC-SHA512(secret, sorted_bytes)` hex → same length-check + XOR-fold constant-time compare. Signed payload = **re-serialized sorted-key JSON**, not raw bytes. Header `x-nowpayments-sig`.

### 2.3 `src/services/flutterwave.rs`
`API_BASE = "https://api.flutterwave.com/v3"`.
`initialize_payment(cfg, &InitRequest{email, amount_subunit, currency, tx_ref, order_id, package_key, platform, redirect_url})`:
- POST `{API_BASE}/payments`, `bearer_auth(flutterwave_secret_key)` (empty/missing → `Internal("FLUTTERWAVE_SECRET_KEY not configured")`), `Content-Type: application/json`, body
  `{tx_ref, amount: amount_subunit as f64 / 100.0 (MAJOR units), currency, redirect_url, customer:{email}, meta:{order_id,package_key,platform}, payment_options:"card"}`.
- Parse `{status:String, message:String, data?:{link:Option<String>, tx_ref:Option<String>}}`; require `http.is_success() && status.eq_ignore_ascii_case("success")` else `BadRequest("payment provider declined the request")`; missing data → `Internal`.
`verify_transaction(cfg, tx_ref)`: `tx_ref` must match `[A-Za-z0-9-_]+` else `BadRequest("invalid tx_ref")`; GET `{API_BASE}/transactions/verify_by_reference?tx_ref={tx_ref}` bearer; non-2xx → `BadRequest("flutterwave verify http error")`; `status != success` → `BadRequest("payment verification failed")`; then `select_successful_transaction(data.unwrap_or_default(), tx_ref)`.

`select_successful_transaction(items: Vec<FlutterwaveVerifyData>, tx_ref:&str) -> AppResult<FlutterwaveVerifyData>`: iterate; skip `tx_ref != Some(tx_ref)`; mark `saw_reference`; success = `status.eq_ignore_ascii_case("successful")`; second success → `BadRequest("ambiguous successful transactions")`; if one success → return; if `saw_reference` but none → `BadRequest("payment was not successful")`; else `BadRequest("transaction not found")`.

`amount_matches(order_subunit:i64, paid_amount:Option<f64>) -> bool`: `None`/non-finite → false; `paid_subunit = floor(paid*100)` as i64 (floor, never round); return `paid_subunit >= order_subunit`.

`FlutterwaveVerifyData { id:Option<i64>, tx_ref:Option<String>, amount:Option<f64>, currency:Option<String>, status:Option<String> }`.

---

## 3. Billing engine — `src/services/billing.rs`

### 3.1 Platform wallet
`PlatformWallet { _id, decart_budget_usd, revenue_usd, updated_at }`, collection `platform_wallet` in the **primary DB only**, single doc `_id = "platform"` (`WALLET_ID`), shared across products (one Decart account). Additional string-array fields used: `funded_orders`, `refunded_orders`, `billed_charges`. Arrays are **never sliced/evicted**.
`get_or_create_wallet(db)`: find `_id="platform"`; else upsert `$setOnInsert` of zeroed doc; on lost race return winner; missing after upsert → `Internal`.

`order_operation_key(storage, order_id) = "{CARGO_PKG_NAME}:{storage}:{order_id}"`.
`CARGO_PKG_NAME = "livemorph-backend"` (hyphen, from `Cargo.toml`). **CORRECTION**: an earlier analyst report stated `livemorph_backend` (underscore) — that is wrong; `Cargo.toml` `[package] name = "livemorph-backend"`. The marker is `livemorph-backend:{storage}:{order_id}`.
`{storage}` is `ProductId` Display (`livemorph` / secondary wire id). Product-scoped to survive cross-DB id collisions.

`legacy_wallet_marker_owned_by_order(db, order, storage)`: if the same `_id` exists in the *other* product's `payment_orders` → `Conflict("legacy wallet marker for order '…' is ambiguous across product stores; …")`; else `true`.

### 3.2 Economics formulas
- `order_revenue_usd(cfg, order)`:
  - `currency == "USD"` (case-insens.) → `amount_subunit / 100.0`
  - `currency == "NGN"` → `usd_ngn_rate > 0 ? amount_subunit / (usd_ngn_rate*100) : amount_usd`
  - else → `amount_usd`
- `decart_budget_from_payment(cfg, revenue) = max(revenue * (1 - clamp(platform_margin_ratio, 0, 0.9)), 0)`
- `require_safe_settlement_amounts(revenue, budget)`: all finite, `revenue >= 0`, `budget >= 0`, `budget <= revenue + 1e-7`, else `Internal("unsafe settlement economics rejected (finite revenue >= budget >= 0 required)")`.
- `settlement_amounts_or_legacy(cfg, order, snapshot) -> (revenue, budget, used_legacy_fallback)`: `snapshot.complete_amounts()` (both `Some`, finite, `>= 0`) → use it, flag `false`; else recompute from order and flag `true`.
- `prepaid_decart_seconds = decart_usd_per_second > 0 ? budget / decart_usd_per_second : 0.0`.
- `funding_analysis(cfg, revenue_usd, credits) -> (funded, sold)`: `funded = decart_usd_per_second>0 ? decart_budget_from_payment/decart_usd_per_second : 0`, `sold = credits_per_second>0 ? credits/credits_per_second : 0`.
- `underfunded_packs(cfg) -> Vec<(name, funded, sold)>`: for every token pack use `revenue = min(price_usd, price_ngn_kobo/(usd_ngn_rate*100))` when rate>0 else `0`; plus each ACTIVATION_PLANS entry (`activation:{id}`), each CREDIT_PLANS entry (`credit-plan:{id}`), and `starter-pack`; include when `sold > funded + 1e-9`.
- `validate_production_economics(cfg)`: no-op outside production; else `Err` listing every underfunded entry with the formula sentence.

### 3.3 Plan precedence primitives
- `plan_rank(plan)`: `starter=1, creator=2, pro=3`, anything else (incl. free/`""`) `=0`. Case-insensitive (`to_ascii_lowercase`).
- `entitlement_sort_key(order) -> String` = `format!("{:020}:{}", timestamp_millis(paid_at ?? provisioned_at ?? created_at), order.id)`.
- `plan_change_allowed(current_plan:Option<&str>, current_order_sort:Option<&str>, target_plan, incoming_sort) -> bool`:
  `target_rank > current_rank` **OR** (`target_rank == current_rank` **AND** (`current_order_sort.map(|c| c <= incoming_sort).unwrap_or(true)`)).
- `upgrade_source_is_valid(source:Option<&str>, current:&str, current_order_sort:Option<&str>, target:&str, incoming_sort:&str) -> bool`:
  `source == None` → true; `source.eq_ignore_ascii_case(current)` → true; else need non-empty `current_order_sort`, and `plan_rank(current) > plan_rank(source)` and (`plan_rank(target) > plan_rank(current)` OR `current_sort <= incoming_sort`).
- `extended_expiry(current, paid_at, provisioned_at)` = `base = max(current if current > paid, paid)`; `paid = paid_at ?? provisioned_at ?? now`; result `base + 365 days`.
- Mongo mirrors: `pack_tier_rank_expression(field)` (`$switch` on `$toLower($ifNull(field,""))`: basic 1, starter 2, creator 3, mid 4, pro 5, default 0); `plan_rank_expression()` (`$switch` on `$plan`: starter 1, creator 2, pro 3, default 0);
  `order_guard(order, sort)` = `$or:[{license_order_id: order.id},{license_order_sort:{$exists:false}},{license_order_sort:null},{license_order_sort:{$lte: sort}}]`;
  `plan_write_guard(order, sort, target)` = `$and:[{$expr:{$gte:[target_rank, plan_rank_expression()]}}, {$or:[{$expr:{$gt:[target_rank, plan_rank_expression()]}}, order_guard(...)]}]`.

### 3.4 Test interleave hooks
`LicenseInterleaveStage { BeforeKeyInsert, AfterKeyInsert, BeforeKeyWrite, AfterKeyWrite, AfterUserWrite }`.
`LicenseInterleaveHook = Arc<dyn Fn(&str /*order_id*/, LicenseInterleaveStage) + Send + Sync>`; `set_license_interleave_hook(Option<...>)`; invoked via `tokio::task::block_in_place`. Production installs none.

### 3.5 `settle_and_provision` / `settle_and_provision_in(db, cfg, &mut order, storage) -> AppResult<User>`
`storage` is authoritative (from the collection the order was loaded from; `settle_and_provision` derives it via `ProductId::parse(order.product).unwrap_or(LiveMorph)`).

1. **Already provisioned** (`order.status == "provisioned"`): load user (404 `user` if absent). If secondary → `apply_secondary_entitlements`; on `Some(ak)` set `order.access_key_plain`, `order.plan`; errors only logged. If `kind=="activation"` and no plaintext → `recover_activation_secret_for_order`. Then `grant_referral_reward_after_purchase(db,cfg,storage,order.user_id)`. Return user.
2. Status must be `paid` or `provisioning`, else `BadRequest("order status is '{s}', expected paid")`.
3. Load raw order doc; `snapshot = decode_settlement_snapshot(doc)`; `(revenue, budget, _) = settlement_amounts_or_legacy`; `require_safe_settlement_amounts`.
4. **Claim loop** (≤3 attempts, 200 ms sleep between):
   - CAS `{_id, status:"paid"}` → `$set {status:"provisioning", claimed_at: now, revenue_usd, decart_budget_usd, prepaid_decart_seconds}`. `matched_count == 1` → break with `now_claim`.
   - Reload. If `provisioned` → return user.
   - If `provisioning` and `now - (claimed_at ?? created_at) > 120 s`: CAS `{_id, status:"provisioning", claimed_at: latest.claimed_at}` → `{status:"paid"}`; on match set local status paid and retry.
   - `attempts >= 3` → `Conflict("order provision in progress")`.
5. Load user (`NotFound("user")`).
6. **Upgrade source validation** (secondary & `kind=="upgrade"`): read `raw_secondary_users` doc; `current = plan ?? "starter"`, `current_sort = license_order_sort`; `target = order.plan ?? order.package_key`; `incoming_sort = entitlement_sort_key(order)`; if `!upgrade_source_is_valid(...)` → CAS order `$set {status:"refund_required", refund_revoke_credits:false, refund_reason:"upgrade source plan changed: expected {source}, current {current}"}` and `Conflict("your plan changed after this upgrade order was created — the order is flagged for refund")`.
7. **Starter-pack single claim** (secondary & `kind=="starter_pack"`): user `update_one({_id, $or:[{starter_pack_order_id: order.id}, {starter_pack:{$ne:true}, starter_pack_order_id:{$exists:false}}]}, $set {starter_pack:true, starter_pack_order_id:order.id, updated_at})`. `matched_count == 0` → order `$set {status:"refund_required", refund_revoke_credits:false, refund_reason:"starter pack already claimed on this account"}` + `Conflict("starter pack already claimed — this order is flagged for refund")`.
8. **Fund wallet once**: `get_or_create_wallet`; `operation = order_operation_key(storage, order.id)`; `legacy_funded` = wallet `funded_orders` contains bare `order.id` **and** `legacy_wallet_marker_owned_by_order`. Filter = `{_id:"platform", funded_orders:{$nin:[operation, order.id]}}` when legacy_funded else `{_id:"platform", funded_orders:{$ne: operation}}`; update `$inc {decart_budget_usd: budget, revenue_usd: revenue}`, `$push {funded_orders: operation}`, `$set {updated_at}`.
9. **Credit user once**: `find_one_and_update({_id:user, provisioned_orders:{$nin:[operation, order.id]}}, {$inc:{credit_balance: order.credits}, $push:{provisioned_orders: operation}, $set:{updated_at}})` returning After. On `Some(u)`: `balance_after = u.total_credits()`, `user = u`, insert ledger `{_id: new_id(), user_id, delta: order.credits, balance_after, kind:"purchase", ref_id: order.id, note: "settled pack={package_key} revenue_usd={:.4} decart_budget_usd={:.4} prepaid_secs={:.1}", created_at}` — `E11000` swallowed, other errors logged only.
10. **Pack tier** (only when `order.kind.is_none()`): `new_rank` from `package_key` (`basic`1, `starter`2, `mid`4, `pro`5, else 0); update `{_id: user, $expr:{$gt:[new_rank, {$max:[pack_tier_rank_expression("$tier"), pack_tier_rank_expression("$plan")]}]}}` → `$set {tier: package_key, plan: package_key, updated_at}` (only upgrades).
11. Order `$set {credit_applied:true}` (observability).
12. **Finalize**: local `order.status="provisioned"`, `order.provisioned_at = now`; CAS `{_id, status:"provisioning", claimed_at: now_claim}` → `$set {status:"provisioned", provisioned_at, revenue_usd, decart_budget_usd, prepaid_decart_seconds}`. `matched_count==0` → log + return fresh user (no compensation).
13. Secondary → `apply_secondary_entitlements` (failures logged, never fatal; `Some(ak)` → in-memory plaintext/plan). Activation without plaintext → `recover_activation_secret_for_order`.
14. `grant_referral_reward_after_purchase(db, cfg, storage, order.user_id)`.
15. Return reloaded user.

### 3.6 Entitlement appliers
`apply_secondary_entitlements(db,cfg,users_coll,&mut order,&user) -> AppResult<Option<AccessKey>>` dispatches on `order.kind`:
- `"activation"` → `ensure_activation_key`
- `"upgrade"` → if `order.plan` present: `apply_upgrade(db,cfg,order,target)`; returns `None`
- `"starter_pack"` → same claim update as step 7, then order `$set {entitlement_applied:true, entitlement_status:"applied"}`; `None`
- `"renew"` → `apply_renewal`, then `$set {entitlement_applied:true, entitlement_status:"applied"}`; `None`
- other → `None`

**`ensure_activation_key`**: if an active key exists for the user: expired (`expires_at <= now`) → deactivate (`active:false, deactivated_reason:"expired"`) and fall through to mint; else `apply_activation_to_key(order, existing)` → `None`.
Else: load raw user; if `!plan_change_allowed(user.plan, user.license_order_sort, order.package_key, sort)` → `mark_entitlement_superseded` → `None`. Build `AccessKey::new(plan, order.credits)`, then override `key = activation_plaintext_for_order(cfg,order)`, `key_hash = hash_token(key)`, `user_id`, `credits_granted = 0.0`, `expires_at = extended_expiry(None, paid_at, provisioned_at)`; add fields `license_order_id=order.id`, `license_order_sort=sort`, `activation_order_id=order.id`, `secret_version:"order-derived-v1"`, `applied_entitlement_orders:[order.id]`. Insert; `E11000` → find the winning active key, `apply_activation_to_key`, return `None`. Then `apply_user_plan(order, plan, Some(hash))`; if false → `finalize_license_writes` (winner → sync order `access_key_hash`/`plan` from user, return `Some(ak)`; else `None`). Then `finalize_license_writes`; winner → mirror order fields from user, `Some(ak)`; loser → `None`.

**`apply_activation_to_key(db,cfg,order,key_doc)`** (about 130 lines):
- `same_order_recovery = key.license_order_id == order.id && key.activation_order_id == order.id`.
- `key_hash = same_order_recovery ? previous : (kind=="activation" ? hash_token(plaintext_for_order) : previous)`.
- `new_expiry = extended_expiry(key.expires_at, paid_at, provisioned_at)`.
- If `same_order_recovery`: update `{_id, active:true, license_order_id:order.id, activation_order_id:order.id}` `$addToSet {applied_entitlement_orders: order.id}` `$set {updated_at}`.
- Else: update `{_id, active:true, applied_entitlement_orders:{$ne:order.id}, $and:[plan_write_guard(order, sort, order.package_key)]}` → `$set {plan: order.package_key, expires_at: new_expiry, key_hash, activation_order_id: order.id, secret_version:"order-derived-v1", license_order_id: order.id, license_order_sort: sort, updated_at}` + `$push {applied_entitlement_orders}`.
- `apply_user_plan(order, order.package_key, Some(key_hash))`; if key write matched but user write failed and not same-order recovery → **rollback** `{_id, license_order_id: order.id}` restoring plan/expiry/key_hash/activation_order_id/license_order_id/license_order_sort, `$pull applied_entitlement_orders`.
- `synchronize_user_to_license`, `finalize_license_writes`; winner → mirror `access_key_hash`/`plan` from user onto the order.

**`apply_user_plan(db,order,target,key_hash:Option<&str>) -> AppResult<bool>`**: `$set {plan: target, license_order_id: order.id, license_order_sort: sort, product:"secondary", updated_at}` (+ `access_key_hash` if given), filter `{_id: order.user_id, applied_entitlement_orders:{$ne: order.id}, $and:[plan_write_guard(order, sort, target)]}`, `$push applied_entitlement_orders`. On 0 matches return `true` only if the marker already lists the order.

**`apply_user_license_order(db,order,key_hash)`**: filter `{_id, applied_entitlement_orders:{$ne: order.id}, $and:[order_guard(order, sort)]}` → `$set {access_key_hash, license_order_id, license_order_sort, updated_at}` + `$push` marker.

**`apply_upgrade(db,cfg,order,target)`**: require an active key else `NotFound("active license for upgrade")`. Hook BeforeKeyWrite. `keys.update_one({user_id, active:true, applied_entitlement_orders:{$ne:order.id}, $and:[plan_write_guard(order,sort,target)]}, $set {plan:target, license_order_id:order.id, license_order_sort:sort, updated_at} + $push marker)`. Hook AfterKeyWrite. Re-read active key hash (`NotFound` if gone). `apply_user_plan(order,target,Some(hash))`. Hook AfterUserWrite. `finalize_license_writes`.

**`apply_renewal(db,order)`** (≤8 loop iterations):
- find active key, else `NotFound("active license for renewal")`.
- If `applied_entitlement_orders` contains order.id → `apply_user_license_order` with existing hash → return.
- If `license_order_id == order.id` (legacy recovery) → `update_one({_id, active:true, license_order_id:order.id}, $addToSet {applied_entitlement_orders: order.id} + $set updated_at)`; on match → `apply_user_license_order` → return; on miss retry loop.
- `new_expiry = extended_expiry(key.expires_at, paid_at, provisioned_at)`; `new_order_id/new_sort` = order's when `current_sort <= sort` (or current_sort absent) else keep existing.
- CAS filter `{_id, active:true, applied_entitlement_orders:{$ne:order.id}, expires_at: <current cloned BSON or null>, license_order_sort: <current or null>}` → `$set {expires_at:new_expiry, license_order_id:new_order_id, license_order_sort:new_sort, updated_at}` + `$push marker`. On match → `apply_user_license_order`, return.
- Exhausted → `Conflict("renewal could not be applied after concurrent license changes; retry the order")`.

**`synchronize_user_to_license(db, user_id, key_id) -> AppResult<bool>`**: find key `{_id, user_id, active:true}` → `false` if absent; user doc → `false` if absent. `key_rank = plan_rank(key.plan)`, `user_rank = plan_rank(user.plan)`. `explicit_unordered_key = license_order_sort empty && license_order_id empty`. Ordering guard: none if `explicit_unordered_key || key_rank > user_rank`; else `$or:[{license_order_sort:{$exists:false}},{license_order_sort:null},{license_order_sort:{$lte: sort}},{license_order_id: order_id},{access_key_hash: key_hash}]`. `$set {plan: key.plan, access_key_hash: key_hash, updated_at}` + `license_order_sort`/`license_order_id` when non-empty. Filter `{_id}` + (unless explicit_unordered) `$expr:{$gte:[key_rank, plan_rank_expression()]}` + the `$or`. Explicit-unordered also `$unset {license_order_id:"", license_order_sort:""}`. Returns `true` on update, else `true` if the user already has `plan` + `access_key_hash` equal.

**`reconcile_license_divergence(db,_cfg,user_id) -> AppResult<Option<String>>`** (≤8 iterations): read active key + user. `key_wins = key_rank > user_rank || (key_rank == user_rank && key_sort non-empty && key_sort >= user_sort)`. If key wins and all four fields already equal → return `Some(key_order)`; else `synchronize_user_to_license` → `Some(key_order)`, else loop. If user wins and `user_order`/`user_plan` empty → `None`. Load winner order `{_id: user_order, user_id}` (else `None`); `target = winner.package_key`; if `plan_rank(target) < plan_rank(user_plan)` → `None`. `new_expiry` = extended if winner `kind=="activation"` **and** winner.id != key_order, else keep current expiry (prevents double 365-day). `winner_hash` = user_hash for activation else key_hash; empty → `None`. Update key `{_id, active:true, plan: key_plan, $expr:{$gte:[plan_rank(target), plan_rank_expression()]}}` → `$set {plan:target, license_order_id:user_order, license_order_sort:user_sort, updated_at}` (+ activation extras `key_hash`, `activation_order_id`, `secret_version`, `expires_at`) + `$addToSet {applied_entitlement_orders: user_order}`. 0 match → loop. For activation also `$set {access_key_hash}` on the order and, if hashes differ, on the user (`{_id, plan:user_plan, license_order_id:user_order}`). Return `Some(user_order)`.

**`finalize_license_writes(db,cfg,order) -> AppResult<bool>`**: `winner = reconcile_license_divergence(order.user_id)`. If `winner == order.id` → order `$set {entitlement_applied:true, entitlement_status:"applied"}`, `supersede_newer_lower_rank_orders`, `true`; else `mark_entitlement_superseded` (`$set {entitlement_status:"superseded", entitlement_applied:false}`) and `false`.

**`supersede_newer_lower_rank_orders(db, winner)`**: `lower_plans` = `[starter, creator, pro]` with rank < `plan_rank(winner.package_key)`; if empty return. Find secondary orders `{user_id, _id:{$ne: winner.id}, kind:{$in:["activation","upgrade"]}, package_key:{$in: lower_plans}, entitlement_applied:true}`; each with `entitlement_sort_key(candidate) > entitlement_sort_key(winner)` → mark superseded.

### 3.7 Activation secret recovery
`recover_activation_secret_for_order(db,cfg,order)`: only `kind=="activation"`; find the user's active key (else `None`); delegate with `fallback_order = Some(order)`.
`recover_activation_secret_for_key(db,cfg,user_id,key_id)`: key `{_id, user_id, active:true}` else `None`; delegate with `fallback_order = None`.
`recover_activation_secret_with_document`: locate the activation order by `activation_order_id` (+`user_id`); else by `{user_id, kind:"activation", status:"provisioned", access_key_hash: key.key_hash}`; else fallback order if `key.license_order_id == fallback.id || fallback.access_key_hash == key.key_hash`. Require `kind=="activation" && status=="provisioned"` else `None`. Compute plaintext + `derived_hash`. If key hash matches → return plaintext. If key is **bound** (`device_id` non-empty) or has `secret_delivered_at` → `None`. Else rotate: CAS `{_id, active:true, key_hash: old}` → `$set {key_hash: derived_hash, activation_order_id, secret_version:"order-derived-v1", updated_at}`; 0 match → `None`. Then order `$set access_key_hash = derived_hash`; `synchronize_user_to_license` false → `Conflict("activation secret rotated but user/license reconciliation was rejected; retry recovery")`. Return plaintext.

### 3.8 Wallet reversal (refund economics)
`reverse_wallet_for_refund(db,cfg,order)` → `storage = ProductId::parse(order.product).unwrap_or(LiveMorph)`.
`reverse_wallet_for_refund_in(db,cfg,order,storage)`:
1. Read raw order. If `refund_revoke_credits == false` **or** (`order.status=="refunded"` and `credit_applied == false`) → CAS `{_id, status:"refunded"}` `$set {wallet_reversed_at: now, wallet_reversal_status:"skipped_credit_free"}`, return (this check runs **before** the legacy fallback).
2. `snapshot = load_settlement_snapshot_in` (`NotFound("order")` if missing row); `(revenue,budget,legacy) = settlement_amounts_or_legacy`; `require_safe_settlement_amounts`.
3. `get_or_create_wallet`; `operation = order_operation_key(storage, order.id)`. Read wallet doc; `bare_marker_present` = `refunded_orders` or `funded_orders` contains bare `order.id`; `legacy_marker_owned` = `bare_marker_present && legacy_wallet_marker_owned_by_order` (may `Conflict`).
4. If `refunded_orders` contains `operation` or legacy → order `$set {wallet_reversed_at}`, return.
5. `was_funded` = `funded_orders` contains `operation` or legacy. If `!was_funded && !legacy` → order `$set {wallet_reversed_at, wallet_reversal_status:"skipped_unfunded"}` (log error), return.
6. Wallet pipeline: `{_id:"platform", refunded_orders:{$ne: operation}}` → `$set {decart_budget_usd: max(ifNull-<budget>,0), revenue_usd: max(ifNull-<revenue>,0), refunded_orders: concatArrays(ifNull [], [operation]), updated_at}`.
7. Order `$set {wallet_reversed_at, wallet_reversal_status:"reversed"}`.

### 3.9 Decart budget debit
`platform_budget_enforced(cfg) = cfg.is_production() || !cfg.allow_credits_adjust`.
`debit_decart_budget(db,cfg,seconds,charge_id)`:
- skip if not enforced, `seconds <= 0`, or `cost = seconds*decart_usd_per_second <= 0`.
- `update_one({_id:"platform", billed_charges:{$ne: charge_id}, decart_budget_usd:{$gte: cost}}, {$inc:{decart_budget_usd:-cost}, $push:{billed_charges: charge_id}, $set:{updated_at}})`.
- 0 match → `get_or_create_wallet`; if wallet already contains `charge_id` → `Ok` (duplicate no-op); else retry; still 0 and charge absent → `PaymentRequired("platform Decart budget exhausted — top up Decart account / wait for new purchases")`.

### 3.10 Orphan reconciler (audit only)
`reconcile_orphaned_provisions(db,_cfg) -> AppResult<usize>`: for each DB (`secondary ∈ [false,true]`) iterate `payment_orders {status:"provisioned", credit_applied:true}`; if a ledger row `{ref_id: order.id, kind:"purchase"}` exists skip; if user missing skip; else insert audit doc `{_id:new_id(), user_id, delta: order.credits, balance_after: user.total_credits(), balance_after_basis:"current_at_reconciliation", kind:"purchase", ref_id: order.id, note:"reconciled audit row after crash; balance_after is the current balance observed at reconciliation, not the historical post-purchase balance", created_at}`; duplicate-key ignored; count fixed. **Never** re-increments the user.

### 3.11 Entitlement revocation on refund
`revoke_secondary_entitlement_for_refund(db, order)`:
- `starter_pack` → user `update_one({_id, starter_pack_order_id: order.id}, {$unset:{starter_pack:"", starter_pack_order_id:""}, $set:{updated_at}})`.
- `activation|upgrade|renew` → keys filter `{user_id, active:true, license_order_id: order.id}`; for activation with `order.access_key_hash`, filter becomes `{user_id, active:true, $or:[{license_order_id: order.id},{key_hash: hash, $and:[{$or:[{license_order_id:{$exists:false}},{license_order_id:null}]}]}]}`; `update_many` `$set {active:false, deactivated_reason:"refunded", refunded_order_id: order.id, updated_at}`. Then user filter `{_id, license_order_id: order.id}` (same hash-based `$or` widening for activation) → `$unset {access_key_hash, plan, license_order_id, license_order_sort}`, `$set {tier:"free", refunded_license_order_id: order.id, updated_at}`.

---

## 4. Order engine — `src/services/orders.rs`

- `set_plan_order_provider_init_hook(Option<Arc<dyn Fn(&str,&str,&str)->Option<AppResult<()>> + Send + Sync>>)`; `plan_order_provider_init(kind, plan, provider)` returns the hook's `Option<AppResult<()>>` when installed (test seam; if it returns `Some`, the real provider call is skipped).
- `resolve_pricing(kind, plan) -> Option<(f64,f64)>`: `starter_pack` → `STARTER_PACK`; `credits|plan` → `credit_plan`; `activation|renew|upgrade` → `activation_plan`; else `None`.
- `normalize_provider(p)`: lowercase; `crypto|usdt|nowpayments` → `"nowpayments"`; `flutterwave|fw` → `"flutterwave"`; else the lowercased string.
- `CreatedOrder { order, authorization_url, pay_address, pay_amount, pay_currency, network, crypto_status, reference, dev_mode }`.

`create_plan_order(db, cfg:&Arc<Config>, req, auth, kind, plan, provider) -> AppResult<CreatedOrder>`:
1. `product = ProductId::from_request(req)`; `provider = normalize_provider(provider)`.
2. Load user in product DB; missing → `NotFound("user")`.
3. If `kind == "upgrade"`: `current = user.plan ?? "starter"`; equal (case-insens.) to `plan` → `BadRequest("you are already on the requested plan")`; `source_plan = Some(current)`; price = `upgrade_pricing(current, plan)`, else fallback `activation_plan(plan)` else `(0,0)`. Else `resolve_pricing(kind,plan)` else `BadRequest("unknown plan for this purchase type")`.
4. Reject `!(dollars finite && >0) || !(credits finite && >0)` → `BadRequest("unknown plan for this purchase type")`.
5. `currency = provider=="nowpayments" ? "USD" : cfg.paystack_currency`; `amount_subunit = currency NGN ? round(dollars*usd_ngn_rate*100) : round(dollars*100)` (i64).
6. Insert order **before** provider init with: `_id = order_id = new_id()`, `user_id`, `product`, `package_key = plan`, `credits`, `amount_usd = dollars`, `amount_subunit`, `currency`, `provider`, `status:"creating"`, `provider_ref = Some(order_id)`, all other provider fields `None`, `kind: Some(kind)`, `plan: Some(plan)`, `source_plan`, `device_id: None`, `created_at`, rest `None`.
7. Provider init (skipped if the test hook returns `Some(outcome)`):
   - `paystack`: missing `paystack_secret_key` → `BadRequest("paystack payments are not configured on this host")`. On success: `provider_ref = init.reference`, `authorization_url`, `provider_access_code`. On error and **non-production** → dev fallback: `provider_ref = order_id`, `dev_mode = true`. On error in production → propagate.
   - `nowpayments`: missing/empty key → `BadRequest("crypto payments are not configured on this host")`. `pay_cur = cfg.nowpayments_default_pay_currency`. `create_invoice(cfg, dollars, order_id, "{product} {kind} {plan} (${(dollars*100).round()/100})", pay_cur)`. Set `provider_ref = invoice.payment_id`, `pay_address`, `pay_amount`, `pay_currency = invoice.pay_currency ?? pay_cur`, `network`, `crypto_status = invoice.payment_status`, `currency = "USD"`, `amount_subunit = round(dollars*100)`.
   - `flutterwave`: missing/empty secret → `BadRequest("flutterwave payments are not configured on this host")`. `redirect_url = cfg.paystack_callback_url (non-empty) ?? "{public_base_url trimmed}/api/v1/payments/callback/paystack"`. `initialize_payment(... tx_ref = order_id ...)`; `provider_ref = init.tx_ref ?? order_id`; `authorization_url = init.link`.
   - other → `BadRequest("unsupported provider: {p}")`.
8. Success: `dev_mode = Some(true)` when dev else `None`; update `{_id, status:"creating"}` → `$set {status:"pending", provider_ref, provider_access_code, authorization_url, pay_address, pay_amount, pay_currency, network, crypto_status, currency, amount_subunit, dev_mode}`.
9. Failure: best-effort `{_id, status:"creating"}` → `$set {status:"failed", end_reason:"provider_init_failed"}`; return the error.

`created_order_json(c)` → `{ok:true, order_id, kind, plan, credits, amount_usd, amount_subunit, currency, provider, status, product, dev_mode, authorization_url, reference, pay_address, pay_amount, pay_currency, network, crypto_status}`.

---

## 5. `src/routes/activation.rs` (all `require_user`)

`PayBody { plan_id?, plan?, target_plan?, method?, email? }`.
`resolved_plan(body, fallback)` = `target_plan ?? plan_id ?? plan ?? fallback`.
`purchase_kind_allowed(product, kind)` = `true` unless `kind ∈ {activation, starter_pack, upgrade, renew, credits}`, in which case `product == Secondary`. (`token_pack` is allowed on both.)

`pay_kind(db, cfg, req, kind, plan, provider)`:
1. Rate limit IP `"order-create"` 10/60 → 429 `"too many order attempts"`.
2. `!purchase_kind_allowed(product(req), kind)` → `Forbidden("this purchase kind is only available on the secondary product")`.
3. `provider ∉ {paystack, nowpayments, flutterwave}` → `BadRequest("unsupported payment provider")`.
4. plan empty, `len > 32`, or any char not ASCII alnum/`-`/`_` → `BadRequest("invalid plan id")`.
5. `kind == "starter_pack"` forces `plan = "starter"`.
6. `require_user`.
7. `kind == "starter_pack"`: count users `{_id: user, starter_pack: true}` in the product DB; `> 0` → `Conflict("starter pack already claimed — pick an upgrade plan")`.
8. `create_plan_order(...)` → `200` with `created_order_json`.

Routes (all `POST`, body `PayBody` unless noted):
| path | kind | fallback plan | provider |
|---|---|---|---|
| `/starter-pack/pay` | starter_pack | `"starter"` | paystack |
| `/starter-pack/pay-flutterwave` | starter_pack | `"starter"` | flutterwave |
| `/starter-pack/pay-crypto` | starter_pack | `"starter"` | nowpayments |
| `/activation/pay` | activation | `"creator"` | paystack |
| `/activation/pay-flutterwave` | activation | `"creator"` | flutterwave |
| `/activation/pay-crypto` | activation | `"creator"` | nowpayments |
| `/activation/pay-nowpayments` | activation | `"creator"` | nowpayments |
| `/upgrade/pay` | upgrade | `"creator"` | paystack |
| `/upgrade/pay-flutterwave` | upgrade | `"creator"` | flutterwave |
| `/upgrade/pay-crypto` | upgrade | `"creator"` | nowpayments |
| `/renew` | renew | `"starter"` | paystack |
| `/credits/purchase` | credits | `"starter"` | `body.method ?? "paystack"` |
| `/credits/purchase-flutterwave` | credits | `"starter"` | flutterwave |
| `/credits/pay-crypto` | credits | `"starter"` | nowpayments |

`GET /starter-pack/status` (auth): product must be Secondary else `Forbidden("starter pack is only available on the secondary product")`. Latest order `{user_id, kind:"starter_pack"}` sorted `created_at:-1`. Absent → `status:"none", credits:0.0, plan:"starter", order_id:""`. Map: `provisioned|paid` → `"approved"`; `pending|provisioning` → `"pending"`; `failed|refunded|cancelled` → `"rejected"`; else `"none"`. Response `{status, credits, plan, order_id, product}`.

`POST /starter-pack/confirm-crypto` and `POST /activation/confirm-crypto` → `confirm_crypto_impl`:
`CryptoConfirmBody { payment_id?, tx_id?, order_id?, proof_path?, proof_image? }`.
1. auth; product must be Secondary else `Forbidden("this purchase kind is only available on the secondary product")`.
2. Rate limit IP `"confirm-crypto"` 10/60 → 429 `"too many confirm attempts — try again in 60 seconds"`.
3. `payment_id = trim(payment_id ?? tx_id)` non-empty else `BadRequest("payment_id required")`.
4. Find order `{user_id, provider_ref: payment_id}` else `NotFound("order")`.
5. `inv = nowpayments::get_payment_status(cfg, provider_ref)`; `status = inv.payment_status`.
6. Build `$set {crypto_status: status}`; add `proof_path` (trimmed, `chars().count() <= 512`) and `proof_image` (trimmed, `len <= 1_000_000` bytes) when provided.
7. If `is_paid(status)`: if `amount_covers(order.pay_amount, order.pay_currency, inv.actually_paid, inv.outcome_amount, inv.outcome_currency)` → CAS `{_id, status:{$in:["pending","creating"]}}` → `$set {status:"paid", crypto_status}`. Else no transition.
   Else if `is_terminal_failure(status)` → CAS `{_id, status:{$in:["pending","creating","paid"]}}` → `$set {status:"failed", crypto_status}`.
   Else update `{_id}` → `$set set`.
8. Re-read order status (default `"pending"`); respond `{ok:true, payment_id: provider_ref, status, order_status, product}`.

`GET /activation/nowpayments-status/{payment_id}`: auth; rate limit IP `"nowpayments-status"` 20/60 → 429 `"too many status polls — try again in 60 seconds"`. Ownership: order `{provider_ref: payment_id, user_id}` in the request product's DB, else `NotFound("payment")`. `get_payment_status` → `{payment_id, status, pay_amount, pay_currency}`.

---

## 6. `src/routes/keys.rs` (Secondary only; `require_user` + `require_secondary`)

`require_secondary` → `BadRequest("license keys are only supported for the secondary product")` when not Secondary.
`resolve_license_key(body)` = `(key ?? access_key).trim().to_uppercase()` or `""`.
`resolve_device_id(req, body_device)`: trimmed non-empty body value wins; else headers `x-device-id` / `X-Device-Id`, trimmed non-empty; each capped at 128 chars (`chars().take(128)`); else `""`.
`expires_at_string(Option<DateTime>)` = RFC3339 or `None`.

### 6.1 `POST /keys/validate` — body `{key?, access_key?, device_id?, user_id?}`
1. auth; secondary check. Rate limit IP `"sec_key_validate"` 10/60 → 429 `"too many validation attempts — try again in 60 seconds"`.
2. Empty key → `BadRequest("license key required (send \`key\` or \`access_key\`)")`.
3. `key_hash = hash_token(key)`. Empty `device_id` → `BadRequest("device_id required for activation — client must send a stable machine id")`.
4. If `body.user_id` non-empty and `!= auth.user_id` → `Forbidden("user_id does not match authenticated session")`.
5. Read-only checks: `find_one {key_hash, active:true}` else `NotFound("invalid or inactive license key")`. `expires_at < now` → `Forbidden("license key has expired — please renew")`. `user_id` non-empty and ≠ auth → `Forbidden("this license key is already bound to another account")`. `device_id` bound non-empty and ≠ supplied → `Forbidden("this license is activated on another device — sign in on the original device or contact support to transfer")`.
6. **Grant-bearing key** (`credits_granted > 0 && user_id == ""`): find the account's prior active key `{user_id: auth, active:true, _id:{$ne: ak.id}}`; if present → `key_replacement_read_interleave(ak.id, user_id)`; then CAS-retire that exact prior document snapshot: filter `{_id: previous_id, user_id, active:true, key_hash, plan, device_id, activated_at, updated_at, credits_granted, credits_consumed, license_order_id, license_order_sort}` (each compared to the read value, `Null` when absent) → `$set {active:false, deactivated_reason:"replaced_by_key", replaced_by_key_id: ak.id, updated_at}`. 0 match → `Conflict("active license changed during replacement; retry activation")`. Then `key_replacement_interleave(ak.id, user_id)`.
   Claim: `find_one_and_update({key_hash, active:true, credits_granted:{$gt:0.0}}, {$set:{user_id, device_id, activated_at, credits_granted:0.0, credits_consumed: ak.credits_granted}})`. DB error → `restore_prior_licenses_after_failed_claim(...)`.
   Matched → `grant = ak.credits_granted` **exactly**. Miss → re-read `{key_hash, active:true}`; gone → `NotFound` via restore path; if `latest.credits_granted > 0 || (latest.user_id non-empty && ≠ auth)` → `Conflict("license key was activated concurrently by another request")` via restore path; device mismatch → `Forbidden` via restore path; else `grant = 0.0`.
7. **Zero-grant key**: `claim_zero_grant_binding(db, ak.id, user_id, device_id, now)` — CAS `{_id, active:true, $and:[{$or:[user_id missing, "", self]},{$or:[device_id missing, null, ""]}]}` → `$set {device_id, user_id, activated_at}`. Miss → re-read `{_id, active:true}` (else `NotFound`); other user → `Conflict("license key was activated concurrently by another request")`; other device → `Forbidden(...)` same text as above.
   Then resume: if `ak.credits_consumed > 0 && ak.user_id == auth` and the user lacks marker `redeemed_access_keys: ak.id` → `grant = ak.credits_consumed`.
8. Load user (`NotFound("user")`). If `grant > 0`: `find_one_and_update({_id, redeemed_access_keys:{$ne: ak.id}}, {$inc:{credit_balance: grant}, $push:{redeemed_access_keys: ak.id}, $set:{product:"secondary", device_id, updated_at}})`. On `Some(u)` insert ledger `{_id:new_id(), user_id, delta: grant, balance_after: u.total_credits(), kind:"access_key", ref_id: ak.id, note:"plan={ak.plan}", created_at}` (only warn on non-duplicate errors). Else (grant 0): update user `$set {product:"secondary", device_id, updated_at}`.
9. Re-read key by `_id` (fallback to the earlier value) → `synchronize_user_to_license(db, user_id, ak.id)`; re-read user.
10. Response:
```json
{"ok":true,"valid":true,"access_key":key,"key":key,"plan":ak.plan,
 "device_id": bound_device, "expires_at": <rfc3339|null>,
 "credits":{"total":user.total_credits(),"used":0.0,"remaining":user.total_credits(),
            "credit_balance":user.credit_balance,"bonus_balance":user.bonus_balance,"plan":ak.plan},
 "product":"secondary"}
```
(`bound_device` = persisted key `device_id` if non-empty else the supplied one.)

`restore_prior_licenses_after_failed_claim(db, user_id, replacement_key_id, retired_ids, original_error)`: no retired ids → original error. If a `count_documents {user_id, active:true} > 0` → original error; count error → `Internal("license replacement failed and prior-license recovery could not be verified; retry")`. `update_many({_id:{$in: retired}, user_id, active:false, deactivated_reason:"replaced_by_key", replaced_by_key_id: replacement}, {$set:{active:true, updated_at}, $unset:{deactivated_reason:"", replaced_by_key_id:""}})`. `E11000` and another active key exists → original error; other failure → `Internal("license replacement failed and prior-license restoration also failed; retry")`.

### 6.2 `POST /keys/lookup` — body `{key?, access_key?, device_id?, user_id?}`
auth + secondary; rate limit IP `"sec_key_lookup"` 10/60 → 429 `"too many lookup attempts — try again in 60 seconds"`. `key = trim().to_uppercase()` or `""`. Lookup by `{key_hash, active:true}` when key supplied; else fall back to own active key `{user_id, active:true}`. None → `{found:false, active:false, expired:false}`.
Found: `expired = expires_at < now`; `own = user_id non-empty && == auth`. If key supplied and not own → `{found:false}` only. Recover plaintext via `recover_activation_secret_for_key(db,cfg,user_id,ak.id)`; output key = recovered ?? (supplied key if any) ?? `""`.
Response `{found:true, active, expired, key, access_key, plan, device_id (own only else null), user_id (own only else null), expires_at}`.

### 6.3 `GET /keys/status?key=&device_id=` and `POST /keys/status` (body `LookupBody`)
auth + secondary; rate limit IP `"sec_key_status"` 10/60 → 429 `"too many status attempts — try again in 60 seconds"`. `device_check` = trimmed non-empty supplied device. `key` trimmed/uppercased; `key_supplied` = non-empty. Lookup by hash if supplied else own active.
Found: `expired`; `own`. `key_supplied && !own` → `{valid:false, found:false, expired:false, product:"secondary"}`. If own and both bound device and supplied device non-empty and unequal → `{valid:false, found:true, reason:"device_mismatch", expired, product}`. Else `{valid: active && !expired && (user_id empty || user_id == auth), found:true, expired, access_key: supplied key or "", plan, device_id (own only else null), expires_at, activated_at (rfc3339|null), product}`.
None → `{valid:false, found:false, expired:false, product}`.

### 6.4 `POST /keys/dev-issue` — body `{plan?, credits?, admin_secret?}`
Production → `Forbidden("dev-issue disabled in production")`. Rate limit IP `"dev-issue"` 5/60. Admin secret constant-time compare (`expected.is_empty() || !ct_eq` → `Forbidden("admin secret required")`). `plan ?? "starter"`; `credits ?? activation_plan(plan).credits ?? 1000.0`, clamped `[0.0, 50000.0]`. `AccessKey::new(plan, credits)` inserted. Response `{ok:true, key, plan, credits_granted}`.

### 6.5 Test seams
`set_key_replacement_interleave_hook(Option<Arc<dyn Fn(&str,&str)+Send+Sync>>)` → called `(replacement_key_id, user_id)` after retiring the prior key.
`set_key_replacement_read_interleave_hook(...)` → called after reading the prior active key, before retiring.

---

## 7. `src/routes/credits.rs`

### 7.1 `GET /credits/balance` (auth)
Loads user in product DB (`NotFound("user")`). Response `{credit_balance, bonus_balance, total: total_credits(), credits: total_credits(), product, plan}`.

### 7.2 `POST /credits/add` — body `{amount?, set_total?, admin_secret?, user_email?, credit_key?}`
1. `product = from_request`; rate limit IP `"credits-add"` 10/60 → 429 `"too many credit redemption attempts — try again in 60 seconds"`.
2. **Credit-key branch** (`credit_key` present, no admin secret needed):
   - `key = trim().to_uppercase()`; empty → `BadRequest("credit_key is empty")`.
   - auth; load user; `key_hash = hash_token(key)`; `credit_keys` coll for product.
   - `find_one {key_hash, product}` else `Conflict("credit key is invalid or has already been used")`.
   - `used` and owner ≠ self → same `Conflict`.
   - If not used: CAS `find_one_and_update({key_hash, product, used:false}, {$set:{used:true, user_id, redeemed_at: now}})`; `None` → same `Conflict`.
   - `credits` read as f64, else Int32/Int64 coerced; non-finite or `<= 0` → `Internal("credit key has no balance")`.
   - `find_one_and_update({_id: user, redeemed_credit_keys:{$ne: key_hash}}, {$inc:{credit_balance: credits}, $push:{redeemed_credit_keys: key_hash}, $set:{updated_at}})`; `None` → `Conflict("credit key is invalid or has already been used")`.
   - Ledger `{delta: credits, balance_after: fresh.total_credits(), kind:"credit_key", ref_id: key_hash (hash only), note:"manual credit key redemption", created_at}` (duplicate swallowed).
   - Response `{ok:true, already:false, credits_added: credits, credit_balance, bonus_balance, total, balance: public_view, product}`.
3. **Admin branch**:
   - `admin_credit_mutation_allowed(cfg) = !cfg.is_production()`; false → `Forbidden("admin credit mutations are disabled in production")`.
   - Rate limit IP `"admin-secret"` 5/60 → 429 `"too many admin attempts — try again in 60 seconds"`.
   - Admin secret **always** required (`expected non-empty && ct_eq`) else `Forbidden("admin secret required for credit mutations")`.
   - Target = `users {email: user_email}` (else `NotFound("user")`) or the authenticated user.
   - Validation: `set_total` finite `&& >= 0` else `BadRequest("set_total must be a finite value >= 0")`; each of `amount`/`set_total` finite with `abs <= 1_000_000` else `BadRequest("amount/set_total must be finite and within ±1000000")`.
   - `(delta,label)` = `set_total - target.total_credits()` with `"admin_set_total"`, or `amount` with `"admin_add"`; neither → `BadRequest("send \`amount\` or \`set_total\`")`.
   - `set_total`: aggregation pipeline `$set {bonus_balance: min(ifNull bonus, total), credit_balance: max(total - ifNull bonus, 0.0), updated_at}`, returning **Before**; `ledger_delta = total - before.total_credits()`.
   - `delta > 0`: `$inc {credit_balance: delta}` returning After.
   - `delta < 0`: filter `$expr:{$gte:[add(ifNull credit, ifNull bonus), need]}`; pipeline `$set {bonus_balance: max(ifNull bonus - need, 0), credit_balance: max(ifNull credit - (need - min(ifNull bonus, need)), 0), updated_at}` returning After; `None` → `InsufficientCredits`.
   - Ledger `{delta: ledger_delta, balance_after: fresh.total_credits(), kind: label, ref_id: None, note:"admin operation"}`, inserted via `record_committed_audit("admin credit mutation", …)`.
   - Response `{ok:true, credit_balance, bonus_balance, total, balance, product}`.

`record_committed_audit(operation, write_future) -> bool`: awaited write `Ok` → `true`; `Err` whose string contains `E11000` or `duplicate key` → `true`; else log and `false`. Callers ignore the boolean (committed mutation is authoritative).

### 7.3 `POST /credits/keys/issue` — body `{admin_secret?, credits?, product?, count?}`
`product = ProductId::parse(body.product) ?? from_request`. Rate limit IP `"admin-secret"` 5/60. `expected.is_empty() || !ct_eq` → `Forbidden("admin secret required")`. `credits ?? 1000.0` finite else `BadRequest("credits must be finite")`; clamp `[10.0, 500_000.0]`; `count ?? 1` clamp `[1,100]`. For each: `full = "CK-{random_key_part()}-{random_key_part()}"`; doc `{_id:new_id(), key_hash: hash_token(full), credits, product, used:false, created_at}`. `insert_many`. Response **201** `{ok:true, keys:[full...], credits, product}`.

### 7.4 `GET /credits/ledger` (auth)
Product ledger `find {user_id}` sort `created_at:-1` limit 50 → JSON array of ledger docs (`_id` renamed, `{_id,user_id,delta,balance_after,kind,ref_id,note,created_at}`).

### 7.5 `POST /credits/adjust` — body `{amount, note?}`
`!allow_credits_adjust || is_production` → `Forbidden("credits adjust disabled in this environment")`. auth. `amount == 0.0` → `BadRequest("amount must be non-zero")`; non-finite → `BadRequest("amount must be finite")`.
`> 0` → `$inc {credit_balance: amount}` returning After. `< 0` → bonus-first pipeline (same shape as 7.2) with filter `$expr total >= need`; `None` → `InsufficientCredits`.
Ledger `{delta: amount, balance_after, kind: amount>0 ? "purchase" : "adjustment", ref_id: None, note: body.note}` via `record_committed_audit("credit adjustment", …)`. Response `{credit_balance, bonus_balance, total}`.

### 7.6 `POST /credits/burn` — body `{amount?, reason?, session_id?, product?}`
1. auth; **rate limit keyed by `auth.user_id`**, action `"credits-burn"` 30/60 → 429 `"too many burn requests"`.
2. `amount` finite and `>= 0.001` else `BadRequest("amount must be finite and >= 0.001 credits")`; `> 1_000_000` → `BadRequest("amount too large")`.
3. `reason = (reason ?? product).chars().take(256)`; `session_id = trim, non-empty, chars().take(128)`.
4. Debit pipeline pieces: `new_bonus = max($bonus_balance - amount, 0)`; `new_credit = max($credit_balance - (amount - min($bonus_balance, amount)), 0)`; `debit_stage = {bonus_balance, credit_balance, updated_at}`. `balance_filter = {_id, $expr:{$gte:[add(ifNull credit, ifNull bonus), amount]}}`.
5. **With session_id**:
   - `ledger_ref = burn_ledger_ref_id(user_id, sid) = "burn:v1:{user_id.len}:{user_id}:{sid}"`.
   - `request_hash = burn_request_hash(amount, reason)` = `hex(SHA256("livemorph-credit-burn-v1\0" || amount.to_bits().to_be_bytes() [8 bytes big-endian f64 bits] || (Some: [0x01] || (reason.len() as u64).to_be_bytes() || reason bytes; None: [0x00])))`.
   - `original_response = {ok:true, credit_balance:<pipeline new_credit>, bonus_balance:<pipeline new_bonus>, total:<add>, product:{$ifNull:["$product","livemorph"]}}` (stored as pipeline expressions).
   - `receipt = {session_id: sid, request_hash, response: original_response, created_at}`.
   - Filter = `balance_filter` + `burn_sessions:{$ne: sid}` + `burn_receipts.session_id:{$ne: sid}`.
   - Single pipeline update `$set` with `bonus_balance`, `credit_balance`, `updated_at`, `burn_sessions: $concatArrays(ifNull [] ,[sid])`, `burn_receipts: $concatArrays(ifNull [], [receipt])`, returning After.
   - `None` → re-read `users` doc with `{$or:[{"burn_receipts.session_id": sid},{"burn_sessions": sid}]}`; `burn_replay_response(existing, sid, request_hash)`:
        - matching `request_hash` → return stored `response` document as JSON (and repair a missing audit row: if `response.total` numeric, insert ledger `{delta: -amount, balance_after: total, kind:"burn", ref_id: ledger_ref, note: reason}` only when no existing ledger `{user_id, kind:"burn", ref_id:{$in:[ledger_ref, sid]}}`; via `record_committed_audit`); HTTP 200.
        - mismatched hash → `Conflict("session_id was already used with a different burn request")`.
        - only legacy `burn_sessions` marker → `Conflict("session_id predates burn request binding; use a new session_id")`.
        - nothing found → `Ok(None)` ⇒ `InsufficientCredits`.
   - Success → ledger `{delta: -amount, balance_after: fresh.total_credits(), kind:"burn", ref_id: ledger_ref, note: reason}` (duplicates swallowed).
   - Response `{ok:true, credit_balance, bonus_balance, total, product: fresh.product}`.
6. **Without session_id**: single pipeline update with `balance_filter`, returning After; `None` → `InsufficientCredits`; ledger `kind:"burn", ref_id: None` via `record_committed_audit("credit burn without session id", …)`; same response shape.

Purity helpers: `burn_request_hash(amount, Option<&str>) -> String`, `burn_ledger_ref_id(&str, &str) -> String`, `burn_replay_response(user: Option<&Document>, session_id, request_hash) -> AppResult<Option<serde_json::Value>>`.

---

## 8. `src/routes/referral.rs` (Secondary only)

- `referrals_enabled(product) = matches!(product, Secondary)`.
- `code_for_email(_email)` **ignores the email** — generates random codes: `"LM"` + 16 chars from alphabet `ABCDEFGHJKLMNPQRSTUVWXYZ23456789` (no I/O/0/1), 80 bits (`rand::rng().random_range(0..30)`).
- `GET /referral/my-code` (auth): not secondary → `Forbidden("referrals are not enabled for this product")`; load user (`NotFound("user")`). If `referral_code` absent: up to 5 attempts of `update_one({_id, referral_code:{$exists:false}}, $set{referral_code: generated})`; `E11000` → retry; other error → propagate; after each write re-read and take the persisted code. Still none → `Internal("could not allocate a referral code — please retry")`. Response `{code, earned, credits_earned, product}` where `earned = referral_earned ?? 0.0`.
- `POST /referral/attach` — body `{referral_code?, code?, device_id?, email?}`:
  1. Rate limit IP `"referral-attach"` 5/60 → 429 `"too many referral attempts"`. auth. Not secondary → `Forbidden`.
  2. `code = (referral_code ?? code).trim().to_uppercase()` non-empty else `BadRequest("referral code required")`; `len > 32` or any non-ASCII-alnum → `BadRequest("invalid referral code")`.
  3. Load attacher (`NotFound("user")`). `user.referral_code == code` → `BadRequest("you cannot use your own referral code")`.
  4. Referrer `find_one {referral_code: code}`: absent → `NotFound("referral code")`; inactive → `BadRequest("referral code is not active")`; `referrer.id == auth.user_id` → `BadRequest("you cannot use your own referral code")`; 2-cycle (`referrer.referred_by == user.referral_code`) → `BadRequest("referral cycle not allowed")`.
  5. Atomic bind `update_one({_id: auth, referred_by:{$exists:false}}, $set{referred_by: code, updated_at})`. 0 matched → `{ok:true, already:true, product}`. Else `{ok:true, referrer_credited:0.0, reward:"pending_first_purchase", product}`.
- `grant_referral_reward_after_purchase(db, cfg, product, attacher_id)` (called from settlement):
  1. Return unless secondary; attacher lookup failures/absent → return; `referred_by` absent → return.
  2. If ledger `{kind:"referral", ref_id: attacher_id}` exists → return (lookup error → log + return).
  3. Referrer `{referral_code: code, is_active:true}`; missing/err → return. Self (`referrer.id == attacher_id`) → return. 2-cycle (referrer.referred_by == attacher.referral_code) → return.
  4. `reward = cfg.referral_credits.unwrap_or(100.0)`; non-finite or `<= 0` → return.
  5. `MAX_REFERRALS = 50`: `find_one_and_update({_id: referrer, $expr:{$lt:[{$ifNull:["$referral_count",0]}, 50]}}, {$inc:{referral_earned: reward, bonus_balance: reward, referral_count: 1}, $set:{updated_at}})` returning After; `None` → return.
  6. Ledger `{user_id: referrer, delta: reward, balance_after: credited.total_credits(), kind:"referral", ref_id: attacher_id, note:"referral bonus for attacher {attacher_id} first purchase"}`. `E11000` → apply reversal pipeline: `$set {referral_earned: ifNull - reward, bonus_balance: max(ifNull - reward, 0), referral_count: ifNull - 1, updated_at}`; other errors logged.

---

## 9. `src/routes/creator.rs`

`PayoutDetails { _id, user_id, account_name, bank_name, account_number, routing_number:Option<String>, country:Option<String>, product, updated_at }`, collection `creator_payouts` in the product DB.

`GET /creator/payout-details` (auth): `find_one {user_id}`; response `{details: <doc|null>, product}`. (No product gate, even though LiveMorph's `enable_creator_payout` flag is `false`.)

`POST /creator/payout-details` — body `{account_name?, bank_name?, account_number?, routing_number?, country?}`:
- Validation (all trimmed; char counts, not bytes): `account_name` required, ≤120 → `BadRequest("{name} required")` / `BadRequest("{name} too long (max {max} chars)")`; `bank_name` required ≤120; `account_number` required ≤34; `routing_number` optional ≤20; `country` optional ≤64. Blank optional → `None`.
- Atomic upsert: `find_one_and_update({user_id}, {$set: {account_name, bank_name, account_number, routing_number, country, product, updated_at}, $setOnInsert: {_id: new_id(), user_id}}, {upsert:true, return After})`; `None` → `Internal("payout upsert failed")`.
- Response `{ok:true, details, product}`.

---

## 10. `src/routes/public.rs`

`GET /public/feature-flags` (no auth):
```
Secondary: {enable_starter_pack:true, enable_activation:true, enable_crypto: nowpayments_api_key non-empty,
            enable_creator_payout:true, free_credits_enabled:true,
            free_credits_amount: signup_bonus_credits, referral_enabled:true}
LiveMorph: {enable_starter_pack:false, enable_activation:false, enable_crypto: same,
            enable_creator_payout:false, free_credits_enabled:true,
            free_credits_amount: signup_bonus_credits, referral_enabled:false}
Response: {"flags":{...},"product":"…"}
```

`GET /public/storage-reset-token` (auth): rate limit IP `"directive-poll"` 10/60 → 429 `"too many polls"`. `admin_directives` (product DB) `find_one {kind:"storage_reset", product, consumed:false, acked_by:{$ne: user}, expires_at:{$gt: now}}` sorted `created_at:-1` → `{token}` or `{token:""}`.

`POST /public/storage-reset-token` — body `{admin_secret?, kind?}`: rate limit IP `"directive-issue"` 5/60 **before** the secret compare → 429 `"too many requests"`. `expected.is_empty() || !ct_eq` → `Forbidden("admin secret required")`. `kind ?? "storage_reset"`; `token = "{product.wire_id}:{uuid4_simple}"`. Insert `{_id:new_id(), kind, product, token, consumed:false, created_at: now, expires_at: now + 15 min}`. Response `{token, ok:true}`.

`GET /public/logout-token` (auth): same as storage-reset but `kind:"force_logout"`; response `{token}` / `{token:""}`.

`consume_directive(db, req, body, kind)` for `POST /public/storage-reset` (`kind="storage_reset"`) and `POST /public/logout` (`kind="force_logout"`), body `{token?}`:
- auth; rate limit IP `"directive-consume"` 10/60 → 429 `"too many requests"`.
- `token` trimmed non-empty → `update_one({token, kind, product}, {$addToSet:{acked_by: user}, $set:{last_ack_at: now}})`. `consumed` is **never** globally set — acknowledgement is per user.
- Response `{ok:true}`.

---

## 11. `src/routes/payments.rs`

`configure` registers authenticated routes; `configure_webhooks` registers `POST /payments/webhook/paystack`, `POST /payments/webhook/nowpayments`, `GET /payments/callback/paystack`.

### 11.1 `GET /payments/packages` (no auth)
`providers = ["paystack"]` + `"nowpayments"` when key non-empty + `"flutterwave"` when secret non-empty + `"manual"` when `allow_manual_payments`. Response `{packages: TokenPackage::catalog(), providers, currency: paystack_currency, product}`.

### 11.2 `POST /payments/orders` — body `{package_key, provider?="paystack", product? (ignored), currency?, pay_currency?, device_id?}`
1. auth. Rate limit `"{user_id}:{ip}"` `"order-create"` 10/60 **and** IP `"order-create-ip"` 20/60 → 429 `"too many order creations"`.
2. `pack = TokenPackage::by_key(package_key)` else `BadRequest("unknown package")`. `provider = normalize_provider(...)`; nowpayments with empty key → `BadRequest("crypto payments are not configured on this host")`; provider ∉ `{paystack, nowpayments, flutterwave, manual}` → `BadRequest("unsupported payment provider")`.
3. `currency = body.currency ?? (nowpayments ? "USD" : paystack_currency)`; must be NGN or USD (case-insens.) else `BadRequest("unsupported currency; use NGN or USD")`; uppercased. `amount_subunit = NGN ? pack.price_ngn_kobo : round(pack.price_usd*100)`.
4. `order_id = new_id()`; `reference = "{p2|lm}_{uuid4_simple}"` (p2 for Secondary). Order: `provider_ref = Some(reference)`, `status = "creating"` (set just before insert), `kind = None`, `plan = None`, `source_plan = None`, `device_id = body.device_id`, `created_at`.
5. `provider=="manual" && !allow_manual_payments` → `Forbidden("manual payments disabled (development only)")`.
6. Insert order into the product DB (**before** provider init).
7. Provider init: paystack (as §2.1, `package_key = pack.key`; sets `authorization_url`, `provider_access_code`, `provider_ref = init.reference`); nowpayments (`pay_cur = body.pay_currency ?? default`, description `"LiveMorph {pack.name} pack"`, `price_usd = pack.price_usd`; then `provider_ref = payment_id`, `pay_address`, `pay_amount`, `pay_currency`, `network`, `crypto_status`, `currency="USD"`, `amount_subunit = round(price_usd*100)`); flutterwave (redirect `paystack_callback_url` non-empty ?? `"{public_base_url trimmed}/api/v1/payments/callback/paystack"`, `tx_ref = order_id`, sets `provider_ref = tx_ref ?? order_id`, `authorization_url = link`).
8. Failure → `{_id, status:"creating"}` → `$set {status:"failed"}` (no `end_reason` here) and return error.
9. Success → `$set` of the whole order doc minus `_id`, filtered `{_id, status:"creating"}`; **201** with `{order_id, package_key, credits, amount_usd, amount_subunit, currency, provider, status, authorization_url, reference, pay_address, pay_amount, pay_currency, network, crypto_status}`.

### 11.3 `POST /payments/orders/verify` — body `{order_id, reference?}`
1. auth. Rate limit IP `"order-verify"` 30/60 → 429 `"too many verify attempts"`.
2. Order lookup restricted to the request product: `{_id: order_id, user_id}`; fallback `{provider_ref: body.reference, user_id}`. `NotFound("order")`. If storage product ≠ request product → `NotFound`.
3. `status == "provisioned"` → `provision_order_in` then `{order_id, status, credits, access_key, plan, balance}`.
4. Per provider:
   - `paystack`: verify the **stored** `provider_ref` (`BadRequest("missing reference")`); `amount != order.amount_subunit` → `BadRequest("amount mismatch")`; currency mismatch (case-insens.) → `BadRequest("currency mismatch")`; CAS `{_id, status:{$in:["pending","paid","creating","cancelled"]}}` → `$set {status:"paid", paid_at}`.
   - `nowpayments|crypto`: verify stored payment id; `inv.payment_id != payment_id` → `BadRequest("payment id mismatch")`. Terminal failure → CAS `{_id, status:{$in:["pending","creating"]}}` → `$set {status:"failed", crypto_status}`; if matched → local failed; return `BadRequest("crypto payment {status}")`. Not paid → `$set {crypto_status}` and `200 {order_id, status, crypto_status, pay_address, pay_amount, pay_currency, in_flight}`. Paid but `!amount_covers` → same 200 body with `in_flight` (no transition). Paid & covers → CAS pending/paid/creating/cancelled → `$set {status:"paid", paid_at, crypto_status}`.
   - `flutterwave`: verify stored `tx_ref`; `!amount_matches` → `BadRequest("amount mismatch")`; currency must match (Some + eq_ignore_case) else `BadRequest("currency mismatch")`; CAS as paystack.
   - `manual`: `!allow_manual_payments` → `Forbidden("manual payments disabled")`; else CAS → paid.
   - other → `BadRequest("unsupported provider: {p}")`.
5. `provision_order_in`; `200 {order_id, status, credits, access_key, plan, balance}`.

`GET /payments/orders/{id}` (auth): rate limit `"{user}:{ip}"` `"order-status"` 20/60 and IP `"order-status-ip"` 40/60 → 429 `"too many status polls"`. Lookup `{_id: path, user_id}` then `{provider_ref: path, user_id}` in the request product DB. If `pending` and provider ∈ `{nowpayments, crypto}`: fetch upstream; on paid + `amount_covers` → CAS `{_id, status:{$in:["pending","paid","creating","cancelled"]}}` → `$set {status:"paid", paid_at, crypto_status}` then `provision_order_in` (best-effort). Paid-but-not-covering → 200 with `{order_id, status, crypto_status, in_flight:true}`.

`POST /payments/orders/cancel` — body `{order_id, reference?}`: auth; lookup `{_id, user_id}` in the request product DB (`NotFound`); non-`pending` → `BadRequest("only pending orders can be cancelled")`; CAS `{_id, status:{$in:["pending","creating"]}}` → `$set {status:"cancelled"}`; 0 matched → `Conflict("order already settled — cannot cancel")`; response `{order_id, status:"cancelled"}`.

### 11.4 `POST /payments/webhook/paystack` (public)
1. Rate limit IP `"webhook-paystack"` 120/60 → 429 `"too many webhook calls"`.
2. Secret = `paystack_webhook_secret` non-empty else `paystack_secret_key` non-empty; none → `Internal("webhook secret not configured")` (fail closed, all envs). Header `x-paystack-signature`; `verify_webhook_signature(secret, raw_body, sig)` false → `Forbidden("invalid paystack signature")`.
3. Parse JSON (bad → `BadRequest("invalid json body")`). `event != "charge.success"` → `{ok:true, ignored:true}`. `reference = data.reference` else `BadRequest("no reference")`.
4. `find_order_any_db({provider_ref: reference})` (LiveMorph first) else `NotFound("order")`.
5. `status == "provisioned"` → `provision_order_in` → `{ok:true, already:true, recovered:true}`.
6. `dev_row = order.dev_mode == true && !is_production()`; if not dev: `verify_transaction(cfg, reference)`, require `status=="success"` (else `BadRequest("payment not successful upstream")`), `verified.amount == order.amount_subunit` and `currency.eq_ignore_ascii_case` else `BadRequest("webhook amount/currency does not match order")`.
7. CAS `{_id, status:{$in:["pending","paid","creating","cancelled"]}}` → `$set {status:"paid", paid_at}`. 0 matched → reload: `provisioned` → provision + `{ok:true, already:true, recovered:true}`; `paid|provisioning` → provision + `{ok:true, recovered:true}`; else `{ok:true, already:true}`.
8. Provision → `{ok:true, provisioned:true}`.

### 11.5 `POST /payments/webhook/nowpayments` (public)
1. Rate limit IP `"webhook-nowpayments"` 120/60.
2. `nowpayments_ipn_secret` must be non-empty (else `Forbidden("NOWPayments IPN secret not configured")`); `verify_ipn_signature(secret, raw_body, x-nowpayments-sig)` false → `Forbidden("invalid nowpayments signature")`.
3. Parse JSON (`BadRequest("invalid json body")`). `payment_id` = string value, or number stringified; `payment_status` and `order_id` as strings (defaults `""`). Both id and order id empty → `BadRequest("missing payment_id/order_id")`.
4. `!is_paid(payment_status)` → `{ok:true, ignored:true, status}`.
5. Find order: `order_id` non-empty → `{_id: order_id}`; else `{provider_ref: payment_id}`; across both DBs → `NotFound("order")`.
6. `order.provider != "nowpayments"` → `BadRequest("order is not a nowpayments order")`; missing stored `provider_ref` → `BadRequest("order has no stored payment id")`; `payment_id` non-empty and ≠ stored → `BadRequest("IPN payment_id does not match the order's stored payment")`.
7. `status == provisioned` → provision + `{ok:true, already:true, recovered:true}`.
8. Upstream re-fetch `get_payment_status(provider_ref)`; `!is_paid(inv.payment_status)` → `BadRequest("payment is not settled upstream")`; `!amount_covers(order.pay_amount, order.pay_currency, inv.actually_paid, inv.outcome_amount, inv.outcome_currency)` → `BadRequest("IPN amount does not cover the order")`.
9. CAS `{_id, status:{$in:["pending","paid","creating","cancelled"]}}` → `$set {status:"paid", paid_at, crypto_status: payment_status}`. 0 matched → same recovery ladder as paystack; else `{ok:true, already:true}`.
10. Provision → `{ok:true, order_id, status, user_id}`.

### 11.6 `GET /payments/callback/paystack` (public, HTML)
Rate limit IP `"paystack-callback"` 120/60 → raw 429 (no body). `reference = query.reference ?? query.trxref` (may be empty). Lookup `{provider_ref: reference}` in both DBs: product = Secondary if found there, else `ProductId::parse(order.product) ?? LiveMorph`; else fall back on `reference.starts_with("p2_")`. Deep link `"{scheme}://payments/return"` (+ `?reference=<percent-encoded>&order_id=<id>` when the order was found; unreserved chars `A-Za-z0-9-_.~` kept, everything else `%XX`). Returns an HTML page (`Cache-Control: no-store`) with an escaped reference block and an inline `location.href` redirect; brand name "Secondary" or "LiveMorph".

### 11.7 Refunds
`RefundBody { order_id, reason?, admin_secret? }`. `POST /payments/orders/refund`:
1. Rate limit IP `"order-refund"` 5/60 **before** the secret check → 429 `"too many refund attempts"`.
2. Admin secret: `expected.is_empty() || !ct_eq` → `Forbidden("admin secret required")`.
3. auth; `storage = from_request`. Lookup `{_id: order_id}` restricted to that product DB → `NotFound("order")`; cross-product hit → `NotFound`.
4. `!order.credits.is_finite() || < 0` → `Internal("refund rejected: order credits must be finite and non-negative")`.
5. `credit_free = status == "refund_required"` **or** (`status ∈ {refund_pending, refunded}` and raw doc has `refund_revoke_credits == false`, or `status == "refunded" && credit_applied == false`).
6. `classify_provider_refund_status(status)` → `confirmed|completed|processed|refunded|success|successful` → `Confirmed`; `failed|failure|cancelled|canceled|rejected` → `Failed`; else/None → `Pending`.

**`execute_credit_free_refund(db,cfg,storage,order)` → `Pending(status)` | `Refunded{already}`**:
- `status == "refunded"` → `reverse_wallet_for_refund_in`, `Refunded{already:true}`.
- `initial = status=="refund_required"`, `pending = status=="refund_pending"`; neither → `BadRequest("only refund_required orders can use credit-free recovery")`.
- `pending` with raw `refund_revoke_credits != false` → `Conflict("refund requires the normal credit-revocation path")`.
- `initial`: CAS `{_id, status:"refund_required"}` → `$set {status:"refunding", refund_revoke_credits:false, refund_started_at}`; 0 match → `Conflict("refund-required order state changed; retry")`.
- `provider_confirmed` (pending only) = stored `provider_refund_status` classifies `Confirmed`.
- If not confirmed: `submitting = status=="refunding"` → `$set {provider_refund_started_at}`; call `request_provider_refund` (submitting) or `poll_provider_refund`:
  - `Pending(s)` → order `$set {status:"refund_pending", provider_refund_status:s, refund_revoke_credits:false}`; return `Pending(s)`.
  - `Confirmed(s)` → CAS `{_id, status:{$in:["refunding","refund_pending"]}}` → `$set {status:"refund_pending", provider_refund_status:s, provider_refunded_at}`; 0 → `Conflict("provider confirmed refund but local state changed; reconcile before retrying")`; `provider_confirmed = true`.
  - `Rejected(err)` → if submitting: `$set {status:"refund_required", provider_refund_status:"rejected", refund_error}`; return `Err`.
  - `Uncertain(err)` → `$set {status: submitting ? "refund_review" : "refund_pending", provider_refund_status:"unknown", refund_error}`; return `Err`.
- Finalize CAS `{_id, status:"refund_pending", refund_revoke_credits:false}` → `$set {status:"refunded", refunded_at, revoked_credits:0.0, entitlement_revoked:false, credit_applied:false}`; 0 → `Conflict("credit-free refund finalization lost its claim; retry without granting credits")`; then `reverse_wallet_for_refund_in` (error logged only). `Refunded{already:false}`.
- Responses: Pending → **202** `{order_id, status:"refund_pending", provider_status, revoked_credits:0.0, balance:null}`; Refunded → **200** `{order_id, status:"refunded", already, revoked_credits:0.0, balance:null}`.

**Normal refund path**:
- `status == "refunded"` fast path: write audit from the stored receipt (if any), `reverse_wallet_for_refund_in`, read `revoked_credits`, → 200 `{order_id, status:"refunded", already:true, revoked_credits, balance: target_user.public_view()}`.
- Status machine: `provisioned` → CAS `{_id, status:"provisioned"}` → `$set {status:"refunding", refund_started_at}` (0 match → `Conflict("order refund state changed; retry")`); `refund_pending` → read `provider_refund_status` classification; `refunding|refund_review` → `Conflict("refund submission may already be in flight; reconcile the provider before retrying")`; else → `BadRequest("only provisioned orders can be refunded")`.
- Provider call (as in credit-free): `Pending` → `$set {status:"refund_pending", provider_refund_status}` + **202** `{order_id, status:"refund_pending", provider_status, revoked_credits:0.0}`; `Confirmed` → CAS `{_id, status:{$in:["refunding","refund_pending"]}}` → `$set {status:"refund_pending", provider_refund_status, provider_refunded_at}` (0 → `Conflict("provider confirmed the refund but local state changed; reconcile before retrying")`); `Rejected` (initial submission only) → `$set {status:"provisioned", provider_refund_status:"rejected", refund_error}` then `Err`; `Uncertain` → `$set {status: initial ? "refund_review" : "refund_pending", provider_refund_status:"unknown", refund_error}` then `Err`.
- **Debit** (atomic, `refund_debit_pipeline(order, operation)`, filter `{_id: user, refunded_payment_orders:{$ne: operation}}`), where `operation = order_operation_key(storage, order.id)`:
  ```
  total   = max(ifNull credit_balance,0) + max(ifNull bonus_balance,0)
  take    = max(0, min(order.credits, total))
  take_bonus  = min(max(ifNull bonus_balance,0), take)
  take_credit = take - take_bonus
  $set { bonus_balance: bonus_before - take_bonus,
         credit_balance: credit_before - take_credit,
         refunded_payment_orders: concatArrays(ifNull [], [operation]),
         refund_receipts: concatArrays(ifNull [], [ {order_id: operation, revoked_credits: take,
              bonus_debited: take_bonus, credit_debited: take_credit,
              credit_balance: new_credit, bonus_balance: new_bonus, total: new_credit+new_bonus,
              created_at} ]),
         updated_at }
  ```
  Receipt lookup by `order_id == operation`; missing → `Conflict("refund debit marker exists without a receipt; manual reconciliation required")` when the update matched nothing, else `Internal("committed refund debit has no receipt")`.
- Audit: ledger `_id = "refund:{operation}"`, `{user_id, delta: -revoked_credits, balance_after: receipt.total, kind:"refund", ref_id: order.id, note: reason}` via `record_committed_audit("payment refund", …)`.
- Secondary → `revoke_secondary_entitlement_for_refund` (error aborts and is retryable).
- Finalize CAS `{_id, status:"refund_pending"}` → `$set {status:"refunded", refunded_at, revoked_credits, entitlement_revoked: is_secondary}`; 0 → `Conflict("refund finalization lost the local state claim; retry to resume without debiting again")`. Then `reverse_wallet_for_refund_in` (error logged only).
- Response **200** `{order_id, status:"refunded", revoked_credits, balance: public_view}` where balance uses the receipt's `credit_balance`/`bonus_balance`.

Provider refund calls (`request_provider_refund`):
- `manual`: production or `!allow_manual_payments` → `Rejected("manual-payment refunds are local development operations only")`; else `Confirmed("local_manual")`.
- `paystack`: POST `https://api.paystack.co/refund`, bearer secret, JSON `{"transaction": provider_ref}`; network error → `Uncertain(...)`; unreadable body → `Uncertain`; `provider_ok = payload.status == true`; `data_status = payload["data"]["status"]`; then `refund_stage_from_response` (5xx → `Uncertain`; non-2xx or `!provider_ok` → `Rejected("payment provider rejected the refund")`; `Confirmed` → `Confirmed(lowercased status or "confirmed")`; `Pending` → `Pending(lowercased status or "accepted_unconfirmed")`; `Failed` → `Rejected("payment provider reported that the refund failed")`).
- `flutterwave`: POST `https://api.flutterwave.com/v3/transactions/{verified.id}/refund`, bearer, JSON `{}`; preflight `verify_transaction(provider_ref)` failure → `Rejected("could not resolve the Flutterwave transaction for refund")`; no numeric id → `Rejected("Flutterwave transaction has no refundable id")`; `provider_ok = payload.status eq_ignore_case "success"`; same stage mapping.
- `nowpayments|crypto` → `Rejected(Conflict("NOWPayments refunds require an off-chain/provider-dashboard refund and reconciliation; no local revocation was performed"))`.
- other → `Rejected("refunds are not implemented for provider {p}")`.

`poll_provider_refund`: `paystack` GET `https://api.paystack.co/refund/{urlencoded provider_ref}` bearer, same stage mapping (network → `Uncertain`); `manual` → `Confirmed("local_manual")`; others → `Rejected(Conflict("provider refund is pending and has no safe automatic status reconciliation; verify it in the provider dashboard"))`.

### 11.8 `sweep_pending_orders(db, cfg:&Arc<Config>) -> AppResult<usize>`
Runs per DB (`secondary ∈ [false,true]`), each phase limited to 200 docs.
1. **Re-verify**: `{status:{$in:["pending","creating","cancelled"]}, created_at:{$lt: now-3min}}`. Per provider: paystack `verify_transaction` → `status=="success" && amount==amount_subunit && currency eq_ignore_ascii_case`; flutterwave `verify_transaction` → `status=="successful" && amount_matches(amount_subunit, amount) && currency eq_ignore_ascii_case`; nowpayments/crypto `get_payment_status` → `is_paid && amount_covers(pay_amount,pay_currency,actually_paid,outcome_amount,outcome_currency)`; else not paid (skip). If paid: CAS `{_id, status:{$in:["pending","creating","cancelled"]}}` → `$set {status:"paid", paid_at}` (0 → skip); `provision_order_in`; count on success.
2. **Recovery**: `$or:[{status:"paid"},{status:"provisioning", claimed_at:{$lt: now-3min}},{status:"provisioning", claimed_at:{$exists:false}, created_at:{$lt: now-3min}}]` → `provision_order_in`.
3. **Secondary only, entitlements**: `{status:"provisioned", kind:{$in:["activation","upgrade","renew","starter_pack"]}, entitlement_applied:{$ne:true}}` → `provision_order_in` (Secondary).
4. **Credit-free refunds**: `$or:[{status:"refund_required"},{status:"refund_pending", refund_revoke_credits:false}]` → `execute_credit_free_refund`; count only `Refunded{already:false}`; errors logged.
5. **Wallet reversal**: `{status:"refunded", wallet_reversed_at:{$exists:false}}` → `reverse_wallet_for_refund_in`; count each.
Returns total `swept`.

### 11.9 Test-imported payments helpers
`users_for_order_location(primary:&Database, secondary:&Database, is_secondary:bool) -> Collection<User>` → `secondary.collection("users")` else `primary.collection("users")`. `ProviderRefundStage { Confirmed, Pending, Failed }`. `classify_provider_refund_status(Option<&str>)`.

---

## 12. Provider-layer purity functions imported by tests (exact list)

From `tests/` import scan (`livemorph_backend::…`):

**`services::billing`**
- `activation_plaintext_for_order(&Config, &PaymentOrder) -> AppResult<String>`
- `order_operation_key(ProductId, &str) -> String`
- `reverse_wallet_for_refund(&Db, &Config, &PaymentOrder) -> AppResult<()>` (async; `reverse_wallet_for_refund_in(&Db,&Config,&PaymentOrder,ProductId)` also imported)
- `settle_and_provision_in(&Db, &Config, &mut PaymentOrder, ProductId) -> AppResult<User>` (async)
- `set_license_interleave_hook(Option<LicenseInterleaveHook>)`
- `LicenseInterleaveStage` (enum: `BeforeKeyInsert, AfterKeyInsert, BeforeKeyWrite, AfterKeyWrite, AfterUserWrite`)
- `synchronize_user_to_license(&Db, &str, &str) -> AppResult<bool>` (async)
- `entitlement_sort_key(&PaymentOrder) -> String`
- `plan_rank(&str) -> i32`
- `plan_change_allowed(Option<&str>, Option<&str>, &str, &str) -> bool`
- `funding_analysis(&Config, f64, f64) -> (f64, f64)`
- `underfunded_packs(&Config) -> Vec<(String, f64, f64)>`
- (also imported in tests: `billing::{self, order_operation_key, plan_change_allowed}`)

**`services::orders`**
- `normalize_provider(&str) -> String`
- `set_plan_order_provider_init_hook(Option<Arc<dyn Fn(&str,&str,&str) -> Option<AppResult<()>> + Send + Sync>>)`
- `resolve_pricing(&str, &str) -> Option<(f64,f64)>`

**`services::paystack`**
- `verify_webhook_signature(&str, &[u8], &str) -> bool`

**`services::nowpayments`**
- `CryptoInvoice` (struct; `is_paid`, `is_in_flight`, `is_terminal_failure`, `amount_covers`, `verify_ipn_signature`, `deserialize_payment_id` are public but only `CryptoInvoice` is imported by tests)

**`services::flutterwave`**
- `select_successful_transaction(Vec<FlutterwaveVerifyData>, &str) -> AppResult<FlutterwaveVerifyData>`
- `FlutterwaveVerifyData` (struct)
- (`amount_matches(i64, Option<f64>) -> bool` is public; used by handler code)

**`routes::credits`**
- `record_committed_audit<F,T,E>(&str, F) -> bool` where `F: Future<Output=Result<T,E>>, E: Display` (async)
- `burn_request_hash(f64, Option<&str>) -> String`
- `burn_replay_response(Option<&Document>, &str, &str) -> AppResult<Option<serde_json::Value>>`
- (`burn_ledger_ref_id(&str,&str) -> String` public)

**`routes::keys`**
- `claim_zero_grant_binding(&Db, &str /*key_id*/, &str /*user_id*/, &str /*device_id*/, bson::DateTime) -> AppResult<()>` (async)
- `set_key_replacement_interleave_hook(Option<KeyReplacementInterleaveHook>)` where hook = `Arc<dyn Fn(&str /*key_id*/, &str /*user_id*/) + Send + Sync>`
- `set_key_replacement_read_interleave_hook(Option<...>)`

**`routes::payments`**
- `classify_provider_refund_status(Option<&str>) -> ProviderRefundStage`
- `ProviderRefundStage { Confirmed, Pending, Failed }`
- `users_for_order_location(&Database, &Database, bool) -> Collection<User>`
- `sweep_pending_orders(&Db, &Arc<Config>) -> AppResult<usize>` (async)

**`routes::referral`**
- `code_for_email(&str) -> String`
- `referrals_enabled(ProductId) -> bool`
- `grant_referral_reward_after_purchase(&Db, &Config, ProductId, &str)` (async, returns `()`)

Also imported by tests: `product::ProductId`, `config::Config`, `db::Db`, `models::{AccessKey, PaymentOrder, User, CreditLedgerEntry, TokenPackage}`, `error::AppError`, `routes::auth::hash_token`.

---

## 13. Invariants a TS port must preserve

1. **One active key per user** is a DB-level unique partial index, not application logic: `{user_id}` unique where `{active:true, user_id: string > ""}`. Any write that could leave two active bound keys must first retire the prior key with the snapshot CAS described in §6.1.
2. **All idempotency is single-document atomic** (no transactions): wallet `funded_orders`/`refunded_orders`/`billed_charges`, user `provisioned_orders` / `redeemed_access_keys` / `redeemed_credit_keys` / `refunded_payment_orders` / `burn_sessions` + `burn_receipts` / `applied_entitlement_orders`, order `claimed_at`/`credit_applied`/`entitlement_applied`, `credit_ledger` unique `(ref_id, kind)`, `credit_keys.used`, `payment_orders.provider_ref` unique.
3. **Wallet markers are product-scoped operation ids** (`livemorph-backend:{storage}:{order_id}`); bare legacy ids are honoured only when the order id exists in exactly one product store.
4. **Keys are hash-at-rest**: only `key_hash = HMAC-SHA256(pepper, key)` is stored; plaintext is reconstructed only via the deterministic `activation_plaintext_for_order` derivation and only for the authenticated owner. `AccessKey.key` is never serialized.
5. **Refund debits are bonus-first** and capped at `order.credits`, committed atomically with the receipt; audit insertion never fails the response.
6. **Money gates**: Paystack exact `amount == amount_subunit`; Flutterwave `floor(paid*100) >= amount_subunit`; NOWPayments `actually_paid (same pay currency) + 1e-9 >= pay_amount`, `finished` only.
7. **Rate limits run before secret comparisons** on `payments/orders/refund`, `public/storage-reset-token`, `keys/dev-issue`, `credits/keys/issue`, and the `credits/add` admin branch.
8. **`code_for_email` is random**, not email-derived; 16 chars from `ABCDEFGHJKLMNPQRSTUVWXYZ23456789` prefixed with `LM`.
9. **`reconcile_orphaned_provisions` is audit-only** — it must never `$inc` a user balance.
10. **All outbound provider clients**: 30 s timeout, no redirect following, fixed URL constants, user-influenced path segments validated (`[A-Za-z0-9-_.]` for Paystack refs, `[A-Za-z0-9-_]` for NOWPayments ids and Flutterwave tx_refs).
