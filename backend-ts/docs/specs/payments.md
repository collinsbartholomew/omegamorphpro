# Payments, orders, credits and settlement specification

Status: **accepted after owner spot-verification** (order_operation_key format, TokenPackage catalogue, refund branch split and the 18-site rate-limit inventory were re-read directly against `backend/src`).

Scope: `routes/{payments,credits,activation}.rs`, `services/{billing,orders,nowpayments,flutterwave,paystack,plans,tokens}.rs`, `models/{payment,credit_ledger,user}.rs`, `realtime/balance_ws.rs`, plus the shared `error.rs`/`ratelimit.rs`/`product.rs`/`db/mod.rs`/`config.rs` surface they depend on.

Audience: implementers of `backend-ts/`.

Scope: the whole money path of `livemorph-backend` v1.8.0 — order creation, provider initialization, provider verification (webhook, poll, browser callback, sweeper), settlement into the platform wallet + user ledger, entitlement application for the Secondary product, refunds (credit-free and credit-revoking), and the credit ledger/balance WebSocket that clients read. Everything below was read from the tree at `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH`; every claim carries a `file.rs:line` anchor. The single mount point for all of it is `web::scope("/api/v1")` at `backend/src/main.rs:491`, with payments webhooks registered *before* the authenticated payments handlers (`backend/src/main.rs:498-499`).

## 1. Files and line counts in scope

| File | Lines | Role |
|---|---:|---|
| `backend/src/routes/payments.rs` | 2501 | Token-pack orders, verify/status/cancel/refund, Paystack+NOWPayments webhooks, browser callback, sweeper |
| `backend/src/routes/credits.rs` | 1000 | Balance, ledger, admin add/set_total, credit-key mint+redeem, demo adjust, burn |
| `backend/src/routes/activation.rs` | 466 | Starter pack / activation / upgrade / renew / credit-plan order routes (thin wrappers over `services::orders`) |
| `backend/src/services/billing.rs` | 2375 | Settlement, wallet funding, refund reversal, entitlements, Decart budget debit, reconcilers |
| `backend/src/services/orders.rs` | 411 | Plan-order engine (create → provider init → CAS to pending/failed) |
| `backend/src/services/nowpayments.rs` | 291 | Invoice create, status poll, IPN HMAC, amount tolerance |
| `backend/src/services/flutterwave.rs` | 235 | Hosted checkout init, verify-by-reference, amount match |
| `backend/src/services/paystack.rs` | 223 | Initialize, verify, webhook HMAC-SHA512 |
| `backend/src/services/plans.rs` | 185 | ACTIVATION_PLANS, CREDIT_PLANS, STARTER_PACK, upgrade pricing |
| `backend/src/services/tokens.rs` | 27 | Two-line façade: `provision_order*` → `billing::settle_and_provision*` |
| `backend/src/services/http_client.rs` | 26 | Single shared reqwest client (30 s timeout, no redirects) |
| `backend/src/models/payment.rs` | 160 | `TokenPackage`, `PaymentOrder`, `PaymentSettlementSnapshot` |
| `backend/src/models/credit_ledger.rs` | 14 | `CreditLedgerEntry` |
| `backend/src/realtime/balance_ws.rs` | 250 | `GET /api/v1/ws` balance push |
| `backend/src/models/user.rs` | 133 | `total_credits`, `hd_entitled`, `public_view` |
| `backend/src/error.rs` | 114 | `AppError` → status/body mapping |
| `backend/src/auth/ratelimit.rs` | 338 | `check_rate_limit`, `client_ip`, `ws_origin_ok` |
| `backend/src/db/mod.rs` | 885 | Collections, indexes (unique `provider_ref`, unique `(ref_id, kind)`) |
| `backend/src/product.rs` | 124 | `ProductId` parse/display, header+query resolution |
| `backend/src/config.rs` | 901 | Pricing/economic knobs and their defaults |

Two independent databases: `db.db` (LiveMorph) and `db.db_secondary` (Secondary), each with its own `users`, `payment_orders`, `credit_ledger` (`backend/src/db/mod.rs:12-20`, accessors `:59-120`). The platform wallet is a *single* shared document `_id = "platform"` living only in the **primary** database (`backend/src/services/billing.rs:38-47`), because there is one Decart account.

Product identity comes from headers/query only — `X-Frontend-Id`, `x-frontend-id`, `X-Client-Product`, `x-client-product`, else `product=`/`frontend_id=` in the query, else `LiveMorph` (`backend/src/product.rs:89-117`). Aliases: `livemorph|lm|morph|live-morph`; `secondary|sec|second|product2|p2` plus the configured `SECONDARY_PRODUCT_ID` (default `"secondary"`, `backend/src/product.rs:32`, `:71-85`). Body fields named `product` are deliberately ignored on order creation (`backend/src/routes/payments.rs:121-125`, `:217-219`).

Authenticated routes use `require_user`, which only reads the `AuthUser` extension that the *optional* `JwtAuth` middleware inserts (`backend/src/auth/middleware.rs:221-226`; middleware inserts but never rejects, `:130-217`). Missing/invalid token therefore yields `401 {"error":"unauthorized","message":"unauthorized: not authenticated"}` via `AppError::Unauthorized` (`backend/src/error.rs:9-17`, `:38`).

## 2. The order state machine

`PaymentOrder.status` is an **untyped `String`** (`backend/src/models/payment.rs:31`). The comment there documents only `pending | paid | failed | expired | provisioned`, which is a five-value fiction: the code writes **twelve** distinct values and never writes `expired` at all. A TypeScript port that types `status` as that five-member union will fail to compile against real rows, and a port that trusts the comment will not implement four of the reachable states.

Status → writer → anchor:

| Status | Written by | Anchor |
|---|---|---|
| `creating` | order row insert, both creation engines | `backend/src/routes/payments.rs:269`, `backend/src/services/orders.rs:167` |
| `pending` | init-succeeded flip | `backend/src/routes/payments.rs:401-423`, `backend/src/services/orders.rs:321-339` |
| `failed` | init-failed flip; crypto terminal failure; activation crypto-confirm | `backend/src/routes/payments.rs:375-397`, `:570-606`, `backend/src/services/orders.rs:344-349` |
| `cancelled` | user cancel | `backend/src/routes/payments.rs:1304-1324` |
| `paid` | Paystack verify, crypto verify, Paystack webhook, NOWPayments IPN, sweeper, activation confirm | `backend/src/routes/payments.rs:536-556`, `:1186-1225`, `:2270-2311`, `:2396-2412` |
| `provisioning` | settlement claim | `backend/src/services/billing.rs:510-521` |
| `provisioned` | settlement finalize | `backend/src/services/billing.rs:778-793` |
| `refund_required` | upgrade-source mismatch, duplicate starter pack | `backend/src/services/billing.rs:637-650`, `:595-608` |
| `refunding` | refund claim (provisioned branch, credit-free branch) | `backend/src/routes/payments.rs:1946-1959`, `:1683-1697` |
| `refund_pending` | provider accepted-but-unconfirmed, or confirmed-and-persisted | `backend/src/routes/payments.rs:2032-2041`, `:1724-1736` |
| `refund_review` | provider outcome unknowable (timeout after submit) | `backend/src/routes/payments.rs:2016-2028` |
| `refunded` | refund finalize | `backend/src/routes/payments.rs:2103-2118`, `:1793-1809` |
| `expired` | **never written anywhere** — dead value in the comment | — |

### 2.1 Transition table

Every transition is a conditional `update_one`; the filter *is* the state machine. Read this as the authoritative edge list.

| From → to | Filter | File |
|---|---|---|
| `creating` → `pending` | `{_id, status:"creating"}` | `backend/src/routes/payments.rs:409-410`, `backend/src/services/orders.rs:323` |
| `creating` → `failed` | `{_id, status:"creating"}` | `backend/src/routes/payments.rs:382`, `backend/src/services/orders.rs:346` |
| `pending`\|`creating` → `cancelled` | `{status: {$in:["pending","creating"]}}` | `backend/src/routes/payments.rs:1309` |
| `pending`\|`paid`\|`creating`\|`cancelled` → `paid` | `{status: {$in:[...]}}` | `backend/src/routes/payments.rs:544`, `:664`, `:1187`, `:2271-2274` |
| `pending`\|`creating` → `failed` | `{status: {$in:["pending","creating"]}}` | `backend/src/routes/payments.rs:573-575` |
| `pending`\|`creating`\|`paid` → `failed` | `{status: {$in:["pending","creating","paid"]}}` | `backend/src/routes/activation.rs:345` |
| `pending`\|`creating` → `paid` | `{status: {$in:["pending","creating"]}}` | `backend/src/routes/activation.rs:333` |
| `pending`\|`creating`\|`cancelled` → `paid` | `{status: {$in:["pending","creating","cancelled"]}}` | `backend/src/routes/payments.rs:2404` |
| `paid` → `provisioning` | `{status:"paid"}` | `backend/src/services/billing.rs:512` |
| `provisioning` → `paid` (stale reclaim) | `{status:"provisioning", claimed_at: <claim's claimed_at>}` | `backend/src/services/billing.rs:548-553` |
| `provisioning` → `provisioned` | `{status:"provisioning", claimed_at: <this claim>}` | `backend/src/services/billing.rs:778-784` |
| `paid`/`provisioning` → `refund_required` | **unguarded `$set`** (`{_id}` only) | `backend/src/services/billing.rs:595-604`, `:637-646` |
| `provisioned` → `refunding` | `{_id, status:"provisioned"}` | `backend/src/routes/payments.rs:1946-1954` |
| `refund_required` → `refunding` | `{_id, status:"refund_required"}` | `backend/src/routes/payments.rs:1683-1692` |
| `refunding`\|`refund_pending` → `refund_pending` | `{status: {$in:["refunding","refund_pending"]}}` | `backend/src/routes/payments.rs:1738-1748`, `:2050-2059` |
| `refunding` → `refund_required` | `{_id, status:"refunding"}` | `backend/src/routes/payments.rs:1759-1768` |
| `refunding` → `provisioned` | `{_id, status:"refunding"}` | `backend/src/routes/payments.rs:2002-2011` |
| `refunding` → `refund_review` | `{_id}` (no status guard) | `backend/src/routes/payments.rs:2016-2028` |
| `refund_pending` → `refunded` | `{_id, status:"refund_pending"}` (credit-revoking) / `{_id, status:"refund_pending", refund_revoke_credits:false}` (credit-free) | `backend/src/routes/payments.rs:2103-2112`, `:1793-1803` |

### 2.2 Negative guards that matter

- Cancel **never** matches `paid` (`backend/src/routes/payments.rs:1304-1308`) — a concurrently captured payment must not be clobbered to `cancelled` and stranded.
- Activation confirm's CAS **excludes** `paid` (`{status: {$in:["pending","creating"]}}`, `backend/src/routes/activation.rs:333`) while its failure branch **includes** it (`:345`). Same endpoint, two different notions of "settled".
- `cancel_order` pre-checks `status != "pending"` → `400 "only pending orders can be cancelled"` (`backend/src/routes/payments.rs:1298-1302`), then CASes on `pending|creating`; a miss returns `409 "order already settled — cannot cancel"` (`:1320-1324`).

### 2.3 Verbatim conflict strings

Reproduce these exactly — clients and tests match on them.

| Message | Status | Anchor |
|---|---|---|
| `order provision in progress` | 409 | `backend/src/services/billing.rs:563` |
| `order status is '<status>', expected paid` | 400 | `backend/src/services/billing.rs:477-482` |
| `starter pack already claimed — this order is flagged for refund` | 409 | `backend/src/services/billing.rs:647-649` |
| `your plan changed after this upgrade order was created — the order is flagged for refund` | 409 | `backend/src/services/billing.rs:605-607` |
| `renewal could not be applied after concurrent license changes; retry the order` | 409 | `backend/src/services/billing.rs:1535-1537` |
| `order already settled — cannot cancel` | 409 | `backend/src/routes/payments.rs:1321-1323` |
| `order refund state changed; retry` | 409 | `backend/src/routes/payments.rs:1955-1957` |
| `refund submission may already be in flight; reconcile the provider before retrying` | 409 | `backend/src/routes/payments.rs:1968-1972` |
| `only provisioned orders can be refunded` | 400 | `backend/src/routes/payments.rs:1973-1977` |
| `only refund_required orders can use credit-free recovery` | 400 | `backend/src/routes/payments.rs:1665-1669` |
| `refund requires the normal credit-revocation path` | 409 | `backend/src/routes/payments.rs:1676-1680` |
| `refund-required order state changed; retry` | 409 | `backend/src/routes/payments.rs:1693-1695` |
| `provider confirmed refund but local state changed; reconcile before retrying` | 409 | `backend/src/routes/payments.rs:1749-1753` |
| `refund finalization lost the local state claim; retry to resume without debiting again` | 409 | `backend/src/routes/payments.rs:2114-2118` |
| `legacy wallet marker for order '<id>' is ambiguous across product stores; migrate it to a product-scoped operation id before settlement or reversal` | 409 | `backend/src/services/billing.rs:180-183` |

## 3. Idempotency

### 3.1 The operation key

Every financial write is keyed by one string derived from `(product store, order id)`:

```rust
pub fn order_operation_key(storage: ProductId, order_id: &str) -> String {
    format!("{}:{storage}:{order_id}", env!("CARGO_PKG_NAME"))
}
```

