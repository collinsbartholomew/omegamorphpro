/**
 * Unified activation / starter / upgrade / renew / credits order routes.
 *
 * Port of `backend/src/routes/activation.rs` (466 lines). Thin product-aware
 * wrappers over the shared order engine (`services/orders`); pricing, provider
 * init and persistence live there. Entitlement kinds are Secondary-only.
 */

import {
  type AppContext,
  type HandlerRequest,
  type HttpResponse,
  type RouteModule,
  requestClientIp,
  jsonOk,
} from '../lib/http.js';
import { authenticateRequest, requireUser } from '../auth/middleware.js';
import { badRequest, conflict, forbidden, notFound, rateLimited } from '../lib/errors.js';
import { checkRateLimit } from '../lib/ratelimit.js';
import { productFromHeadersQuery, productAsStr, type ProductId } from '../lib/product.js';
import { readString, readNumber, idFilter, upd } from '../lib/document.js';
import { paymentOrders, paymentOrdersSecondary } from '../lib/db.js';
import { createPlanOrder, createdOrderJson } from '../services/orders.js';
import { getPaymentStatus, isPaid, isTerminalFailure, amountCovers } from '../services/nowpayments.js';


function ordersReadColl(app: AppContext, product: ProductId) {
  return product === 'secondary' ? paymentOrdersSecondary(app.db) : paymentOrders(app.db);
}

function usersColl(app: AppContext, product: ProductId) {
  return (product === 'secondary' ? app.db.dbSecondary : app.db.db).collection('users');
}

function bodyObject(request: HandlerRequest): Record<string, unknown> {
  return request.body !== null && typeof request.body === 'object'
    ? (request.body as Record<string, unknown>)
    : {};
}


function asciiAlnumDashUnderscore(value: string): boolean {
  return Array.from(value).every((c) => {
    const code = c.codePointAt(0) ?? -1;
    const alnum = (code >= 0x30 && code <= 0x39) || (code >= 0x41 && code <= 0x5a) || (code >= 0x61 && code <= 0x7a);
    return alnum || c === '-' || c === '_';
  });
}

function resolvedPlan(body: Record<string, unknown>, fallback: string): string {
  const target = body['target_plan'];
  if (typeof target === 'string') return target;
  const planId = body['plan_id'];
  if (typeof planId === 'string') return planId;
  const plan = body['plan'];
  if (typeof plan === 'string') return plan;
  return fallback;
}

function purchaseKindAllowed(product: ProductId, kind: string): boolean {
  return !(['activation', 'starter_pack', 'upgrade', 'renew', 'credits'] as const).includes(kind as never)
    || product === 'secondary';
}

async function payKind(
  request: HandlerRequest,
  app: AppContext,
  kind: string,
  plan: string,
  provider: string,
): Promise<HttpResponse> {
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'order-create', 10, 60)) {
    throw rateLimited('too many order attempts');
  }
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  if (!purchaseKindAllowed(product, kind)) {
    throw forbidden('this purchase kind is only available on the secondary product');
  }
  if (provider !== 'paystack' && provider !== 'nowpayments' && provider !== 'flutterwave') {
    throw badRequest('unsupported payment provider');
  }
  if (plan === '' || Buffer.byteLength(plan, 'utf8') > 32 || !asciiAlnumDashUnderscore(plan)) {
    throw badRequest('invalid plan id');
  }
  const effectivePlan = kind === 'starter_pack' ? 'starter' : plan;
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  if (kind === 'starter_pack') {
    const already = (await usersColl(app, product).countDocuments(idFilter({ _id: auth.user_id, starter_pack: true }))) > 0;
    if (already) {
      throw conflict('starter pack already claimed — pick an upgrade plan');
    }
  }
  const created = await createPlanOrder(app.db, app.config, auth, product, kind, effectivePlan, provider);
  return jsonOk(createdOrderJson(created));
}

async function starterPackPay(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return payKind(request, app, 'starter_pack', resolvedPlan(bodyObject(request), 'starter'), 'paystack');
}
async function starterPackPayFlutterwave(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return payKind(request, app, 'starter_pack', resolvedPlan(bodyObject(request), 'starter'), 'flutterwave');
}
async function starterPackPayCrypto(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return payKind(request, app, 'starter_pack', resolvedPlan(bodyObject(request), 'starter'), 'nowpayments');
}

