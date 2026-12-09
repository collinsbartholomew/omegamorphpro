/**
 * Platform bootstrap — one route family, product-id dispatch.
 *
 * Port of `backend/src/routes/bootstrap.rs` (276 lines).
 *
 * Path (unified `/api/v1` namespace): `GET /api/v1/bootstrap`.
 *
 * Identity: `X-Frontend-Id` / `X-Client-Product` / `?product=` / `?frontend_id=`
 * → `ProductId::LiveMorph`  → `bootstrap_for_livemorph()`
 *   → `ProductId::Secondary` → `bootstrap_for_secondary()`
 *
 * There is **no path-based product routing** and no route named after a
 * product (`docs/PARITY-SPEC.md` §4); the only difference between the two
 * payloads is which endpoint keys and feature flags the client receives.
 */

import { configRevision, PACKAGE_VERSION, type Config } from '../lib/config.js';
import { isProductionConfig } from '../lib/config.js';
import type { HandlerRequest, HttpResponse, RouteDefinition, RouteModule } from '../lib/http.js';
import { jsonOk } from '../lib/http.js';
import { productAsStr, productFromRequest, type ProductId } from '../lib/product.js';
import { appForceUpdate, appLatestVersion, appMaintenance, supportEmail } from '../lib/runtime-env.js';

/** `public_base` (`bootstrap.rs:35-37`) — trailing `/` stripped. */
function publicBase(cfg: Config): string {
  return cfg.publicBaseUrl.replace(/\/+$/, '');
}

/** `ws_origin` (`bootstrap.rs:39-47`). */
function wsOrigin(httpBase: string): string {
  if (httpBase.startsWith('https://')) {
    return httpBase.replace('https://', 'wss://');
  }
  if (httpBase.startsWith('http://')) {
    return httpBase.replace('http://', 'ws://');
  }
  return `ws://${httpBase.replace(/^\/+/, '')}`;
}

/** `shared_endpoints` (`bootstrap.rs:49-65`). */
function sharedEndpoints(cfg: Config): Record<string, string> {
  const base = publicBase(cfg);
  const wso = wsOrigin(base);
  return {
    api_base: base,
    health: `${base}/api/v1/health`,
    bootstrap: `${base}/api/v1/bootstrap`,
    balance_ws: `${wso}/api/v1/ws`,
    realtime_ws: `${wso}/api/v1/realtime`,
    ice_servers: `${base}/api/v1/webrtc/ice-servers`,
    packages: `${base}/api/v1/payments/packages`,
    paystack_callback: `${base}/api/v1/payments/callback/paystack`,
    support_tickets: `${base}/api/v1/support/tickets`,
    version_check: `${base}/api/v1/update/check`,
    auth_refresh: `${base}/api/v1/auth/refresh`,
  };
}

/** `shared_meta` (`bootstrap.rs:67-77`). */
function sharedMeta(cfg: Config, product: ProductId): Record<string, unknown> {
  return {
    ok: true,
    product: productAsStr(product),
    server_time: rfc3339(new Date()),
    version: PACKAGE_VERSION,
    // Expose only a boolean — the raw RUST_ENV string leaks the deploy mode.
    production: isProductionConfig(cfg),
    config_revision: configRevision(),
  };
}

/** `shared_credits` (`bootstrap.rs:79-86`). */
function sharedCredits(cfg: Config): Record<string, unknown> {
  return {
    credits_per_second: cfg.creditsPerSecond,
    min_credits_to_start: cfg.minCreditsToStart,
    signup_bonus: cfg.signupBonusCredits,
    hd_multiplier: cfg.hdCreditMultiplier,
  };
}

/** `shared_payments` (`bootstrap.rs:88-98`). */
function sharedPayments(cfg: Config): Record<string, unknown> {
  return {
    paystack: nonEmpty(cfg.paystackSecretKey),
    paystack_public_key: cfg.paystackPublicKey,
    nowpayments: nonEmpty(cfg.nowpaymentsApiKey),
    flutterwave: nonEmpty(cfg.flutterwaveSecretKey),
    flutterwave_public_key: cfg.flutterwavePublicKey,
    currency: cfg.paystackCurrency,
    usd_ngn_rate: cfg.usdNgnRate,
  };
}

/** `shared_decart` (`bootstrap.rs:100-106`). */
function sharedDecart(cfg: Config): Record<string, unknown> {
  return {
    default_model: cfg.decartDefaultModel,
    allowed_models: cfg.decartAllowedModels,
    proxy_only: true,
  };
}

/** `shared_ui` (`bootstrap.rs:108-117`). */
function sharedUi(): Record<string, unknown> {
  return {
    min_app_version: appLatestVersion(),
    force_update: appForceUpdate(),
    // Same source as /settings/dashboard-maintenance so bootstrap clients
    // actually see maintenance mode.
    maintenance: appMaintenance(),
    support_email: supportEmail(),
  };
}

function nonEmpty(value: string | null): boolean {
  return value !== null && value !== '';
}