`backend/src/services/billing.rs:132-134`. `CARGO_PKG_NAME` is `livemorph-backend` (the crate name, `backend/Cargo.toml`). `{storage}` is `ProductId::Display` → `as_str()` (`backend/src/product.rs:120-123`, `:64-69`), i.e. `livemorph` or the configured secondary id (`secondary` by default).

Concrete shapes:

- `livemorph-backend:livemorph:550e8400-e29b-41d4-a716-446655440000`
- `livemorph-backend:secondary:550e8400-e29b-41d4-a716-446655440000`

The same key is reused at `backend/src/services/billing.rs:658` (wallet funding), `:692-695` (user credit), and is embedded in the refund ledger `_id` as `format!("refund:{}", …)` (`backend/src/routes/payments.rs:1620`). Order ids are hyphenated UUIDv4 (`backend/src/db/mod.rs:883-885`).

The product segment is load-bearing: order UUIDs *can* collide across the two independent databases (imported/legacy rows), and without the segment one product's marker would suppress the other's funding or refund.

### 3.2 Marker sets

Idempotency is enforced by membership in append-only arrays, never by a separate lock collection.

| Marker field | Lives on | Filter shape | Anchor |
|---|---|---|---|
| `funded_orders` | wallet | `$ne: operation` (plus `$nin:[operation, order.id]` for the legacy case), then `$push` | `backend/src/services/billing.rs:664-683` |
| `refunded_orders` | wallet | `$ne` + `$concatArrays` | `backend/src/services/billing.rs:296-308` |
| `billed_charges` | wallet | `$ne: charge_id` + `$push` + `decart_budget_usd >= cost` | `backend/src/services/billing.rs:2133-2142` |
| `provisioned_orders` | user | `$nin:[operation, order.id]` + `$push` | `backend/src/services/billing.rs:690-704` |
| `redeemed_credit_keys` | user | `$ne: key_hash` + `$push` | `backend/src/routes/credits.rs:188-202` |
| `refunded_payment_orders` | user | `$ne: operation` + `$concatArrays` | `backend/src/routes/payments.rs:2073-2078` |
| `refund_receipts` | user | `$concatArrays` | `backend/src/routes/payments.rs:1571-1606` |
| `burn_sessions` / `burn_receipts` | user | `$ne` / `$ne` on `burn_receipts.session_id` + `$concatArrays` | `backend/src/routes/credits.rs:829-845` |
| `applied_entitlement_orders` | user + access key | `$ne: order.id` + `$push`/`$addToSet` | `backend/src/services/billing.rs:1349-1359`, `:1415-1432` |

**These arrays are never sliced.** `backend/src/services/billing.rs:200-203` and `:676-679` state the rule explicitly: evicting an old marker lets a later retry fund or reverse the same order twice. A TS port must not add a `$slice` "for document size".

### 3.3 Watermarks

Timestamps double as mutexes. Each is written by exactly one path and read by the recovery paths.

| Field | Meaning | Anchor |
|---|---|---|
| `claimed_at` | settle-claim instant; 120 s staleness window | `backend/src/services/billing.rs:507-559` |
| `refund_started_at` | refund claim instant | `backend/src/routes/payments.rs:1689`, `:1951` |
| `provider_refund_started_at` | before the provider call is issued | `backend/src/routes/payments.rs:1714`, `:1985` |
| `provider_refunded_at` | provider confirmed | `backend/src/routes/payments.rs:1744`, `:2056` |
| `wallet_reversed_at` + `wallet_reversal_status` | wallet reversal done (`reversed` / `skipped_credit_free` / `skipped_unfunded`) | set `backend/src/services/billing.rs:226`, `:289`, `:313`; queried `backend/src/routes/payments.rs:2487-2498` |
| `provider_refund_status` | provider's own status string | `backend/src/routes/payments.rs:1702`, `:1764`, `:1779`, `:1964` |
| `credit_applied` | observability flag — **no longer a mutex** | `backend/src/services/billing.rs:764-770`, read `:2199` |
| `entitlement_applied` / `entitlement_status` | Secondary entitlement finalize state | `backend/src/services/billing.rs:1141-1146`, `:1182-1189`, `:2450` |
| `paid_at` / `provisioned_at` | payment and finalize instants; the 365-day term is anchored to `paid_at` | `backend/src/services/billing.rs:1158-1172`, `:862-870` |

### 3.4 Indexes that make it work

- Unique **partial** index on `payment_orders.provider_ref` where `provider_ref` is a string, in **both** databases (`backend/src/db/mod.rs:361-377`, `:511-523`).
- Unique **partial** index on `credit_ledger.(ref_id, kind)` where `ref_id` is a string, in both databases (`backend/src/db/mod.rs:536-548`).
- `payment_orders.{user_id, created_at}` (`backend/src/db/mod.rs:379-389`, `:525-534`).
- `payment_orders.{status, created_at}` — the sweeper's index (`backend/src/db/mod.rs:391-404`).

Duplicate-key errors from these indexes are swallowed as success at `backend/src/routes/credits.rs:88-104`, `backend/src/services/billing.rs:721-725`, `backend/src/routes/credits.rs:226-230`, `:926-930`.

### 3.5 Duplicate-webhook behaviour

Paystack (`backend/src/routes/payments.rs`):

- order already `provisioned` → drive `provision_order_in` and return `{"ok":true,"already":true,"recovered":true}` (`:1148-1152`).
- CAS miss → re-read the order: `provisioned` → recovered+already; `paid`/`provisioning` → recovered; anything else → `{"ok":true,"already":true}` (`:1204-1220`).
- CAS hit → `{"ok":true,"provisioned":true}` (`:1229`).
- Unknown reference → `404` (`:1145`).

NOWPayments is symmetric (`backend/src/routes/payments.rs:2234-2308`), with `404` at `:2216`.

Hard rejections that must **not** be softened into acks:

- `"webhook amount/currency does not match order"` — `400` (`backend/src/routes/payments.rs:1169-1181`).
- `"IPN amount does not cover the order"` — `400` (`backend/src/routes/payments.rs:2260-2268`).

## 4. Paystack

### 4.1 Initialize

`POST https://api.paystack.co/transaction/initialize`, `Authorization: Bearer <PAYSTACK_SECRET_KEY>` (`backend/src/services/paystack.rs:9-17`, `:73-84`). Body:

```json
{
  "email": "<user.email>",
  "amount": 750000,
  "currency": "NGN",
  "reference": "lm_3f2a…",
  "callback_url": "<PAYSTACK_CALLBACK_URL or null>",
  "metadata": { "order_id": "…", "package_key": "basic", "platform": "livemorph" }
}
```

`amount` is `i64` in the minor unit (`backend/src/services/paystack.rs:86-90`). The reference for token packs is `format!("{}_{}", ref_prefix, Uuid::new_v4().simple())` where `ref_prefix` is `p2` for Secondary and `lm` for LiveMorph (`backend/src/routes/payments.rs:220-224`); for plan orders the reference **is** the bare order UUID (`backend/src/services/orders.rs:168`, `:216`).

Failure mapping (`backend/src/services/paystack.rs`):

| Condition | Result |
|---|---|
| no `PAYSTACK_SECRET_KEY` | `Internal("PAYSTACK_SECRET_KEY not configured")` (`:67-70`) |
| transport error | `Internal("paystack init network: {e}")` (`:92`) |
| unparseable body | `Internal("paystack init parse: {e}")` (`:95-98`) |
| non-2xx or `status:false` | `BadRequest("payment provider declined the request")` (`:100-105`) |
| `data` absent | `Internal("paystack init missing data")` (`:107-109`) |

### 4.2 Verify

`GET https://api.paystack.co/transaction/verify/{urlencoded reference}` (`backend/src/services/paystack.rs:112-162`).

- Reference is validated as `[A-Za-z0-9._-]+` and non-empty before encoding → `400 "invalid reference"` (`:121-127`).
- Non-2xx → `400 "paystack verify http error"` (`:139-141`).
- `status:false` → `400 "payment verification failed"` (`:147-150`).
- `data.status != "success"` → `400 "payment was not successful"` (`:156-159`).

### 4.3 Amount and currency arithmetic

Kobo conversion is `pack.price_ngn_kobo` verbatim for NGN, or `(pack.price_usd * 100.0).round() as i64` for USD (`backend/src/routes/payments.rs:210-214`; plan orders: `(dollars * cfg.usd_ngn_rate * 100.0).round()` for NGN, `(dollars * 100.0).round()` otherwise, `backend/src/services/orders.rs:151-155`).

The comparison is **integer exact**: `data.amount != order.amount_subunit` → `400 "amount mismatch"` (`backend/src/routes/payments.rs:530-535`). Currency is compared case-insensitively (`:533`).

For NOWPayments orders the currency is force-set to `"USD"` and `amount_subunit` recomputed as `(pack.price_usd * 100.0).round()`, regardless of what the request asked for (`backend/src/routes/payments.rs:330-331`).

### 4.4 Webhook HMAC

HMAC-SHA512 over the **raw body bytes**, hex-encoded, compared to `x-paystack-signature` (`backend/src/services/paystack.rs:165-185`). The compare is length-checked then byte-wise XOR-folded (constant-time-ish).

Secret preference: `PAYSTACK_WEBHOOK_SECRET` (if non-empty) else `PAYSTACK_SECRET_KEY` (if non-empty) (`backend/src/routes/payments.rs:1101-1123`). If neither is configured the handler **fails closed** with `Internal("webhook secret not configured")` — unsigned webhooks are never accepted, not even in development (`:1120-1123`). Bad signature → `403 "invalid paystack signature"` (`:1117-1119`).

### 4.5 Event handling

Only `charge.success` is acted on; anything else returns `200 {"ok":true,"ignored":true}` (`backend/src/routes/payments.rs:1128-1131`). Missing `data.reference` → `400 "no reference"` (`:1133-1136`).

`dev_mode` rows skip the upstream re-verify **only outside production** (`order.dev_mode && !cfg.is_production()`, `backend/src/routes/payments.rs:1157-1184`); for those rows the order document is authoritative on amount/currency.

### 4.6 Browser callback

`GET /api/v1/payments/callback/paystack`, rate-limited 120/60 s per IP before any Mongo work, returning a bare `429` with no body on rejection (`backend/src/routes/payments.rs:70-75`).

Accepts `?reference=` or `?trxref=` (`:995-999`). Product detection prefers the order's stored `product` (via a cross-DB lookup on `provider_ref`), falling back to the `p2_` reference prefix (`:1005-1021`). It builds a deep link `{scheme}://payments/return?reference=…&order_id=…` with per-byte percent-encoding of the reference (`:1022-1041`), HTML-escapes both the reference and the deep link (`:1042-1048`), and returns `200 text/html; charset=utf-8` with `Cache-Control: no-store` (`:1054-1079`).

### 4.7 Refund

`POST https://api.paystack.co/refund` with `{"transaction": "<provider_ref>"}` (`backend/src/routes/payments.rs:1442-1446`). A transport error is classified **Uncertain** (`:1448-1450`); an unreadable body is **Uncertain** (`:1452-1456`); `status:true` + `data.status` is classified through `classify_provider_refund_status` (`:1457-1462`). Status polling is `GET https://api.paystack.co/refund/{urlencoded reference}` (`:1537-1551`).

## 5. NOWPayments

Base URL `https://api.nowpayments.io/v1` (`backend/src/services/nowpayments.rs:14`).

### 5.1 Invoice creation

`POST {API_BASE}/payment` with header `x-api-key` (`backend/src/services/nowpayments.rs:88-100`, `:134-142`):

```json
{
  "price_amount": 5.0,
  "price_currency": "usd",
  "pay_currency": "usdttrc20",
  "order_id": "550e8400-…",
  "order_description": "LiveMorph Spark pack",
  "ipn_callback_url": "<NOWPAYMENTS_IPN_CALLBACK_URL or PAYSTACK_CALLBACK_URL>",
  "success_url": null,
  "cancel_url": null
}
```

`success_url`/`cancel_url` are omitted entirely when `None` (`skip_serializing_if`, `backend/src/services/nowpayments.rs:96-99`). `ipn_callback_url` falls back from the NOWPayments-specific var to the Paystack callback var (`:118-121`).

Descriptions differ by creation engine — `"LiveMorph {name} pack"` for token packs (`backend/src/routes/payments.rs:320`) versus `"{product} {kind} {plan} (${dollars})"` for plan orders (`backend/src/services/orders.rs:255-261`).

Error mapping: no API key → `Internal("NOWPAYMENTS_API_KEY not configured")` (`:102-107`); transport → `Internal("nowpayments request: {e}")` (`:142`); body read failure → `Internal("nowpayments response error")` (`:148`); non-2xx → `BadRequest("payment provider rejected the request")` (`:150-155`); parse failure → `Internal("nowpayments parse: {e}")` (`:157-158`).

### 5.2 `payment_id` canonicalisation

NOWPayments documents `payment_id` as an integer but sometimes returns it as a string. A custom visitor accepts either (`backend/src/services/nowpayments.rs:17-19`, `:38-86`):

- string: must be all ASCII digits, leading zeros stripped, `"0"` if all zeros (`:55-65`);
- `u64`: `value.to_string()` (`:67-72`);
- `i64`: rejects negatives, else `value.to_string()` (`:74-82`).

The result is a canonical decimal string used as `provider_ref`.

### 5.3 Status poll

`GET {API_BASE}/payment/{payment_id}` with `x-api-key` (`backend/src/services/nowpayments.rs:166-172`). The path segment is validated as `[A-Za-z0-9_-]+` first → `400 "invalid payment_id"` (`:166-172`). Non-2xx → `400 "payment status check failed"` (`:187-190`).

