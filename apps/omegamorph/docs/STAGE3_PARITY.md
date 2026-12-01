# Stage 3 parity evidence

Stage 3 implements all eight captured routes plus native authentication, the shared realtime workspace, batch editor, preset studio, global dialogs, and local navigation. All media remains local.

## Verified implementation

- Home: exact hero/CTA copy, six use cases with 34 clips, posters/thumbnails, play/pause, position-preserving variation selection, cycle-complete stop, reduced-motion behavior, model cards, and footer actions.
- Models: Lucy 2.6/2.5/2.1 realtime and batch, Restyle realtime/batch, Try-On 3.6/3.5 realtime and batch; exact pricing, registry metadata, local examples, API and About panels.
- Workspace: camera/upload/example inputs, stage/PiP layouts, prompt/reference/preset controls, version and surface synchronization, recording controls, and session-health states.
- Batch: complete input and instruction editor with file type/readability/500 MiB validation and Try-On garment references. Generation, progress, output, and queued completion are honestly disabled because no Rust batch-job endpoint exists.
- Studio: 51 built-ins, tabs/search/filter/folders, create/edit/version/rollback/delete, local previews and metadata. Server-character persistence is explicitly separated from local state and is completed in Stage 4.
- Account surfaces: actual license activation/status, ledger-derived usage, server-driven billing/orders, and personal auth forms. Unsupported generic keys, organizations, auto top-up, hosted invoices, Stripe portal/receipts, and self-serve refunds are CONTRACT-disabled.
- Global UI: add credits, updates, documentation, insufficient credits, maintenance, disclosures, contact/enterprise, and preset dialogs.
- Accessibility and layout: desktop/tablet/mobile shell, keyboard navigation, focus handling, local WebP posters for Qt builds without AVIF support, and no prohibited motion/effects.

## Automated evidence

- Full native `OmegaMorph --verify-qml`: PASS across every route, Realtime/Batch/API/About surfaces, and global dialogs.
- CTest: 3/3 pass (`omegamorph_smoke`, `omegamorph_qml_runtime`, `omegamorph_qml_quick`).
- Stage 2 shared QML suite: 113 assertions pass.
- Stage 3 focused QML suite: 10 assertions pass for all three registries, Batch validation/reference contracts, updates, insufficient credits, and maintenance.
- Native smoke: registry, preset, lifecycle, API bridge, and side-effect-free upload inspection pass.
- Assets: 150 files, 47,573,072 bytes, 53 production references, zero unresolved paths or integrity violations; all 65 AVIF posters were converted to local WebP.
- Hygiene and asset self-tests: all pass; no remote runtime dependencies, prohibited motion, browser artifacts, analytics, or deployment references.
- Localization: 1,816 source texts synchronized with zero new on repeat.

## Remaining integration work

Stage 4 owns server-character signal-to-API synchronization and persistence, live API mappings, RTC reconnection/backpressure and media cleanup, and order/provider failure handling. Stage 5 owns accessibility/platform packaging. Stage 6 owns loopback, visual screenshot, failure-injection, and memory suites. Stage 7 owns final performance and production audit. No live provider settlement, browser launch, camera/WebRTC playback, or cross-platform build is claimed by this stage.
