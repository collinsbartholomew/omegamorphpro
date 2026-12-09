/**
 * Payment, token-pack, order-lifecycle and settlement routes.
 *
 * Port of `backend/src/routes/payments.rs` (2501 lines) and the settle worker it
 * drives (`services/tokens.rs` → `services/billing.rs::settle_and_provision_in`).
 *
 * ## Route registration order is part of the contract
 * `main.rs:498-499` mounts the provider webhooks BEFORE the authenticated
 * payments handlers, so a body-consuming middleware cannot break signature
 * verification. `paymentsRoutes` therefore lists the two webhooks and the
 * browser callback first (`payments.rs:36-40`).
 *
 * ## What this file must never "clean up"
 * `payments.rs` carries deliberate race defences that look redundant: the four
 * distinct become-paid filters, the 120 s stale-claim reclaim, the never-sliced
 * marker arrays, a `creating → pending` flip whose result is deliberately
 * discarded, and a sweeper that includes `cancelled`. Each is ported verbatim
 * with the Rust line that justifies it (PARITY-SPEC §1).
 */

import type { AuthUser } from '../auth/middleware.js';
import { authenticateRequest, requireUser } from '../auth/middleware.js';
import { isProductionConfig, type Config } from '../lib/config.js';
import { newId } from '../lib/crypto.js';
import { paymentOrders, paymentOrdersSecondary, type Db } from '../lib/db.js';
import {
  hasField,
  idFilter,
  readBool,
  readDate,
  readNumber,
  readString,
  type Document,
  type DocumentRow,
  withoutId,
} from '../lib/document.js';
import {
  badRequest,
  conflict,
  forbidden,
  internal,
  notFound,
  rateLimited,
  type AppError,
} from '../lib/errors.js';
import { checkRateLimit } from '../lib/ratelimit.js';
import { constantTimeEqual } from '../lib/crypto.js';
import { debug, error, warn } from '../lib/logger.js';
import {
  emptyOk,
  htmlOk,
  jsonCreated,
  jsonOk,
  type AppContext,
  type Handler,
  type HandlerRequest,
  type HttpResponse,
  type RouteDefinition,
  type RouteModule,
  requestClientIp,
} from '../lib/http.js';
import { productFromRequest, type ProductId } from '../lib/product.js';
import {
  tokenPackageCatalog,
  tokenPackageByKey,
  type PaymentOrder,
} from '../models/payment.js';
import {
  initializeTransaction as paystackInitialize,
  verifyTransaction as paystackVerify,
  verifyWebhookSignature as verifyPaystackWebhook,
} from '../services/paystack.js';
import {
  amountCovers,
  createInvoice as nowpaymentsCreateInvoice,
  getPaymentStatus as nowpaymentsGetStatus,
  isInFlight as nowpaymentsIsInFlight,
  isPaid as nowpaymentsIsPaid,
  isTerminalFailure as nowpaymentsIsTerminalFailure,
  parseJsonRaw,
  rawFieldNumberText,
  rawFieldString,
  verifyIpnSignature as verifyIpnWebhook,
} from '../services/nowpayments.js';
import {
  amountMatches as flutterwaveAmountMatches,
  initializePayment as flutterwaveInitialize,
  verifyTransaction as flutterwaveVerify,
} from '../services/flutterwave.js';
import {
  classifyProviderRefundStatus,
  executeCreditFreeRefund,
  findRefundReceipt,
  ordersCollection as ordersForStore,
  usersForOrderLocation,
  getOrCreateWallet,
  orderOperationKey,
  ordersCollection,
  pollProviderRefund,
  refundDebitPipeline,
  reconcileOrphanedProvisions,
  requestProviderRefund,
  reverseWalletForRefund,
  reverseWalletForRefundIn,
  revokeSecondaryEntitlementForRefund,
  settleAndProvision,
  settleAndProvisionIn,
  writeRefundAudit,
  type ProviderRefundError,
  type ProviderRefundOutcome,
  type SettledUser,
} from '../services/refund.js';

// Re-exported for `impl-commerce`, whose `services/orders.ts` and `routes/keys.rs`
// call sites depend on this surface. See the export block at the bottom of
// `services/refund.ts` for the authoritative definitions.
export {
  getOrCreateWallet,
  orderOperationKey,
  reconcileOrphanedProvisions,
  reverseWalletForRefund,
  reverseWalletForRefundIn,
  settleAndProvision,
  settleAndProvisionIn,
};

// ── Order documents ──────────────────────────────────────────────────────────

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function eqIgnoreCase(left: string, right: string): boolean {
  return left.toLowerCase() === right.toLowerCase();
}

function nonEmpty(value: string | null): boolean {
  return value !== null && value.length > 0;
}

class OrderDecodeError extends Error {}

/**
 * `bson::from_bson::<PaymentOrder>(Bson::Document(doc))`.
 *
 * The non-`Option` Rust fields are required and type-checked; every `Option`
 * field reads as `null` when absent OR when it holds the wrong BSON type, which
 * is exactly what `Document::get_str`/`get_i64`/`get_bool` do.
 */
export function paymentOrderFromDocument(document: Document): PaymentOrder {
  const id = readString(document, '_id');
  const userId = readString(document, 'user_id');
  const packageKey = readString(document, 'package_key');
  const currency = readString(document, 'currency');
  const provider = readString(document, 'provider');
  const status = readString(document, 'status');
  const credits = readNumber(document, 'credits');
  const amountUsd = readNumber(document, 'amount_usd');
  const amountSubunit = readNumber(document, 'amount_subunit');
  const createdAt = readDate(document, 'created_at');
  if (
    id === null ||
    userId === null ||
    packageKey === null ||
    currency === null ||
    provider === null ||
    status === null ||
    credits === null ||
    amountUsd === null ||
    amountSubunit === null ||
    createdAt === null
  ) {
    throw new OrderDecodeError(`order decode: ${id ?? '<no _id>'} is missing a required field`);
  }
  // `#[serde(default = "default_order_product")]` on `product`.
  const product = readString(document, 'product') ?? 'livemorph';
  return {
    _id: id,
    user_id: userId,
    product,
    package_key: packageKey,
    credits,
    amount_usd: amountUsd,
    amount_subunit: amountSubunit,
    currency,
    provider,
    status,
    // NOT `skip_serializing_if` in Rust, so these three serialise as explicit
    // null and are always present on the document.
    provider_ref: readString(document, 'provider_ref'),
    provider_access_code: readString(document, 'provider_access_code'),
    authorization_url: readString(document, 'authorization_url'),
    pay_address: readString(document, 'pay_address'),
    pay_amount: readNumber(document, 'pay_amount'),
    pay_currency: readString(document, 'pay_currency'),
    network: readString(document, 'network'),
    crypto_status: readString(document, 'crypto_status'),
    kind: readString(document, 'kind'),
    plan: readString(document, 'plan'),
    source_plan: readString(document, 'source_plan'),
    access_key_hash: readString(document, 'access_key_hash'),
    // `#[serde(skip)]`: never persisted, so it never round-trips from BSON.
    access_key_plain: null,
    device_id: readString(document, 'device_id'),
    created_at: createdAt,
    paid_at: readDate(document, 'paid_at'),
    claimed_at: readDate(document, 'claimed_at'),
    provisioned_at: readDate(document, 'provisioned_at'),
    credit_applied: hasField(document, 'credit_applied')
      ? readBool(document, 'credit_applied', false)
      : null,
    dev_mode: hasField(document, 'dev_mode') ? readBool(document, 'dev_mode', false) : null,
  };
}

/**
 * `bson::to_document(&order)` — the whole-document write at `payments.rs:402-410`.
 *
 * `access_key_plain` is `#[serde(skip)]` (PARITY-SPEC §16.10): a port that
 * spreads the JS order object here would persist the plaintext activation
 * secret. The three non-skipped optionals are written as explicit `null`.
 */
export function orderToSetDocument(order: PaymentOrder): DocumentRow {
  const document: DocumentRow = {
    _id: order._id,
    user_id: order.user_id,
    product: order.product,
    package_key: order.package_key,
    credits: order.credits,
    amount_usd: order.amount_usd,
    amount_subunit: order.amount_subunit,
    currency: order.currency,
    provider: order.provider,
    status: order.status,
    provider_ref: order.provider_ref,
    provider_access_code: order.provider_access_code,
    authorization_url: order.authorization_url,
    created_at: order.created_at,
  };
  if (order.pay_address !== null) document['pay_address'] = order.pay_address;
  if (order.pay_amount !== null) document['pay_amount'] = order.pay_amount;
  if (order.pay_currency !== null) document['pay_currency'] = order.pay_currency;
  if (order.network !== null) document['network'] = order.network;
  if (order.crypto_status !== null) document['crypto_status'] = order.crypto_status;
  if (order.kind !== null) document['kind'] = order.kind;
  if (order.plan !== null) document['plan'] = order.plan;
  if (order.source_plan !== null) document['source_plan'] = order.source_plan;
  if (order.access_key_hash !== null) document['access_key_hash'] = order.access_key_hash;
  if (order.device_id !== null) document['device_id'] = order.device_id;
  if (order.paid_at !== null) document['paid_at'] = order.paid_at;
  if (order.claimed_at !== null) document['claimed_at'] = order.claimed_at;
  if (order.provisioned_at !== null) document['provisioned_at'] = order.provisioned_at;
  if (order.credit_applied !== null) document['credit_applied'] = order.credit_applied;
  if (order.dev_mode !== null) document['dev_mode'] = order.dev_mode;
  return document;
}

// ── Shared request plumbing ──────────────────────────────────────────────────