### 5.4 Status mapping

| NOWPayments status | Our meaning | Anchor |
|---|---|---|
| `finished` | **paid** (the only paid value) | `backend/src/services/nowpayments.rs:201-203` |
| `failed`, `expired`, `refunded` | terminal failure | `:205-210` |
| `waiting`, `confirming`, `confirmed`, `sending`, `partially_paid` | in flight | `:212-217` |

`confirmed` is deliberately **not** paid: chain acceptance is not settlement (`:196-200`).

### 5.5 Amount coverage

`amount_covers(quoted_amount, quoted_currency, actually_paid, outcome_amount, outcome_currency)` (`backend/src/services/nowpayments.rs:224-242`):

1. If both `quoted_amount` and `actually_paid` exist → `actually_paid + 1e-9 >= quoted_amount`.
2. Else if `quoted_amount` and `outcome_amount` exist **and** both currencies exist and are equal case-insensitively → `outcome_amount + 1e-9 >= quoted_amount`.
3. Else `false` (fails closed).

`outcome_amount` is denominated in the outcome coin (BTC/ETH), never USD; comparing it to `amount_subunit / 100` is the bug this function exists to prevent.

### 5.6 IPN HMAC

HMAC-SHA512 over the **key-sorted re-serialisation** of the parsed body, header `x-nowpayments-sig` (`backend/src/services/nowpayments.rs:245-271`). `sort_json` recurses objects (sorted keys) and arrays (order preserved) (`:273-291`). See §16 for the byte-exactness requirement.

Missing secret → `403 "NOWPayments IPN secret not configured"` (`backend/src/routes/payments.rs:2170-2174`). Bad signature → `403 "invalid nowpayments signature"` (`:2167-2169`).

### 5.7 IPN body handling

`payment_id` accepts string or number and is stringified (`backend/src/routes/payments.rs:2179-2186`). `payment_status` and `order_id` are read as strings (`:2187-2196`). Both empty → `400 "missing payment_id/order_id"` (`:2198-2200`). Non-paid status → `200 {"ok":true,"ignored":true,"status":…}` (`:2202-2208`).

Lookup prefers `_id = order_id`, else `provider_ref = payment_id` (`:2210-2214`). Then a strict binding chain:

- provider must be `nowpayments` → else `400 "order is not a nowpayments order"` (`:2222-2224`);
- `provider_ref` must exist → else `400 "order has no stored payment id"` (`:2225-2228`);
- `payment_id` must equal `provider_ref` → else `400 "IPN payment_id does not match the order's stored payment"` (`:2229-2233`);
- upstream re-fetch must report paid → else `400 "payment is not settled upstream"` (`:2241-2246`);
- `amount_covers` must hold → else `400 "IPN amount does not cover the order"` (`:2253-2268`).

### 5.8 Refunds

Refunds are **not** implemented: `409 "NOWPayments refunds require an off-chain/provider-dashboard refund and reconciliation; no local revocation was performed"` (`backend/src/routes/payments.rs:1515-1519`). No polling either — `poll_provider_refund` has no NOWPayments arm (`:1526-1557`).

## 6. Flutterwave

Base URL `https://api.flutterwave.com/v3` (`backend/src/services/flutterwave.rs:18`).

### 6.1 Availability advertisement

`GET /api/v1/payments/packages` returns `providers: ["paystack", …]` and only appends `nowpayments` when `NOWPAYMENTS_API_KEY` is set and non-empty, `flutterwave` when `FLUTTERWAVE_SECRET_KEY` is set and non-empty, and `manual` when `ALLOW_MANUAL_PAYMENTS` is true (`backend/src/routes/payments.rs:85-104`). The payload also carries `currency: cfg.paystack_currency` and `product` (`:107-112`).

Note the asymmetry: `flutterwave` is *advertised* here but token-pack creation still accepts it — the whitelist at `backend/src/routes/payments.rs:187-192` is `paystack | nowpayments | flutterwave | manual`.

### 6.2 Initialize

`POST {API_BASE}/payments`, bearer auth, body (`backend/src/services/flutterwave.rs:20-33`, `:97-109`):

```json
{
  "tx_ref": "<order_id>",
  "amount": 20.0,
  "currency": "NGN",
  "redirect_url": "https://host/api/v1/payments/callback/paystack",
  "customer": { "email": "…" },
  "meta": { "order_id": "…", "package_key": "…", "platform": "…" },
  "payment_options": "card"
}
```

**`amount` is in MAJOR units** — `req.amount_subunit as f64 / 100.0` (`backend/src/services/flutterwave.rs:99`), the opposite convention from Paystack.

Errors: no key → `Internal("FLUTTERWAVE_SECRET_KEY not configured")` (`:84-89`); transport → `Internal("flutterwave init network: {e}")` (`:119`); parse → `Internal("flutterwave init parse: {e}")` (`:125`); non-2xx or `status != "success"` → `BadRequest("payment provider declined the request")` (`:127-136`).

The redirect URL is `PAYSTACK_CALLBACK_URL` if set and non-empty, else `{PUBLIC_BASE_URL trimmed}/api/v1/payments/callback/paystack` (`backend/src/routes/payments.rs:345-354`, `backend/src/services/orders.rs:280-286`).

### 6.3 Verify

`GET {API_BASE}/transactions/verify_by_reference?tx_ref={tx_ref}` (`backend/src/services/flutterwave.rs:197-203`).

- `tx_ref` must match `[A-Za-z0-9_-]+` → else `400 "invalid tx_ref"` (`:190-196`).
- Non-2xx → `400 "flutterwave verify http error"` (`:205-207`).
- `status != "success"` → `400 "payment verification failed"` (`:213-216`).
- Then `select_successful_transaction(parsed.data.unwrap_or_default(), tx_ref)` (`:218`).

### 6.4 Transaction selection

`select_successful_transaction` (`backend/src/services/flutterwave.rs:142-184`) walks the returned array:

- skips entries whose `tx_ref` does not equal the requested one;
- records that the reference was seen at all;
- skips non-`successful` entries (case-insensitive);
- a **second** `successful` entry for the same reference → `400 "ambiguous successful transactions"` (`:163-171`);
- exactly one → return it;
- none but reference seen → `400 "payment was not successful"` (`:178-180`);
- reference never seen → `400 "transaction not found"` (`:181-183`).

This is what stops an earlier failed attempt from hiding a later successful charge, and stops two successful charges from being settled as one.

### 6.5 Amount matching

`amount_matches(order_subunit: i64, paid_amount: Option<f64>)` (`backend/src/services/flutterwave.rs:223-235`):

- `None` or non-finite → `false`;
- `paid_subunit = (paid * 100.0).floor() as i64` — **floor, never round** (9.995 against a 10.00 order is 999, not 1000);
- `paid_subunit >= order_subunit` — underpayment never provisions.

Currency compare is `data.currency` case-insensitive against `order.currency`, and a missing currency is a mismatch (`backend/src/routes/payments.rs:696-699`).

### 6.6 Refund

Flutterwave refunds need the **numeric transaction id**, not the stored `tx_ref`. The code re-verifies first to obtain it (`backend/src/routes/payments.rs:1477-1486`), then `POST {API_BASE}/transactions/{id}/refund` with an empty JSON body (`:1487-1493`). Success is `status == "success"` (case-insensitive string, not a bool — `:1504-1508`).

### 6.7 No polling, no webhook

`poll_provider_refund` has no Flutterwave arm, so a pending Flutterwave refund returns `409 "provider refund is pending and has no safe automatic status reconciliation; verify it in the provider dashboard"` (`backend/src/routes/payments.rs:1526-1557`).

There is **no Flutterwave webhook at all**. Settlement depends entirely on the client polling or the sweeper (`backend/src/routes/payments.rs:2323-2326`, `:2361-2376`).

## 7. The refund pipeline

Entry point `POST /api/v1/payments/orders/refund` → `refund_order` (`backend/src/routes/payments.rs:1817-2138`).

### 7.0 Guard ladder (before any state change)

1. Rate limit per IP: `order-refund` 5/60 s (`backend/src/routes/payments.rs:1827-1831`).
2. Admin secret, constant-time, non-empty expected value required → `403 "admin secret required"` (`:1832-1838`). `ALLOW_MANUAL_PAYMENTS` and `ALLOW_CREDITS_ADJUST` are irrelevant here — refunds are privileged in every environment.
3. `require_user` (`:1840`).
4. Order lookup scoped to the request's product store, by `_id` only — the *order's* owner is the target, not the caller (`:1841-1855`).
5. `order.credits` must be finite and non-negative → `Internal("refund rejected: order credits must be finite and non-negative")` (`:1872-1876`).

Then the **branch split**, which is the single most important thing to get right:

```
credit_free = status == "refund_required"
           || (status in {refund_pending, refunded} && (refund_revoke_credits == false
                                                       || (status == "refunded" && credit_applied == false)))
```

`backend/src/routes/payments.rs:1877-1891`. `credit_free == true` → §7.1. `false` → §7.2.

### 7.1 Credit-free branch

`execute_credit_free_refund` (`backend/src/routes/payments.rs:1645-1815`). Used for orders rejected **before** wallet funding, user credit, or entitlement application: duplicate starter pack, stale discounted upgrade.

Numbered steps:

1. If already `refunded` → reverse wallet economics, return `Refunded { already: true }` (`:1659-1662`).
2. `initial = status == "refund_required"`, `pending = status == "refund_pending"`. Neither → `400 "only refund_required orders can use credit-free recovery"` (`:1663-1669`).
3. If `pending`, read the raw `refund_revoke_credits`; if it is not exactly `false` → `409 "refund requires the normal credit-revocation path"` (`:1670-1681`). A missing field defaults to `true` — fail closed.
4. If `initial`, CAS `refund_required → refunding` setting `refund_revoke_credits:false` and `refund_started_at`; miss → `409 "refund-required order state changed; retry"` (`:1682-1697`).
5. Determine `provider_confirmed` from the stored `provider_refund_status` when `pending` (`:1698-1707`).
6. If not confirmed: stamp `provider_refund_started_at` (only while `refunding`), then call `request_provider_refund` (initial submission) or `poll_provider_refund` (already pending) (`:1708-1722`).
7. Handle the outcome (`:1723-1786`):
   - `Pending` → `$set status:refund_pending, provider_refund_status, refund_revoke_credits:false` and return `CreditFreeRefund::Pending` (HTTP 202).
   - `Confirmed` → CAS `refunding|refund_pending → refund_pending` with `provider_refund_status` + `provider_refunded_at`; miss → `409 "provider confirmed refund but local state changed; reconcile before retrying"`.
   - `Rejected` → if we were submitting, `$set status:refund_required, provider_refund_status:"rejected", refund_error` and return the error.
   - `Uncertain` → `$set status: refund_review (submitting) | refund_pending (polling), provider_refund_status:"unknown", refund_error` and return the error.
8. Finalize: CAS `{status:"refund_pending", refund_revoke_credits:false} → {status:"refunded", refunded_at, revoked_credits:0.0, entitlement_revoked:false, credit_applied:false}`; miss → `409 "credit-free refund finalization lost its claim; retry without granting credits"` (`:1793-1809`).
9. Reverse wallet economics; a failure is logged and **not** returned (`:1811-1814`).

Response shapes (`backend/src/routes/payments.rs:1894-1909`):

- `202` `{"order_id","status":"refund_pending","provider_status","revoked_credits":0.0,"balance":null}`
- `200` `{"order_id","status":"refunded","already":bool,"revoked_credits":0.0,"balance":null}`

### 7.2 Credit-revoking branch

`backend/src/routes/payments.rs:1911-2137`.

1. Load the target user (`:1911-1914`), compute `operation = order_operation_key(storage, order.id)` (`:1915`).
2. **Already refunded fast path** (`:1917-1941`): re-write the audit row from the existing receipt, re-run wallet reversal, read `revoked_credits` back off the order, return `200 {"already":true}`.
3. Claim by status (`:1944-1978`):
   - `provisioned` → CAS to `refunding` + `refund_started_at`; miss → `409 "order refund state changed; retry"`.
   - `refund_pending` → read `provider_refund_status` and treat confirmed as already done.
   - `refunding` | `refund_review` → `409 "refund submission may already be in flight; reconcile the provider before retrying"`.
   - anything else → `400 "only provisioned orders can be refunded"`.
4. Provider step if not confirmed (`:1980-2068`) — same four outcomes as §7.1 step 7, except `Rejected` while submitting resets the order to **`provisioned`** (not `refund_required`) with `provider_refund_status:"rejected"` (`:1997-2015`), and `Confirmed` CASes `refunding|refund_pending → refund_pending` with `provider_refunded_at` (`:2049-2066`), miss → `409 "provider confirmed the refund but local state changed; reconcile before retrying"`.
5. **Atomic user debit + receipt** (`:2073-2078`): `find_one_and_update({_id: user_id, refunded_payment_orders: {$ne: operation}}, refund_debit_pipeline(order, operation))`.
6. Read the receipt back; missing receipt → `409 "refund debit marker exists without a receipt; manual reconciliation required"` when the update returned `None`, else `Internal("committed refund debit has no receipt")` (`:2079-2093`).
7. Write the audit ledger row (`:2094`).
8. If Secondary, revoke the entitlement (`:2096-2101`) — failure is retryable because the provider confirmation and the exact debit receipt are already durable.
9. Finalize: CAS `{status:"refund_pending"} → {status:"refunded", refunded_at, revoked_credits, entitlement_revoked: is_secondary}`; miss → `409 "refund finalization lost the local state claim; retry to resume without debiting again"` (`:2103-2118`).
10. Reverse wallet economics; failure logged only (`:2120-2125`).
11. Respond `200 {"order_id","status":"refunded","revoked_credits","balance"}` with the balances **from the receipt**, not from a re-read (`:2126-2137`).

