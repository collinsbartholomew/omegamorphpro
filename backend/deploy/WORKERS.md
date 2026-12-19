# Permanent worker roster

Five permanent `stepfun-ai/step-5-preview` workers. The orchestrator (this
session) issues instructions, resolves conflicts, and verifies every report;
the workers implement and test within a fixed scope and may not expand it.

| Worker | Scope | Writes | Gate |
|--------|-------|--------|------|
| `fw4-worker` | Flutterwave v3 removal, v4 charge/verify wiring | `backend/src`, `backend/tests` | `cargo check --tests --locked` |
| `parity-worker` | Test-contract parity vs the original clone | `apps/omegamorph/qml`, `apps/omegamorph/tests/qml` | `qmltestrunner` |
| `dbsync-analyst` | Deep DB-sync analysis (read-only) | none | report only |
| `sync-auditor` | Site/backend value-drift audit (read-only) | none | report only |
| `verify-worker` | Runs every gate, reports regressions | none | all gates |

## Orchestrator rules

1. Workers may not expand scope. A worker that finds work outside its scope
   reports it; the orchestrator reassigns or rejects it.
2. No worker runs `cargo build`, `cargo test` against a live database, `cmake`,
   or `next build`. `cargo check --tests --locked` and `qmltestrunner` are the
   only gates. Builds are the orchestrator's, and only after implementations
   land.
3. Every claim a worker makes must carry `file:line`. A claim without a citation
   is rejected and re-run.
4. Workers that would have to invent data to satisfy a task must STOP and
   report, not guess. Inventing an identifier or a fallback is the failure mode
   this rule exists to prevent.
5. The orchestrator verifies each report against the cited lines before acting
   on it. A worker that is wrong is corrected, not trusted.

## Decisions recorded by the orchestrator

### Flutterwave

v3 is removed. v4 is the only Flutterwave rail: OAuth2 `client_credentials`
tokens, `POST {base}/charges`, `GET {base}/charges/{id}`, and the existing
`flutterwave-signature` Base64 HMAC-SHA256 webhook. v3 was not deprecated, so
this is a deliberate migration, not a deprecation response.

### Test-contract conflicts

The owner's rule is that design tokens are the only exemption from parity.
Where a test asserts the port's divergent behaviour, the test is wrong. Both
conflicts resolve in favour of the original clone:

- Grid: 1 column below 768, 2 from 768 to 1023, 3 from 1024. The QML and
  `tst_parity_responsive.qml` both change.
- Transaction empty state: "No transactions found". The QML and
  `tst_parity_billing.qml` both change.

### Database sync

Analysis first, no implementation until `dbsync-analyst` and `sync-auditor`
report. The known constraint: product isolation between the two slots is an
audited security property, so any unification that would let one slot read or
mutate the other's user data is rejected outright. Reference data (catalog,
prices, plans, feature flags, economics) is the candidate for a single source
of truth; user data (balances, ledger, orders, sessions, tokens) is not.