async function authenticatedUser(request: HandlerRequest, app: AppContext): Promise<AuthUser> {
  const outcome = await authenticateRequest(app.config, app.db, request.headers, request.rawQuery);
  return requireUser(outcome);
}

function requestBody(request: HandlerRequest): Record<string, unknown> {
  const body: unknown = request.body;
  if (!isRecord(body)) throw badRequest('invalid json body');
  return body;
}

function optionalString(body: Record<string, unknown>, field: string): string | null {
  const value: unknown = body[field];
  return typeof value === 'string' ? value : null;
}

/** A body field that must be a string for a Mongo `_id` lookup. */
function textOrEmpty(value: string | null): string {
  return value ?? '';
}

interface OrderLookup {
  readonly order: PaymentOrder;
  readonly isSecondary: boolean;
}

/**
 * `find_order_for_product` (`payments.rs:1235-1257`).
 *
 * Locate an order in ONE authoritative product store. The order's legacy
 * `product` field is deliberately not queried: storage location determines the
 * namespace, and a stale/missing field must not redirect account access.
 */
async function findOrderForProduct(
  handle: Db,
  product: ProductId,
  filter: Document,
): Promise<OrderLookup | null> {
  const orders = product === 'secondary' ? paymentOrdersSecondary(handle) : paymentOrders(handle);
  const found = await orders.findOne(idFilter(filter));
  if (found === null) return null;
  // Rust decodes the secondary store through `bson::from_bson`, so a malformed
  // row is `AppError::Internal("secondary order decode: {e}")`, never a leak.
  let decoded: PaymentOrder;
  try {
    decoded = paymentOrderFromDocument(found);
  } catch (cause) {
    throw internal(cause instanceof Error ? `secondary order decode: ${cause.message}` : 'order decode failed');
  }
  return { order: decoded, isSecondary: product === 'secondary' };
}

/**
 * `find_order_any_db` (`payments.rs:1262-1272`) — primary first, then secondary.
 * Used only by the public provider callbacks, which carry no authenticated
 * request-product header.
 */
async function findOrderAnyDb(handle: Db, filter: Document): Promise<OrderLookup | null> {
  const primary = await findOrderForProduct(handle, 'livemorph', filter);
  return primary ?? (await findOrderForProduct(handle, 'secondary', filter));
}

function storageOf(isSecondary: boolean): ProductId {
  return isSecondary ? 'secondary' : 'livemorph';
}

function productIdOf(product: ProductId): string {
  return product === 'secondary' ? 'secondary' : 'livemorph';
}

// ── `GET /payments/packages` (payments.rs:79-113) ────────────────────────────

/** Pure handler: no I/O, so it resolves rather than awaits. */
function listPackages(request: HandlerRequest, app: AppContext): Promise<HttpResponse> {
  const product = productFromRequest(request.headers, request.rawQuery);
  const providers: string[] = ['paystack'];
  if (nonEmpty(app.config.nowpaymentsApiKey)) providers.push('nowpayments');
  if (nonEmpty(app.config.flutterwaveSecretKey)) providers.push('flutterwave');
  if (app.config.allowManualPayments) providers.push('manual');
  // Secondary UI also expects plan-style packs; same Paystack rail.
  return Promise.resolve(
    jsonOk({
      packages: tokenPackageCatalog(),
      providers,
      currency: app.config.paystackCurrency,
      product: productIdOf(product),
    }),
  );
}

// ── `POST /payments/orders` (token packs, payments.rs:146-442) ───────────────

const defaultProvider = 'paystack';

/** `normalize_provider` — `crypto|usdt|nowpayments → nowpayments`. */
function normalizeProvider(provider: string): string {
  const lowered = provider.toLowerCase();
  if (lowered === 'crypto' || lowered === 'usdt' || lowered === 'nowpayments') return 'nowpayments';
  return lowered;
}

const createOrder: Handler = async (request, app): Promise<HttpResponse> => {
  const { db, config } = app;
  const body = requestBody(request);
  const auth = await authenticatedUser(request, app);

  // Rate-limit order creation: each call can trigger a provider init (Paystack/
  // Flutterwave/NOWPayments invoice), so cap it to protect the merchant API
  // quota and stop order-row spam.
  const ip = requestClientIp(request);
  // Key by user_id+IP so one authenticated user cannot exhaust the merchant
  // provider quota, while the IP bucket still bounds anonymous floods.
  const key = `${auth.user_id}:${ip}`;
  if (!checkRateLimit(key, 'order-create', 10, 60) || !checkRateLimit(ip, 'order-create-ip', 20, 60)) {
    throw rateLimited('too many order creations');
  }

  const packageKey = optionalString(body, 'package_key') ?? '';
  const pack = tokenPackageByKey(packageKey);
  if (pack === null) throw badRequest('unknown package');

  const provider = normalizeProvider(optionalString(body, 'provider') ?? defaultProvider);
  if (provider === 'nowpayments' && !nonEmpty(config.nowpaymentsApiKey)) {
    throw badRequest('crypto payments are not configured on this host');
  }

  // Reject unknown providers BEFORE any order row is inserted: an arbitrary
  // provider string would otherwise create an unverifiable pending order.
  if (
    provider !== 'paystack' &&
    provider !== 'nowpayments' &&
    provider !== 'flutterwave' &&
    provider !== 'manual'
  ) {
    throw badRequest('unsupported payment provider');
  }

  const requestedCurrency =
    optionalString(body, 'currency') ??
    (provider === 'nowpayments' ? 'USD' : config.paystackCurrency);
  // Whitelist: only NGN (kobo) and USD (cents) are priced. Anything else would
  // be charged in the user-supplied currency at USD/NGN minor-unit values.
  if (!eqIgnoreCase(requestedCurrency, 'NGN') && !eqIgnoreCase(requestedCurrency, 'USD')) {
    throw badRequest('unsupported currency; use NGN or USD');
  }
  const currency = requestedCurrency.toUpperCase();

  const amountSubunit = currency === 'NGN' ? pack.price_ngn_kobo : Math.round(pack.price_usd * 100.0);

  const orderId = newId();
  // Product comes from the request headers ONLY — never from the body.
  const product = productFromRequest(request.headers, request.rawQuery);
  const reference = `${product === 'secondary' ? 'p2' : 'lm'}_${newId().replace(/-/g, '')}`;
  const deviceId = optionalString(body, 'device_id');

  const order: PaymentOrder = {
    _id: orderId,
    user_id: auth.user_id,
    product: productIdOf(product),
    package_key: pack.key,
    credits: pack.credits,
    amount_usd: pack.price_usd,
    amount_subunit: amountSubunit,
    currency,
    provider,
    status: 'pending',
    provider_ref: reference,
    provider_access_code: null,
    authorization_url: null,
    pay_address: null,
    pay_amount: null,
    pay_currency: null,
    network: null,
    crypto_status: null,
    kind: null,
    plan: null,
    source_plan: null,
    access_key_hash: null,
    access_key_plain: null,
    device_id: deviceId === null || deviceId.length === 0 ? null : deviceId,
    created_at: new Date(),
    paid_at: null,
    claimed_at: null,
    provisioned_at: null,
    credit_applied: null,
    dev_mode: null,
  };

  if (provider === 'manual' && !config.allowManualPayments) {
    // Checked AFTER the row is constructed but BEFORE it is inserted
    // (payments.rs:259-263).
    throw forbidden('manual payments disabled (development only)');
  }

  const orders = ordersCollection(db, product === 'secondary');
  // Persist BEFORE calling the provider: if the process dies between provider
  // init and insert, the user is charged at the provider with no order row (the
  // IPN then 404s and credits never provision). The row starts as "creating"
  // and is flipped to "pending" only after init succeeds.
  const inserted: PaymentOrder = { ...order, status: 'creating' };
  await orders.insertOne(orderToSetDocument(inserted));

  const initFailure = await runProviderInit(db, config, inserted, provider, product, pack, {
    payCurrency: optionalString(body, 'pay_currency') ?? config.nowpaymentsDefaultPayCurrency,
  });
  if (initFailure !== null) {
    // Init failed after the row exists — mark it failed so it is never
    // provisioned and webhooks find it (instead of an orphan charge).
    await orders.updateOne(
      idFilter({ _id: inserted._id, status: 'creating' }),
      { $set: { status: 'failed' } },
    );
    throw initFailure;
  }

  // Init succeeded — flip creating → pending with the provider refs.
  const flipped: PaymentOrder = { ...inserted, status: 'pending' };
  // `_id` must not appear in a `$set`: Rust writes the update literal without it.
  const setDocument = withoutId(orderToSetDocument(flipped));
  await orders.updateOne(
    idFilter({ _id: inserted._id, status: 'creating' }),
    { $set: setDocument },
  );

  // The `201` payload is exactly these keys (payments.rs:425-441): there is NO
  // `ok` and NO `dev_mode` in this response, unlike the plan-order engine.
  return jsonCreated({
    order_id: flipped._id,
    package_key: flipped.package_key,
    credits: flipped.credits,
    amount_usd: flipped.amount_usd,
    amount_subunit: flipped.amount_subunit,
    currency: flipped.currency,
    provider: flipped.provider,
    status: flipped.status,
    authorization_url: flipped.authorization_url,
    reference: flipped.provider_ref,
    pay_address: flipped.pay_address,
    pay_amount: flipped.pay_amount,
    pay_currency: flipped.pay_currency,
    network: flipped.network,
    crypto_status: flipped.crypto_status,
  });
};