The debit pipeline itself (`backend/src/routes/payments.rs:1571-1606`) computes, as aggregation expressions:

- `total = $max($ifNull(credit_balance,0),0) + $max($ifNull(bonus_balance,0),0)`
- `take = $max(0, $min(order.credits, total))`
- `take_bonus = $min(bonus_before, take)`, `take_credit = take - take_bonus`
- writes `bonus_balance`, `credit_balance`, appends `operation` to `refunded_payment_orders`, and appends a receipt document `{order_id: operation, revoked_credits, bonus_debited, credit_debited, credit_balance, bonus_balance, total, created_at}` to `refund_receipts`.

The audit row's `_id` is `format!("refund:{}", operation)` and its `kind` is `"refund"`, `ref_id` is the bare order id (`backend/src/routes/payments.rs:1608-1633`).

### 7.3 Wallet reversal

`reverse_wallet_for_refund_in` (`backend/src/services/billing.rs:204-319`), nine ordered steps:

1. Read the raw order. If `refund_revoke_credits == false`, or (`status == "refunded"` and `credit_applied == false`) → stamp `wallet_reversed_at` + `wallet_reversal_status:"skipped_credit_free"` and return (`:217-233`). This runs **before** the legacy snapshot fallback so a pre-snapshot `refund_required` row cannot subtract unrelated funds.
2. Load the settlement snapshot (`:234`).
3. Resolve `(revenue, budget, used_legacy_fallback)` (`:235-236`).
4. `require_safe_settlement_amounts` (`:237`) — finite, both `>= 0`, `budget <= revenue + 1e-7`, else `Internal("unsafe settlement economics rejected (finite revenue >= budget >= 0 required)")` (`:152-164`).
5. `get_or_create_wallet` (`:244`), compute `operation` (`:245`).
6. Read the wallet document once and evaluate markers (`:253-269`): `refunded_orders`/`funded_orders` may hold the **bare** order id from pre-scoping builds. If a bare marker is present, `legacy_wallet_marker_owned_by_order` must prove the order id exists in exactly one product store — otherwise `409` with the ambiguity message (`:170-186`).
7. If `refunded_orders` already holds the operation (or the legacy-owned bare id) → stamp `wallet_reversed_at` and return (`:270-278`).
8. If `funded_orders` does not hold the operation (and not legacy-owned) **and** the snapshot was complete → log `refund economics skipped: snapshotted order has no wallet funding marker`, stamp `wallet_reversed_at` + `wallet_reversal_status:"skipped_unfunded"`, return (`:279-295`).
9. Otherwise reverse: pipeline `$set` with `decart_budget_usd = $max($subtract($ifNull(decart_budget_usd,0), budget), 0)`, `revenue_usd` likewise, `refunded_orders = $concatArrays($ifNull(…,[]), [operation])`, `updated_at`, filtered on `{_id:"platform", refunded_orders: {$ne: operation}}`; then stamp `wallet_reversed_at` + `wallet_reversal_status:"reversed"` (`:296-317`).

### 7.4 Provider classification

`classify_provider_refund_status` (`backend/src/routes/payments.rs:1350-1360`):

- Confirmed: `confirmed | completed | processed | refunded | success | successful`
- Failed: `failed | failure | cancelled | canceled | rejected`
- everything else (including empty/`None`) → Pending

Only explicit terminal success counts as money returned (`:1347-1349`).

`refund_stage_from_response` (`:1384-1412`): 5xx → Uncertain; non-2xx or `provider_ok == false` → Rejected; otherwise classify `data.status` — Confirmed returns the lowercased status, Pending returns `"accepted_unconfirmed"` when the status was empty.

Provider matrix (`request_provider_refund`, `:1414-1524`): `manual` (dev only, `Confirmed("local_manual")`), `paystack`, `flutterwave`, `nowpayments`/`crypto` (hard 409), anything else → `400 "refunds are not implemented for provider {other}"`.

Poll matrix (`poll_provider_refund`, `:1526-1557`): `paystack`, `manual`, everything else → 409.

### 7.5 No partial refunds

The pipeline refunds the **whole order**: `take` is clamped to `order.credits` but never parameterised by the caller. There is no amount field in `RefundBody` (`backend/src/routes/payments.rs:1333-1338`), no partial-refund ledger kind, and the wallet reversal subtracts the full snapshotted `revenue`/`budget` (`backend/src/services/billing.rs:1576`, `:1333-1338`, `:1445`, `:1487-1493`, `:1586`). A TS port must not add one without a new state machine.

## 8. Credit ledger

### 8.1 Entry shape

```rust
pub struct CreditLedgerEntry {
    #[serde(rename = "_id")] pub id: String,
    pub user_id: String,
    pub delta: f64,
    pub balance_after: f64,
    pub kind: String,
    pub ref_id: Option<String>,
    pub note: Option<String>,
    pub created_at: bson::DateTime,
}
```

`backend/src/models/credit_ledger.rs:3-14`. `kind` is documented as `signup_bonus | purchase | generation | adjustment | refund` — the actual set is larger (below).

### 8.2 Kinds actually written

| `kind` | Writer | `ref_id` | Anchor |
|---|---|---|---|
| `purchase` | settlement | order id | `backend/src/services/billing.rs:708-720` |
| `purchase` | reconciler (audit-only repair) | order id | `backend/src/services/billing.rs:2218-2228` |
| `purchase` | demo adjust, positive amount | `None` | `backend/src/routes/credits.rs:619-633` |
| `refund` | refund audit | bare order id | `backend/src/routes/payments.rs:1619-1628` |
| `credit_key` | credit-key redemption | key hash (never the key) | `backend/src/routes/credits.rs:213-225` |
| `admin_add` | admin add | `None` | `backend/src/routes/credits.rs:299-307` |
| `admin_set_total` | admin set_total | `None` | `backend/src/routes/credits.rs:299-307` |
| `adjustment` | demo adjust, negative amount | `None` | `backend/src/routes/credits.rs:619-633` |
| `burn` | credit burn | `burn:v1:{len}:{user_id}:{session_id}` or `None` | `backend/src/routes/credits.rs:883-892`, `:914-923`, `:954-963` |
| `signup_bonus` / `generation` | written elsewhere in the crate, not in this surface | — | — |

### 8.3 Uniqueness

Unique **partial** index on `(ref_id, kind)` where `ref_id` is a string, in both databases (`backend/src/db/mod.rs:536-548`). This is what makes a crashed settlement idempotent: the purchase row can only land once, so the reconciler's insert is a no-op duplicate.

Burn refs are namespaced by account: `format!("burn:v1:{}:{}:{}", user_id.len(), user_id, session_id)` (`backend/src/routes/credits.rs:679-681`) — the length prefix keeps `("a","b:c")` distinct from `("a:b","c")` (`:991-998`).

### 8.4 Signed amounts and balance

`delta` is signed (negative for burns/refunds). `balance_after` is the post-image total at write time. The user's total is `credit_balance + bonus_balance` (`backend/src/models/user.rs:89-91`).

`balance_after` is **not** always historically exact: the reconciler writes the *current* balance and labels it with `balance_after_basis: "current_at_reconciliation"` plus an explanatory `note` (`backend/src/services/billing.rs:2209-2228`). Do not "fix" this by recomputing history.

### 8.5 Bonus-first clamping

Every debit spends `bonus_balance` first, then `credit_balance`, and clamps both at zero:

| Site | Anchor |
|---|---|
| refund debit | `backend/src/routes/payments.rs:1571-1606` |
| admin `set_total` (true set) | `backend/src/routes/credits.rs:316-334` |
| admin negative delta | `backend/src/routes/credits.rs:368-384` |
| demo adjust negative | `backend/src/routes/credits.rs:589-605` |
| burn | `backend/src/routes/credits.rs:785-806` |

Each is guarded by `$expr: {$gte: [$add($ifNull(credit_balance,0), $ifNull(bonus_balance,0)), need]}` so an over-spend matches nothing and becomes `402 insufficient_credits` rather than a negative balance.

### 8.6 Balance reads

`GET /api/v1/credits/balance` (`backend/src/routes/credits.rs:26-52`) returns `credit_balance`, `bonus_balance`, `total`, `credits` (same value as `total`), `product`, `plan`.

Ledger listing: `GET /api/v1/credits/ledger`, sorted `created_at: -1`, limit 50 (`backend/src/routes/credits.rs:491-512`).

### 8.7 The balance WebSocket

`GET /api/v1/ws` → `balance_ws` (`backend/src/realtime/balance_ws.rs:24-250`).

Handshake requirements, in order:

1. Bearer token from `Authorization`; `?token=` is accepted **only outside production** (`:33-39`). Missing → `401 "missing token"`.
2. `decode_access` → `401 "invalid token"` (`:41-42`).
3. Rate limit `{sub}:{ip}` 10/60 s **and** `{ip}` 30/60 s → `429 "too many balance connections"` (`:44-53`).
4. Product from `?product=` / `?frontend_id=` else headers (`:55-59`).
5. `claims.aud` must be present and equal the product → `401 "token missing product binding"` / `"token bound to another product"` (`:61-68`).
6. User must exist in the product DB with `is_active && token_version == claims.ver` → `401 "user not found for product"` (`:70-97`).
7. `ws_origin_ok` → `403 "cross-origin websocket rejected"` (`:99-103`).
8. Global semaphore of 1024 sockets → `429 "too many balance sockets"` (`:105-110`).

Then the session loop:

- `hello` frame: `{type:"hello", product, user_id, config_revision, hint, public_base_url}` (`:127-139`).
- 10 s tick (`:141`).
- Visible state tuple `(total, credit_balance, plan, token_version, is_active)`; a `balance_update` frame is sent only when the tuple changes (`:165-185`). Equal totals can still hide a bonus purchase, a burn, or a plan change — hence the full tuple.
- `total < MIN_CREDITS_TO_START` → one `force_disconnect` frame `{reason:"credits_depleted"}` then `close(Normal)` (`:186-203`).
- Every 3rd tick (30 s) a `config_update` frame **only if** `config_revision()` actually changed (`:204-218`).
- 120 s silence bound: `timeout(120s, msg_stream.next())` breaks the loop (`:219-244`). `StreamExt::next` is cancel-safe so no frame is lost.
- `Ping` → `Pong`; a text frame containing `"ping"` → `{"type":"pong",…}`.

`MIN_CREDITS_TO_START` defaults to `5.0` (`backend/src/config.rs:816`).

## 9. Token packages and pricing

### 9.1 Token pack catalogue

`TokenPackage::catalog()` (`backend/src/models/payment.rs:116-151`), lookup by key at `:153-155`.

| key | name | credits | price_usd | price_ngn_kobo | popular |
|---|---|---:|---:|---:|---|
| `basic` | Spark | 500.0 | 5.0 | 750_000 | false |
| `starter` | Creator | 1_200.0 | 10.0 | 1_500_000 | false |
| `mid` | Studio | 3_000.0 | 20.0 | 3_000_000 | true |
| `pro` | Stage | 8_000.0 | 45.0 | 6_750_000 | false |

### 9.2 NGN / USD arithmetic

`amount_subunit` is `price_ngn_kobo` for NGN and `(price_usd * 100.0).round()` for USD (`backend/src/routes/payments.rs:210-214`). Currency is whitelisted to `NGN`/`USD` case-insensitively before that, else `400 "unsupported currency; use NGN or USD"` (`:201-208`).

The fixed kobo prices imply an FX rate baked in at catalogue time. At the default `USD_NGN_RATE = 1600.0`, `basic` sells for 750 000 kobo = ₦7 500 = **$4.6875**, not $5.00 — which is why `underfunded_packs` checks the *lower* of the two revenues (`backend/src/services/billing.rs:348-363`). Any port that prices NGN from `price_usd * usd_ngn_rate` will over-charge by ~6.7% on that pack.

### 9.3 There is no `hd` field

`PaymentOrder` has no HD field of any kind (`backend/src/models/payment.rs:4-15`, `:26-83`). `TokenPackage` has no HD field. `GET /payments/packages` does not emit one (`backend/src/routes/payments.rs:107-112`). The plan catalogue has no HD column (`backend/src/services/plans.rs:91-146`, `:149-163`).

HD is a *server-side entitlement derived from the user's tier/plan*, not a purchase attribute:

- `User::hd_entitled()` checks `tier` then `plan` against `["starter","pro","mid","creator","premium","elite"]` (`backend/src/models/user.rs:97-105`).
- `HD_CREDIT_MULTIPLIER` defaults to `1.5` (`backend/src/config.rs:817`).
- It is consumed by streaming/proxy (`backend/src/routes/streaming.rs:38-39`, `backend/src/realtime/proxy.rs:673`) and surfaced by bootstrap (`backend/src/routes/bootstrap.rs:84`).

A client-supplied `?tier=hd` is a *request*, never a billing input.

### 9.4 Secondary plan families

`ACTIVATION_PLANS` (`backend/src/services/plans.rs:24-28`) — annual licence plans:

