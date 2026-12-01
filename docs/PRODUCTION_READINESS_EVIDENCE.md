# Production Readiness Evidence — LiveMorph / OmegaMorph

Execution window: 2026-11-30.

## Status and scope

This is an execution record, not an unconditional production-readiness claim. It covers both Qt/QML/C++ desktop clients, the Rust backend, Decart/LiveKit integration, authentication and entitlements, payments/credits/refunds, realtime lifecycle and billing, Linux packaging, deployment scripts, and verification tooling.

The final gate passed after the latest RTC, direct-Decart, camera-recovery, prompt, teardown, packaging, and crash-recovery remediations. External provider, native-platform, and operational limitations remain below.

## Final repository gate

The definitive run used a fresh loopback MongoDB with `enableTestCommands=1`, a 65,536-file-descriptor limit, one build job, a 2 GiB memory cap, no swap, and hard timeouts:

```bash
LIVEMORPH_TEST_MONGODB_URI=mongodb://127.0.0.1:27027 \
QML_TEST_TIMEOUT=180 \
FRONTEND_TEST_TIMEOUT=3600 \
CARGO_TEST_TIMEOUT=3600 \
CARGO_BUILD_TIMEOUT=3600 \
bash verify.sh --quick
```

Result: **ALL VERIFY GATES PASSED**.

| Check | Result |
|---|---:|
| Backend standard unit and contract tests | 119 passed, 0 failed |
| Explicit Mongo-backed tests | 66 passed, 0 failed |
| Live backend integration against fresh isolated databases | 73 passed, 0 failed |
| Public endpoint smoke | 36 passed, 0 failed |
| Stale-slot regression | Passed |
| LiveMorph CTest and QML load | 7/7 suites passed; QML PASS |
| OmegaMorph CTest, including required QML Quick | 37/37 suites passed |
| OmegaMorph application QML load | PASS |
| OmegaMorph asset and hygiene gates | 0 violations |
| Deployment/dotenv tests in the gate | 63 passed, 0 failed; 1 unavailable-PowerShell skip |
| LiveMorph no-motion and i18n checks | No banned motion; 1,048 messages synchronized |
| Kaggle static deployment configuration | 54 managed variables; hermetic check passed |

Focused backend execution during this window also passed:

- `auth_realtime_remediations`: 21/21.
- `rtc_proxy_defects`: 3/3.
- `startup_reaper_remediations`: 5/5.
- Commerce and billing Mongo suites shown in the final gate: 16/16, 10/10, 5/5, 3/3, 3/3, 2/2, and 1/1 as applicable.

Additional frontend execution evidence:

- LiveMorph frontend integration: 72/72.
- LiveMorph Decart transport lifecycle: 18/18.
- LiveMorph camera/stage recovery: 15/15.
- LiveMorph ASan frontend integration: 72/72.
- LiveMorph ASan application QML startup/shutdown stress: 20/20.
- Native and ASan application teardown includes the heap-parent child-destruction regression.
- OmegaMorph auth-session suite: 20/20 after stabilizing its post-shutdown request quiescence check.

## Principal verified remediations

### Prompting and Decart integration

- Fresh normal and scene prompts follow Decart's documented whole-person model: `Substitute` transforms face and body; scene `Restyle` also includes the person. Explicit custom prompts and an opt-in identity lock remain authoritative.
- Decart 0.3.3 prompt and image acknowledgement behavior is preserved. Backend validation failures are nonfatal and prompt ACKs are correlated with the exact original prompt required by the native waiter.
- Normal mode retains REST session start/end, same-origin realtime validation, platform billing, HD entitlement, and first-tick admission. Direct custom-key mode is explicit and does not send the custom key to the backend or QML.

### Native realtime and shutdown

- `SessionManager` uses weak transport ownership, and the focused parent/child teardown regression passes under ASan.
- Stale connect failures, prompt/image completions, camera-frame delivery, auxiliary sinks, and reconnect generation are fenced so an older transport cannot corrupt a newer session.
- Late REST rotations cannot replace a connected or queue-progressing dial; retryable failures use the bounded reconnect ladder; SDK-unavailable remains terminal.
- Camera activation, stale-frame readiness, capture errors, recovery actions, and permission refresh were regression-tested.
- Direct mode no longer allows a LiveMorph credit-depletion event to stop or lock a valid direct custom-key session; a late normal-mode intent response is still ended.

### Backend realtime lifecycle

- REST and WS admission share the effective first whole-second charge: `max(min_credits_to_start, credits_per_second × tier_multiplier)`.
- Mongo lookup failures remain retryable and cannot falsely revoke healthy sessions.
- Direct WS end accepts either `connecting` or `generating` after a cross-replica snapshot race, and late provider events cannot resurrect an ended row.
- Ended unacknowledged rows keep the admission barrier. Single-instance startup has an explicit dead-owner acknowledgement path; multi-replica recovery still waits for real teardown acknowledgement.
- Startup/reaper paths use durable `stop_pending`, per-session stop IDs, atomic slot release, idempotent acknowledgement, and registry re-signalling. The ACK/late-add race and failed user-pull recovery have Mongo interleaving regressions.

### Packaging and platform contracts

- Linux packaging now repairs RUNPATH on every staged ELF and preserves the exact main-executable RUNPATH; package, relocation, dependency, and isolated QML startup checks pass.
- A 64-character secondary product id is consistently accepted as a URI scheme across CMake, desktop metadata, XDG registration validation, and packaging self-tests.
- OmegaMorph QML Quick, install-layout, configure-regression, Android/iOS static metadata, assets, hygiene, and package-runtime gates pass in the final matrix.

## External and operational limitations

1. A fresh Decart session was attempted during this work, but the configured provider key returned **401 Invalid or expired API key**. Current external media and a fresh backend-linked sustained session are therefore unverified. Earlier evidence in this project had a successful 60-second Decart session with 1,305 transformed 1280×720 frames through generation second 50 plus a clean ten-second shutdown; that historical success is not represented as a current provider check.
2. No physical camera or real TURN/CGNAT path was tested. No native Windows or macOS build was performed. PowerShell parsing was skipped because no PowerShell host is installed.
3. Docker is unavailable, so Compose runtime verification was not performed. Live Paystack/Flutterwave/NOWPayments, OAuth-provider, SMTP, ngrok, and real Kaggle operations were not exercised; provider-ambiguous refund outcomes intentionally require reconciliation.
4. The live integration suite retains one reset-token log-scrape warning, and its dependent new-password login check is skipped when no token is available.
5. Current DEB metadata intentionally requires Qt 6.12.1 and OpenSSL 4, with OpenSSL 3 additionally required by the bundled LiveKit SDK. Older distributions need a rebuild against their oldest supported ABI. Host OpenSSL 3/4 linker warnings do not prove portability to every image.
6. The local MongoDB 8.3.9 test server initially aborted when the shell's 1,024-file-descriptor limit was reached. The final gate used a fresh disposable server with `LimitNOFILE=65536`; this is environmental test setup, not a backend failure.
7. Historical TSan coverage was incomplete. No claim is made that every sanitizer, third-party library, GPU-specific frame path, or deployment image is defect-free.
8. `deploy_kaggle.py` remains a private, gitignored deployment file with a clean-skip test path. Its mocked and hermetic checks do not prove a real deployment cycle.

These limitations must be resolved or explicitly accepted by the release owner before any environment-specific production sign-off.
