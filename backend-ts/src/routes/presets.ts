/**
 * Preset templates, saved user presets, preset folders and preset media.
 *
 * Mirror of `backend/src/routes/presets.rs`. Everything lives under the unified
 * `/api/v1` scope, product-scoped exactly like `user_characters.rs`: LiveMorph
 * and Secondary each have their own collection in their own database.
 *
 * Templates are a static catalogue shipped with the app; saved presets and
 * folders are per-user and stored in Mongo.
 */

import type { HandlerRequest, AppContext, HttpResponse } from '../lib/http.js';
import { jsonOk, jsonCreated } from '../lib/http.js';
import { requireUser } from '../auth/middleware.js';
import { authenticateRequest } from '../auth/middleware.js';
import { productFromHeadersQuery, productAsStr, type ProductId } from '../lib/product.js';
import { newId } from '../lib/crypto.js';
import { idFilter, upd, readString } from '../lib/document.js';
import { badRequest, conflict, notFound } from '../lib/errors.js';
import type { AnyCollection } from '../lib/db.js';

interface Template {
  readonly id: string;
  readonly name: string;
  readonly category: string;
  readonly prompt: string;
  readonly image: string;
  readonly sort_order: number;
}

const TEMPLATES: readonly Template[] = [
  { id: 'cyberpunk', name: 'Cyberpunk', category: 'Sci-Fi', prompt: 'Transform into a cyberpunk character with neon accents, chrome armor and a rain-soaked neon city background', image: '/assets/presets/cyberpunk.webp', sort_order: 1 },
  { id: 'anime', name: 'Anime', category: 'Style', prompt: 'Convert to a hand-drawn anime character with large expressive eyes and soft cel shading', image: '/assets/presets/anime.webp', sort_order: 2 },
  { id: 'noir', name: 'Film Noir', category: 'Style', prompt: 'Restyle as a 1940s film noir character in a trench coat with dramatic low-key lighting', image: '/assets/presets/noir.webp', sort_order: 3 },
  { id: 'watercolor', name: 'Watercolor', category: 'Style', prompt: 'Render as a soft watercolor painting with visible brush strokes and paper texture', image: '/assets/presets/watercolor.webp', sort_order: 4 },
  { id: 'vampire', name: 'Vampire', category: 'Horror', prompt: 'Become an elegant vampire noble in gothic attire with a pale complexion and a gothic castle backdrop', image: '/assets/presets/vampire.webp', sort_order: 5 },
  { id: 'cyber-ronin', name: 'Cyber Ronin', category: 'Sci-Fi', prompt: 'Futuristic samurai with neon accents and chrome armor', image: '/assets/presets/cyber-ronin.webp', sort_order: 6 },
  { id: 'crimson-knight', name: 'Crimson Knight', category: 'Fantasy', prompt: 'Armored knight in deep crimson plate, heroic stance', image: '/assets/presets/crimson-knight.webp', sort_order: 7 },
  { id: 'forest-spirit', name: 'Forest Spirit', category: 'Fantasy', prompt: 'Ethereal guardian of the ancient woods, glowing runes', image: '/assets/presets/forest-spirit.webp', sort_order: 8 },
];

function coll(app: AppContext, product: ProductId, name: string): AnyCollection {
  return product === 'secondary' ? app.db.dbSecondary.collection(name) : app.db.db.collection(name);
}

/** `GET /api/v1/presets/templates` — the static restyling prompt catalogue. */
export async function templates(request: HandlerRequest): Promise<HttpResponse> {
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  return jsonOk({ templates: TEMPLATES, product: productAsStr(product) });
}

/** `GET /api/v1/presets/media` — preview media for each template. */
export async function media(request: HandlerRequest): Promise<HttpResponse> {
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const items = TEMPLATES.map((t) => ({ template_id: t.id, image: t.image, name: t.name }));
  return jsonOk({ media: items, product: productAsStr(product) });
}

/** `GET /api/v1/presets` — the caller's saved presets, newest first. */
export async function list(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const docs = await coll(app, product, 'presets')
    .find(idFilter({ user_id: auth.user_id }))
    .toArray();
  docs.sort((a, b) => {
    const at = a['created_at'] instanceof Date ? a['created_at'].getTime() : 0;
    const bt = b['created_at'] instanceof Date ? b['created_at'].getTime() : 0;
    return bt - at;
  });
  return jsonOk({ presets: docs, product: productAsStr(product) });
}

interface PresetBody {
  name?: string;
  prompt?: string;
  image_url?: string;
  folder_id?: string;
}

/** `POST /api/v1/presets` — create a saved preset for the caller. */
export async function create(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const body = (request.body ?? {}) as PresetBody;
  const name = (body.name ?? '').trim();
  const prompt = (body.prompt ?? '').trim();
  if (name === '' || prompt === '') {
    throw badRequest('name and prompt are required');
  }
  const id = newId();
  const document = {
    _id: id,
    user_id: auth.user_id,
    product: productAsStr(product),
    name,
    prompt,
    image_url: body.image_url ?? '',
    folder_id: body.folder_id ?? '',
    versions: [],
    created_at: new Date(),
  };
  await coll(app, product, 'presets').insertOne(document);
  return jsonCreated({ id, product: productAsStr(product) });
}