| id | name | dollars | credits | popular |
|---|---|---:|---:|---|
| `starter` | Starter | 20.0 | 300.0 | false |
| `creator` | Creator | 75.0 | 500.0 | true |
| `pro` | Pro | 120.0 | 2_000.0 | false |

`CREDIT_PLANS` (`backend/src/services/plans.rs:31-37`) — top-ups:

| id | name | dollars | credits | popular |
|---|---|---:|---:|---|
| `test` | Test | 0.5 | 50.0 | false |
| `starter` | Starter | 20.0 | 1_000.0 | false |
| `pro` | Pro | 60.0 | 5_000.0 | true |
| `premium` | Premium | 150.0 | 10_000.0 | false |
| `elite` | Elite | 550.0 | 50_000.0 | false |

`STARTER_PACK = (10.0, 500.0)` (`backend/src/services/plans.rs:39-41`), and the starter-pack route **forces** `plan = "starter"` regardless of the request body (`backend/src/routes/activation.rs:109-111`).

**`starter` exists in both tables with different prices and credits.** `activation_plan("starter")` → $20/300 credits; `credit_plan("starter")` → $20/1000 credits. `resolve_pricing` picks by *kind* (`backend/src/services/orders.rs:60-71`), so the collision is only a trap for a port that keys a single map by plan id.

### 9.5 Display copy

`plans_for(product)` emits, for Secondary, the CREDIT_PLANS with `timeLabel` and `features` (`backend/src/services/plans.rs:91-146`):

- `test` → `~8 sec`, `starter` → `~3 min`, `pro` → `~14 min`, `premium` → `~28 min`, `elite` → `~139 min` (computed at 6 credits/second).
- features: `test` → base two; `starter` → base + "All presets included"; others → base + presets + "Priority Support".

For LiveMorph it emits the token-pack catalogue with keys `id/name/dollars/credits/popular` (`backend/src/services/plans.rs:149-163`).

`activation_plans_json()` adds `features` per activation plan (`backend/src/services/plans.rs:49-62`): starter → Face Swap / Recording-Snapshots / Video Tutorials; creator → Everything in Starter + Voice Changer / Creator Program / 15% Referral Commission / Background Change; pro → Everything in Creator + 1-on-1 Setup Call / Priority Support.

### 9.6 Upgrade pricing

`upgrade_pricing(from, to)` (`backend/src/services/plans.rs:66-76`):

| from → to | dollars |
|---|---:|
| starter → creator | 50.0 |
| starter → pro | 100.0 |
| creator → pro | 40.0 |
| anything else | `None` |

Credits for the *target* plan are carried by `resolve_pricing("upgrade", plan)` → `activation_plan(plan)` (`backend/src/services/orders.rs:68`), i.e. the full target-plan credit grant. The credits the user already holds are **not** deducted — the discount is entirely in the price (`backend/src/services/orders.rs:125-131`).

`create_plan_order` captures `source_plan` from the user's current plan at creation time and rejects a self-upgrade with `400 "you are already on the requested plan"` (`backend/src/services/orders.rs:114-124`). Settlement revalidates that source plan (`backend/src/services/billing.rs:578-609`).

## 10. Route by route contract

All paths below are relative to the `/api/v1` scope (`backend/src/main.rs:491`). Webhooks are registered **before** the authenticated handlers (`backend/src/main.rs:498-499`) so a body-consuming middleware cannot break signature verification.

| # | Method | Path | Auth | Rate limit | Success | Principal errors | File |
|---|---|---|---|---|---|---|---|
| 1 | GET | `/payments/packages` | none | — | `200 {packages,providers,currency,product}` | — | `routes/payments.rs:79-113` |
| 2 | POST | `/payments/orders` | JWT | `{uid}:{ip}` 10/60, `{ip}` 20/60 | `201` | 400 unknown package / unsupported provider / unsupported currency; 403 manual disabled | `routes/payments.rs:146-442` |
| 3 | POST | `/payments/orders/verify` | JWT | `{ip}` 30/60 | `200` | 400 amount/currency mismatch; 404 order | `routes/payments.rs:451-775` |
| 4 | GET | `/payments/orders/{id}` | JWT | `{uid}:{ip}` 20/60, `{ip}` 40/60 | `200` | 404 order | `routes/payments.rs:792-987` |
| 5 | POST | `/payments/orders/cancel` | JWT | **none** | `200 {order_id,status}` | 400 only pending; 409 already settled; 404 | `routes/payments.rs:1274-1330` |
| 6 | POST | `/payments/orders/refund` | JWT + admin secret | `{ip}` 5/60 | `200` / `202` | 403 admin secret; 400/409 per §7 | `routes/payments.rs:1817-2138` |
| 7 | POST | `/payments/webhook/paystack` | HMAC | `{ip}` 120/60 | `200` | 403 bad sig; 400 amount/currency; 404 order | `routes/payments.rs:42-50`, `:1085-1230` |
| 8 | POST | `/payments/webhook/nowpayments` | HMAC | `{ip}` 120/60 | `200` | 403 bad/missing secret; 400 mismatch; 404 | `routes/payments.rs:52-60`, `:2141-2321` |
| 9 | GET | `/payments/callback/paystack` | none | `{ip}` 120/60 (bare 429) | `200 text/html` | — | `routes/payments.rs:62-77`, `:991-1080` |
| 10 | GET | `/credits/balance` | JWT | — | `200` | 404 user | `routes/credits.rs:26-52` |
| 11 | GET | `/credits/ledger` | JWT | — | `200 [entry…]` (50) | — | `routes/credits.rs:491-512` |
| 12 | POST | `/credits/add` | key **or** JWT+admin secret | `{ip}` 10/60; `{ip}` 5/60 | `200` | 403 prod/secret; 409 key used; 402 insufficient | `routes/credits.rs:106-419` |
| 13 | POST | `/credits/adjust` | JWT | — | `200` | 403 unless dev+flag; 402 | `routes/credits.rs:522-643` |
| 14 | POST | `/credits/keys/issue` | admin secret | `{ip}` 5/60 | `201 [{keys,credits,product}]` | 403 secret | `routes/credits.rs:437-489` |
| 15 | POST | `/credits/burn` | JWT | **user id** 30/60 | `200` | 400 amount; 402 insufficient; 409 replay mismatch | `routes/credits.rs:732-975` |
| 16 | POST | `/starter-pack/pay` | JWT | `{ip}` 10/60 | `200` | 403 secondary-only; 409 already claimed | `routes/activation.rs:136-140` |
| 17 | POST | `/starter-pack/pay-flutterwave` | JWT | `{ip}` 10/60 | `200` | as 16 | `routes/activation.rs:141-145` |
| 18 | POST | `/starter-pack/pay-crypto` | JWT | `{ip}` 10/60 | `200` | as 16 | `routes/activation.rs:146-150` |
| 19 | GET | `/starter-pack/status` | JWT | — | `200 {status,credits,plan,order_id,product}` | 403 secondary-only | `routes/activation.rs:152-199` |
| 20 | POST | `/starter-pack/confirm-crypto` | JWT | `{ip}` 10/60 | `200` | 400 payment_id required; 404 order | `routes/activation.rs:201-204` |
| 21 | POST | `/activation/pay` | JWT | `{ip}` 10/60 | `200` | 403/400 as 16 | `routes/activation.rs:206-210` |
| 22 | POST | `/activation/pay-flutterwave` | JWT | `{ip}` 10/60 | `200` | as 21 | `routes/activation.rs:211-215` |
| 23 | POST | `/activation/pay-crypto` | JWT | `{ip}` 10/60 | `200` | as 21 | `routes/activation.rs:216-220` |
| 24 | POST | `/activation/pay-nowpayments` | JWT | `{ip}` 10/60 | `200` | as 21 | `routes/activation.rs:221-225` |
| 25 | POST | `/activation/confirm-crypto` | JWT | `{ip}` 10/60 | `200 {ok,payment_id,status,order_status,product}` | 400/404 | `routes/activation.rs:244-371` |
| 26 | GET | `/activation/nowpayments-status/{payment_id}` | JWT | `{ip}` 20/60 | `200` | 404 payment (not owned) | `routes/activation.rs:373-413` |
| 27 | POST | `/upgrade/pay` | JWT | `{ip}` 10/60 | `200` | 400 already on plan; 403/409 | `routes/activation.rs:415-419` |
| 28 | POST | `/upgrade/pay-flutterwave` | JWT | `{ip}` 10/60 | `200` | as 27 | `routes/activation.rs:420-424` |
| 29 | POST | `/upgrade/pay-crypto` | JWT | `{ip}` 10/60 | `200` | as 27 | `routes/activation.rs:425-429` |
| 30 | POST | `/renew` | JWT | `{ip}` 10/60 | `200` | 403/409 | `routes/activation.rs:431-435` |
| 31 | POST | `/credits/purchase` | JWT | `{ip}` 10/60 | `200` | 400 unknown plan | `routes/activation.rs:437-442` |
| 32 | POST | `/credits/purchase-flutterwave` | JWT | `{ip}` 10/60 | `200` | as 31 | `routes/activation.rs:443-447` |
| 33 | POST | `/credits/pay-crypto` | JWT | `{ip}` 10/60 | `200` | as 31 | `routes/activation.rs:448-452` |
| 34 | GET | `/ws` | JWT (query token dev-only) | `{sub}:{ip}` 10/60, `{ip}` 30/60 | `101` | 401/403/429 per §8.7 | `routes/realtime.rs:10`, `realtime/balance_ws.rs:24-250` |

### 10.1 `create_order` (token packs)

Body (`backend/src/routes/payments.rs:115-133`): `package_key` (required), `provider` (default `"paystack"`), `product` (**ignored** — product comes from headers only), `currency`, `pay_currency`, `device_id`.

Validation order, and this order matters for error codes:

1. `require_user` → 401.
2. Rate limits (both must pass).
3. `TokenPackage::by_key` → `400 "unknown package"` (`:169-170`).
4. Provider normalisation `crypto|usdt|nowpayments → nowpayments` (`:139-144`); `nowpayments` with empty/missing key → `400 "crypto payments are not configured on this host"` (`:173-183`).
5. Provider whitelist → `400 "unsupported payment provider"` (`:187-192`).
6. Currency default (USD for nowpayments, else `PAYSTACK_CURRENCY`), whitelist NGN/USD, then uppercase (`:194-208`).
7. `manual` while `ALLOW_MANUAL_PAYMENTS` is false → `403 "manual payments disabled (development only)"` (`:259-263`). Note this is checked **after** the order row is constructed but **before** it is inserted.

The row is inserted as `creating` **before** the provider call (`:265-277`), then flipped. The `201` payload is exactly these keys (`:425-441`): `order_id`, `package_key`, `credits`, `amount_usd`, `amount_subunit`, `currency`, `provider`, `status`, `authorization_url`, `reference`, `pay_address`, `pay_amount`, `pay_currency`, `network`, `crypto_status`. There is **no** `ok` and **no** `dev_mode` in this response (unlike the plan-order engine).

### 10.2 Plan-order routes

All of §10.2's 18 routes funnel into `pay_kind` (`backend/src/routes/activation.rs:74-134`):

1. Rate limit `{ip}` `order-create` 10/60 → `429 "too many order attempts"`.
2. `purchase_kind_allowed` — `activation|starter_pack|upgrade|renew|credits` are Secondary-only → `403 "this purchase kind is only available on the secondary product"` (`:69-72`, `:93-97`).
3. Provider must be `paystack|nowpayments|flutterwave` → `400 "unsupported payment provider"` (`:98-100`).
4. Plan id: non-empty, ≤32 chars, `[A-Za-z0-9_-]+` → `400 "invalid plan id"` (`:101-108`).
5. `starter_pack` forces `plan = "starter"` (`:109-111`).
6. `require_user`, then for `starter_pack` a pre-check `count_documents({_id, starter_pack:true})` → `409 "starter pack already claimed — pick an upgrade plan"` (`:113-131`). This pre-check is **raceable**; the authoritative single-claim is at settlement (§12).
7. `orders::create_plan_order`.

`PayBody` precedence for the plan id is `target_plan` → `plan_id` → `plan` → route fallback (`backend/src/routes/activation.rs:45-67`). Fallbacks: `starter` for starter-pack/renew/credits routes, `creator` for activation/upgrade routes. `credits/purchase` also accepts `method` (default `paystack`) and passes it as the provider (`:437-442`).

Plan-order responses are `200` with `created_order_json` (`backend/src/services/orders.rs:368-390`): `ok`, `order_id`, `kind`, `plan`, `credits`, `amount_usd`, `amount_subunit`, `currency`, `provider`, `status`, `product`, `dev_mode`, `authorization_url`, `reference`, `pay_address`, `pay_amount`, `pay_currency`, `network`, `crypto_status`.

### 10.3 Status route

`GET /payments/orders/{id}` (`backend/src/routes/payments.rs:792-987`).

Lookup by `_id` first, then by `provider_ref`, both scoped to `user_id` and to the request's product store (`:817-833`); a storage/request product mismatch is a `404` (`:839-841`).

Live crypto refresh while `status == "pending"` and provider is `nowpayments|crypto` (`:844-932`): fetch upstream, and if paid run `amount_covers` — on failure return `200` with `in_flight: true` and **do not** provision; on success CAS `pending|paid|creating|cancelled → paid` and try to provision, returning `200` with `provisioned: true`. If not paid, just persist `crypto_status`.

Then the `provisioned` early return (`:937-956`) which calls `provision_order_in` — this is what makes status a recovery path for missing entitlements.

