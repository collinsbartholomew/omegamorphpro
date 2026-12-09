/**
 * User-owned custom characters.
 *
 * Port of `backend/src/routes/user_characters.rs` (268 lines), including the
 * `image_url: Option<Option<String>>` update shape (absent = leave, null =
 * clear, string = set) and the atomic per-user quota reservation.
 */

import {
  type AppContext,
  type HandlerRequest,
  type HttpResponse,
  type RouteModule,
  jsonOk,
  jsonCreated,
} from '../lib/http.js';
import { authenticateRequest, requireUser } from '../auth/middleware.js';
import { badRequest, notFound, rateLimited } from '../lib/errors.js';
import { checkRateLimit } from '../lib/ratelimit.js';
import { productFromHeadersQuery, type ProductId } from '../lib/product.js';
import { newId } from '../lib/crypto.js';
import { readString, readBool, readDate, upd, type DocumentRow } from '../lib/document.js';



function usersColl(app: AppContext, product: ProductId) {
  const dbHandle = product === 'secondary' ? app.db.dbSecondary : app.db.db;
  return dbHandle.collection<DocumentRow>('users');
}

function ucColl(app: AppContext, product: ProductId) {
  const dbHandle = product === 'secondary' ? app.db.dbSecondary : app.db.db;
  return dbHandle.collection<DocumentRow>('user_characters');
}

/** `valid_image_url` — https (any host) or http to loopback only; no credentials. */
function validImageUrl(value: string): boolean {
  if (Buffer.byteLength(value, 'utf8') > 2000) return false;
  let parsed: URL;
  try {
    parsed = new URL(value);
  } catch {
    return false;
  }
  if (parsed.username !== '' || parsed.password !== '') return false;
  if (parsed.protocol === 'https:') return parsed.hostname !== '';
  if (parsed.protocol === 'http:') {
    return parsed.hostname === '127.0.0.1' || parsed.hostname === '::1' || parsed.hostname === 'localhost';
  }
  return false;
}

function charsTake(value: string, count: number): string {
  return Array.from(value).slice(0, count).join('');
}

function publicView(row: DocumentRow): Record<string, unknown> {
  return {
    id: readString(row, '_id') ?? '',
    name: readString(row, 'name') ?? '',
    prompt: readString(row, 'prompt') ?? '',
    image_url: readString(row, 'image_url'),
    is_favorite: readBool(row, 'is_favorite', false),
    created_at: readDate(row, 'created_at'),
    updated_at: readDate(row, 'updated_at'),
  };
}

async function listCharacters(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const rows = await ucColl(app, product).find({ user_id: auth.user_id }).sort({ created_at: -1 }).toArray();
  return jsonOk({ characters: rows.map((row) => publicView(row)) });
}

async function createCharacter(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const body =
    request.body !== null && typeof request.body === 'object'
      ? (request.body as Record<string, unknown>)
      : {};
  const name = charsTake((typeof body['name'] === 'string' ? body['name'] : '').trim(), 100);
  if (name === '') throw badRequest('name is required');
  const prompt = charsTake((typeof body['prompt'] === 'string' ? body['prompt'] : '').trim(), 4000);
  if (prompt === '') throw badRequest('prompt is required');
  let imageUrl: string | null = null;
  if (typeof body['image_url'] === 'string') {
    const trimmed = body['image_url'].trim();
    if (!validImageUrl(trimmed)) {
      throw badRequest('image_url must be https or loopback http');
    }
    imageUrl = charsTake(trimmed, 2000);
  }
  if (!checkRateLimit(auth.user_id, 'character-create', 20, 60)) {
    throw rateLimited('too many character creates');
  }
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const users = usersColl(app, product);
  const characters = ucColl(app, product);
  const legacyMissing = (await users.countDocuments({ _id: auth.user_id, character_count: { $exists: false } })) > 0;
  if (legacyMissing) {
    const actual = await characters.countDocuments({ user_id: auth.user_id });
    await users.updateOne(
      { _id: auth.user_id, character_count: { $exists: false } },
      upd({ $set: { character_count: actual } }),
    );
  }
  const reserved = await users.updateOne(
    { _id: auth.user_id, $expr: { $lt: [{ $ifNull: ['$character_count', 0] }, 50] } },
    upd({ $inc: { character_count: 1 } }),
  );
  if (reserved.matchedCount === 0) {
    throw badRequest('maximum 50 custom characters reached');
  }
  const now = new Date();
  const doc: DocumentRow = {
    _id: newId(),
    user_id: auth.user_id,
    name,
    prompt,
    is_favorite: false,
    created_at: now,
    updated_at: now,
  };
  if (imageUrl !== null) doc['image_url'] = imageUrl;
  try {
    await characters.insertOne(doc);
  } catch {
    await users.updateOne({ _id: auth.user_id }, upd({ $inc: { character_count: -1 } }));
    throw badRequest('could not save character');
  }
  return jsonCreated({ character: publicView(doc) });
}