async function runProviderInit(
  db: Db,
  cfg: Config,
  order: PaymentOrder,
  provider: string,
  product: ProductId,
  pack: { readonly key: string; readonly name: string; readonly price_usd: number },
  crypto: { readonly payCurrency: string },
): Promise<Error | null> {
  try {
    if (provider === 'paystack') {
      const user = await loadOrderUser(db, product, order.user_id);
      const init = await paystackInitialize(cfg, {
        email: user.email,
        amount_subunit: order.amount_subunit,
        currency: order.currency,
        reference: order.provider_ref ?? '',
        order_id: order._id,
        package_key: pack.key,
        platform: productIdOf(product),
      });
      order.authorization_url = init.authorization_url;
      order.provider_access_code = init.access_code;
      order.provider_ref = init.reference;
    } else if (provider === 'nowpayments') {
      const invoice = await nowpaymentsCreateInvoice(
        cfg,
        pack.price_usd,
        order._id,
        `LiveMorph ${pack.name} pack`,
        crypto.payCurrency,
      );
      order.provider_ref = invoice.payment_id;
      order.pay_address = invoice.pay_address;
      order.pay_amount = invoice.pay_amount;
      order.pay_currency = invoice.pay_currency ?? crypto.payCurrency;
      order.network = invoice.network;
      order.crypto_status = invoice.payment_status;
      // NOWPayments orders are force-priced in USD regardless of the request.
      order.currency = 'USD';
      order.amount_subunit = Math.round(pack.price_usd * 100.0);
    } else if (provider === 'flutterwave') {
      const user = await loadOrderUser(db, product, order.user_id);
      const init = await flutterwaveInitialize(cfg, {
        email: user.email,
        amount_subunit: order.amount_subunit,
        currency: order.currency,
        tx_ref: order._id,
        order_id: order._id,
        package_key: pack.key,
        platform: productIdOf(product),
        redirect_url: providerRedirectUrl(cfg),
      });
      order.provider_ref = init.tx_ref ?? order._id;
      order.authorization_url = init.link;
    }
    return null;
  } catch (cause) {
    if (cause instanceof OrderDecodeError) return internal(cause.message);
    if (isAppError(cause)) return cause;
    return internal(String(cause));
  }
}

function isAppError(cause: unknown): cause is AppError {
  return (
    typeof cause === 'object' &&
    cause !== null &&
    'code' in cause &&
    'detail' in cause &&
    typeof (cause as { code: unknown }).code === 'string'
  );
}

/** `PAYSTACK_CALLBACK_URL` if set, else `{PUBLIC_BASE_URL}/api/v1/payments/callback/paystack`. */
function providerRedirectUrl(cfg: Config): string {
  const configured = cfg.paystackCallbackUrl;
  if (configured !== null && configured.length > 0) return configured;
  return `${cfg.publicBaseUrl.replace(/\/+$/, '')}/api/v1/payments/callback/paystack`;
}

async function loadOrderUser(db: Db, product: ProductId, userId: string): Promise<{ email: string }> {
  const usersColl = usersForOrderLocation(db, product === 'secondary');
  const found = await usersColl.findOne(idFilter({ _id: userId }));
  const email = found === null ? null : readString(found, 'email');
  if (email === null) throw notFound('user');
  return { email };
}

// ── `POST /payments/orders/verify` (payments.rs:444-775) ─────────────────────

const verifyOrder: Handler = async (request, app): Promise<HttpResponse> => {
  const { db, config } = app;
  const body = requestBody(request);
  const auth = await authenticatedUser(request, app);
  const requestProduct = productFromRequest(request.headers, request.rawQuery);

  // Rate-limit verify/status/cancel polls per IP — the client polls every 5s.
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'order-verify', 30, 60)) {
    throw rateLimited('too many verify attempts');
  }

  // Resolve ONLY in the request's storage namespace; a primary-first cross-DB
  // hit could otherwise verify/provision the sibling product's colliding order.
  const orderId = optionalString(body, 'order_id');
  let lookup = await findOrderForProduct(db, requestProduct, {
    _id: textOrEmpty(orderId),
    user_id: auth.user_id,
  });
  // Provider-reference fallback is scoped to the same product store.
  const reference = optionalString(body, 'reference');
  if (lookup === null && reference !== null) {
    lookup = await findOrderForProduct(db, requestProduct, {
      provider_ref: reference,
      user_id: auth.user_id,
    });
  }
  if (lookup === null) throw notFound('order');
  const order = lookup.order;
  const storage = storageOf(lookup.isSecondary);
  // Keep the storage/request invariant explicit before any provider call.
  if (storage !== requestProduct) throw notFound('order');

  if (order.status === 'provisioned') {
    // A finalized order can still be missing its post-finalize entitlement
    // writes. Drive the real recovery path before responding.
    const user = await settleAndProvisionIn(db, config, order, storage);
    return jsonOk(successEnvelope(order, user));
  }

  const inFlight = await verifyOrderWithProvider(db, config, order, lookup.isSecondary);
  if (inFlight !== null) {
    // The crypto verify path answers `200` with `in_flight` rather than an error.
    return jsonOk(inFlight.body);
  }

  const user = await settleAndProvisionIn(db, config, order, storage);
  return jsonOk(successEnvelope(order, user));
};

function successEnvelope(order: PaymentOrder, user: SettledUser): Record<string, unknown> {
  return {
    order_id: order._id,
    status: order.status,
    credits: order.credits,
    access_key: order.access_key_plain,
    plan: order.plan,
    balance: settledUserPublicView(user),
  };
}

function settledUserPublicView(user: SettledUser): Record<string, unknown> {
  return {
    id: user._id,
    email: user.email,
    display_name: user.display_name,
    credit_balance: user.credit_balance,
    bonus_balance: user.bonus_balance,
    tier: user.tier,
    product: user.product,
    plan: user.plan,
  };
}

async function verifyOrderWithProvider(
  db: Db,
  cfg: Config,
  order: PaymentOrder,
  isSecondary: boolean,
): Promise<InFlightPayload | null> {
  const orders = ordersCollection(db, isSecondary);
  switch (order.provider) {
    case 'paystack': {
      // Verify ONLY the order's own server-stored provider_ref. A
      // client-supplied reference must never select the upstream transaction —
      // otherwise one paid transaction could provision unlimited orders (the
      // order lookup above is already scoped to the authenticated user, and
      // provider_ref is unique per DB).
      const reference = order.provider_ref;
      if (reference === null || reference.length === 0) throw badRequest('missing reference');
      const data = await paystackVerify(cfg, reference);
      debug(`paystack verify succeeded reference=${data.reference}`);
      if (data.amount !== order.amount_subunit) throw badRequest('amount mismatch');
      if (!eqIgnoreCase(data.currency, order.currency)) throw badRequest('currency mismatch');
      markPaid(order);
      // Guarded write: only flip to "paid" if still pending. The billing settle
      // flow claims paid→provisioning atomically; an unguarded write here would
      // clobber the claim and allow a double-provision race.
      await orders.updateOne(
        idFilter({ _id: order._id, status: { $in: ['pending', 'paid', 'creating', 'cancelled'] } }),
        { $set: { status: 'paid', paid_at: order.paid_at } },
      );
      return null;
    }
    case 'nowpayments':
    case 'crypto': {
      // Same binding rule as Paystack: verify only the order's own
      // server-stored provider_ref (the NOWPayments payment_id).
      const paymentId = order.provider_ref;
      if (paymentId === null || paymentId.length === 0) {
        throw badRequest('missing crypto payment_id');
      }
      const invoice = await nowpaymentsGetStatus(cfg, paymentId);
      if (invoice.payment_id !== paymentId) throw badRequest('payment id mismatch');
      order.crypto_status = invoice.payment_status;
      if (nowpaymentsIsTerminalFailure(invoice.payment_status)) {
        // Only un-settled orders may fail: a concurrent settlement
        // (provisioning/provisioned) must never be clobbered to failed.
        const failed = await orders.updateOne(
          idFilter({ _id: order._id, status: { $in: ['pending', 'creating'] } }),
          { $set: { status: 'failed', crypto_status: invoice.payment_status } },
        );
        if (failed.matchedCount > 0) order.status = 'failed';
        throw badRequest(`crypto payment ${invoice.payment_status}`);
      }
      if (!nowpaymentsIsPaid(invoice.payment_status)) {
        const inFlight = nowpaymentsIsInFlight(invoice.payment_status);
        await orders.updateOne(idFilter({ _id: order._id }), {
          $set: { crypto_status: invoice.payment_status },
        });
        return new InFlightPayload(inFlight, {
          order_id: order._id,
          status: order.status,
          crypto_status: invoice.payment_status,
          pay_address: order.pay_address,
          pay_amount: order.pay_amount,
          pay_currency: order.pay_currency,
          in_flight: inFlight,
        });
      }
      // Amount gate on the client-driven crypto verify path. Compare the
      // actually-paid amount against the quoted pay_amount in the SAME
      // pay_currency; outcome_amount is denominated in outcome_currency
      // (e.g. BTC) and must never be compared to amount_subunit/100 directly.
      const covers = amountCovers(
        order.pay_amount,
        order.pay_currency,
        invoice.actually_paid,
        invoice.outcome_amount,
        invoice.outcome_currency,
      );
      if (!covers) {
        warn(`crypto paid but amount does not cover quote — not provisioning order=${order._id}`);
        return new InFlightPayload(nowpaymentsIsInFlight(invoice.payment_status), {
          order_id: order._id,
          status: order.status,
          crypto_status: invoice.payment_status,
          pay_address: order.pay_address,
          pay_amount: order.pay_amount,
          pay_currency: order.pay_currency,
          in_flight: nowpaymentsIsInFlight(invoice.payment_status),
        });
      }
      markPaid(order);
      await orders.updateOne(
        idFilter({ _id: order._id, status: { $in: ['pending', 'paid', 'creating', 'cancelled'] } }),
        {
          $set: {
            status: 'paid',
            paid_at: order.paid_at,
            crypto_status: invoice.payment_status,
          },
        },
      );
      return null;
    }
    case 'flutterwave': {
      const txRef = order.provider_ref;
      if (txRef === null || txRef.length === 0) throw badRequest('missing tx_ref');
      const data = await flutterwaveVerify(cfg, txRef);
      debug(`flutterwave verify succeeded tx_ref=${txRef}`);
      if (!flutterwaveAmountMatches(order.amount_subunit, data.amount)) {
        throw badRequest('amount mismatch');
      }
      if (data.currency === null || !eqIgnoreCase(data.currency, order.currency)) {
        throw badRequest('currency mismatch');
      }
      markPaid(order);
      await orders.updateOne(
        idFilter({ _id: order._id, status: { $in: ['pending', 'paid', 'creating', 'cancelled'] } }),
        { $set: { status: 'paid', paid_at: order.paid_at } },
      );
      return null;
    }
    case 'manual': {
      if (!cfg.allowManualPayments) throw forbidden('manual payments disabled');
      markPaid(order);
      await orders.updateOne(
        idFilter({ _id: order._id, status: { $in: ['pending', 'paid', 'creating', 'cancelled'] } }),
        { $set: { status: 'paid', paid_at: order.paid_at } },
      );
      return null;
    }
    default:
      throw badRequest(`unsupported provider: ${order.provider}`);
  }
}