**The block at `:962-970` is dead code**: it re-tests `order.status == "provisioned"` after the `:937` branch already returned, so `provisioned` is always `false` there and `balance` is always `null` in the final response.

### 10.4 Verify route

`POST /payments/orders/verify` (`backend/src/routes/payments.rs:444-528`, `:517-764`).

Body: `order_id` (required), `reference` (optional, used only as a *lookup* fallback — never as the provider reference).

- `provisioned` → drive `provision_order_in`, return `200 {order_id,status,credits,access_key,plan,balance}` (`:502-515`).
- Provider dispatch (`:517-752`), each arm verifies **only** `order.provider_ref`:
  - `paystack` — amount must equal `amount_subunit`, currency case-insensitive equal; CAS to `paid`.
  - `nowpayments|crypto` — payment id must echo back; terminal failure → guarded `failed` (only from `pending|creating`) then `400 "crypto payment {status}"`; not-paid → persist `crypto_status`, return `200` with `in_flight`; paid but `amount_covers` false → `200` with `in_flight: true`, **no** provisioning; paid and covered → CAS to `paid`.
  - `flutterwave` — `amount_matches`, currency case-insensitive; CAS to `paid`.
  - `manual` — `403` unless dev; immediate CAS to `paid`.
  - other → `400 "unsupported provider: {other}"`.
- Then `provision_order_in` and the success envelope (`:755-764`).

### 10.5 Balance and ledger

Covered in §8.6.

### 10.6 Burn

`POST /credits/burn` (`backend/src/routes/credits.rs:646-975`).

Body: `amount` (default 0), `reason`, `session_id`, `product` (used as a reason fallback only).

1. `require_user`, rate limit keyed on **`auth.user_id`** — not IP (`:739-741`).
2. `amount` must be finite and `>= 0.001` → `400 "amount must be finite and >= 0.001 credits"`; `> 1_000_000` → `400 "amount too large"` (`:744-753`).
3. `reason` = `reason` or `product`, truncated to 256 chars; `session_id` trimmed, non-empty, truncated to 128 chars (`:754-764`).
4. Balance filter `$expr` `credit+bonus >= amount` (`:773-784`).
5. With `session_id` (`:813-937`): compute `request_hash = burn_request_hash(amount, reason)` (SHA-256 over domain tag + `amount.to_bits().to_be_bytes()` + a length-prefixed reason, `:660-673`), build the original response document, filter additionally on `burn_sessions: {$ne: sid}` **and** `burn_receipts.session_id: {$ne: sid}`, then `find_one_and_update` with a pipeline `$set` that debits and appends both arrays in one write.
   - Miss → re-read the user, run `burn_replay_response` (`:687-730`): identical hash → return the stored original response verbatim (`200`), and repair a missing audit row without touching balances (`:877-910`); different hash → `409 "session_id was already used with a different burn request"`; legacy bare `burn_sessions` marker with no receipt → `409 "session_id predates burn request binding; use a new session_id"`; nothing → `402 insufficient_credits`.
6. Without `session_id` (`:940-974`): plain guarded pipeline debit, `402` on miss, audit insert via `record_committed_audit`.

Response `200`: `{ok:true, credit_balance, bonus_balance, total, product}`.

## 11. Rate limit inventory for this surface

`check_rate_limit(key, action, max_requests, window_secs)` — in-memory sliding window, key normalised to `(key.to_lowercase(), action)`, `MAX_BUCKETS = 65_536`, poisoned mutex fails **closed** (`backend/src/auth/ratelimit.rs:13`, `:134-206`).

**18 call sites, 15 distinct action strings.** `order-create` and `admin-secret` each appear twice, so the buckets are shared across those pairs.

| # | Action | Key | Limit | Anchor |
|---|---|---|---|---|
| 1 | `paystack-callback` | ip | 120 / 60 | `backend/src/routes/payments.rs:72` |
| 2 | `order-create` | `{user_id}:{ip}` | 10 / 60 | `backend/src/routes/payments.rs:162-166` |
| 3 | `order-create-ip` | ip | 20 / 60 | `backend/src/routes/payments.rs:164` |
| 4 | `order-verify` | ip | 30 / 60 | `backend/src/routes/payments.rs:464-466` |
| 5 | `order-status` | `{user_id}:{ip}` | 20 / 60 | `backend/src/routes/payments.rs:806-810` |
| 6 | `order-status-ip` | ip | 40 / 60 | `backend/src/routes/payments.rs:808` |
| 7 | `webhook-paystack` | ip | 120 / 60 | `backend/src/routes/payments.rs:1096-1098` |
| 8 | `order-refund` | ip | 5 / 60 | `backend/src/routes/payments.rs:1829-1831` |
| 9 | `webhook-nowpayments` | ip | 120 / 60 | `backend/src/routes/payments.rs:2151-2153` |
| 10 | `order-create` | ip | 10 / 60 | `backend/src/routes/activation.rs:84-86` |
| 11 | `confirm-crypto` | ip | 10 / 60 | `backend/src/routes/activation.rs:268-271` |
| 12 | `nowpayments-status` | ip | 20 / 60 | `backend/src/routes/activation.rs:382-385` |
| 13 | `credits-add` | ip | 10 / 60 | `backend/src/routes/credits.rs:115-118` |
| 14 | `admin-secret` | ip | 5 / 60 | `backend/src/routes/credits.rs:248-251` |
| 15 | `admin-secret` | ip | 5 / 60 | `backend/src/routes/credits.rs:451-453` |
| 16 | `credits-burn` | **user id** | 30 / 60 | `backend/src/routes/credits.rs:739-741` |
| 17 | `ws-balance` | `{sub}:{ip}` | 10 / 60 | `backend/src/realtime/balance_ws.rs:48-52` |
| 18 | `ws-balance-ip` | ip | 30 / 60 | `backend/src/realtime/balance_ws.rs:49-52` |

Notes that change behaviour:

- **`||` short-circuits.** `if !check(a) || !check(b)` means the second bucket is *not consumed* when the first already denied (`backend/src/routes/payments.rs:163-164`, `:807-808`, `backend/src/realtime/balance_ws.rs:48-49`). A port that evaluates both unconditionally will double-charge the second bucket on every rejected request.
- `credits-burn` is the only limit keyed on an identity rather than an IP, so it is immune to IP rotation and equally unaffected by shared NAT.
- The two `admin-secret` sites share one bucket per IP: exhausting it on `/credits/add` also blocks `/credits/keys/issue`.
- `POST /payments/orders/cancel` has **no** rate limit of its own; it inherits nothing.
- The Paystack browser callback returns a bare `429` with an empty body rather than the `AppError` envelope (`backend/src/routes/payments.rs:73`), because the handler returns `HttpResponse` directly.
- Rate-limit state is per-process. Horizontally scaling silently multiplies every limit by the instance count (`backend/src/auth/ratelimit.rs:129-133`).
- `client_ip` only trusts `X-Forwarded-For` when the direct peer is in `TRUSTED_PROXY_IPS` (empty by default = trust nobody), and walks XFF from the right, skipping trusted hops (`backend/src/auth/ratelimit.rs:21-76`). `X-Real-IP` is never used.

## 12. Platform wallet and economic guards

### 12.1 Shape

```rust
pub struct PlatformWallet {
    #[serde(rename = "_id")] pub id: String,
    pub decart_budget_usd: f64,
    pub revenue_usd: f64,
    pub updated_at: bson::DateTime,
}
```

`backend/src/services/billing.rs:27-36`. Collection `platform_wallet`, document `_id = "platform"`, **primary database only** (`:38-47`). One shared Decart account ⇒ one shared budget.

Creation is an atomic `$setOnInsert` upsert; a lost race re-reads the winner's row rather than returning a duplicate-key 500 (`backend/src/services/billing.rs:49-78`).

### 12.2 Guard table

| Guard | Rule | Anchor |
|---|---|---|
| revenue derivation | USD → `amount_subunit/100`; NGN → `amount_subunit/(usd_ngn_rate*100)` if rate > 0 else `amount_usd`; other → `amount_usd` | `backend/src/services/billing.rs:83-96` |
| budget derivation | `revenue * (1 - clamp(margin, 0, 0.9))`, floored at 0 | `backend/src/services/billing.rs:99-102` |
| safety | finite, `revenue >= 0`, `budget >= 0`, `budget <= revenue + 1e-7` | `backend/src/services/billing.rs:152-164` |
| prepaid seconds | `budget / decart_usd_per_second` (0 when the rate is ≤ 0) | `backend/src/services/billing.rs:496-500` |
| claim snapshot | `paid → provisioning` writes `revenue_usd`, `decart_budget_usd`, `prepaid_decart_seconds`, `claimed_at` in one write | `backend/src/services/billing.rs:484-521` |
| funding | `$inc` both fields, `$push` operation, filtered on `funded_orders: {$ne: operation}` | `backend/src/services/billing.rs:653-683` |
| refund reversal | `$max($subtract(...), 0)` on both fields, `$concatArrays` the marker | `backend/src/services/billing.rs:296-308` |
| usage debit | `$inc -cost` + `$push billed_charges`, filtered on `$ne: charge_id` **and** `decart_budget_usd >= cost` | `backend/src/services/billing.rs:2113-2168` |
| enforcement toggle | enforced when `is_production() || !allow_credits_adjust` | `backend/src/services/billing.rs:2109-2111`, test `:2291-2301` |
| underfunded report | per-pack `(name, funded_seconds, sold_seconds)` where `sold > funded + 1e-9` | `backend/src/services/billing.rs:340-374` |
| boot refusal | production only; error lists every offending pack | `backend/src/services/billing.rs:376-398`, called at `backend/src/main.rs:248-255` |

The usage-debit 402 string is verbatim: `"platform Decart budget exhausted — top up Decart account / wait for new purchases"` (`backend/src/services/billing.rs:2161-2164`).

### 12.3 Defaults

`credits_per_second = 6.0`, `decart_usd_per_second = 0.02`, `platform_margin_ratio = 0.35`, `usd_ngn_rate = 1600.0`, `min_credits_to_start = 5.0`, `hd_credit_multiplier = 1.5`, `paystack_currency = "NGN"`, `nowpayments_default_pay_currency = "usdttrc20"`, `allow_manual_payments = false`, `allow_credits_adjust = false`, `public_base_url = "http://127.0.0.1:3001"` (`backend/src/config.rs:798-841`).

`is_production()` is a **fail-closed allowlist**: only `development|dev|local|test` are non-production; anything else (including typos and `staging`) gets every production guard (`backend/src/config.rs:390-397`).

### 12.4 What the wallet does *not* track

It does not track per-product revenue (that lives on the order rows), and it does not track user credits (those live on `users`). The refund path reads the **order's** snapshot, not the wallet, to decide how much to subtract — so a refund of an order whose funding marker was lost is skipped (`wallet_reversal_status:"skipped_unfunded"`), never guessed.

## 13. Implementation traps

Twenty things that will bite a faithful port. Each is a real defect or a deliberate hazard in the Rust, not a style opinion.

1. **`create_order` ignores the CAS result.** The `creating → pending` update at `backend/src/routes/payments.rs:405-423` discards the `UpdateResult`. If a webhook already flipped the row, the `201` still reports `status: "pending"` from the in-memory order while the database says `paid`. Preserve awareness; do not "fix" silently, because a port that starts returning 409 here changes the client contract.

2. **`order_status` tail is unreachable.** `backend/src/routes/payments.rs:937-956` returns for every `provisioned` order, so the identical test at `:962-970` can never be true and `balance` is always `null` in the final envelope.

3. **The browser callback returns a bare 429.** No `AppError` envelope, no JSON body (`backend/src/routes/payments.rs:73`). A client that always parses JSON breaks here.

4. **Error messages carry serde prefixes.** `AppError`'s `Display` impls prepend `unauthorized: `, `bad request: `, `conflict: `, `payment required: `, `forbidden: `, `not found: ` (`backend/src/error.rs:8-28`), so the JSON `message` is e.g. `"conflict: starter pack already claimed — this order is flagged for refund"`. `Internal(detail)` is replaced with the literal `"internal error"` and the detail is only logged (`:70-77`). All errors set `Cache-Control: no-store`; 429s also set `Retry-After` and `X-RateLimit-Reset` to the same value (default 60) (`:78-88`).

5. **`access_key_plain` is `#[serde(skip)]`.** `backend/src/models/payment.rs:60-61`. It is set in memory and returned exactly once; it is **never persisted**. The whole-document `$set` at `backend/src/routes/payments.rs:402-410` therefore cannot leak it. Any port that spreads the order object into an update will persist the plaintext activation secret.

6. **Two order-creation engines with different key checks.** `services::orders` checks provider config before the row exists in some paths and after in others; `routes::payments::create_order` inserts first and fails after (`backend/src/routes/payments.rs:172-183` vs `backend/src/services/orders.rs:205`, `:240-249`, `:275-279`, `:320`, `:336`, `:229-235`). Their error strings differ (`"crypto payments are not configured on this host"` in both, but `"paystack payments are not configured on this host"` only in `orders.rs:206-208`).

7. **`dev_mode` is trusted for amount.** When `order.dev_mode && !is_production()`, the Paystack webhook skips the upstream re-verify entirely and treats the order row as authoritative on amount and currency (`backend/src/routes/payments.rs:1157-1184`). Never reachable in production because `is_production()` is fail-closed.

8. **Four distinct become-paid filters.** `pending|paid|creating|cancelled` (verify, webhooks), `pending|creating` (activation confirm), `pending|creating|cancelled` (sweeper), and the unguarded `$set` in the refund/refund_required paths. Collapsing them into one changes which races are survivable.

