# Full-Stack Production Readiness Audit — 2026-11-21

## Scope and method

Five fresh backend agents were launched (auth/runtime, money, realtime/client,
routes/client, DB/deploy). Three returned detailed findings; the other two were
rate-limited. Every scope was also reviewed directly. No findings were accepted
as fixed without compilation and live verification. Test services used an isolated
MongoDB on :27018 and an isolated backend on :3876, not the development instances.

## Defects fixed in this pass

### Realtime billing and lifecycle
- Reporting and watermark are now a single commit. A post-debit balance read or
  telemetry failure can no longer advance the watermark or cause the next tick
  to charge the same usage twice.
- Slot ownership is explicit (`slot_claimed`). Rows are stamped unclaimed at
  creation and claimed only after the atomic claim succeeds; failed claims never
  release another session's slot. Healers count only claimed rows.
- Restart recovery uses actual proxy activity (90s inactivity) and never zeroes
  a user who still owns a fresh slot elsewhere in the deployment.
- Token/account revocation is revalidated every 10s on an active realtime
  stream; ended REST intents also terminate generation.
- Charge IDs remain deterministic by Decart session + tick/final seconds, and
  the previous row's exact `billed_watermark` is restored on reconnect.
- Upstream writer tasks are timeout-bounded and aborted on teardown; queue
  reservations are released by RAII even when `select!` cancels a send future.

### Frontend/backend contract synchronization
- REST session intent IDs are passed through the Qt WS handshake. HD requests
  require entitlement; standard requests always bill standard. `starter` is now
  included in the HD tier matrix to match the UI.
- Prompts/images are queued until the SDP answer is applied, matching the
  provider protocol. The integration test already proves this ordering.
- ICE configuration is fetched only after authentication is installed, never
  unauthenticated at app boot. REST and WS origins now share one
  `baseUrlChanged` rewiring path, and base URLs must be origin-only (no path).
- Prompt rejection has a UI failure path, and `generation_ended` returns the
  session to Connected instead of leaving a perpetual "morphing" state.
- Upstream error codes are normalized to stable machine codes rather than
  provider-specific prose.

### Authentication and security
- Late refresh/profile/OTP/OAuth responses are invalidated by a shared auth
  epoch on every local session clear, so they cannot re-login after sign-out.
- OTP and password-reset mail errors propagate correctly in production, including
  missing SMTP. Provider/recipient details stay out of client responses.
- Per-email throttles are uniform regardless of account existence; DB counts
  are not used as an enumeration oracle.
- Production config now rejects path-prefixed public base URLs, and frontend
  normalizers apply the same origin-only rule.

### Build and verification harness
- `verify.sh` now always prefers `.test.env` for its own gate backend unless an
  explicit secret is provided; a nonempty production `.env` secret no longer
  masks the test secret. The admin integration tests pass.
- The frontend integration test's OAuth URL raw string was converted to an
  escaped normal string because moc treated `//` inside the raw string as a
  comment. OAuth poll responses are delayed deterministically to make state
  verification happen before exchange.

## Verification evidence

| Check | Result |
|---|---|
| Backend unit/hardening/regression tests | 62 passed, 0 failed |
| Live integration suite on isolated stack | 71 passed, 0 failed, 1 intentional warning |
| Endpoint smoke | 36/36 pass |
| Frontend CTest (`lm_smoke`, `lm_frontend_integration`) | 100% pass |
| `LiveMorph --verify-qml` | PASS |
| i18n catalog/no-motion/deployment gates | PASS |
| `verify.sh` full gate | **ALL GATES PASSED** |
| `git diff --check` | clean |

The isolated services were stopped after verification. No commits were made.

## Residual decisions still outside code fixes

1. Pack economics still requires business repricing/credits/margin changes;
   startup reports every underfunded pack explicitly.
2. Credits and USD still use f64. Integer minor units or Decimal128 require a
   data migration, not a silent rewrite.
3. Provider-originated chargebacks/refunds still need verified event handling
   and a policy for already-spent credits; manual refunds and wallet recovery
   are correct.
4. Strict cross-replica rate limiting needs Redis/gateway enforcement. Startup
   and slot cleanup themselves are replica-safe.
5. Configured long-lived TURN credentials should be replaced with per-user
   short-lived TURN REST/HMAC credentials (STUN-only default is safe).