async function getCharacter(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const id = request.params['id'] ?? '';
  const row = await ucColl(app, product).findOne({ _id: id, user_id: auth.user_id });
  if (row === null) throw notFound('character');
  return jsonOk({ character: publicView(row) });
}

async function updateCharacter(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const id = request.params['id'] ?? '';
  const body =
    request.body !== null && typeof request.body === 'object'
      ? (request.body as Record<string, unknown>)
      : {};
  const set: Record<string, unknown> = { updated_at: new Date() };
  const unset: Record<string, unknown> = {};
  if (typeof body['name'] === 'string') {
    const name = charsTake(body['name'].trim(), 100);
    if (name === '') throw badRequest('name cannot be empty');
    set['name'] = name;
  }
  if (typeof body['prompt'] === 'string') {
    const prompt = charsTake(body['prompt'].trim(), 4000);
    if (prompt === '') throw badRequest('prompt cannot be empty');
    set['prompt'] = prompt;
  }
  if (Object.prototype.hasOwnProperty.call(body, 'image_url')) {
    const raw = body['image_url'];
    if (raw === null) {
      unset['image_url'] = '';
    } else if (typeof raw === 'string') {
      const trimmed = raw.trim();
      if (!validImageUrl(trimmed)) {
        throw badRequest('image_url must be https or loopback http');
      }
      set['image_url'] = trimmed;
    }
  }
  if (typeof body['is_favorite'] === 'boolean') {
    set['is_favorite'] = body['is_favorite'];
  }
  const row = await ucColl(app, product).findOneAndUpdate(
    { _id: id, user_id: auth.user_id },
    upd({ $set: set, $unset: unset }),
    { returnDocument: 'after' },
  );
  if (row === null) throw notFound('character');
  return jsonOk({ character: publicView(row) });
}

async function deleteCharacter(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const id = request.params['id'] ?? '';
  const result = await ucColl(app, product).deleteOne({ _id: id, user_id: auth.user_id });
  if (result.deletedCount === 0) throw notFound('character');
  await usersColl(app, product).updateOne({ _id: auth.user_id }, [
    { $set: { character_count: { $max: [{ $subtract: [{ $ifNull: ['$character_count', 0] }, 1] }, 0] } } },
  ]);
  return jsonOk({ ok: true });
}

const routes: RouteModule = {
  routes: [
    { method: 'GET', path: '/characters/mine', handler: listCharacters },
    { method: 'POST', path: '/characters/mine', handler: createCharacter, parseBody: 'json' },
    { method: 'GET', path: '/characters/mine/:id', handler: getCharacter },
    { method: 'PUT', path: '/characters/mine/:id', handler: updateCharacter, parseBody: 'json' },
    { method: 'DELETE', path: '/characters/mine/:id', handler: deleteCharacter },
  ],
};

export { routes };
export default routes;