function markPaid(order: PaymentOrder): void {
  order.status = 'paid';
  order.paid_at = new Date();
}

/**
 * The crypto verify path returns a 200 `in_flight` envelope instead of throwing
 * (`payments.rs:625-633`, `:649-657`), so the "not an error" case travels as a
 * value rather than through the error channel.
 */
class InFlightPayload {
  constructor(readonly inFlight: boolean, readonly body: Record<string, unknown>) {}
}

// ── `GET /payments/orders/{id}` (payments.rs:792-987) ────────────────────────

const orderStatus: Handler = async (request, app): Promise<HttpResponse> => {
  const { db, config } = app;
  const auth = await authenticatedUser(request, app);
  const requestProduct = productFromRequest(request.headers, request.rawQuery);

  // Rate-limit status polls: a pending crypto order triggers an upstream
  // provider status call on every poll, so cap to protect the merchant quota.
  const ip = requestClientIp(request);
  const key = `${auth.user_id}:${ip}`;
  if (!checkRateLimit(key, 'order-status', 20, 60) || !checkRateLimit(ip, 'order-status-ip', 40, 60)) {
    throw rateLimited('too many status polls');
  }

  // Resolve by id/reference ONLY in the request product's store. Legacy
  // order.product values remain informational; database location is the
  // authority and shared user/order ids cannot select the sibling product.
  const orderKey = request.params['id'] ?? '';
  let lookup = await findOrderForProduct(db, requestProduct, {
    _id: orderKey,
    user_id: auth.user_id,
  });
  lookup ??= await findOrderForProduct(db, requestProduct, {
    provider_ref: orderKey,
    user_id: auth.user_id,
  });
  if (lookup === null) throw notFound('order');
  const order = lookup.order;
  const storage = storageOf(lookup.isSecondary);
  if (storage !== requestProduct) throw notFound('order');

  // Live-refresh crypto status while pending.
  if (
    order.status === 'pending' &&
    (order.provider === 'nowpayments' || order.provider === 'crypto') &&
    order.provider_ref !== null
  ) {
    const invoice = await nowpaymentsGetStatusSilently(config, order.provider_ref);
    if (invoice !== null) {
      order.crypto_status = invoice.payment_status;
      if (nowpaymentsIsPaid(invoice.payment_status)) {
        const covers = amountCovers(
          order.pay_amount,
          order.pay_currency,
          invoice.actually_paid,
          invoice.outcome_amount,
          invoice.outcome_currency,
        );
        if (!covers) {
          warn(`crypto paid but amount does not cover quote — not provisioning order=${order._id}`);
          return jsonOk({
            order_id: order._id,
            status: order.status,
            crypto_status: invoice.payment_status,
            in_flight: true,
          });
        }
        markPaid(order);
        // Guarded write: only flip pending→paid; never clobber a settled claim
        // (same double-provision class as verify).
        await ignoreFailure(
          ordersCollection(db, lookup.isSecondary).updateOne(
            idFilter({ _id: order._id, status: { $in: ['pending', 'paid', 'creating', 'cancelled'] } }),
            {
              $set: {
                status: 'paid',
                paid_at: order.paid_at,
                crypto_status: invoice.payment_status,
              },
            },
          ),
        );
        // Auto-provision when the poll sees `finished`.
        try {
          const user = await settleAndProvisionIn(db, config, order, storage);
          return jsonOk({
            order_id: order._id,
            status: order.status,
            credits: order.credits,
            crypto_status: order.crypto_status,
            pay_address: order.pay_address,
            pay_amount: order.pay_amount,
            pay_currency: order.pay_currency,
            network: order.network,
            balance: settledUserPublicView(user),
            provisioned: true,
          });
        } catch {
          // A reconcile failure must not fail the poll; the sweeper recovers.
        }
      } else {
        await ignoreFailure(
          ordersCollection(db, lookup.isSecondary).updateOne(idFilter({ _id: order._id }), {
            $set: { crypto_status: invoice.payment_status },
          }),
        );
      }
    }
  }

  // A provisioned status can still precede entitlement writes on standalone
  // MongoDB. GET status is a legitimate recovery fast path for every Secondary
  // entitlement kind, not just activation.
  if (order.status === 'provisioned') {
    const user = await settleAndProvisionIn(db, config, order, storage);
    return jsonOk({
      order_id: order._id,
      status: order.status,
      provider: order.provider,
      credits: order.credits,
      crypto_status: order.crypto_status,
      pay_address: order.pay_address,
      pay_amount: order.pay_amount,
      pay_currency: order.pay_currency,
      network: order.network,
      authorization_url: order.authorization_url,
      reference: order.provider_ref,
      access_key: order.access_key_plain,
      plan: order.plan,
      balance: settledUserPublicView(user),
      provisioned: true,
    });
  }

  // NOTE (parity, not a bug to fix): the identical `provisioned` test at
  // payments.rs:962-970 is unreachable — the branch above already returned for
  // every `provisioned` order — so `provisioned` is always false and `balance`
  // always null in the final envelope (PARITY-SPEC §13 trap 2).
  return jsonOk({
    order_id: order._id,
    status: order.status,
    provider: order.provider,
    credits: order.credits,
    crypto_status: order.crypto_status,
    pay_address: order.pay_address,
    pay_amount: order.pay_amount,
    pay_currency: order.pay_currency,
    network: order.network,
    authorization_url: order.authorization_url,
    reference: order.provider_ref,
    balance: null,
    provisioned: false,
  });
};

async function nowpaymentsGetStatusSilently(
  config: Config,
  paymentId: string,
): Promise<Awaited<ReturnType<typeof nowpaymentsGetStatus>> | null> {
  try {
    return await nowpaymentsGetStatus(config, paymentId);
  } catch {
    return null;
  }
}

// ── `GET /payments/callback/paystack` (payments.rs:62-77, 991-1080) ───────────

const paystackCallback: Handler = async (request, app): Promise<HttpResponse> => {
  // Unauthenticated GET that runs a cross-DB Mongo lookup on the
  // attacker-controlled `reference` — rate-limit per IP before that work.
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'paystack-callback', 120, 60)) {
    // A bare 429 with NO body and NO AppError envelope (payments.rs:73): a
    // client that always parses JSON breaks here, and that is the contract.
    return emptyOk(429);
  }
  return paystackBrowserCallback(app.db, request);
};