async function starterPackStatus(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  if (product !== 'secondary') {
    throw forbidden('starter pack is only available on the secondary product');
  }
  const order = await ordersReadColl(app, product).findOne(
    idFilter({ user_id: auth.user_id, kind: 'starter_pack' }),
    { sort: { created_at: -1 } },
  );
  let status = 'none';
  let credits = 0.0;
  let plan = 'starter';
  let orderId = '';
  if (order !== null) {
    status = readString(order, 'status') ?? 'pending';
    credits = readNumber(order, 'credits') ?? 0.0;
    plan = readString(order, 'plan') ?? 'starter';
    orderId = readString(order, '_id') ?? '';
  }
  const mapped = mapStarterPackStatus(status);
  return jsonOk({ status: mapped, credits, plan, order_id: orderId, product: productAsStr(product) });
}

function mapStarterPackStatus(status: string): string {
  if (status === 'provisioned' || status === 'paid') return 'approved';
  if (status === 'pending' || status === 'provisioning') return 'pending';
  if (status === 'failed' || status === 'refunded' || status === 'cancelled') return 'rejected';
  return 'none';
}

async function confirmCryptoImpl(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  if (product !== 'secondary') {
    throw forbidden('this purchase kind is only available on the secondary product');
  }
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'confirm-crypto', 10, 60)) {
    throw rateLimited('too many confirm attempts — try again in 60 seconds');
  }
  const body = bodyObject(request);
  const rawPayment = typeof body['payment_id'] === 'string' ? body['payment_id'] : (typeof body['tx_id'] === 'string' ? body['tx_id'] : null);
  const paymentId = (rawPayment ?? '').trim();
  if (paymentId === '') {
    throw badRequest('payment_id required');
  }
  const coll = ordersReadColl(app, product);
  const order = await coll.findOne(idFilter({ user_id: auth.user_id, provider_ref: paymentId }));
  if (order === null) throw notFound('order');
  const orderId = readString(order, '_id') ?? '';
  const providerRef = readString(order, 'provider_ref') ?? '';
  const invoice = await getPaymentStatus(app.config, providerRef);
  const status = invoice.payment_status;
  const set: Record<string, unknown> = { crypto_status: status };
  const proofPath = typeof body['proof_path'] === 'string' ? body['proof_path'].trim() : '';
  if (proofPath !== '' && Array.from(proofPath).length <= 512) set['proof_path'] = proofPath;
  const proofImage = typeof body['proof_image'] === 'string' ? body['proof_image'].trim() : '';
  if (proofImage !== '' && Buffer.byteLength(proofImage, 'utf8') <= 1_000_000) set['proof_image'] = proofImage;
  if (isPaid(status)) {
    const covers = amountCovers(
      readNumber(order, 'pay_amount'),
      readString(order, 'pay_currency'),
      invoice.actually_paid,
      invoice.outcome_amount,
      invoice.outcome_currency,
    );
    if (covers) {
      await coll.updateOne(idFilter({ _id: orderId, status: { $in: ['pending', 'creating'] } }), upd({ $set: { status: 'paid', crypto_status: status } }));
    }
  } else if (isTerminalFailure(status)) {
    await coll.updateOne(idFilter({ _id: orderId, status: { $in: ['pending', 'creating', 'paid'] } }), upd({ $set: { status: 'failed', crypto_status: status } }));
  } else {
    await coll.updateOne(idFilter({ _id: orderId }), upd({ $set: set }));
  }
  const reRead = await coll.findOne(idFilter({ _id: orderId }));
  const orderStatus = reRead === null ? 'pending' : (readString(reRead, 'status') ?? 'pending');
  return jsonOk({ ok: true, payment_id: providerRef, status, order_status: orderStatus, product: productAsStr(product) });
}

async function starterPackConfirmCrypto(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return confirmCryptoImpl(request, app);
}

async function activationPay(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return payKind(request, app, 'activation', resolvedPlan(bodyObject(request), 'creator'), 'paystack');
}
async function activationPayFlutterwave(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return payKind(request, app, 'activation', resolvedPlan(bodyObject(request), 'creator'), 'flutterwave');
}
async function activationPayCrypto(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return payKind(request, app, 'activation', resolvedPlan(bodyObject(request), 'creator'), 'nowpayments');
}
async function activationPayNowpayments(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return payKind(request, app, 'activation', resolvedPlan(bodyObject(request), 'creator'), 'nowpayments');
}
async function activationConfirmCrypto(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return confirmCryptoImpl(request, app);
}

