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
| Recording | Start/stop/download, actual output frames, duration cap, failure cleanup | PENDING |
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
| Memory | Sanitizers, ownership review, repeated start/stop/reconnect leak tests | DONE (Linux ASan/UBSan/LSan; zero findings) |
| Verification | CTest, QML runtime, loopback, failure injection, screenshots, static checks, packaging evidence | IN PROGRESS |