async function paystackBrowserCallback(db: Db, request: HandlerRequest): Promise<HttpResponse> {
  const query = parseQuery(request.rawQuery);
  const reference = query['reference'] ?? query['trxref'] ?? '';

  // Product detection: prefer the order's stored `product` (robust for plan
  // orders whose bare-UUID reference carries no prefix), falling back to the
  // `p2_`/`lm_` reference prefix for token-pack orders.
  let productOpt: ProductId | null = null;
  let orderIdOpt: string | null = null;
  if (reference.length > 0) {
    const lookup = await findOrderAnyDb(db, { provider_ref: reference });
    if (lookup !== null) {
      orderIdOpt = lookup.order._id;
      productOpt = lookup.isSecondary ? 'secondary' : parseProductOrPrimary(lookup.order.product);
    }
  }
  const product = productOpt ?? (reference.startsWith('p2_') ? 'secondary' : 'livemorph');
  const scheme = product === 'secondary' ? 'secondary' : 'livemorph';
  const brandName = product === 'secondary' ? 'Secondary' : 'LiveMorph';

  const deep = reference.length === 0
    ? `${scheme}://payments/return`
    : (() => {
        // Echo the order id alongside the reference: the desktop client reads
        // `order_id` and verifies the payment immediately on return instead of
        // waiting for the checkout banner's poll.
        let encoded = '';
        for (const byte of Buffer.from(reference, 'utf8')) {
          if (
            (byte >= 0x41 && byte <= 0x5a) ||
            (byte >= 0x61 && byte <= 0x7a) ||
            (byte >= 0x30 && byte <= 0x39) ||
            byte === 0x2d ||
            byte === 0x5f ||
            byte === 0x2e ||
            byte === 0x7e
          ) {
            encoded += String.fromCharCode(byte);
          } else {
            encoded += `%${byte.toString(16).toUpperCase().padStart(2, '0')}`;
          }
        }
        return orderIdOpt === null
          ? `${scheme}://payments/return?reference=${encoded}`
          : `${scheme}://payments/return?reference=${encoded}&order_id=${orderIdOpt}`;
      })();

  const refEscaped = escapeRefHtml(reference);
  const deepEscaped = escapeLinkHtml(deep);
  const refBlock = reference.length === 0 ? '' : `<p>Reference: <code>${refEscaped}</code></p>`;
  const html = `<!DOCTYPE html>
<html lang="en"><head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width, initial-scale=1"/>
<title>${brandName} — Payment</title>
<style>
body{margin:0;font-family:system-ui,-apple-system,sans-serif;background:#0b0b0f;color:#eee;
display:flex;min-height:100vh;align-items:center;justify-content:center}
.card{max-width:420px;padding:28px;border-radius:14px;border:1px solid #333;background:#14141a}
h1{font-size:1.25rem;margin:0 0 8px}
p{color:#aaa;line-height:1.5;font-size:.95rem}
a{color:#8b5cf6}
code{font-size:.8rem;word-break:break-all;color:#ccc}
</style></head><body><div class="card">
<h1>Payment complete</h1>
<p>You can return to <strong>${brandName}</strong>. Credits appear after the app confirms the payment (usually a few seconds).</p>
<p><a href="${deepEscaped}">Open ${brandName}</a></p>
${refBlock}
<script>try{location.href=${rustDebugString(deep)};}catch(e){}</script>
</div></body></html>`;
  return htmlOk(html);
}

/**
 * `let _ = ...await` at payments.rs:874, :915, :922 — a best-effort status write
 * whose failure must not fail the poll (the next tick retries it).
 */
async function ignoreFailure(operation: Promise<unknown>): Promise<void> {
  try {
    await operation;
  } catch {
    // Intentionally ignored, exactly like the Rust discard.
  }
}

function parseProductOrPrimary(value: string): ProductId {
  return value === 'secondary' ? 'secondary' : 'livemorph';
}

/**
 * The two HTML escapers at payments.rs:1042-1047.
 *
 * The reference gets all four entities; the deep link only `&` and `"`
 * because `<`/`>` never reach it (the reference is percent-encoded first and
 * the order id is a UUID). Reproduce the asymmetry rather than unifying it.
 */
function escapeRefHtml(value: string): string {
  return value
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/\"/g, '&quot;');
}

function escapeLinkHtml(value: string): string {
  return value.replace(/&/g, '&amp;').replace(/\"/g, '&quot;');
}

/**
 * Rust's `format!("{deep:?}")` — the JS string literal in the redirect script.
 *
 * `{:?}` on a `String` wraps it in double quotes and escapes the backslash, the
 * quote, and the C0 controls; everything else is emitted verbatim.
 */
function rustDebugString(value: string): string {
  let out = '"';
  for (const char of value) {
    const code = char.codePointAt(0) ?? 0;
    if (char === '"') out += '\\"';
    else if (char === '\\') out += '\\\\';
    else if (char === '\n') out += '\\n';
    else if (char === '\r') out += '\\r';
    else if (char === '\t') out += '\\t';
    else if (code < 0x20 || code === 0x7f) out += `\\u{${code.toString(16)}}`;
    else out += char;
  }
  return `${out}"`;
}

function parseQuery(rawQuery: string): Record<string, string> {
  const out: Record<string, string> = {};
  for (const pair of rawQuery.split('&')) {
    const eq = pair.indexOf('=');
    const key = eq === -1 ? pair : pair.slice(0, eq);
    const value = eq === -1 ? '' : pair.slice(eq + 1);
    out[decodeQueryComponent(key)] = decodeQueryComponent(value);
  }
  return out;
}

function decodeQueryComponent(value: string): string {
  try {
    return decodeURIComponent(value.replace(/\+/g, ' '));
  } catch {
    return value;
  }
}

export {};

// ── `POST /payments/webhook/paystack` (payments.rs:1085-1230) ────────────────

const webhookPaystack: Handler = async (request, app): Promise<HttpResponse> => {
  const { db, config } = app;

  // Per-IP rate limit on the unauthenticated endpoint: signature-checked below,
  // but the HMAC still costs CPU and the handler does Mongo reads.
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'webhook-paystack', 120, 60)) {
    throw rateLimited('too many webhook calls');
  }

  // Verify HMAC-SHA512 of the RAW body using the secret (Paystack standard).
  // Secret preference: PAYSTACK_WEBHOOK_SECRET (if non-empty) else
  // PAYSTACK_SECRET_KEY (if non-empty).
  const secret = nonEmpty(config.paystackWebhookSecret)
    ? config.paystackWebhookSecret
    : nonEmpty(config.paystackSecretKey)
      ? config.paystackSecretKey
      : null;
  if (secret === null) {
    // Fail closed: unsigned webhooks are never accepted, even in development.
    throw internal('webhook secret not configured');
  }
  const rawBody = rawWebhookBody(request);
  const signature = request.headers.get('x-paystack-signature') ?? '';
  if (!verifyPaystackWebhook(secret, rawBody, signature)) {
    throw forbidden('invalid paystack signature');
  }

  const payload = parseJsonObject(rawWebhookText(rawBody));
  const event = stringAt(payload, 'event');
  if (event !== 'charge.success') {
    return jsonOk({ ok: true, ignored: true });
  }
  const reference = stringAtPath(payload, ['data', 'reference']);
  if (reference === null) throw badRequest('no reference');

  // Find the order FIRST so a dev_mode row can skip the upstream re-verify (its
  // fake reference has no real upstream transaction). The HMAC above already
  // authenticated the sender, so for dev rows the order row is authoritative on
  // amount/currency.
  const lookup = await findOrderAnyDb(db, { provider_ref: reference });
  if (lookup === null) throw notFound('order');
  let order = lookup.order;
  const storage = storageOf(lookup.isSecondary);

  if (order.status === 'provisioned') {
    await settleAndProvisionIn(db, config, order, storage);
    return jsonOk({ ok: true, already: true, recovered: true });
  }

  // Re-verify with Paystack and enforce amount + currency against the order —
  // a charge.success for the wrong amount must never provision full credits.
  // Skipped only for dev_mode rows OUTSIDE production (no upstream txn exists).
  const devRow = (order.dev_mode ?? false) && !isProduction(config);
  if (!devRow) {
    let verified;
    try {
      verified = await paystackVerify(config, reference);
    } catch (cause) {
      error(`paystack webhook re-verify failed error=${String(cause)}`);
      throw cause;
    }
    if (verified.status !== 'success') {
      throw badRequest('payment not successful upstream');
    }
    // Amount/currency must match the order exactly (amount is in subunits).
    // Currency compare is case-insensitive so a lowercase PAYSTACK_CURRENCY
    // config cannot silently 400 every webhook while the verify path passes.
    if (verified.amount !== order.amount_subunit || !eqIgnoreCase(verified.currency, order.currency)) {
      error(
        `paystack webhook amount/currency mismatch order=${order._id} reference=${reference} ` +
          `expected=${order.amount_subunit} got=${verified.amount} ` +
          `expected_cur=${order.currency} got_cur=${verified.currency}`,
      );
      throw badRequest('webhook amount/currency does not match order');
    }
  } else {
    warn(`dev_mode order — skipping upstream re-verify (non-production) order=${order._id}`);
  }

  // CAS: only transition from pending/paid → paid, prevents duplicate provisioning.
  const claimed = await ordersCollection(db, lookup.isSecondary)
    .updateOne(
      idFilter({ _id: order._id, status: { $in: ['pending', 'paid', 'creating', 'cancelled'] } }),
      { $set: { status: 'paid', paid_at: new Date() } },
    )
    .catch(() => null);
  const claimedMatched = claimed !== null && claimed.matchedCount > 0;
  if (!claimedMatched) {
    // Recover stuck paid/provisioning rows on retries instead of acking
    // blindly — the settle claim is stale-reclaimable and exactly-once.
    const latest = await findOrderAnyDb(db, { _id: order._id });
    if (latest !== null) {
      if (latest.order.status === 'provisioned') {
        await settleAndProvisionIn(db, config, latest.order, storageOf(latest.isSecondary));
        return jsonOk({ ok: true, already: true, recovered: true });
      }
      if (latest.order.status === 'paid' || latest.order.status === 'provisioning') {
        await settleAndProvisionIn(db, config, latest.order, storageOf(latest.isSecondary));
        return jsonOk({ ok: true, recovered: true });
      }
    }
    return jsonOk({ ok: true, already: true });
  }

  // Sync the in-memory order to the claimed state so the provisioning step
  // (which requires status == "paid") succeeds on the first webhook delivery.
  order = { ...order, status: 'paid', paid_at: new Date() };
  await settleAndProvisionIn(db, config, order, storage);
  return jsonOk({ ok: true, provisioned: true });
};

// ── `POST /payments/webhook/nowpayments` (payments.rs:2141-2321) ─────────────

