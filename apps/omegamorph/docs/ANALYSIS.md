# OmegaMorph source analysis

## Scope and evidence

The source is a compiled Next.js capture recovered read-only from commit `f0b7ad3` into the ignored `@OMEGA_MORPH` analysis directory. It contains 375 files (62,117,299 bytes): eight product HTML documents plus the archive index, 68 JavaScript chunks, seven CSS files, 140 resized AVIF images, 37 WebM clips, 19 MP4 clips, 19 SVGs, 18 WebP images, 16 WOFF2 fonts, and supporting PNG/JPEG/JSON files. No source TypeScript project or package manifest exists, so behavior was reconstructed from SSR markup, RSC payloads, route-specific chunks, styles, and local rendering. The other Qt application and Rust backend were inspected directly.

The capture has two limitations that must not become product behavior:

- Account pages were captured while signed out and contain redirect records and an empty SSR shell. Their complete components and API calls exist in the chunks.
- The model chunk `1ap79k2b2upt6.js` has corrupted regular-expression source in the bundled CSP grammar. It blanks hydrated model pages. Static streamed DOM replay works; realtime playground behavior is recovered from `2agojhguycwgh.js` and supporting modules.

## Source route inventory

| Route | Native counterpart | Content and behavior |
|---|---|---|
| `/` | `HomePage.qml` | Responsive hero, copy/CTA, six use-case tabs, variation thumbnails, play/pause and cycle-complete state, three model cards, sidebar, account header, footer |
| `/models/lucy` | `ModelWorkspace.qml` with Lucy registry | Model/version selection, Realtime/Batch/API/About tabs, camera/upload/example inputs, prompts, reference image, enhance, fast/HD option, presets, recording, connection health, endpoint list, parameter table, pricing, example clips |
| `/models/lucy-restyle` | Same workspace with Restyle registry | Restyle realtime and batch variants, one realtime model, text prompts, 1 credit/sec source display, examples |
| `/models/lucy-vton` | Same workspace with Try-On registry | Try-On 3.6/3.5, prompt and/or garment reference, fast/HD option, examples |
| `/studio` | `PresetLibraryPage.qml` | Built-in/user preset tabs, folders, search, model filters, create/edit/version/rollback/publish/delete, prompt/image editor, preview comparison, organization/private visibility where supported |
| `/api-keys` | `AccessKeysPage.qml` | Key table, creation dialog, one-time reveal/copy, expiration and credit-limit fields, management keys, delete confirmation |
| `/usage` | `UsagePage.qml` | Total credit spend, day/week/month grouping, model/key filters, stacked bar chart |
| `/billing` | `BillingPage.qml` | Balance, add-credits modal, fixed/custom packs, auto top-up card, refund card, open invoices, transaction history and actions |

Additional shared UI includes collapsible desktop sidebar and mobile drawer, breadcrumbs, account/credit menu, contact and enterprise forms, notifications/toasts, deepfake disclosure, watermark disclosure, idle disconnect dialog, loading/error/empty states, keyboard navigation, reduced-motion handling, and responsive layouts. Organization administration, watermark administration, and sign-in HTML were not captured and are not silently invented from another product.

## Home behavior and assets

Hero copy: “Every industry that runs on video just went live”. Supporting copy presents a live enterprise/creator editing canvas. Primary CTA opens Lucy; secondary CTA opens the local API guide. Use cases map exactly:

| UI label | Asset directory | Clips |
|---|---|---|
| Virtual try-on | `homepage/hero/virtual-try-on` | base + 5 variations, 9.5 s each, 1180x630 VP9/AVIF |
| Space edit | `homepage/hero/space-edit` | base + 4 variations, 13.866 s |
| Ad variations | `homepage/hero/ad-transcreation` | base + 5 variations, 8 s |
| Social engagement | `homepage/hero/social-engagement` | base + 5 variations, about 7 s |
| Social monetization | `homepage/hero/product-replacement` | base + 4 variations, 7.966 s |
| Live shopping | `homepage/hero/live-shopping` | base + 5 variations, about 8 s |

The initial hero starts on Virtual try-on/base. Variation buttons replace the clip and preserve current playback time. Pause toggles play/pause. Advancing past the last variation moves to the next use case; completing one full use-case cycle stops autoplay. Reduced-motion users start paused. Model cards use `homepage/lucy-{edit,vton,restyle}.webm` and matching posters. All required media will be renamed and embedded locally with no runtime remote dependency.

## Model registry and playground behavior

Lucy has realtime 2.6/2.5/2.1 and batch equivalents. Restyle has `lucy-restyle-2`. Try-On has 3.6/3.5 realtime and batch. Source pricing displayed:

- Lucy realtime and Try-On: 2 credits/sec standard, 4 credits/sec fast and batch at 720p.
- Restyle realtime and batch: 1 credit/sec at 720p.
- Image editing examples in the bundle: 1 credit at 480p and 2 at 720p.

