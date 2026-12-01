# Stage 6 verification evidence

Completed comprehensive functional, visual, integration, and memory testing with exactly 16 assigned agents: 12 Kimi, 2 Mistral, and 2 GLM distributed evenly across four NVIDIA providers. Transient failures were resumed without adding agents. The visual harness, functional QML, memory stress, persistence stress, package runtime, and memory gate lanes were completed directly after repeated transport failures, preserving the stage count.

This is the historical original Stage 6 record from 2026-11-27. Current repeat-stage evidence and counts are recorded in `VERIFICATION.md` and `REPEAT_STAGE6_RESULTS.md`; the figures below are not a current support claim.

## Reproduced verification

Verified on Linux with Qt 6.12.1, one CPU, and a hard 2 GB cgroup memory cap:

- Full normal build and CTest: **26/26 tests pass**, including the new API-failure, memory-stress, persistence-stress, and install-layout targets.
- Full QML suite: **193/193 pass**. New functional QML checks pass 7/7 and new visual-layout checks pass 38/38; the focused accessibility suite remains 12/12.
- API failure injection: **23/23 pass** for malformed/deep JSON, content limits/types, timeouts, cancellation/generation fences, HTTP failures, retry-after, refresh single-flight, and idempotent cleanup.
- Expanded session lifecycle: **18/18 pass** for LiveKit credential rotation, Hidden/Suspended behavior, deferred starts, late responses, terminal errors, reentrancy, and duplicate end suppression.
- Memory stress: **6/6 pass** for session churn, external session destruction, late callbacks, and queued-command shutdown.
- Persistence stress: **6/6 pass** for atomic preset round trips, malformed-store recovery, settings bounds, and secure-store write/read/remove cycles. Media controller remains 16/16; Stage 5 native remains 6/6.
- Real visual evidence: **30/30 PNG captures** across desktop, tablet, and mobile form factors and ten states. PNG structure, dimensions, and SHA-256 hashes validate; representative captures were visually inspected. Visual verifier self-tests pass 3/3.
- Linux package runtime: `OmegaMorph-1.0.0-linux-x86_64.tar.gz` (**188,440,964 bytes**) was created, hashed, relocated, and passed isolated offscreen QML verification. Package runtime self-tests pass 3/3.
- Sanitizers: targeted **5/5**, native **23/23**, and QML **2/2** pass. `runner.exit` is 0 and every step status is 0/0. The memory log gate reports **0 unique findings and 0 occurrences** across all three logs. Memory-gate self-tests pass 9/9.
- Static packaging gate and 5 self-test classes, 16 asset self-tests, and 19 hygiene self-test classes all pass.
- Assets: 150 files, 47,573,072 bytes, 53 production references, zero violations.
- Hygiene: zero violations across 312 text files and 144 binary assets.
- Localization: 1,876 source texts, zero new on repeat. `OmegaMorph --verify-qml` passes without safe-area, `Accessible` attachment, or `Keys` attachment errors.

The earlier media startup timeout was load-related and passed in isolation before the final full-suite rerun. The sanitizer runner rejects incomplete logs rather than reporting a false pass. QML-only suppression covers known third-party offscreen Qt cache allocations; native tests run without suppression and application-specific leaks remain detectable.

## Repairs and test hardening

- Fixed the confirmation close button's 8 px horizontal overflow found by the new visual suite.
- Expanded test-local Billing, Usage, Preset, Auth, API, Session, and Platform doubles to match real component state/signals, removing duplicate-signal and undefined-service failures without changing production contracts.
- Added real `--shot` capture, visual manifest/verifier, API failure injection, session/media/persistence stress, package runtime validation, sanitizer presets/runner, and memory log analysis.
- Corrected strict-warning, settings-key policy, dynamic page-loading, dialog mapping, and test-only secret-naming issues while keeping production behavior unchanged except for the close-button layout fix.

## Stage 7 findings still open

The audits identified concrete optimization and correctness work: capture-mutex GUI stalls, repeated frame conversion/allocation churn, unbounded outbound set-image jobs and cross-thread strings, redundant retained images, synchronous preset persistence, eager dialog/page instantiation, large preset-image decoding, touch-target and text-overflow gaps, mobile deep-link forwarding, and Android Keystore support. These are assigned to Stage 7 rather than being hidden by the passing tests.

No native non-Linux build, real Decart/LiveKit provider session, physical camera/microphone, external payment provider, clean-machine dependency certification, screen-reader session, or device-specific package signing was verified. No commit was made and no Rust backend source was edited.