const webhookNowpayments: Handler = async (request, app): Promise<HttpResponse> => {
  const { db, config } = app;

  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'webhook-nowpayments', 120, 60)) {
    throw rateLimited('too many webhook calls');
  }

  // IPN HMAC (x-nowpayments-sig) when the secret is configured; required in
  // production and REJECTED outright when it is not (the opposite default from
  // the Paystack webhook, whose missing secret also fails closed but through a
  // different code path).
  const secret = nonEmpty(config.nowpaymentsIpnSecret) ? config.nowpaymentsIpnSecret : null;
  if (secret === null) {
    throw forbidden('NOWPayments IPN secret not configured');
  }
  const rawBody = rawWebhookBody(request);
  const signature = request.headers.get('x-nowpayments-sig') ?? '';
  if (!verifyIpnWebhook(secret, rawBody, signature)) {
    throw forbidden('invalid nowpayments signature');
  }

  const parsed = parseJsonRaw(rawBody);
  if (parsed === null) throw badRequest('invalid json body');
  // `payment_id` accepts a string or a number and is stringified; a JSON number
  // is emitted as its source literal so a zero-padded id cannot sneak through.
  // `match v { String(s) => s.clone(), Number(n) => n.to_string(), _ => "" }`.
  // A JSON number is emitted as its source literal (payments.rs:2179-2186).
  const paymentId = rawFieldString(parsed, 'payment_id') ?? rawFieldNumberText(parsed, 'payment_id') ?? '';
  const paymentStatus = rawFieldString(parsed, 'payment_status') ?? '';
  const orderId = rawFieldString(parsed, 'order_id') ?? '';

  if (paymentId.length === 0 && orderId.length === 0) {
    throw badRequest('missing payment_id/order_id');
  }
  if (!nowpaymentsIsPaid(paymentStatus)) {
    return jsonOk({ ok: true, ignored: true, status: paymentStatus });
  }

  const filter = orderId.length > 0 ? { _id: orderId } : { provider_ref: paymentId };
  const lookup = await findOrderAnyDb(db, filter);
  if (lookup === null) throw notFound('order');
  let order = lookup.order;
  const storage = storageOf(lookup.isSecondary);

  // The signed IPN must be bound to THIS order's stored payment: provider,
  // payment id, and an upstream re-fetch must all agree. A validly signed but
  // inconsistent IPN is rejected instead of provisioning from body data.
  if (order.provider !== 'nowpayments') {
    throw badRequest('order is not a nowpayments order');
  }
  const providerRef = order.provider_ref;
  if (providerRef === null || providerRef.length === 0) {
    throw badRequest('order has no stored payment id');
  }
  if (paymentId.length > 0 && paymentId !== providerRef) {
    throw badRequest("IPN payment_id does not match the order's stored payment");
  }
  if (order.status === 'provisioned') {
    await settleAndProvisionIn(db, config, order, storage);
    return jsonOk({ ok: true, already: true, recovered: true });
  }

  // Upstream re-verification: never provision from the signed body alone.
  const invoice = await nowpaymentsGetStatus(config, providerRef);
  if (!nowpaymentsIsPaid(invoice.payment_status)) {
    throw badRequest('payment is not settled upstream');
  }
  // Amount check: the actually-paid amount must cover the quoted pay_amount,
  // both in the SAME pay_currency. outcome_amount is in outcome_currency
  // (e.g. BTC) and must NOT be compared to the USD price (amount_subunit/100).
  // Fails closed when neither actually_paid nor a same-currency outcome exists.
  const covers = amountCovers(
    order.pay_amount,
    order.pay_currency,
    invoice.actually_paid,
    invoice.outcome_amount,
    invoice.outcome_currency,
  );
  if (!covers) {
    error(`nowpayments IPN underpayment — amount does not cover quote order=${order._id} payment_id=${paymentId}`);
    throw badRequest('IPN amount does not cover the order');
  }

  const claimed = await ordersCollection(db, lookup.isSecondary)
    .updateOne(
      idFilter({ _id: order._id, status: { $in: ['pending', 'paid', 'creating', 'cancelled'] } }),
      { $set: { status: 'paid', paid_at: new Date(), crypto_status: paymentStatus } },
    )
    .catch(() => null);
  const claimedMatched = claimed !== null && claimed.matchedCount > 0;
  if (!claimedMatched) {
    // A retry that finds a stuck paid/provisioning row must DRIVE recovery (the
    // settle claim is stale-reclaimable), not blindly ack success.
    const latest = await findOrderAnyDb(db, { _id: order._id });
    if (latest !== null) {
      if (latest.order.status === 'provisioned') {
        await settleAndProvisionIn(db, config, latest.order, storageOf(latest.isSecondary));
        return jsonOk({ ok: true, already: true, recovered: true });
      }
      if (latest.order.status === 'paid' || latest.order.status === 'provisioning') {
        await settleAndProvisionIn(db, config, latest.order, storageOf(latest.isSecondary));
        return jsonOk({ ok: true, recovered: true });
      }
    }
    return jsonOk({ ok: true, already: true });
  }

  order = { ...order, status: 'paid', paid_at: new Date() };
  const user = await settleAndProvisionIn(db, config, order, storage);
  return jsonOk({ ok: true, order_id: order._id, status: order.status, user_id: user._id });
};

/**
 * The raw request bytes.
 *
 * The two webhook routes are declared `parseBody: 'raw'` (see `paymentsRoutes`
 * below). `src/lib/http.ts`'s content-type parser stores the exact bytes and
 * `requestFromFastify` exposes them as `rawBody` while setting `body` to null,
 * so a handler cannot accidentally MAC a re-serialised form. If that wiring is
 * ever removed the handler refuses rather than guessing at a MAC.
 */
function rawWebhookBody(request: HandlerRequest): Uint8Array {
  // `request.rawBody` is set by `app.ts`'s application/json content-type parser
  // and exposed by `requestFromFastify`, which deliberately sets `body` to null
  // for a raw route. The bytes are the ones the provider signed.
  const raw = request.rawBody;
  if (raw !== null) return raw;
  // A parsed body is never a valid MAC input — `{"a":1}` and `{"a":1.0}` are the
  // same JSON document and different bytes. Refuse rather than guess.
  throw internal("webhook raw body unavailable: mount the webhook routes with parseBody 'raw'");
}

function rawWebhookText(body: Uint8Array): string {
  return Buffer.from(body).toString('utf8');
}

function parseJsonObject(text: string): Record<string, unknown> {
  let parsed: unknown;
  try {
    parsed = JSON.parse(text) as unknown;
  } catch {
    throw badRequest('invalid json body');
  }
  if (!isRecord(parsed)) throw badRequest('invalid json body');
  return parsed;
}

function stringAt(payload: Record<string, unknown>, field: string): string {
  const value: unknown = payload[field];
  return typeof value === 'string' ? value : '';
}

function stringAtPath(payload: Record<string, unknown>, path: readonly string[]): string | null {
  let cursor: unknown = payload;
  for (const segment of path) {
    if (!isRecord(cursor)) return null;
    cursor = cursor[segment];
  }
  return typeof cursor === 'string' ? cursor : null;
}

// ── `POST /payments/orders/cancel` (payments.rs:1274-1330) ───────────────────

const cancelOrder: Handler = async (request, app): Promise<HttpResponse> => {
  const { db } = app;
  const body = requestBody(request);
  const auth = await authenticatedUser(request, app);
  const requestProduct = productFromRequest(request.headers, request.rawQuery);

  // POST /payments/orders/cancel has NO rate limit of its own (PARITY-SPEC §11).
  const orderId = optionalString(body, 'order_id');
  const lookup = await findOrderForProduct(db, requestProduct, {
    _id: textOrEmpty(orderId),
    user_id: auth.user_id,
  });
  if (lookup === null) throw notFound('order');
  const order = lookup.order;
  if (storageOf(lookup.isSecondary) !== requestProduct) throw notFound('order');

  if (order.status !== 'pending') {
    throw badRequest('only pending orders can be cancelled');
  }

  // CAS: only cancel if still pending/creating — a webhook that claimed
  // pending→paid concurrently must win. NEVER match "paid" here, or a
  // concurrently-captured payment would be clobbered to "cancelled" and
  // stranded (paid but never provisioned, no auto-refund).
  const result = await ordersCollection(db, lookup.isSecondary).updateOne(
    idFilter({ _id: order._id, status: { $in: ['pending', 'creating'] } }),
    { $set: { status: 'cancelled' } },
  );
  if (result.matchedCount === 0) {
    throw conflict('order already settled — cannot cancel');
  }

  return jsonOk({ order_id: order._id, status: 'cancelled' });
};

// ── `POST /payments/orders/refund` (payments.rs:1817-2138) ───────────────────

