# Agent Roster: Persistent Employees

> These agents are **permanent team members**, not one-shot helpers. They keep their label,
> their provider, their accumulated context and their file ownership for the entire project.
> Work is delivered to them with `agent_send`, never by spawning a replacement.

---

## Operating rules

1. **Never re-spawn to change task.** Use `agent_send` to the existing label.
2. **Labels are permanent.** They appear in commit messages and review notes.
3. **Ownership is exclusive.** Two agents never edit the same file. The foundation
   (`src/lib/*`, `src/models/*`, `src/app.ts`, `src/index.ts`) is owned by the human owner
   and is read-only to everybody else.
4. **Analysts are read-only forever.** They never gain write access.
5. **A failed agent is retried, not replaced.** If a provider is down, re-task or move the
   agent to another provider with `agent_send`'s `model`/`provider` parameters, keeping its
   session and context intact.
6. **The human owner is the only merger.** No agent's output lands unreviewed.

---

## Analysts (read-only)

### `constance-analyst-auth` — provider hms1
**Slice:** `backend/src/routes/auth.rs` (2,020 lines), `backend/src/services/google_oauth.rs` (150)
**Deliverable:** exhaustive behavioural spec of every auth endpoint, OTP flow, OAuth flow,
account deletion/export, and the rate-limit tuples.
**Status:** report delivered; spot-verified against source (rate-limit tuples at
auth.rs:114/129/201/463/470/545/653/748/837/1029/1422/1478/1661/1703,
`account_tombstone_update` ~1140, `hash_token` 1375, `oauth_cleanup_links`).
**Re-tasked for:** answering implementer questions, and a final diff review of `impl-auth`.

### `freddy-analyst-payments` — provider hms2
**Slice:** `backend/src/routes/payments.rs` (2,501),
`backend/src/services/{paystack,nowpayments,flutterwave}.rs`
**Deliverable:** order lifecycle, payment providers, webhook verification, refund pipeline.
**Status:** report delivered; spot-verified (paystack browser callback 429 empty body,
`list_packages` provider order, `create_order` dual rate limits, `cancel_order` CAS +
conflict string, `refund_order` ordering, credit-free refund classification).
**Re-tasked for:** final diff review of `impl-payments`.

### `amy-analyst-streaming` — provider hms3
**Slice:** `backend/src/routes/streaming.rs` (1,320), `backend/src/realtime/proxy.rs` (3,292),
`backend/src/realtime/balance_ws.rs` (250)
**Deliverable:** two-row session model, slot CAS, stop barrier, billing ticks, WS protocol,
byte budgets, select ordering, close codes.
**Status:** report delivered; **spot-verification pending**.
**Re-tasked for:** final diff review of `impl-streaming` and `impl-realtime`.

### `emily-dmitri-analyst-platform` — provider hms6
**Slice:** `backend/src/config.rs` (901), `backend/src/main.rs` (718),
`backend/src/db/mod.rs` (885), `backend/tests/*`, `backend/scripts/*`, `verify.sh`,
`backend/.env.example`, `backend/Dockerfile`
**Deliverable:** config field/default/validation table, startup cascade, complete index
inventory, every `#[test]` name, the 41-check shell suite.
**Status:** **RUNNING** as of 2026-12-08 (26 min, 59 tool calls).
**Re-tasked for:** final diff review of `impl-platform`.

---

## Implementers (write access, exclusive slice)

| Label | Provider | Files owned |
|---|---|---|
| `impl-auth` | hms1 | `backend-ts/src/routes/auth.ts`, `src/auth/*.ts`, `src/services/google-oauth.ts` |
| `impl-payments` | hms2 | `backend-ts/src/routes/payments.ts`, `src/services/{paystack,nowpayments,flutterwave,refund}.ts` |
| `impl-commerce` | hms3 | `backend-ts/src/routes/{credits,keys,activation,referral,creator,user-characters,settings,app,public,downloads}.ts`, `src/services/{plans,orders,tokens}.ts` |
| `impl-streaming` | hms4 | `backend-ts/src/routes/{streaming,stream,recording,webrtc,catalog,health,bootstrap,realtime}.ts` |
| `impl-realtime` | hms5 | `backend-ts/src/realtime/{proxy,balance-ws}.ts` |
| `impl-platform` | hms6 | `backend-ts/src/app.ts`, `src/index.ts`, `src/server.ts`, `test/parity/*`, `test/security-hardening.test.ts` |