/**
 * `chrono::Utc::now().to_rfc3339()`.
 * chrono prints the `+00:00` offset with up to nine fractional digits; JS only
 * has millisecond precision, so the fraction is always three digits. Both forms
 * are the same RFC3339 instant.
 */
function rfc3339(date: Date): string {
  return date.toISOString().replace('Z', '+00:00');
}

/** `bootstrap_for_livemorph` (`bootstrap.rs:122-174`). */
function bootstrapForLivemorph(cfg: Config): Record<string, unknown> {
  const body = sharedMeta(cfg, 'livemorph');
  const base = publicBase(cfg);
  const endpoints = sharedEndpoints(cfg);
  endpoints['catalog'] = `${base}/api/v1/catalog`;
  endpoints['packages'] = `${base}/api/v1/payments/packages`;
  endpoints['otp_request'] = `${base}/api/v1/auth/otp/request`;
  endpoints['google_oauth_start'] = `${base}/api/v1/auth/oauth/google/start`;
  endpoints['stream'] = `${base}/api/v1/stream/status`;
  endpoints['recording'] = `${base}/api/v1/recordings/directory`;
  return {
    ...body,
    endpoints,
    credits: sharedCredits(cfg),
    payments: sharedPayments(cfg),
    decart: sharedDecart(cfg),
    ui: sharedUi(),
    features: {
      google_oauth: nonEmpty(cfg.googleClientId),
      otp_auth: true,
      password_auth: true,
      catalog: true,
      license_keys: false,
      obs_mjpeg: true,
      recording: true,
      referrals: false,
      crypto_payments: nonEmpty(cfg.nowpaymentsApiKey),
      workshop: true,
      buy_credits_packs: true,
    },
  };
}

/** `bootstrap_for_secondary` (`bootstrap.rs:177-270`). */
function bootstrapForSecondary(cfg: Config): Record<string, unknown> {
  const body = sharedMeta(cfg, 'secondary');
  const base = publicBase(cfg);
  const endpoints = sharedEndpoints(cfg);
  endpoints['plans'] = `${base}/api/v1/settings/plans`;
  endpoints['keys_validate'] = `${base}/api/v1/keys/validate`;
  endpoints['keys_lookup'] = `${base}/api/v1/keys/lookup`;
  endpoints['credits'] = `${base}/api/v1/credits/balance`;
  endpoints['streaming_start'] = `${base}/api/v1/streaming/session-start`;
  endpoints['streaming_end'] = `${base}/api/v1/streaming/end`;
  endpoints['background_presets'] = `${base}/api/v1/streaming/background-presets`;
  endpoints['auth_signup'] = `${base}/api/v1/auth/register`;
  endpoints['auth_login'] = `${base}/api/v1/auth/login`;
  endpoints['password_reset_request'] = `${base}/api/v1/auth/password-reset-request`;
  endpoints['feature_flags'] = `${base}/api/v1/public/feature-flags`;
  endpoints['starter_pack_status'] = `${base}/api/v1/starter-pack/status`;
  endpoints['downloads_list'] = `${base}/api/v1/downloads/list`;
  endpoints['engine_key'] = `${base}/api/v1/settings/engine-key`;
  endpoints['payment_gateway'] = `${base}/api/v1/settings/payment-gateway`;
  endpoints['crypto_settings'] = `${base}/api/v1/settings/crypto`;
  endpoints['streaming_availability'] = `${base}/api/v1/settings/streaming-availability`;
  return {
    ...body,
    endpoints,
    credits: sharedCredits(cfg),
    payments: sharedPayments(cfg),
    decart: sharedDecart(cfg),
    ui: sharedUi(),
    features: {
      google_oauth: false,
      otp_auth: false,
      password_auth: true,
      catalog: false,
      license_keys: true,
      obs_mjpeg: true,
      recording: false,
      referrals: true,
      crypto_payments: nonEmpty(cfg.nowpaymentsApiKey),
      access_gate: true,
      starter_activation: true,
    },
  };
}

/**
 * `bootstrap_handler` (`bootstrap.rs:22-31`).
 * Single entry — branches to product-specific builders by frontend id.
 */
export function bootstrapHandler(request: HandlerRequest, app: AppContextLike): Promise<HttpResponse> {
  const product = productFromRequest(request.headers, request.rawQuery);
  const body = product === 'secondary' ? bootstrapForSecondary(app.config) : bootstrapForLivemorph(app.config);
  return Promise.resolve(jsonOk(body, 200, { 'cache-control': 'no-store' }));
}

/** The subset of `AppContext` this module reads. */
interface AppContextLike {
  readonly config: Config;
}

/** `configure` (`bootstrap.rs:17-19`). */
/** The route list, in Rust registration order (the `RouteModule` shape). */
export const routes: readonly RouteDefinition[] = [{ method: 'GET', path: '/bootstrap', handler: bootstrapHandler }];

/** `configure` as a `RouteModule`, the shape `src/app.ts`'s registry consumes. */
export const bootstrapRoutes: RouteModule = { routes };