const refundOrder: Handler = async (request, app): Promise<HttpResponse> => {
  const { db, config } = app;
  const body = requestBody(request);

  // Refunds are privileged operations in EVERY environment. The development
  // self-top-up flag is intentionally irrelevant, but the admin secret and
  // normal user authentication remain mandatory.
  //
  // The order is Rust's (payments.rs:1827-1840): rate limit, then the admin
  // secret, THEN `require_user` — so an anonymous flood is told 403/429, not 401.
  const ip = requestClientIp(request);
  if (!checkRateLimit(ip, 'order-refund', 5, 60)) {
    throw rateLimited('too many refund attempts');
  }
  const expected = config.adminSecret ?? '';
  const provided = optionalString(body, 'admin_secret') ?? '';
  // Constant-time, and an EMPTY expected secret is refused outright.
  if (expected.length === 0 || !constantTimeEqual(expected, provided)) {
    throw forbidden('admin secret required');
  }

  // `let _auth = require_user(&req)?;` — the caller must still be authenticated.
  await authenticatedUser(request, app);

  const storage = productFromRequest(request.headers, request.rawQuery);
  const isSecondary = storage === 'secondary';
  const orderId = optionalString(body, 'order_id');
  // Admin operations target the stored order and its owner, not whichever admin
  // account presented the request. Restrict lookup to the request's product DB
  // so colliding ids cannot cross the product boundary.
  const lookup = await findOrderForProduct(db, storage, { _id: textOrEmpty(orderId) });
  if (lookup?.isSecondary !== isSecondary) throw notFound('order');
  const order = lookup.order;
  const reason = optionalString(body, 'reason');

  const usersCollection = usersForOrderLocation(db, isSecondary);
  const ordersRaw = ordersForStore(db, isSecondary);

  if (!Number.isFinite(order.credits) || order.credits < 0.0) {
    throw internal('refund rejected: order credits must be finite and non-negative');
  }

  // THE BRANCH SPLIT — the single most important thing to get right.
  const creditFree =
    order.status === 'refund_required' ||
    (order.status === 'refund_pending' || order.status === 'refunded'
      ? creditFreeFromRawOrder(order, await ordersRaw.findOne(idFilter({ _id: order._id })))
      : false);
  if (creditFree) {
    const responseOrderId = order._id;
    const outcome = await executeCreditFreeRefund(db, config, storage, order);
    if (outcome.kind === 'pending') {
      return jsonOk(
        {
          order_id: responseOrderId,
          status: 'refund_pending',
          provider_status: outcome.providerStatus,
          revoked_credits: 0.0,
          balance: null,
        },
        202,
      );
    }
    return jsonOk({
      order_id: responseOrderId,
      status: 'refunded',
      already: outcome.already,
      revoked_credits: 0.0,
      balance: null,
    });
  }

  const targetUserDocument = await usersCollection.findOne(idFilter({ _id: order.user_id }));
  if (targetUserDocument === null) throw notFound('refund target user');
  const operation = orderOperationKey(storage, order._id);

  if (order.status === 'refunded') {
    // Already-refunded fast path: re-write the audit row from the existing
    // receipt, re-run wallet reversal, read `revoked_credits` back off the order.
    const receipt = findRefundReceipt(targetUserDocument, operation);
    if (receipt !== null) {
      await writeRefundAudit(db, storage, order, receipt, reason);
    }
    await reverseWalletForRefundIn(db, config, order, storage);
    const rawOrder = await ordersRaw.findOne(idFilter({ _id: order._id }));
    const revoked = rawOrder === null ? 0.0 : readNumber(rawOrder, 'revoked_credits') ?? 0.0;
    return jsonOk({
      order_id: order._id,
      status: 'refunded',
      already: true,
      revoked_credits: revoked,
      balance: publicViewOf(targetUserDocument),
    });
  }

  let providerConfirmed = false;
  let working = order;
  switch (order.status) {
    case 'provisioned': {
      const claim = await ordersCollection(db, isSecondary).updateOne(
        idFilter({ _id: order._id, status: 'provisioned' }),
        { $set: { status: 'refunding', refund_started_at: new Date() } },
      );
      if (claim.matchedCount === 0) throw conflict('order refund state changed; retry');
      working = { ...order, status: 'refunding' };
      break;
    }
    case 'refund_pending': {
      const rawOrder = await ordersRaw.findOne(idFilter({ _id: order._id }));
      const stored = rawOrder === null ? null : readString(rawOrder, 'provider_refund_status');
      providerConfirmed = classifyProviderRefund(stored);
      break;
    }
    case 'refunding':
    case 'refund_review':
      throw conflict('refund submission may already be in flight; reconcile the provider before retrying');
    default:
      throw badRequest('only provisioned orders can be refunded');
  }

  if (!providerConfirmed) {
    if (working.status === 'refunding') {
      await ordersRaw.updateOne(
        idFilter({ _id: order._id, status: 'refunding' }),
        { $set: { provider_refund_started_at: new Date() } },
      );
    }
    const initialSubmission = working.status === 'refunding';
    const outcome = initialSubmission
      ? await requestProviderRefund(config, working)
      : await pollProviderRefund(config, working);
    if (!isOutcome(outcome)) {
      if (initialSubmission && outcome.kind === 'rejected') {
        // A definitive rejection before any accepted refund lets the admin
        // correct the issue and retry. Pending/unknown submissions are never
        // reset this way.
        await ordersCollection(db, isSecondary).updateOne(
          idFilter({ _id: order._id, status: 'refunding' }),
          {
            $set: {
              status: 'provisioned',
              provider_refund_status: 'rejected',
              refund_error: outcome.error.message,
            },
          },
        );
        working = { ...working, status: 'provisioned' };
      } else if (outcome.kind === 'uncertain') {
        await ordersCollection(db, isSecondary).updateOne(
          idFilter({ _id: order._id }),
          {
            $set: {
              status: initialSubmission ? 'refund_review' : 'refund_pending',
              provider_refund_status: 'unknown',
              refund_error: outcome.error.message,
            },
          },
        );
      }
      throw outcome.error;
    }
    if (outcome.kind === 'pending') {
      await ordersCollection(db, isSecondary).updateOne(
        idFilter({ _id: order._id }),
        {
          $set: {
            status: 'refund_pending',
            provider_refund_status: outcome.providerStatus,
          },
        },
      );
      return jsonOk(
        {
          order_id: order._id,
          status: 'refund_pending',
          provider_status: outcome.providerStatus,
          revoked_credits: 0.0,
        },
        202,
      );
    }
    const persisted = await ordersCollection(db, isSecondary).updateOne(
      idFilter({ _id: order._id, status: { $in: ['refunding', 'refund_pending'] } }),
      {
        $set: {
          status: 'refund_pending',
          provider_refund_status: outcome.providerStatus,
          provider_refunded_at: new Date(),
        },
      },
    );
    if (persisted.matchedCount === 0) {
      throw conflict('provider confirmed the refund but local state changed; reconcile before retrying');
    }
    working = { ...working, status: 'refund_pending' };
  }

  // The user debit, exact bonus/credit split, and idempotency receipt commit
  // atomically. A crash after provider success or after this write resumes from
  // the receipt without another provider call or user debit.
  const updated = await usersCollection.findOneAndUpdate(
    idFilter({ _id: order.user_id, refunded_payment_orders: { $ne: operation } }),
    refundDebitPipeline(order, operation),
    { returnDocument: 'after' },
  );
  const userDocument = await usersCollection.findOne(idFilter({ _id: order.user_id }));
  if (userDocument === null) throw notFound('refund target user');
  const receipt = findRefundReceipt(userDocument, operation);
  if (receipt === null) {
    if (updated === null) {
      throw conflict('refund debit marker exists without a receipt; manual reconciliation required');
    }
    throw internal('committed refund debit has no receipt');
  }
  await writeRefundAudit(db, storage, order, receipt, reason);

  if (isSecondary) {
    // Failure is retryable: the provider confirmation and exact debit receipt
    // are already durable, so the next request only resumes the
    // entitlement/finalization steps.
    await revokeSecondaryEntitlementForRefund(db, order);
  }
  const revoked = readNumber(receipt, 'revoked_credits') ?? 0.0;
  const finalized = await ordersCollection(db, isSecondary).updateOne(
    idFilter({ _id: order._id, status: 'refund_pending' }),
    {
      $set: {
        status: 'refunded',
        refunded_at: new Date(),
        revoked_credits: revoked,
        entitlement_revoked: isSecondary,
      },
    },
  );
  if (finalized.matchedCount === 0) {
    throw conflict('refund finalization lost the local state claim; retry to resume without debiting again');
  }

  // Reverse wallet economics; failure is logged only — the sweeper and the
  // idempotent refunded fast-path both retry this.
  try {
    await reverseWalletForRefundIn(db, config, { ...order, status: 'refunded' }, storage);
  } catch (cause) {
    error(`wallet economics reversal is pending recovery order=${order._id} error=${String(cause)}`);
  }

  // Balances come from the RECEIPT, not from a re-read (payments.rs:2130-2131).
  const responseUserDocument = (await usersCollection.findOne(idFilter({ _id: order.user_id }))) ?? targetUserDocument;
  return jsonOk({
    order_id: order._id,
    status: 'refunded',
    revoked_credits: revoked,
    balance: publicViewWith(receipt, responseUserDocument),
  });
}

/**
 * The raw-order half of the credit-free predicate (payments.rs:1877-1891).
 *
 * Rust compares `get_bool(field).ok() == Some(false)`, which means the field is
 * PRESENT and holds `false` — a missing field is `None`, not `Some(false)`, so
 * it does not qualify. `refund_revoke_credits` therefore defaults to `true`
 * (fail closed) exactly like the Rust `Option<bool>`.
 */
function creditFreeFromRawOrder(order: PaymentOrder, raw: Document | null): boolean {
  if (raw === null) return false;
  const revokeFlagged =
    hasField(raw, 'refund_revoke_credits') && !readBool(raw, 'refund_revoke_credits', false);
  const creditNotApplied =
    order.status === 'refunded' &&
    hasField(raw, 'credit_applied') &&
    !readBool(raw, 'credit_applied', false);
  return revokeFlagged || creditNotApplied;
}

function classifyProviderRefund(status: string | null): boolean {
  return classifyProviderRefundStatus(status) === 'confirmed';
}

function isOutcome(
  value: ProviderRefundOutcome | ProviderRefundError,
): value is ProviderRefundOutcome {
  return value.kind === 'confirmed' || value.kind === 'pending';
}