**Status: ALL SIX DISPATCHED on 2026-12-08.**

The foundation gate passed before dispatch: `bun run typecheck` (0 errors),
`bun run lint` (0 errors / 0 warnings), `bun test` (139 pass / 0 fail),
`bun run build` (0 errors). `docs/PARITY-SPEC.md` was frozen as the contract and is
read-only to every agent.

Dispatch order was staggered so that the foundation files (`src/lib/*`,
`src/models/*`, `src/auth/*`) were complete, lint-clean and 139-tests green before
any implementer needed to build on them. The foundation is **owner-owned**; no
agent may edit it.

---

## Ownership map (no overlaps)

```
FOUNDATION  (owner only)
  src/lib/env.ts            src/lib/errors.ts         src/lib/product.ts
  src/lib/runtime-env.ts    src/lib/crypto.ts         src/lib/net.ts
  src/lib/ratelimit.ts      src/lib/db.ts             src/lib/http.ts
  src/models/*.ts
  src/auth/jwt.ts           src/auth/password.ts      src/auth/otp.ts
  src/auth/middleware.ts
  src/app.ts                src/index.ts

impl-auth
  src/routes/auth.ts        src/services/google-oauth.ts

impl-payments
  src/routes/payments.ts    src/services/paystack.ts
  src/services/nowpayments.ts   src/services/flutterwave.ts
  src/services/refund.ts

impl-commerce
  src/routes/credits.ts     src/routes/keys.ts        src/routes/activation.ts
  src/routes/referral.ts    src/routes/creator.ts     src/routes/user-characters.ts
  src/routes/settings.ts    src/routes/app.ts         src/routes/public.ts
  src/routes/downloads.ts
  src/services/plans.ts     src/services/orders.ts    src/services/tokens.ts
  src/services/mail.ts

impl-streaming
  src/routes/streaming.ts   src/routes/stream.ts      src/routes/recording.ts
  src/routes/webrtc.ts      src/routes/catalog.ts     src/routes/health.ts
  src/routes/bootstrap.ts   src/routes/realtime.ts
  src/services/streaming.ts

impl-realtime
  src/realtime/proxy.ts     src/realtime/balance-ws.ts
```

---

## Communication log

| Date | From | To | Subject |
|---|---|---|---|
| 2026-12-08 | owner | constance-analyst-auth | dispatched auth analysis |
| 2026-12-08 | constance-analyst-auth | owner | auth spec delivered |
| 2026-12-08 | owner | freddy-analyst-payments | dispatched payments analysis |
| 2026-12-08 | freddy-analyst-payments | owner | payments spec delivered |
| 2026-12-08 | owner | amy-analyst-streaming | dispatched streaming analysis |
| 2026-12-08 | amy-analyst-streaming | owner | streaming spec delivered |
| 2026-12-08 | owner | emily-dmitri-analyst-platform | dispatched platform analysis |
| 2026-12-08 | emily-dmitri-analyst-platform | owner | **pending** |
| 2026-12-08 | owner | **impl-auth** | dispatched: port `routes/auth.rs` (2020 lines) + `google_oauth.rs` |
| 2026-12-08 | owner | **impl-payments** | dispatched: port `routes/payments.rs` (2501) + 4 providers + `billing.rs` |
| 2026-12-08 | owner | **impl-commerce** | dispatched: port 10 route modules + `plans`/`orders`/`tokens`/`mail` services |
| 2026-12-08 | owner | **impl-streaming** | dispatched: port `streaming.rs` (1320) + 8 route modules + streaming service |
| 2026-12-08 | owner | **impl-realtime** | dispatched: port `realtime/proxy.rs` (3292) + `balance_ws.rs` (250) |
| 2026-12-08 | owner | **impl-platform** | dispatched: port `main.rs` app/startup + security hardening suite + parity harness |