9. **Manual refund asymmetry.** `request_provider_refund` rejects manual refunds in production (`backend/src/routes/payments.rs:1420-1428`) but `poll_provider_refund` returns `Confirmed("local_manual")` unconditionally (`:1553`).

10. **Polling supports only Paystack and manual.** A pending Flutterwave or NOWPayments refund can never be auto-reconciled (`backend/src/routes/payments.rs:1530-1557`).

11. **Two `payment_id` canonicalisations.** `nowpayments::deserialize_payment_id` strips leading zeros from strings (`backend/src/services/nowpayments.rs:59-65`), while the IPN handler stringifies a JSON number directly (`backend/src/routes/payments.rs:2183`) and the binding check compares raw strings (`:2229`). A zero-padded IPN payment id will pass deserialisation but fail the equality check.

12. **`sort_json` must be byte-exact.** The NOWPayments MAC input is `serde_json::to_vec` of the key-sorted body (`backend/src/services/nowpayments.rs:245-291`). Any reformatting → 403.

13. **`plans.rs` has two `starter` ids.** `ACTIVATION_PLANS` `starter` is $20/300 (`backend/src/services/plans.rs:25`), `CREDIT_PLANS` `starter` is $20/1000 (`:33`).

14. **Upgrade credits are not netted.** `upgrade_pricing` returns only a price; the order still grants the full target-plan credit count (`backend/src/services/plans.rs:66-76`, `backend/src/services/orders.rs:125-131`).

15. **`renewal_expiry` is test-only.** It exists under `#[cfg(test)]` (`backend/src/services/billing.rs:2246-2256`); production uses `extended_expiry`, which extends from `max(current_expiry, paid_at)` rather than from `paid_at` alone (`:1158-1172`). The two disagree for a live key.

16. **Entitlements are non-transactional.** Key writes and user writes are separate documents on standalone MongoDB, reconciled after the fact by `reconcile_license_divergence` / `finalize_license_writes` (`backend/src/services/billing.rs:811-828`, `:441-473`, `backend/src/routes/payments.rs:2445-2458`). There is no transaction anywhere in this surface.

17. **`credit_applied` is not a mutex.** It is set *after* the credit lands, purely for the audit reconciler (`backend/src/services/billing.rs:764-770`, read at `:2199`). The real mutex is `provisioned_orders`.

18. **The reconciler is audit-only.** It writes a missing `purchase` ledger row and must never `$inc` a user (`backend/src/services/billing.rs:2170-2177`, `:2218-2228`). A port that "repairs" the balance double-credits.

19. **The sweeper includes `cancelled`.** `sweep_pending_orders` scans `pending|creating|cancelled` because a user can cancel in the UI and still pay at the provider (`backend/src/routes/payments.rs:2338-2345`). Removing `cancelled` strands real money.

20. **`ws_origin_ok` deliberately does not trust `Host`.** A raw-socket client can set `Origin` and `Host` to the same attacker domain; only `PUBLIC_BASE_URL` (scheme+host+port) and explicit CORS origins pass (`backend/src/auth/ratelimit.rs:98-123`, `:83-97`).

## 14. Test obligations

Forty-two tests that pin the guards above. Each row names the invariant, not the implementation.

| # | Obligation | Guard it pins | Anchor |
|---:|---|---|---|
| 1 | Every state transition rejects a wrong source status | state-machine filters | `backend/src/routes/payments.rs:544`, `:573-575`, `:1309`, `:1946-1954` |
| 2 | Operation key is `{crate}:{product}:{order_id}` and differs per store | idempotency scoping | `backend/src/services/billing.rs:132-134` |
| 3 | Wallet funding happens exactly once across retries and concurrent workers | `funded_orders` marker | `backend/src/services/billing.rs:664-683` |
| 4 | User credit happens exactly once across retries and concurrent workers | `provisioned_orders` marker | `backend/src/services/billing.rs:690-704` |
| 5 | Sweeper recovers a paid-but-unprovisioned order | `paid`/stale-`provisioning` scan | `backend/src/routes/payments.rs:2419-2438` |
| 6 | Stale claim older than 120 s is reclaimed; a missing `claimed_at` falls back to `created_at` | reclaim arithmetic | `backend/src/services/billing.rs:542-559` |
| 7 | Paystack HMAC accepts a valid signature | HMAC-SHA512 | `backend/src/services/paystack.rs:200-207` |
| 8 | Paystack HMAC rejects a tampered body | raw-body signing | `backend/src/services/paystack.rs:208-216` |
| 9 | Paystack HMAC rejects a wrong secret | key binding | `backend/src/services/paystack.rs:217-223` |
| 10 | Paystack webhook with no configured secret fails closed | `:1120-1123` | `backend/src/routes/payments.rs:1120-1123` |
| 11 | Paystack webhook rejects amount mismatch | integer equality | `backend/src/routes/payments.rs:1169-1181` |
| 12 | Paystack webhook rejects currency mismatch case-insensitively only for real mismatches | `eq_ignore_ascii_case` | `backend/src/routes/payments.rs:1170` |
| 13 | `dev_mode` orders skip re-verify outside production and never inside | env gate | `backend/src/routes/payments.rs:1157-1184` |
| 14 | NOWPayments IPN rejects a payment_id that does not match the stored ref | binding chain | `backend/src/routes/payments.rs:2229-2233` |
| 15 | `amount_covers` fails closed when neither actually_paid nor a same-currency outcome exists | §5.5 rule 3 | `backend/src/services/nowpayments.rs:224-242` |
| 16 | `payment_id` canonicalisation strips leading zeros and rejects negatives | visitor | `backend/src/services/nowpayments.rs:38-86` |
| 17 | `select_successful_transaction` returns the single successful entry | selection | `backend/src/services/flutterwave.rs:142-184` |
| 18 | `select_successful_transaction` rejects two successful entries as ambiguous | selection | `backend/src/services/flutterwave.rs:163-171` |
| 19 | Flutterwave amount floor rejects 9.995 against 10.00 | floor compare | `backend/src/services/flutterwave.rs:223-235` |
| 20 | Credit-free refund path completes without touching user credits | §7.1 | `backend/src/routes/payments.rs:1645-1815` |
| 21 | Credit-free refund refuses when `refund_revoke_credits` is not exactly false | fail-closed default | `backend/src/routes/payments.rs:1670-1681` |
| 22 | Bonus-first split debits bonus then credit, both clamped at 0 | debit pipeline | `backend/src/routes/payments.rs:1571-1606` |
| 23 | Refund replay returns the stored receipt and does not debit twice | `refunded_payment_orders` | `backend/src/routes/payments.rs:2073-2078` |
| 24 | Refund finalization failure after debit resumes without debiting again | receipt + CAS | `backend/src/routes/payments.rs:2103-2118` |
| 25 | A rejected provider refund resets to `provisioned` (credit path) and to `refund_required` (credit-free path) | asymmetry | `backend/src/routes/payments.rs:1997-2015`, `:1757-1771` |
| 26 | An uncertain provider refund lands in `refund_review` and is never resubmitted | `refund_review` | `backend/src/routes/payments.rs:2016-2028` |
| 27 | Wallet reversal is skipped for a credit-free order and records why | `wallet_reversal_status` | `backend/src/services/billing.rs:217-233` |
| 28 | Wallet reversal is skipped when the funding marker is missing but the snapshot is complete | `skipped_unfunded` | `backend/src/services/billing.rs:279-295` |
| 29 | Starter pack single-claim is enforced at settlement, not just at creation | settlement CAS | `backend/src/services/billing.rs:616-651` |
| 30 | A stale upgrade source plan flags the order for refund | `upgrade_source_is_valid` | `backend/src/services/billing.rs:578-609`, `:2258-2285` |
| 31 | Rank/order guards prevent a lower plan from overwriting a higher one | `plan_write_guard` | `backend/src/services/billing.rs:921-949` |
| 32 | Entitlement revocation only deactivates the key owned by that order | `revoke_secondary_entitlement_for_refund` | `backend/src/services/billing.rs:2012-2106` |
| 33 | A renewal extends by exactly 365 days from `max(current_expiry, paid_at)`, once | `extended_expiry` + marker | `backend/src/services/billing.rs:1158-1172`, `:1446-1538` |
| 34 | Activation secret is deterministic for an order and stable across retries | HMAC derivation | `backend/src/services/billing.rs:1737-1765` |
| 35 | Activation secret is never rotated for a bound/delivered key | rotation guard | `backend/src/services/billing.rs:1819-1825` |
| 36 | Ledger uniqueness on `(ref_id, kind)` suppresses a duplicate purchase row | partial unique index | `backend/src/db/mod.rs:536-548` |
| 37 | Reconciler writes an audit row and never credits | audit-only | `backend/src/services/billing.rs:2170-2242` |
| 38 | Burn replay with the same session+hash returns the original response; a different hash is 409 | `burn_receipts` | `backend/src/routes/credits.rs:687-730`, `:813-937` |
| 39 | Burn without a session id still debits atomically and never fails on audit | `record_committed_audit` | `backend/src/routes/credits.rs:940-974`, `:88-104` |
| 40 | Burn ledger refs are account-scoped and unambiguous | `burn_ledger_ref_id` | `backend/src/routes/credits.rs:679-681`, `:991-998` |
| 41 | Credit-key redemption is exactly once and product-scoped | `redeemed_credit_keys` | `backend/src/routes/credits.rs:150-202` |
| 42 | `set_total` is a true in-DB set, rejects negatives, and reports the delta of this operation | pipeline set | `backend/src/routes/credits.rs:282-334` |

Additional obligations not covered by a single anchor:

- **Admin credit mutation disabled in production** — `admin_credit_mutation_allowed` is `!is_production()` and is tested (`backend/src/routes/credits.rs:77-79`, `:981-988`).
- **`debit_decart_budget` exactly once + 402 on exhaustion** — `backend/src/services/billing.rs:2113-2168`; the bypass toggle has its own test (`:2291-2301`).
- **Production economics refusal** — a catalogue that sells more compute than it funds must abort boot (`backend/src/services/billing.rs:376-398`, `backend/src/main.rs:248-255`).
- **Product isolation** — an order in one store must be invisible to a request scoped to the other (`backend/src/routes/payments.rs:498-500`, `:839-841`, `:1294-1296`, `:1853-1855`).
- **Status auto-provision gate** — `GET /payments/orders/{id}` provisions only when the stored status is `provisioned` (`backend/src/routes/payments.rs:937-956`).
- **Cancel never overwrites `paid`** — `backend/src/routes/payments.rs:1304-1308`.
- **Browser callback encoding** — every non-unreserved byte of the reference is percent-encoded and both interpolations are HTML-escaped (`backend/src/routes/payments.rs:1029-1048`).
- **Duplicate webhook ack matrix** — the four distinct envelopes at `backend/src/routes/payments.rs:1148-1220` and `:2234-2308`.
- **WS `aud` binding and `force_disconnect`** — `backend/src/realtime/balance_ws.rs:61-68`, `:186-203`.

## 15. Corrections to my earlier report

Twelve places where the first pass was wrong or incomplete. Each correction was re-read against the tree.

1. **Operation-key format.** I first described it as `{order_id}` plus a product suffix. It is `format!("{}:{storage}:{order_id}", env!("CARGO_PKG_NAME"))` — the crate name comes first, and `{storage}` is `ProductId::as_str()`, not the order's stored `product` field (`backend/src/services/billing.rs:132-134`, `backend/src/product.rs:64-69`, `:120-123`).

2. **Wallet funding is `$inc` + `$push`, not an aggregation pipeline.** Only the *refund* side uses a pipeline (`$max`/`$subtract`/`$concatArrays`). Funding is a plain `$inc` of both fields plus a `$push` of the marker, with the idempotency in the filter (`backend/src/services/billing.rs:669-683` vs `:296-308`).

3. **`credit_applied` is not a mutex.** It is set after the credit lands and is only read by the audit reconciler; the real exactly-once anchor is `provisioned_orders` (`backend/src/services/billing.rs:764-770`, `:2199`).

4. **There are two order-creation engines.** `services::orders::create_plan_order` for plan-shaped purchases and `routes::payments::create_order` for token packs. They differ in reference shape (bare UUID vs `lm_`/`p2_` + UUID), response envelope (`ok`/`dev_mode` present vs absent), dev fallback (`dev_mode` rows vs hard error), and provider config checks (`backend/src/services/orders.rs:89-366`, `:26-44`; `backend/src/routes/payments.rs:375-397`).

5. **There is a second crypto-confirm path.** `POST /activation/confirm-crypto` and `/starter-pack/confirm-crypto` share `confirm_crypto_impl`, which flips `pending|creating → paid` on `is_paid` + `amount_covers` and `pending|creating|paid → failed` on terminal failure — a *third* become-paid filter I had missed (`backend/src/routes/activation.rs:252-371`, `:333`, `:345`).

6. **Flutterwave selection and the amount floor.** I had described a simple equality check. It is a single-successful-transaction selection (ambiguity is a 400) plus a `floor`-based minor-unit compare that tolerates nothing on the under side (`backend/src/services/flutterwave.rs:218`, `:142-184`, `:232`).

7. **The `plans.rs` `starter` collision.** `starter` exists in both `ACTIVATION_PLANS` ($20/300) and `CREDIT_PLANS` ($20/1000); resolution is by purchase *kind*, never by id alone (`backend/src/services/plans.rs:25` vs `:33`).

