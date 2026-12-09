# OmegaMorph backend gap analysis — 2026-12-09

## Source of truth for the frontend's actual API surface

Two frontends were analysed:

1. **Qt client** (`apps/omegamorph/src/services/ApiClient.cpp`): 53 distinct
   endpoint paths via `endpointPath()`. All of them are covered by the current
   backend routes (`auth`, `catalog`, `characters`, `credits`, `downloads`,
   `keys`, `payments`, `recording`, `referral`, `settings`, `streaming`,
   `webrtc`, `update/check`).
2. **The original HTML/Electron bundle** the app was ported from
   (`@OMEGA_MORPH/clone/platform.decart.ai`, a Next.js build). Its JS chunks
   call a DIFFERENT, much larger API surface that the backend does not expose.

The second list is the gap. These are the endpoints the ported frontend needs
and the backend currently lacks.

## Gaps the decart bundle needs, mapped to our `/api/v1` architecture

| Bundle call | What it does | New backend endpoint |
|---|---|---|
| `POST /api/realtime-token` | backend-issued realtime session token | `POST /api/v1/realtime/token` |
| `GET /api/preset-templates` | restyling prompt templates with preview images | `GET /api/v1/presets/templates` |
| `GET/POST /api/presets` | saved user presets | `GET/POST /api/v1/presets` |
| `POST /api/presets` | create a preset | `POST /api/v1/presets` |
| `POST /api/presets/{id}/versions` | version a preset | `POST /api/v1/presets/{id}/versions` |
| `POST /api/presets/{id}/versions/{v}/publish` | publish a version | `POST /api/v1/presets/{id}/versions/{v}/publish` |
| `GET/POST/PATCH /api/preset-folders` | preset folder CRUD | `/api/v1/presets/folders` |
| `GET /api/preset-media/` | preset preview media assets | `GET /api/v1/presets/media` |
| `POST /api/user/watermark-removal` | toggle watermark on output video | `POST /api/v1/user/watermark-removal` |
| `GET/POST /api/user/auto-top-up` | automatic credit top-up settings | `GET/POST /api/v1/user/auto-top-up` |
| `POST /api/blob/upload` | upload a source image for restyling | `POST /api/v1/blob/upload` |
| `POST /api/prompt-suggestions` | AI prompt suggestions | `POST /api/v1/prompt-suggestions` |
| `PATCH /api/generations/feedback` | thumbs up/down on a generation | `PATCH /api/v1/generations/feedback` |
| `POST /api/client/tokens` | issue a programmatic API token | `POST /api/v1/client/tokens` |
| `GET /api/user/billing` | billing/subscription details | `GET /api/v1/user/billing` |
| `POST /api/user/refund` | refund request | `POST /api/v1/user/refund` |
| `GET /api/user/api-keys/list` | user's API keys | `GET /api/v1/user/api-keys/list` |
| `GET/POST /api/surveys/` | surveys | `/api/v1/surveys` |
| `POST /api/contact` / `/api/contact/enterprise` | contact / enterprise contact | `POST /api/v1/contact`, `/api/v1/contact/enterprise` |
| `GET /api/org/management-key` | organisation management key | `GET /api/v1/org/management-key` |
| `GET /api/admin/evaluations` | admin evaluations | `GET /api/v1/admin/evaluations` |

## Notes on architecture alignment

- Everything stays under the single unified `/api/v1` scope; no second API tree.
- Product identity still travels ONLY in `X-Frontend-Id` / `X-Client-Product`
  headers (or `?product=`/`?frontend_id=`), never in the path.
- LiveMorph (`livemorph`) is the default product slot; OmegaMorph's slot is
  `secondary`.
- The new routes are additive; no existing route is renamed or removed.
- Where the bundle expects a different wire shape, our existing conventions
  win: snake_case on struct fields, literal keys on hand-built `json!` bodies,
  the same error envelope and rate-limit tuples.

## Implementation order

Rust first (`backend/src/routes/presets.rs`, `user.rs`, `realtime_token.rs`,
`blob.rs`, `prompt.rs`, `feedback.rs`, `client_tokens.rs`, `org.rs`,
`contact.rs`), then the TypeScript mirror under `backend-ts/src/routes/`.
Register each in the unified scope in Rust registration order and in the TS
`ROUTE_REGISTRY` in `app.ts`.