async function activationNowpaymentsStatus(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  const auth = requireUser(outcome);
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'nowpayments-status', 20, 60)) {
    throw rateLimited('too many status polls — try again in 60 seconds');
  }
  const paymentId = request.params['payment_id'] ?? '';
  const product = productFromHeadersQuery(request.headers, request.rawQuery);
  const owned = await ordersReadColl(app, product).findOne(idFilter({ provider_ref: paymentId, user_id: auth.user_id }));
  if (owned === null) throw notFound('payment');
  const invoice = await getPaymentStatus(app.config, paymentId);
  return jsonOk({
    payment_id: paymentId,
    status: invoice.payment_status,
    pay_amount: invoice.pay_amount,
    pay_currency: invoice.pay_currency,
  });
}

async function upgradePay(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return payKind(request, app, 'upgrade', resolvedPlan(bodyObject(request), 'creator'), 'paystack');
}
async function upgradePayFlutterwave(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return payKind(request, app, 'upgrade', resolvedPlan(bodyObject(request), 'creator'), 'flutterwave');
}
async function upgradePayCrypto(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return payKind(request, app, 'upgrade', resolvedPlan(bodyObject(request), 'creator'), 'nowpayments');
}
async function renew(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return payKind(request, app, 'renew', resolvedPlan(bodyObject(request), 'starter'), 'paystack');
}
async function creditsPurchase(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const body = bodyObject(request);
  const provider = typeof body['method'] === 'string' ? body['method'] : 'paystack';
  return payKind(request, app, 'credits', resolvedPlan(body, 'starter'), provider);
}
async function creditsPurchaseFlutterwave(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return payKind(request, app, 'credits', resolvedPlan(bodyObject(request), 'starter'), 'flutterwave');
}
async function creditsPayCrypto(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  return payKind(request, app, 'credits', resolvedPlan(bodyObject(request), 'starter'), 'nowpayments');
}

const routes: RouteModule = {
  routes: [
    { method: 'POST', path: '/starter-pack/pay', handler: starterPackPay, parseBody: 'json' },
    { method: 'POST', path: '/starter-pack/pay-flutterwave', handler: starterPackPayFlutterwave, parseBody: 'json' },
    { method: 'POST', path: '/starter-pack/pay-crypto', handler: starterPackPayCrypto, parseBody: 'json' },
    { method: 'GET', path: '/starter-pack/status', handler: starterPackStatus },
    { method: 'POST', path: '/starter-pack/confirm-crypto', handler: starterPackConfirmCrypto, parseBody: 'json' },
    { method: 'POST', path: '/activation/pay', handler: activationPay, parseBody: 'json' },
    { method: 'POST', path: '/activation/pay-flutterwave', handler: activationPayFlutterwave, parseBody: 'json' },
    { method: 'POST', path: '/activation/pay-crypto', handler: activationPayCrypto, parseBody: 'json' },
    { method: 'POST', path: '/activation/pay-nowpayments', handler: activationPayNowpayments, parseBody: 'json' },
    { method: 'POST', path: '/activation/confirm-crypto', handler: activationConfirmCrypto, parseBody: 'json' },
    { method: 'GET', path: '/activation/nowpayments-status/:payment_id', handler: activationNowpaymentsStatus },
    { method: 'POST', path: '/upgrade/pay', handler: upgradePay, parseBody: 'json' },
    { method: 'POST', path: '/upgrade/pay-flutterwave', handler: upgradePayFlutterwave, parseBody: 'json' },
    { method: 'POST', path: '/upgrade/pay-crypto', handler: upgradePayCrypto, parseBody: 'json' },
    { method: 'POST', path: '/renew', handler: renew, parseBody: 'json' },
    { method: 'POST', path: '/credits/purchase', handler: creditsPurchase, parseBody: 'json' },
    { method: 'POST', path: '/credits/purchase-flutterwave', handler: creditsPurchaseFlutterwave, parseBody: 'json' },
    { method: 'POST', path: '/credits/pay-crypto', handler: creditsPayCrypto, parseBody: 'json' },
  ],
};

export { routes };
export default routes;
