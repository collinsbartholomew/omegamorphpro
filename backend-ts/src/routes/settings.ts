/**
 * Unified settings routes — product aware via headers.
 *
 * Port of `backend/src/routes/settings.rs` (307 lines). Every handler here is
 * synchronous (no DB), so they return `Promise.resolve(...)` rather than `async`
 * (which would trip `require-await`). Bodies are `json!` literals: the credit /
 * activation plan grids carry the camelCase `timeLabel` key (§2b).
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
import { checkRateLimit } from '../lib/ratelimit.js';
import { productFromHeadersQuery, productAsStr, type ProductId } from '../lib/product.js';
import { constantTimeEqual } from '../lib/crypto.js';
import { plansFor, ACTIVATION_PLANS, activationFeatures } from '../services/plans.js';
import { streamingAvailable } from '../services/streaming.js';
import {
  appLatestVersion,
  appMaintenance,
  dashboardNotificationMessage,
  dashboardNotificationTitle,
  supportEmail,
} from '../lib/runtime-env.js';

function productOf(request: HandlerRequest): ProductId {
  return productFromHeadersQuery(request.headers, request.rawQuery);
}

function nonEmpty(value: string | null): boolean {
  return value !== null && value !== '';
}

function settingsPlans(request: HandlerRequest, _app: AppContext): Promise<HttpResponse> {
  const product = productOf(request);
  return Promise.resolve(jsonOk({ product: productAsStr(product), plans: plansFor(product) }));
}

const ACTIVATION_TIME_LABELS: Readonly<Record<string, string>> = {
  starter: '~2.5 min',
  creator: '~4 min',
};

function settingsActivationPlans(request: HandlerRequest, _app: AppContext): Promise<HttpResponse> {
  const product = productOf(request);
  const plans = ACTIVATION_PLANS.map((plan) => ({
    id: plan.id,
    name: plan.name,
    dollars: plan.dollars,
    credits: plan.credits,
    popular: plan.popular,
    timeLabel: ACTIVATION_TIME_LABELS[plan.id] ?? '~17 min',
    features: activationFeatures(plan.id),
  }));
  return Promise.resolve(jsonOk({ product: productAsStr(product), plans }));
}

function settingsCreditBurnRate(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const product = productOf(request);
  return Promise.resolve(jsonOk({ credits_per_second: app.config.creditsPerSecond, product: productAsStr(product) }));
}

function settingsPlatformSettings(request: HandlerRequest, _app: AppContext): Promise<HttpResponse> {
  const product = productOf(request);
  return Promise.resolve(jsonOk({
    maintenance: appMaintenance(),
    support_email: supportEmail(),
    min_app_version: appLatestVersion(),
    product: productAsStr(product),
  }));
}

function settingsPaymentGateway(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const cfg = app.config;
  const product = productOf(request);
  const crypto = nonEmpty(cfg.nowpaymentsApiKey);
  return Promise.resolve(jsonOk({
    paystack: nonEmpty(cfg.paystackSecretKey),
    paystack_public_key: cfg.paystackPublicKey,
    flutterwave: nonEmpty(cfg.flutterwaveSecretKey),
    flutterwave_public_key: cfg.flutterwavePublicKey,
    crypto,
    crypto_enabled: crypto,
    currency: cfg.paystackCurrency,
    usd_ngn_rate: cfg.usdNgnRate,
    public_key: cfg.paystackPublicKey,
    product: productAsStr(product),
  }));
}

function settingsStreamingAvailability(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const product = productOf(request);
  const available = streamingAvailable(app.config);
  return Promise.resolve(jsonOk({ available: available[0], reason: available[1], product: productAsStr(product) }));
}

function settingsCrypto(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const cfg = app.config;
  const product = productOf(request);
  const enabled = nonEmpty(cfg.nowpaymentsApiKey);
  const coins = enabled
    ? [
        { id: 'usdttrc20', name: 'USDT (TRC20)', network: 'TRON' },
        { id: 'usdterc20', name: 'USDT (ERC20)', network: 'Ethereum' },
        { id: 'btc', name: 'Bitcoin', network: 'BTC' },
        { id: 'eth', name: 'Ethereum', network: 'ETH' },
      ]
    : [];
  const baseAmountUsd = cfg.creditsPerSecond > 0.0
    ? (cfg.minCreditsToStart / cfg.creditsPerSecond) * cfg.decartUsdPerSecond
    : 0.0;
  return Promise.resolve(jsonOk({
    enabled,
    fee_usd: 0.0,
    base_amount_usd: baseAmountUsd,
    base_amount_credits: cfg.minCreditsToStart,
    coins,
    product: productAsStr(product),
  }));
}

function settingsDashboardMaintenance(_request: HandlerRequest, _app: AppContext): Promise<HttpResponse> {
  const maintenance = appMaintenance();
  return Promise.resolve(jsonOk({ maintenance, allowed: !maintenance }));
}

function settingsApiEndpoint(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const product = productOf(request);
  const base = app.config.publicBaseUrl.replace(/\/+$/, '');
  const ws = base.startsWith('https://') ? base.replace('https://', 'wss://')
    : base.startsWith('http://') ? base.replace('http://', 'ws://')
      : `ws://${base}`;
  return Promise.resolve(jsonOk({
    api_base: base,
    realtime: `${ws}/api/v1/realtime`,
    balance_ws: `${ws}/api/v1/ws`,
    product: productAsStr(product),
  }));
}

function settingsDashboardNotification(_request: HandlerRequest, _app: AppContext): Promise<HttpResponse> {
  const title = dashboardNotificationTitle();
  const message = dashboardNotificationMessage();
  if (title !== null && message !== null) {
    return Promise.resolve(jsonOk({ notification: { id: 'dashboard', title, message } }));
  }
  return Promise.resolve(jsonOk({ notification: null }));
}

async function settingsEngineKey(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  requireUser(outcome);
  const product = productOf(request);
  const configured = app.config.decartApiKey.trim() !== '';
  return jsonOk({ mode: 'proxy', configured, message: 'use /api/v1/realtime signaling proxy', product: productAsStr(product) });
}

async function settingsEngineKeyNext(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  requireUser(outcome);
  const product = productOf(request);
  const configured = app.config.decartApiKey.trim() !== '';
  return jsonOk({
    ok: true,
    mode: 'proxy',
    configured,
    rotated: false,
    message: 'proxy mode: the upstream key is static server-side configuration — rotate DECART_API_KEY on the host and restart',
    product: productAsStr(product),
  });
}

function settingsEngineKeyAdmin(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const product = productOf(request);
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'admin-secret', 5, 60)) {
    return Promise.resolve(jsonOk({ ok: false, error: 'too many admin attempts', product: productAsStr(product) }));
  }
  const body = request.body !== null && typeof request.body === 'object' ? (request.body as Record<string, unknown>) : {};
  const expected = app.config.adminSecret ?? '';
  const provided = typeof body['admin_secret'] === 'string' ? body['admin_secret'] : '';
  if (expected === '' || !constantTimeEqual(expected, provided)) {
    return Promise.resolve(jsonOk({ ok: false, error: 'admin secret required', product: productAsStr(product) }));
  }
  const engineKey = typeof body['engine_key'] === 'string' ? body['engine_key'] : null;
  if (engineKey !== null && engineKey.trim() !== '') {
    return Promise.resolve(jsonOk({
      ok: false,
      error: 'engine key overrides are not supported in proxy mode — set DECART_API_KEY on the host and restart',
      supported: false,
      mode: 'proxy',
      product: productAsStr(product),
    }));
  }
  return Promise.resolve(jsonOk({ ok: true, mode: 'proxy', message: 'no engine key supplied; nothing changed', product: productAsStr(product) }));
}

const routes: RouteModule = {
  routes: [
    { method: 'GET', path: '/settings/plans', handler: settingsPlans },
    { method: 'GET', path: '/settings/activation-plans', handler: settingsActivationPlans },
    { method: 'GET', path: '/settings/credit-burn-rate', handler: settingsCreditBurnRate },
    { method: 'GET', path: '/settings/platform-settings', handler: settingsPlatformSettings },
    { method: 'GET', path: '/settings/payment-gateway', handler: settingsPaymentGateway },
    { method: 'GET', path: '/settings/streaming-availability', handler: settingsStreamingAvailability },
    { method: 'GET', path: '/settings/crypto', handler: settingsCrypto },
    { method: 'GET', path: '/settings/dashboard-maintenance', handler: settingsDashboardMaintenance },
    { method: 'GET', path: '/settings/api-endpoint', handler: settingsApiEndpoint },
    { method: 'GET', path: '/settings/dashboard-notification', handler: settingsDashboardNotification },
    { method: 'GET', path: '/settings/engine-key', handler: settingsEngineKey },
    { method: 'POST', path: '/settings/engine-key/next', handler: settingsEngineKeyNext },
    { method: 'POST', path: '/settings/engine-key', handler: settingsEngineKeyAdmin, parseBody: 'json' },
  ],
};

export { routes };
export default routes;
