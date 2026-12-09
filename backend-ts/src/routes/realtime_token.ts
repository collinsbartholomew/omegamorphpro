/**
 * Backend-issued realtime session tokens.
 *
 * Mirror of `backend/src/routes/realtime_token.rs`: an HS256 JWT bound to the
 * caller's product, with a short TTL, that the realtime proxy accepts on the WS
 * handshake exactly like a normal access token.
 */

import type { HandlerRequest, AppContext, HttpResponse } from '../lib/http.js';
import { jsonOk } from '../lib/http.js';
import { authenticateRequest, requireUser } from '../auth/middleware.js';
import { issuePairFor } from '../auth/jwt.js';
import { productFromHeadersQuery, productAsStr } from '../lib/product.js';
import { idFilter } from '../lib/document.js';
import { notFound } from '../lib/errors.js';
import type { RouteDefinition } from '../lib/http.js';

export async function realtimeToken(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const users = product === 'secondary' ? app.db.dbSecondary.collection('users') : app.db.db.collection('users');
  const user = await users.findOne(idFilter({ _id: auth.user_id }));
  if (user === null) throw notFound('user');
  const tokenVersion = typeof user['token_version'] === 'number' ? user['token_version'] : 0;
  const tokens = issuePairFor(app.config, auth.user_id, auth.email, productAsStr(product), tokenVersion);
  return jsonOk({
    token: tokens.access_token,
    expires_in: tokens.expires_in,
    product: productAsStr(product),
  });
}

export const realtimeTokenRoutes: readonly RouteDefinition[] = [
  { method: 'POST', path: '/realtime/token', handler: realtimeToken },
];

export default { routes: realtimeTokenRoutes };