Realtime state includes input selection (camera, upload, three examples), side-by-side desktop input/output or PiP/rail layouts, local/remote video, mirror preference, connection/reconnection quality, stop, fullscreen, record/download (maximum five minutes), prompt submit/debounce, enhance toggle, built-in/user preset selection, save-as-preset, reference-image selection/removal, fast-mode lock while connected, 30-second inactivity prompt, and sign-in/insufficient-credit states. Upload accepts MP4/WebM/MOV up to 500 MiB. Reference images accept JPEG/PNG/WebP; editor images are capped at 50 MiB. Batch has model-specific upload forms, output/progress/feedback states, and queue behavior in the source, but the current backend exposes no batch job contract.

## Presets

The bundle defines 21 text-only restyle presets, 11 short built-ins, 15 character/reference presets, and four garment references. Their names, prompts, and images are fully recovered. Built-ins are deduplicated by family/id and merged with user presets. User presets support search, `all/builtin/mine` tabs, family filters, folders, private/shared visibility in the original, versions, current-version selection, metadata, image upload, and generated thumbnails. The current Rust backend supports custom characters but not folders, versions, template thumbnails, or general-purpose preset endpoints; those capabilities are partitioned into local persistence plus server character synchronization without inventing network contracts.

## Account components

### Access keys

Original controls include name (15 ASCII letters/numbers/spaces/dashes), expiry 1/7/30/90 days or never, optional whole-number credit quota with lifetime/30-day reset, one-time key reveal/copy, management-key creation, quota editing, and delete confirmation. Table columns are name, masked secret, created, last used, credits spent, credit limit, expiry, actions. Current backend only exposes product license validate/lookup/status and development/admin issue endpoints. Production-safe mapping therefore presents the user’s actual license and activation workflow; unsupported generic list/delete/quota operations are not simulated.

### Usage

Original data is `totalSpend`, model list, and `chartData[{label,...modelValues}]`. Filters are day/week/month, model, and API key. The chart is stacked by model with five chart colors and tooltips. Rust `/credits/ledger` supplies the latest 50 entries. Aggregation must use negative deltas for spend and positive deltas for purchases/refunds, grouped client-side by timestamp. Model/key filtering is enabled only when the ledger carries enough metadata; otherwise the UI explains the limitation rather than fabricating attribution.

### Billing

Original has fixed packs, custom amount, balance, auto top-up settings, saved-card state, open invoices, refund request states, and a detailed transaction table. Current mapping uses packages, orders, balance, and ledger. Payment packages and provider availability are server-driven. Auto top-up, hosted invoices, Stripe portal/receipts, and self-serve refunds are not available under the current contract; corresponding controls must be absent or explicitly disabled with a reason, never wired to another provider’s incompatible endpoint.

## Design system

Primary values extracted from CSS:

| Token | Value |
|---|---|
| Background | `#171719` |
| Foreground | `#ffffff` |
| Card / popover / sidebar | `#1f2225` |
| Primary | `#e5e5e5` on `#171717` |
| Secondary / muted surface | `#262a2e` |
| Muted foreground | `#78838e` |
| Accent | `#0037ff` |
| Destructive | `#ff6568` |
| Border | `#32373b`; input `#4d565f` |
| Cloud text | `#fafafc`; dim text `#6f6f6f`; hairline `#2a2a2a` |
| Chart colors | `#92c5ff`, `#3a81f6`, `#2563ef`, `#1a4eda`, `#1f3fad` |
| Radius | base 12 px, field 14 px, small 2–8 px, pills fully rounded |
| Sidebar | 198 px expanded; 48 px top header; mobile breakpoint 768 px |

Body font is Roobert Regular/Medium. Code font is Fira Code. Fonts must be embedded under neutral filenames. The layout uses instant QML state bindings where project rules prohibit QML animation elements. Media playback driven by actual video state is allowed. No HTML, JavaScript, browser engine, remote font, analytics, cookie script, telemetry, or service worker enters the native target.

## Canonical media

There are 181 canonical media files (53,595,897 bytes) excluding resized variants and scripts. Realtime examples are 1280x720 H.264, three per model family. Model-about clips total 3 Lucy, 3 Restyle, and 2 Try-On (the captured Try-On 02 asset is absent and must be represented by the existing two rather than a dead reference). Homepage and preset images are all available locally. Original logos, watermarks, social links, domains, analytics, and branded deployment identifiers are excluded from the native product; neutral native icons and branding replace them.

## Rust/native reuse analysis

Reusable components: the existing native `DecartLiveKitSession` and `DecartCppDriver` (Decart v0.3.3 with LiveKit v1.13.1), bounded latest-wins media mailboxes, camera/device patterns, secure OS credential storage patterns, reconnect/backoff, recording, model objects, headless QML verification, loopback tests, and deployment checks. LiveKit is the current RTC transport; the legacy GStreamer peer is not part of the OmegaMorph target. Existing app files and all current uncommitted user changes remain untouched. OmegaMorph is a separate target that owns its product identity, QSettings namespace, API service, models, QML module, and tests.

Current toolchain: CMake 4.5.1, Qt 6.12.1, Decart C++ SDK 0.3.3, LiveKit C++ SDK 1.13.1, GCC 16.2.1. C++23 is required with extensions disabled. Versionless QML imports, `qt_add_qml_module`, singleton source properties, explicit QML registration, typed C++ models, and Qt Test are mandatory. Current Qt source confirms singleton CMake handling and `loadFromModule` patterns; the official native SDK owns LiveKit room negotiation and RGBA track data flow.