8. **There is no `hd` field anywhere** in the payment or package models. HD is a user-tier-derived entitlement (`backend/src/models/user.rs:97-105`, `backend/src/routes/streaming.rs:38-39`).

9. **The `order_status` tail is unreachable.** `backend/src/routes/payments.rs:937-956` returns first, so `:962-970` never executes.

10. **201 vs 200 key sets differ.** Token-pack creation returns 15 keys with no `ok` and no `dev_mode`; plan-order creation returns 18 keys including both (`backend/src/routes/payments.rs:425-441` vs `backend/src/services/orders.rs:368-390`).

11. **`renewal_expiry` is test-only.** Production uses `extended_expiry`, anchored to `max(current_expiry, paid_at)` (`backend/src/services/billing.rs:2246-2256`, `:1158-1172`).

12. **18 rate-limit call sites, 15 distinct action strings, and `credits-burn` is keyed by user id** rather than by IP (`backend/src/routes/credits.rs:739`).

## 16. Parity hazards

Eleven cross-language hazards. Each is a place where a literal TypeScript translation of the Rust is *syntactically* valid and *semantically* different. Read this section before writing a single line of `backend-ts/`.

### 16.1 BSON `i64` vs JS `number`

`PaymentOrder.amount_subunit` is `i64` (`backend/src/models/payment.rs:28`) and `TokenPackage.price_ngn_kobo` is `i64` (`:13`). Paystack's verify response also carries `amount: i64` (`backend/src/services/paystack.rs:44`), and the equality test against the order is integer-exact (`backend/src/routes/payments.rs:530-532`).

Node's `number` is an IEEE-754 double: integers are exact only to 2^53. Current values are safe (largest is 6 750 000 kobo), but:

- Read these fields with the driver's `Long` type and convert explicitly (`Number(long)` after a range check, or keep `BigInt`).
- **Never** round-trip them through `parseFloat`, `Number(x.toFixed(2))`, or any float arithmetic before comparison. `(pack.price_usd * 100).round() as i64` becomes `Math.round(price_usd * 100)` — which is fine for `5.0`, `10.0`, `20.0`, `45.0` because they are exactly representable, but is not a general rule.
- The Flutterwave path deliberately **floors** rather than rounds (`(paid * 100.0).floor() as i64`, `backend/src/services/flutterwave.rs:232`). `Math.round` there accepts underpayments.

### 16.2 `Double` vs `Int32` in stored amounts

`credits` is `f64` and is stored as BSON **Double**. A hand-written document like `{credits: 500}` stores **Int32**, which will not deserialize into a typed `f64` field.

The only place the Rust defends against this is the raw `credit_keys` read, which tries `f64` then `Int32` then `Int64` (`backend/src/routes/credits.rs:171-179`) — and only because those documents are inserted as untyped BSON. Typed collections (`users`, `payment_orders`, `credit_ledger`) must always be written as Double.

All credits math is Double: `credits_per_second`, burn amounts, ledger `delta`/`balance_after`, the `$expr` balance sums. In the TS driver, write `Double` explicitly (`new Double(500)`) or ensure your schema layer casts numbers to double on write; do not rely on the driver inferring it from a JS `number` — behaviour differs between driver major versions.

### 16.3 `$expr` pipeline arithmetic

Every balance guard is an **aggregation expression**, not a query operator:

- sum ≥ need: `backend/src/routes/credits.rs:356-367`, `:577-588`, `:773-784`
- `$max`/`$min` clamps: `backend/src/routes/credits.rs:368-384`, `:785-806`
- `$switch` rank expressions: `backend/src/services/billing.rs:892-919`
- refund debit: `backend/src/routes/payments.rs:1571-1606`
- wallet reversal: `backend/src/services/billing.rs:296-308`

A TS port must:

- use `$expr` with `$add`, `$ifNull`, `$max`, `$min`, `$subtract`, `$switch`, `$toLower`, `$eq`, `$gte`, `$gt`, `$concatArrays`;
- **not** pre-compute the comparison in JavaScript. `if (user.credit_balance + user.bonus_balance >= need)` re-introduces exactly the read-modify-write race the pipeline avoids — the read is stale the moment it returns;
- keep every `$ifNull` default. A missing field is `null` in an aggregation expression, and `null + 5` is `null`, which makes the whole `$gte` false — i.e. the guard silently denies instead of allowing. The Rust defaults to `0` everywhere; a port that drops them turns every legacy row into an insufficient-funds error.

### 16.4 `ObjectId` vs string `_id`

Every order, user, ledger entry and credit key uses a **string** `_id`:

- orders: `new_id()` = `Uuid::new_v4().to_string()` (`backend/src/db/mod.rs:883-885`), assigned at creation (`backend/src/routes/payments.rs:216`, `backend/src/services/orders.rs:145`);
- users: string ids assigned at signup;
- ledger entries: `new_id()` (`backend/src/services/billing.rs:709`, `backend/src/routes/credits.rs:884`);
- credit keys: `new_id()` (`backend/src/routes/credits.rs:472`);
- the platform wallet: the literal string `"platform"` (`backend/src/services/billing.rs:38`).

Do **not** use `ObjectId` anywhere on these collections, and do not let the driver's default `_id` generation insert an `ObjectId` when you omit the field. Every query in this surface passes a string; a document with an `ObjectId` `_id` is invisible to all of them.

### 16.5 `E11000` detection by code 11000, not message text

Rust currently string-matches: `e.to_string().contains("E11000")` / `contains("duplicate key")` at `backend/src/services/billing.rs:721-725`, `backend/src/routes/credits.rs:226-230`, `:926-930`, `:97`, and `contains("11000")` in the reconciler at `backend/src/services/billing.rs:2235`.

In the TS driver this must be:

```ts
if (err?.code === 11000 || err?.codeName === "DuplicateKey") { /* treated as success */ }
```

Message text is server-version- and locale-dependent. Getting this wrong in the *opposite* direction is worse than in Rust: at `backend/src/services/billing.rs:721-725` and `backend/src/routes/credits.rs:926-930` a duplicate ledger row is deliberately a **success** (the balance mutation already committed); treating it as an error makes a retry look failed and invites a second debit.

### 16.6 `$concatArrays` receipt ordering

Receipt and marker arrays are **append-only and order-significant**:

- `refunded_payment_orders`, `refund_receipts` — `backend/src/routes/payments.rs:1595-1603`
- `burn_sessions`, `burn_receipts` — `backend/src/routes/credits.rs:838-845`
- `funded_orders` / `refunded_orders` — `backend/src/services/billing.rs:679`, `:302-304`

`find_refund_receipt` scans the array and returns the **first** receipt whose `order_id` matches (`backend/src/routes/payments.rs:1560-1569`); `burn_replay_response` does the same for `session_id` (`backend/src/routes/credits.rs:695-703`).

Consequences for a port:

- Never sort, dedupe, or `$slice` these arrays.
- Never use `$addToSet` where the Rust uses `$push`/`$concatArrays`. `$addToSet` reorders and collapses duplicates, which changes which receipt wins and can resurrect a stranding bug the ordering was designed to prevent.
- If you must compact them, the compaction has to preserve the "first match wins" semantics, which means it must preserve order.

### 16.7 Dates as BSON Date

`created_at`, `paid_at`, `claimed_at`, `provisioned_at`, `refunded_at`, `wallet_reversed_at`, `expires_at` are `bson::DateTime` (`backend/src/models/payment.rs:65-73`), written via `bson::DateTime::from_chrono(Utc::now())`.

Pipeline stages mix Rust dates and bare `Utc::now()` — `backend/src/routes/credits.rs:810` and `backend/src/routes/payments.rs:1593` pass `Utc::now()` into a `$set` stage. Both serialise to BSON Date, so they are interchangeable on read.

Requirements for the port:

- Store real `Date` objects, never ISO strings and never epoch millis as `number`.
- Staleness arithmetic (`>120 s`, `>3 min`) must compare against these fields. The 120 s reclaim uses `claimed_at`, falling back to `created_at` when absent (`backend/src/services/billing.rs:542-546`); the sweeper uses `created_at` with a 3-minute cutoff (`backend/src/routes/payments.rs:2329`, `:2422`).
- Never derive staleness from `_id` (a UUIDv4 carries no time) or from a JS `Date.now()` string.
- Some raw documents are written with `Utc::now()` directly (`backend/src/routes/credits.rs:477`, `:160`) and still land as Date — so a schema that types these as string will fail to read documents the Rust wrote.

### 16.8 `matchedCount` semantics

`matched_count == 0` is the codebase's universal "someone else won the CAS" signal. Anchors: `backend/src/routes/payments.rs:1693`, `:1749`, `:1805`, `:1955`, `:2114`, `:2408`; `backend/src/services/billing.rs:522`, `:554`, `:636`, `:794`, `:1108`, `:1486`, `:1529`.

Rules:

- Use `matchedCount`, **never** `modifiedCount`. `matchedCount` counts documents that matched the filter; a no-op update (setting a field to its current value) still returns 1, whereas `modifiedCount` returns 0. Several of these CASes set values that can legitimately equal the existing value, so `modifiedCount` would report a lost race that did not happen.
- Two places **deliberately ignore** the result: `backend/src/routes/payments.rs:405-423` (the `creating → pending` flip) and `backend/src/services/orders.rs:321-339` (same flip in the other engine). That is a known defect; preserve awareness of it (§13 trap 1), do not copy the pattern into new code.
- `count_documents(...) > 0` is used as a secondary check in a few places (`backend/src/services/billing.rs:659-663`, `:2147-2159`; `backend/src/routes/credits.rs:1365-1369`) — those are *after* a CAS miss and are not substitutes for it.

### 16.9 `sort_json` byte-exactness for HMAC

The NOWPayments MAC input is `serde_json::to_vec` of the recursively key-sorted body (`backend/src/services/nowpayments.rs:245-291`).

A TS implementation must:

1. Parse the **raw body bytes** once, keeping the original number representations where possible.
2. Recursively sort object keys. `Array.prototype.sort()` on strings compares UTF-16 code units; Rust's `String` ordering compares UTF-8 bytes. These agree for ASCII keys (all NOWPayments keys are ASCII), and diverge only above U+FFFF — do not assume they agree in general.
3. Re-serialise **compactly**: `{"a":1,"b":2}` — no spaces after `:` or `,`, no pretty-printing, `null` for nulls, arrays in their original order, and numbers emitted exactly as parsed.
4. HMAC-SHA512 with the IPN secret, hex-encode, compare to `x-nowpayments-sig` (length-check then constant-time compare).

`JSON.stringify` is *not* a drop-in: it drops `undefined` (Rust's `serde_json` has no `undefined`), it renders `1.0` as `"1"` where `serde_json` renders `1.0` as `"1.0"` for an `f64`, and a replacer that reorders keys differently from `sort_json` produces a different MAC. Any reformatting yields a 403.

Paystack is the opposite: its HMAC is over the **raw body bytes** exactly as received (`backend/src/services/paystack.rs:165-185`). Do not parse-then-stringify there — capture the raw buffer before any middleware consumes it.

### 16.10 `serde` skip fields never persist

`access_key_plain` is `#[serde(skip)]` (`backend/src/models/payment.rs:60-61`). It exists only in memory, set right after minting, and is returned to the client exactly once (`backend/src/services/billing.rs:818-821`).

Because it is skipped, the whole-document serialisation at `backend/src/routes/payments.rs:402-410` cannot write it. A TS port that does `{...order}` or `$set: order` will happily persist the plaintext activation secret to Mongo — a hash-at-rest guarantee silently lost.

The same applies to the *shape* differences from `skip_serializing_if = "Option::is_none"`: most optional fields are **absent** when `None` (`backend/src/models/payment.rs:37-83`), but `provider_ref`, `provider_access_code`, `authorization_url` and `paid_at` are not skipped and therefore serialise as explicit `null`. API responses that echo the order differ accordingly, and a strict TS schema with `field?: string` will fail on the `null` ones.

### 16.11 `format!("{:.1}")` logging exactness

Three formatted strings are load-bearing for tests and dashboards:

- purchase ledger note: `"settled pack={} revenue_usd={:.4} decart_budget_usd={:.4} prepaid_secs={:.1}"` (`backend/src/services/billing.rs:715-718`);
- underfunded report entry: `"{name}: funds {funded:.2}s but sells {sold:.2}s"` (`backend/src/services/billing.rs:391`);
- the boot error embeds those entries joined with `"; "` (`backend/src/services/billing.rs:388-397`), and the development warning formats the same numbers with `{:.1}` (`backend/src/main.rs:254-255`).

Rust's `{:.N}` rounds half-to-even at the decimal place; JS `toFixed` rounds half-away-from-zero on ties and is subject to binary representation for values like `0.125`. If any test or dashboard greps these strings, reproduce Rust's formatting — a decimal formatter over the exact binary value, not `toFixed` — and keep the exact one-decimal `prepaid_secs` shape.

### 16.12 One more, because it bites hardest

The refund receipt `_id` is `format!("refund:{}", order_operation_key(storage, order.id))` (`backend/src/routes/payments.rs:1620`), which contains **two colons already** plus the crate name. It is used as a ledger `_id`, not as a `ref_id`, so it does not collide with the `(ref_id, kind)` unique index — the `ref_id` is the bare order id (`:1625`). A port that uses the composite key as `ref_id` will trip the unique index on the second refund attempt for a different order only if the crate/product segments are dropped. Keep the two fields exactly as the Rust has them.