function publicViewOf(document: Document): Record<string, unknown> {
  return {
    id: readString(document, '_id') ?? '',
    email: readString(document, 'email') ?? '',
    display_name: readString(document, 'display_name') ?? '',
    credit_balance: readNumber(document, 'credit_balance') ?? 0,
    bonus_balance: readNumber(document, 'bonus_balance') ?? 0,
    tier: readString(document, 'tier') ?? '',
    product: readString(document, 'product') ?? '',
    plan: readString(document, 'plan'),
  };
}

/** `UserPublic` with the receipt's post-image balances substituted. */
function publicViewWith(receipt: Document, document: Document): Record<string, unknown> {
  return {
    ...publicViewOf(document),
    credit_balance: readNumber(receipt, 'credit_balance') ?? 0,
    bonus_balance: readNumber(receipt, 'bonus_balance') ?? 0,
  };
}

export {};

// ── `sweep_pending_orders` (payments.rs:2327-2501) ───────────────────────────

/** The sweeper's per-store scan cap: bound each tick so a backlog cannot pin a worker. */
const SWEEP_LIMIT = 200;

/** `chrono::Duration::minutes(3)` — the sweeper cutoff AND the stale-claim window. */
const SWEEP_CUTOFF_MS = 3 * 60_000;

/**
 * Periodic sweeper: re-verify pending/creating orders upstream so a user who
 * pays and closes the browser still gets provisioned. Covers providers without
 * a server-side IPN (e.g. Flutterwave). Idempotent via the pending/creating→paid
 * CAS plus the settle claim.
 *
 * Five scans per store, in the Rust order:
 *   1. pending|creating|cancelled older than 3 min → re-verify upstream
 *   2. `paid`, or a `provisioning` claim stale for 3 min → settle directly
 *   3. (secondary only) `provisioned` entitlement remnants → re-drive settle
 *   4. `refund_required`, or `refund_pending && refund_revoke_credits:false`
 *   5. `refunded && wallet_reversed_at` absent → reverse wallet economics
 */
export async function sweepPendingOrders(handle: Db, cfg: Config): Promise<number> {
  const cutoff = new Date(Date.now() - SWEEP_CUTOFF_MS);
  let swept = 0;

  // Rust iterates `[false, true]` — primary first, secondary second.
  for (const isSecondary of [false, true]) {
    const orders = ordersCollection(handle, isSecondary);
    const storage: ProductId = isSecondary ? 'secondary' : 'livemorph';

    // 1. Upstream re-verification.
    const pendingCursor = orders
      .find({
        // Include "cancelled": a user can cancel a pending order in the UI and
        // still complete payment at the provider afterwards — the money was
        // taken, so the sweeper must re-verify and provision (never strand a
        // paid order as cancelled).
        status: { $in: ['pending', 'creating', 'cancelled'] },
        created_at: { $lt: cutoff },
      })
      .limit(SWEEP_LIMIT);
    for await (const document of pendingCursor) {
      const providerRef = readString(document, 'provider_ref');
      if (providerRef === null) continue;
      const paid = await sweeperPaid(cfg, document, providerRef);
      if (!paid) continue;
      // CAS pending/creating/cancelled → paid (never clobber a settled claim).
      const claimed = await orders
        .updateOne(
          idFilter({ _id: readString(document, '_id') ?? '', status: { $in: ['pending', 'creating', 'cancelled'] } }),
          { $set: { status: 'paid', paid_at: new Date() } },
        )
        .catch(() => null);
      if (claimed === null || claimed.matchedCount === 0) continue;
      const order = { ...paymentOrderFromDocument(document), status: 'paid', paid_at: new Date() };
      if (await settleAndProvisionIn(handle, cfg, order, storage).then(() => true, () => false)) {
        swept += 1;
      }
    }

    // 2. Recovery phase: orders already marked paid (or stuck in a stale
    //    provisioning claim) need no upstream call — settle them directly so a
    //    crash between the paid CAS and provisioning always self-heals.
    const recoveryCursor = orders
      .find({
        $or: [
          { status: 'paid' },
          { status: 'provisioning', claimed_at: { $lt: cutoff } },
          { status: 'provisioning', claimed_at: { $exists: false }, created_at: { $lt: cutoff } },
        ],
      })
      .limit(SWEEP_LIMIT);
    for await (const document of recoveryCursor) {
      const order = paymentOrderFromDocument(document);
      if (await settleAndProvisionIn(handle, cfg, order, storage).then(() => true, () => false)) {
        swept += 1;
      }
    }

    // 3. (secondary only) Finalization and entitlement writes are separate on
    //    standalone MongoDB. Recover crash remnants even though the order
    //    already says provisioned; deterministic activation secrets remain
    //    owner-only and are never exposed by this worker.
    if (isSecondary) {
      const entitlementCursor = orders
        .find({
          status: 'provisioned',
          kind: { $in: ['activation', 'upgrade', 'renew', 'starter_pack'] },
          entitlement_applied: { $ne: true },
        })
        .limit(SWEEP_LIMIT);
      for await (const document of entitlementCursor) {
        const order = paymentOrderFromDocument(document);
        if (await settleAndProvisionIn(handle, cfg, order, 'secondary').then(() => true, () => false)) {
          swept += 1;
        }
      }
    }

    // 4. Credit-free refund recovery.
    const requiredCursor = orders
      .find({
        $or: [{ status: 'refund_required' }, { status: 'refund_pending', refund_revoke_credits: false }],
      })
      .limit(SWEEP_LIMIT);
    for await (const document of requiredCursor) {
      const order = paymentOrderFromDocument(document);
      const outcome = await executeCreditFreeRefund(handle, cfg, storage, order).then(
        (result) => result,
        () => null,
      );
      if (outcome !== null && outcome.kind === 'refunded' && !outcome.already) swept += 1;
      // Ambiguous provider outcomes intentionally remain in review or pending;
      // they must never be blindly resubmitted.
    }

    // 5. Refund recovery is driven by an order-local completion timestamp, not
    //    by membership in a bounded wallet array. The wallet marker still makes
    //    the actual reversal exactly-once; the order timestamp lets a crash
    //    between those two writes resume and then move off the queue.
    const refundCursor = orders
      .find({ status: 'refunded', wallet_reversed_at: { $exists: false } })
      .limit(SWEEP_LIMIT);
    for await (const document of refundCursor) {
      const order = paymentOrderFromDocument(document);
      await reverseWalletForRefundIn(handle, cfg, order, storage);
      swept += 1;
    }
  }

  return swept;
}

/** `sweep_pending_orders`' per-provider "is this actually paid?" predicate. */
async function sweeperPaid(
  cfg: Config,
  document: Document,
  providerRef: string,
): Promise<boolean> {
  const provider = readString(document, 'provider') ?? '';
  const amountSubunit = readNumber(document, 'amount_subunit') ?? 0;
  const currency = readString(document, 'currency') ?? '';
  switch (provider) {
    case 'paystack': {
      const data = await paystackVerify(cfg, providerRef).catch(() => null);
      if (data === null) return false;
      return (
        data.status === 'success' &&
        data.amount === amountSubunit &&
        eqIgnoreCase(data.currency, currency)
      );
    }
    case 'flutterwave': {
      const data = await flutterwaveVerify(cfg, providerRef).catch(() => null);
      if (data === null) return false;
      return (
        data.status?.toLowerCase() === 'successful' &&
        flutterwaveAmountMatches(amountSubunit, data.amount) &&
        data.currency !== null &&
        eqIgnoreCase(data.currency, currency)
      );
    }
    case 'nowpayments':
    case 'crypto': {
      const invoice = await nowpaymentsGetStatus(cfg, providerRef).catch(() => null);
      if (invoice === null || !nowpaymentsIsPaid(invoice.payment_status)) return false;
      return amountCovers(
        readNumber(document, 'pay_amount'),
        readString(document, 'pay_currency'),
        invoice.actually_paid,
        invoice.outcome_amount,
        invoice.outcome_currency,
      );
    }
    default:
      return false;
  }
}

function isProduction(cfg: Config): boolean {
  return isProductionConfig(cfg);
}

// ── Route module ─────────────────────────────────────────────────────────────

/**
 * `payments::configure` + `payments::configure_webhooks`, in `main.rs`
 * registration order: the webhooks and the public callback are mounted BEFORE
 * the authenticated handlers so a body-consuming middleware cannot break
 * signature verification.
 *
 * Neither webhook declares `parseBody`: both need the raw request bytes for
 * their HMAC, so the app must mount them with a raw-body content parser.
 */
export const paymentsRoutes: RouteModule = {
  routes: [
    { method: 'POST', path: '/payments/webhook/paystack', handler: webhookPaystack, parseBody: 'raw' },
    { method: 'POST', path: '/payments/webhook/nowpayments', handler: webhookNowpayments, parseBody: 'raw' },
    { method: 'GET', path: '/payments/callback/paystack', handler: paystackCallback },
    { method: 'GET', path: '/payments/packages', handler: listPackages },
    { method: 'POST', path: '/payments/orders', handler: createOrder, parseBody: 'json' },
    { method: 'POST', path: '/payments/orders/verify', handler: verifyOrder, parseBody: 'json' },
    { method: 'GET', path: '/payments/orders/:id', handler: orderStatus },
    { method: 'POST', path: '/payments/orders/cancel', handler: cancelOrder, parseBody: 'json' },
    { method: 'POST', path: '/payments/orders/refund', handler: refundOrder, parseBody: 'json' },
  ] as readonly RouteDefinition[],
};

/**
 * The standalone helpers a route module may expose for the app shell and for
 * tests: the sweeper tick and the payment-route inventory.
 */
export const PAYMENTS_ROUTE_TABLE: readonly RouteDefinition[] = paymentsRoutes.routes;

export default paymentsRoutes;
