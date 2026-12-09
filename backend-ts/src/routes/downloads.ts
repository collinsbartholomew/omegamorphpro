/**
 * Unified downloads / tutorial-media routes.
 *
 * Port of `backend/src/routes/downloads.rs` (35 lines). Content is
 * operator-configured via env (`DOWNLOAD_URLS`); an empty list is returned when
 * none are provisioned.
 *
 * NOTE: the Rust handler calls `require_user` only and has NO `check_rate_limit`
 * call (corrected contract: `/downloads/list` carries no rate limit). The wire
 * key is `type` (the mime), never `mime` (downloads.rs:28).
 */

import {
  type AppContext,
  type HandlerRequest,
  type HttpResponse,
  type RouteModule,
  jsonOk,
} from '../lib/http.js';
import { authenticateRequest, requireUser } from '../auth/middleware.js';
import { productFromHeadersQuery, productAsStr } from '../lib/product.js';
import { downloadItems } from '../lib/runtime-env.js';

async function downloadsList(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  // Rust: `let _auth = require_user(&req)?;`
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const items = downloadItems().map((entry) => ({
    id: entry.id,
    name: entry.name,
    url: entry.url,
    type: entry.mime,
  }));
  return jsonOk({
    downloads: items,
    product: productAsStr(product),
  });
}

const routes: RouteModule = {
  routes: [
    { method: 'GET', path: '/downloads/list', handler: downloadsList },
  ],
};

export { routes };
export default routes;
