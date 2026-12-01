# Repeat Stage 1 results

Repeat Stage 1 used exactly 16 agents across four NVIDIA providers (four per
provider). Complex build, session, LiveKit, API, media, and component work was
assigned to Kimi. Model set: 8 `moonshotai/kimi-k3.1-pro`, 2
`mistralai/mistral-large-4-1t-a52b`, 2 `stepfun-ai/step-5-preview`, 2
`z-ai/glm-5.3-flash`, and 2 `minimaxai/minimax-m3.1-flash`.

## Evidence-backed repairs

- Preset selection now uses the same trailing persistence debounce as other
  library-view settings; explicit `persist()` remains the durability barrier.
- Auxiliary video sinks no longer run external `setVideoFrame()` callbacks while
  the sink mutex is held, preventing reentrant add/remove deadlocks.
- Invalid input frames now clear the capture mailbox instead of leaving the last
  valid frame repeating. A new native regression covers this behavior.
- Secure-store outages no longer delete recoverable refresh credentials or the
  public profile cache during session restoration.
- Terminal LiveKit session errors are recognized in both Decart code and message
  fields. Manual reconnects are idempotent during backoff, supersede older dial
  callbacks, and reject cleanup-time work.
- QML-facing `ApiResult.data/items` recursively filter contract credentials while
  preserving C++ credential flow and public health metadata. Activation-specific
  redaction remains intact.
- Platform deep-link capabilities reflect desktop-only delivery, and the
  application event filter is removed during `PlatformServices` destruction.
- `MediaController` permission handling, Android cache lifetime, external session
  destruction, reentrant peer synchronization, and recording detach behavior were
  repaired without changing shared LiveKit ownership.
- Shared mobile buttons enforce their minimum target width.
- CMake headless execution, custom GNU install layouts, dependency development
  exclusions, patchelf scoping, and dependency timestamp policy were repaired.
- The i18n manager now preserves source whitespace, validates caches, prevents
  duplicate/stale translation jobs, retries short responses, preserves stale
  fallback translations, and installs successful in-memory translations even
  when cache persistence fails.
- Test doubles match real validation behavior; smoke close assertions and asset
  checker diagnostics/statistics were corrected.

## Integration verification

- Offline full build: pass with local Decart/LiveKit dependency sources.
- Complete CTest suite: **27/27 pass**, 236.81 s.
- Full QML suite: **201/201 pass**.
- Native stale-frame regression: **8/8 pass**, including init/cleanup.
- Frontend QML secret-boundary workflow: **11/11 pass**, including public health
  metadata and activation-specific secret removal.
- Localization: **1,865 source texts**, with **0 new** on the second `lupdate`.
- Asset and hygiene gates: zero violations.
- `git diff --check`: clean.

Evidence logs:

```text
/home/omega/tmp-build/r2-stage1-ctest.log
/home/omega/tmp-build/r2-frontend-filter.log
/home/omega/tmp-build/r2-performance-initial.log
/home/omega/tmp-build/r2-lupdate-second.log
```

Limits remain the same as in `STAGE7_RESULTS.md`: this is Linux/offscreen
loopback evidence, not non-Linux hardware, physical media, provider, or
clean-machine certification. No Rust backend files were edited and no commit was
created.