/** `POST /api/v1/presets/{id}/versions` — append a new prompt version. */
export async function addVersion(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const id = request.params['id'] ?? '';
  const body = (request.body ?? {}) as PresetBody;
  const prompt = (body.prompt ?? '').trim();
  if (prompt === '') {
    throw badRequest('prompt is required');
  }
  const res = await coll(app, productFromHeadersQuery(request.headers, request.rawQuery), 'presets').updateOne(
    idFilter({ _id: id, user_id: auth.user_id }),
    upd({ $push: { versions: [{ prompt, created_at: new Date(), published: false }] } }),
  );
  if (res.matchedCount === 0) {
    throw notFound('preset not found');
  }
  return jsonOk({ ok: true });
}

/** `POST /api/v1/presets/{id}/versions/{index}/publish` — publish one version. */
export async function publishVersion(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const id = request.params['id'] ?? '';
  const index = Number.parseInt(request.params['index'] ?? '0', 10) || 0;
  const field = `versions.${index}.published`;
  const res = await coll(app, productFromHeadersQuery(request.headers, request.rawQuery), 'presets').updateOne(
    idFilter({ _id: id, user_id: auth.user_id }),
    upd({ $set: { [field]: true } }),
  );
  if (res.matchedCount === 0) {
    throw notFound('preset not found');
  }
  return jsonOk({ ok: true });
}

/** `GET /api/v1/presets/folders` — the caller's preset folders. */
export async function folders(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const items = await coll(app, product, 'preset_folders')
    .find(idFilter({ user_id: auth.user_id }))
    .toArray();
  return jsonOk({ folders: items, product: productAsStr(product) });
}

interface FolderBody {
  name?: string;
}

/** `POST /api/v1/presets/folders` — create a preset folder. */
export async function createFolder(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const body = (request.body ?? {}) as FolderBody;
  const name = (body.name ?? '').trim();
  if (name === '') {
    throw badRequest('name is required');
  }
  const id = newId();
  await coll(app, product, 'preset_folders').insertOne({
    _id: id,
    user_id: auth.user_id,
    product: productAsStr(product),
    name,
    created_at: new Date(),
  });
  return jsonCreated({ id });
}

/** `PATCH /api/v1/presets/folders/{id}` — rename a folder. */
export async function renameFolder(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const id = request.params['id'] ?? '';
  const body = (request.body ?? {}) as FolderBody;
  const name = (body.name ?? '').trim();
  if (name === '') {
    throw badRequest('name is required');
  }
  const res = await coll(app, productFromHeadersQuery(request.headers, request.rawQuery), 'preset_folders').updateOne(
    idFilter({ _id: id, user_id: auth.user_id }),
    { $set: { name } },
  );
  if (res.matchedCount === 0) {
    throw notFound('folder not found');
  }
  return jsonOk({ ok: true });
}

/** `DELETE /api/v1/presets/folders/{id}` — delete a folder. */
export async function deleteFolder(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const id = request.params['id'] ?? '';
  const res = await coll(app, productFromHeadersQuery(request.headers, request.rawQuery), 'preset_folders').deleteOne(
    idFilter({ _id: id, user_id: auth.user_id }),
  );
  if (res.deletedCount === 0) {
    throw notFound('folder not found');
  }
  return jsonOk({ ok: true });
}

/** `DELETE /api/v1/presets/{id}` — delete a preset and its versions. */
export async function deletePreset(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const id = request.params['id'] ?? '';
  const res = await coll(app, productFromHeadersQuery(request.headers, request.rawQuery), 'presets').deleteOne(
    idFilter({ _id: id, user_id: auth.user_id }),
  );
  if (res.deletedCount === 0) {
    throw notFound('preset not found');
  }
  return jsonOk({ ok: true });
}

import type { RouteDefinition } from '../lib/http.js';

export const presetsRoutes: readonly RouteDefinition[] = [
  { method: 'GET', path: '/presets/templates', handler: templates },
  { method: 'GET', path: '/presets/media', handler: media },
  { method: 'GET', path: '/presets', handler: list },
  { method: 'POST', path: '/presets', handler: create, parseBody: 'json' },
  { method: 'POST', path: '/presets/:id/versions', handler: addVersion, parseBody: 'json' },
  { method: 'POST', path: '/presets/:id/versions/:index/publish', handler: publishVersion },
  { method: 'GET', path: '/presets/folders', handler: folders },
  { method: 'POST', path: '/presets/folders', handler: createFolder, parseBody: 'json' },
  { method: 'PATCH', path: '/presets/folders/:id', handler: renameFolder, parseBody: 'json' },
  { method: 'DELETE', path: '/presets/folders/:id', handler: deleteFolder },
  { method: 'DELETE', path: '/presets/:id', handler: deletePreset },
];

export default { routes: presetsRoutes };

export { conflict as _conflict, readString as _readString };