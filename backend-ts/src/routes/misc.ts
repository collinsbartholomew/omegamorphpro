/**
 * Blob upload, prompt suggestions, generation feedback, client API tokens,
 * contact/enterprise contact and the organisation management key.
 *
 * Mirror of `backend/src/routes/misc.rs`, all under `/api/v1`.
 */

import type { HandlerRequest, AppContext, HttpResponse } from '../lib/http.js';
import { jsonOk, jsonCreated } from '../lib/http.js';
import { authenticateRequest, requireUser } from '../auth/middleware.js';
import { productFromHeadersQuery, productAsStr, type ProductId } from '../lib/product.js';
import { newId } from '../lib/crypto.js';
import { idFilter } from '../lib/document.js';
import { badRequest, conflict, forbidden, notFound } from '../lib/errors.js';
import { randomKeyPart } from '../lib/crypto.js';
import { hashToken } from '../lib/crypto.js';
import type { AnyCollection } from '../lib/db.js';
import type { RouteDefinition } from '../lib/http.js';

function coll(app: AppContext, product: ProductId, name: string): AnyCollection {
  return product === 'secondary' ? app.db.dbSecondary.collection(name) : app.db.db.collection(name);
}

/** `POST /api/v1/blob/upload` — accept a base64-encoded source image for restyling. */
export async function blobUpload(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const raw = request.rawBody;
  if (raw === null || raw.length === 0) throw badRequest('empty upload');
  if (raw.length > 20 * 1024 * 1024) throw badRequest('upload exceeds the 20 MiB cap');
  const id = newId();
  await coll(app, productFromHeadersQuery(request.headers, request.rawQuery), 'blobs').insertOne({
    _id: id,
    user_id: auth.user_id,
    product: productAsStr(productFromHeadersQuery(request.headers, request.rawQuery)),
    size: raw.length,
    data: Buffer.from(raw),
    created_at: new Date(),
  });
  return jsonCreated({ blob_id: id, size: raw.length });
}

interface PromptBody {
  prompt?: string;
  model?: string;
}

/** `POST /api/v1/prompt-suggestions` — curated prompt expansion, offline. */
export async function promptSuggestions(request: HandlerRequest): Promise<HttpResponse> {
  const body = (request.body ?? {}) as PromptBody;
  const idea = (body.prompt ?? '').trim();
  if (idea === '') throw badRequest('prompt is required');
  const suggestions = [
    `${idea}, cinematic lighting, shallow depth of field, 4k`,
    `${idea}, soft natural light, 35mm photograph, muted colors`,
    `${idea}, dramatic low-key lighting, film noir style`,
    `${idea}, vibrant neon accents, cyberpunk city background`,
    `${idea}, soft watercolor wash, visible brush strokes`,
  ];
  return jsonOk({ suggestions, product: productAsStr(productFromHeadersQuery(request.headers, request.rawQuery)) });
}

interface FeedbackBody {
  generationId?: string;
  feedback?: string;
}

/** `PATCH /api/v1/generations/feedback` — thumbs up/down on a generation. */
export async function generationFeedback(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const body = (request.body ?? {}) as FeedbackBody;
  const id = (body.generationId ?? '').trim();
  if (id === '') throw badRequest('generationId is required');
  const value = (body.feedback ?? '').trim().toLowerCase();
  if (!['up', 'down', 'positive', 'negative'].includes(value)) {
    throw badRequest('feedback must be up/down/positive/negative');
  }
  const positive = value === 'up' || value === 'positive';
  const res = await coll(app, productFromHeadersQuery(request.headers, request.rawQuery), 'morph_sessions').updateOne(
    idFilter({ _id: id, user_id: auth.user_id }),
    { $set: { feedback_positive: positive, feedback_at: new Date() } },
  );
  if (res.matchedCount === 0) throw notFound('generation not found');
  return jsonOk({ ok: true });
}

interface TokenBody {
  expiresIn?: number;
}

/** `POST /api/v1/client/tokens` — mint a programmatic API token for the caller. */
export async function clientToken(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const body = (request.body ?? {}) as TokenBody;
  const ttl = Math.min(Math.max(body.expiresIn ?? 2_592_000, 60), 31_536_000);
  const token = `lm-${randomKeyPart()}`;
  const hash = hashToken(token);
  const id = newId();
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const expiresAt = new Date(Date.now() + ttl * 1000);
  await coll(app, product, 'client_tokens').insertOne({
    _id: id,
    user_id: auth.user_id,
    product: productAsStr(product),
    token_hash: hash,
    expires_at: expiresAt,
    created_at: new Date(),
    revoked: false,
  });
  return jsonCreated({ id, token, expires_in: ttl, product: productAsStr(product) });
}

interface ContactBody {
  subject?: string;
  message?: string;
  company?: string;
}

async function insertTicket(request: HandlerRequest, app: AppContext, kind: 'general' | 'enterprise'): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const body = (request.body ?? {}) as ContactBody;
  const message = (body.message ?? '').trim();
  if (message === '') throw badRequest('message is required');
  const id = newId();
  await coll(app, product, 'support_tickets').insertOne({
    _id: id,
    user_id: auth.user_id,
    email: auth.email,
    product: productAsStr(product),
    subject: body.subject ?? (kind === 'enterprise' ? 'Enterprise enquiry' : 'General'),
    message,
    kind,
    status: 'open',
    created_at: new Date(),
    ...(kind === 'enterprise' ? { company: body.company ?? '' } : {}),
  });
  return jsonCreated({ id });
}

/** `POST /api/v1/contact` — a general contact request from an authenticated user. */
export async function contact(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return insertTicket(request, app, 'general');
}

/** `POST /api/v1/contact/enterprise` — an enterprise/sales enquiry. */
export async function contactEnterprise(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return insertTicket(request, app, 'enterprise');
}

/** `GET /api/v1/org/management-key` — admin-only management key read. */
export async function managementKey(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  requireUser(outcome);
  const supplied = request.headers.get('x-admin-secret') ?? '';
  const expected = app.config.adminSecret ?? '';
  if (expected === '' || supplied !== expected) {
    throw forbidden('admin secret required');
  }
  return jsonOk({
    management_key: expected,
    product: productAsStr(productFromHeadersQuery(request.headers, request.rawQuery)),
  });
}

export const miscRoutes: readonly RouteDefinition[] = [
  { method: 'POST', path: '/blob/upload', handler: blobUpload, parseBody: 'raw' },
  { method: 'POST', path: '/prompt-suggestions', handler: promptSuggestions, parseBody: 'json' },
  { method: 'PATCH', path: '/generations/feedback', handler: generationFeedback, parseBody: 'json' },
  { method: 'POST', path: '/client/tokens', handler: clientToken, parseBody: 'json' },
  { method: 'POST', path: '/contact', handler: contact, parseBody: 'json' },
  { method: 'POST', path: '/contact/enterprise', handler: contactEnterprise, parseBody: 'json' },
  { method: 'GET', path: '/org/management-key', handler: managementKey },
];

export default { routes: miscRoutes };

export { conflict as _conflict };