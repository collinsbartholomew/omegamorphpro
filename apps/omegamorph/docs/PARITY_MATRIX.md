# Parity and verification checklist

`DONE` means native implementation plus automated evidence. `IN PROGRESS` means the UI exists but service, platform, or production verification remains. `CONTRACT` marks an honest server-contract limitation, never a fake success. `PENDING` means substantial work remains.

| Area | Requirement | Status |
|---|---|---|
| Build | Qt 6.12/C++23, versionless QML, independent OmegaMorph target | DONE |
| Home | Exact copy, CTA behavior, hero media, six use cases, thumbnails, play/pause/cycle state, model cards | DONE |
| Navigation | Desktop collapse, mobile drawer, breadcrumbs, account/credit menu, deep links and restoration | DONE |
| Lucy | Realtime 2.6/2.5/2.1 and batch registry, API/About content, examples and pricing | DONE |
| Restyle | Realtime/batch registry, prompt flow, API/About content, examples and pricing | DONE |
| Try-On | 3.6/3.5, prompt/garment image, API/About content, examples and pricing | DONE |
| Realtime input | Camera, upload, three examples/family, side-by-side/PiP layouts, mirror and switching | DONE |
| RTC | LiveKit single-use credential join/rotation, room media, independent sinks, reconnect, watchdog, backpressure, cleanup | DONE |
| Prompt | Submit/debounce, enhance, reference set/clear, presets, save-as-preset, ack/error handling | DONE |
| Recording | Start/stop/download, actual output frames, duration cap, failure cleanup | DONE (Linux native MPEG-4 MP4 writer; encoded frames, positive packet durations, monotonic DTS, cap/failure/isolation tests) |
| Session health | Stop/fullscreen/quality indicators, idle prompt, insufficient credit and maintenance states | DONE |
| Batch | Complete upload/editor UI with `CONTRACT` disabled generation reason until backend supports jobs | CONTRACT |
| Preset studio | Built-ins/user tabs, search/filter/folders, create/edit/version/rollback/delete, local metadata + server characters | DONE |
| Preset previews | Local before/after comparison and generated thumbnails only when a supported generation path exists | DONE |
| Access keys | Actual license state/activate/revalidate/reveal/expiry/credits; unsupported generic admin operations are `CONTRACT` | DONE |
| Usage | Balance-derived totals, day/week/month chart, filters only with verifiable attribution | DONE |
| Billing | Server packs/providers, create/verify/poll/cancel, balance/ledger, external checkout and deep link | DONE |
| Auto top-up | `CONTRACT`: unavailable state only; no incompatible provider call | CONTRACT |
| Refunds/invoices | `CONTRACT`: no fake self-service refund/portal/receipt/invoice behavior | CONTRACT |
| Account | Register/login/restore/reset/logout/logout-all, secure refresh, personal profile | DONE |
| Organizations | No unsupported server mutation; personal account only | CONTRACT |
| Contact | Validated native contact/enterprise forms using support tickets | DONE |
| Disclosures | Deepfake/watermark/idle dialogs, persisted acknowledgement, accessibility | DONE |
| Localization | Embedded fonts and media, no remote dependencies or original-site traces | DONE |
| Accessibility | Focus order, labels, keyboard navigation, reduced motion, touch targets, screen-reader names | IN PROGRESS |
| Desktop | Windows/macOS/Linux/OpenBSD compile/adapters, native integration and package checks | IN PROGRESS |
| Mobile | Android/iOS compile/adapters, safe areas, permissions, suspend/resume, secure store | PENDING |
| Performance | Latest-wins frames, bounded queues/models, no GUI blocking, lazy assets | DONE (Linux regression evidence) |
| Memory | Sanitizers, ownership review, repeated start/stop/reconnect leak tests | DONE (Linux ASan/UBSan/LSan and full TSan gates; zero findings; third-party Qt/glib TSan races are classifier-exempt, app-owned races fail closed) |
| Verification | CTest, QML runtime, loopback, failure injection, screenshots, static checks, packaging evidence | IN PROGRESS |

## Design-system parity re-audit (2026-12-06, visual, both apps captured)

A pixel-level comparison of OmegaMorph's 30-state capture against LiveMorph's
reference capture found the chrome diverging from the shared "Obsidian Hex"
design system; all defects were token-level and fixed at the root so every
component follows (names are API, only values changed):

- **Surface tints.** OmegaMorph rendered on `#171719`/`#1f2225`/`#262a2e`
  blue-grey surfaces; the reference is a pure grayscale ladder on true black.
  Retuned to `#000000` base, `#080808` raised, `#101010` overlay, `#181818`
  elevated, `#222222` hover — the dominant palette of every screen is now
  (0,0,0)/(8,8,8)/(248,248,248), identical to the reference.
- **Accent.** `#0037ff` saturated blue (also present in the native palette,
  text selection, and the usage chart series) is now `#ffffff` with
  `#000000` text-on-accent; status hues align to the reference's
  (success `#34d399`, warning `#fbbf24`, error `#fb7185`, info `#38bdf8`).
- **Corner radii.** 12/14/16/24 px rounded panels are now the reference's
  sharp 0-4 px ladder (field radius keeps its contract slot above base).
- **Typography.** The body/mono families were requested as "Roobert"/"Fira
  Code Light" from woff2 resources Qt cannot register, so the whole app
  silently rendered in a system fallback. Maple Mono (the reference's
  embedded OFL font) is now embedded, registered by `FontRegistry`, and set
  application-wide; the type scale and weights match the reference
  (title 17, heading 20, banner 24, headline 32, display 56, auth 42,
  labels bold + tracked).
- Remaining chromatic pixels in captures are the original product's hero
  videos and generated preset thumbnails (media content), not chrome.

Verification: theme token suite 22/22 (alias, contrast, radius, alpha
contracts), full QML suite green, 30/30 captures with visual and
state-expectation gates, qmllint/asset/hygiene gates green, and the
LiveMorph-vs-OmegaMorph capture comparison above.

## Behavioral parity gap closed (2026-12-06): password-free and OAuth sign-in

A behavioral audit against the reference client and the backend's route table
found OmegaMorph's account auth supporting password register/login/reset only,
while the backend exposes `POST /auth/otp/request`, `POST /auth/otp/verify`,
`GET /auth/oauth/google/status|start|poll`, and
`POST /auth/oauth/google/exchange`, and the reference client uses them. Closed:

- `ApiClient` gained the six endpoints (request/verify OTP, Google
  status/start/poll/exchange) plus first-class `RequestSpec::query` support — a
  path cannot carry `?` through `QUrl::setPath` in strict mode, so query
  parameters now attach via `setQuery`.
- `AuthSession` gained `requestOtpCode`/`verifyOtpCode` (single-flight guarded,
  pasted-code normalization, generic mapped errors) and the Google flow
  (availability property, start → system browser via `Platform.openExternal`,
  bounded poll loop, ticket+verifier exchange), all sharing the existing
  credential-completion path, epoch discipline, and shutdown cancellation.
- `AuthPage` gained an email-code mode (send → verify, resend, back-to-password)
  and a server-gated "Continue with Google" button with browser-open and
  waiting-notice handling.
- The i18n production regression gate passes (36 checks, negative control
  included); the catalog grew to 1,964 texts, idempotent under lupdate.

Verification: `auth_session_integration` extended with loopback suites for both
flows (25 tests green, including single-flight dedup, wrong-code mapping, paste
normalization, poll-until-ticket, and exchange), a new QML behavior test
(`test_auth_email_code_and_google_flows`), full CTest 40/40, 30/30 captures,
and the visual/state/hygiene/asset gates.
