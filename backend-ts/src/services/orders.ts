/**
 * Unified plan-order engine.
 *
 * Port of `backend/src/services/orders.rs` (411 lines). One implementation for
 * every product × kind × provider. Pricing comes from the plan catalog; the
 * order is persisted BEFORE provider init ("creating") and flips to "pending"
 * after init or "failed" on error. Outside production a paystack init failure
 * leaves a dev-mode pending row (dev_mode=true, provider_ref=order_id) so the
 * webhook's dev_row skip can confirm it.
 */

import type { Db } from '../lib/db.js';
import { paymentOrders, paymentOrdersSecondary } from '../lib/db.js';
import type { Config } from '../lib/config.js';
import { isProductionConfig } from '../lib/config.js';
import { badRequest, notFound } from '../lib/errors.js';
import type { AuthUser } from '../auth/middleware.js';
import type { ProductId } from '../lib/product.js';
import { productAsStr } from '../lib/product.js';
import { newId } from '../lib/crypto.js';
import { idFilter, readString, upd, type DocumentRow } from '../lib/document.js';
import { STARTER_PACK, creditPlan, activationPlan, upgradePricing } from './plans.js';
import { initializeTransaction } from './paystack.js';
import { createInvoice } from './nowpayments.js';
import { initializePayment } from './flutterwave.js';
import type { FlutterwaveInitRequest } from './flutterwave.js';



function usersColl(db: Db, product: ProductId) {
  return (product === 'secondary' ? db.dbSecondary : db.db).collection<DocumentRow>('users');
}

/** Writes carry a string uuid `_id`, so they use the relaxed schema. */
function ordersWriteColl(db: Db, product: ProductId) {
  return (product === 'secondary' ? db.dbSecondary : db.db).collection<DocumentRow>('payment_orders');
}

/** Reads/updates go through the shared accessor (collection name centralised). */
function ordersReadColl(db: Db, product: ProductId) {
  return product === 'secondary' ? paymentOrdersSecondary(db) : paymentOrders(db);
}

/** `resolve_pricing(kind, plan)` → (usd, credits). */
export function resolvePricing(kind: string, plan: string): [number, number] | null {
  if (kind === 'starter_pack') return [STARTER_PACK[0], STARTER_PACK[1]];
  if (kind === 'credits' || kind === 'plan') {
    const p = creditPlan(plan);
    return p === null ? null : [p.dollars, p.credits];
  }
  if (kind === 'activation' || kind === 'renew' || kind === 'upgrade') {
    const p = activationPlan(plan);
    return p === null ? null : [p.dollars, p.credits];
  }
  return null;
}

/** `normalize_provider(p)`. */
export function normalizeProvider(provider: string): string {
  const lowered = provider.toLowerCase();
  if (lowered === 'crypto' || lowered === 'usdt' || lowered === 'nowpayments') return 'nowpayments';
  if (lowered === 'flutterwave' || lowered === 'fw') return 'flutterwave';
  return lowered;
}

export interface CreatedOrder {
  order_id: string;
  kind: string;
  plan: string;
  credits: number;
  amount_usd: number;
  amount_subunit: number;
  currency: string;
  provider: string;
  status: string;
  product: string;
  dev_mode: boolean;
  authorization_url: string | null;
  reference: string | null;
  pay_address: string | null;
  pay_amount: number | null;
  pay_currency: string | null;
  network: string | null;
  crypto_status: string | null;
}

export async function createPlanOrder(
  db: Db,
  cfg: Config,
  auth: AuthUser,
  product: ProductId,
  kind: string,
  plan: string,
  provider: string,
): Promise<CreatedOrder> {
  const normalizedProvider = normalizeProvider(provider);
  const user = await usersColl(db, product).findOne({ _id: auth.user_id });
  if (user === null) throw notFound('user');
  const email = readString(user, 'email') ?? '';

  let sourcePlan: string | null = null;
  if (kind === 'upgrade') {
    const current = readString(user, 'plan') ?? 'starter';
    if (current.toLowerCase() === plan.toLowerCase()) {
      throw badRequest('you are already on the requested plan');
    }
    sourcePlan = current;
  }

  let dollars: number;
  let credits: number;
  if (kind === 'upgrade') {
    const discounted = upgradePricing(sourcePlan ?? 'starter', plan);
    if (discounted !== null) {
      dollars = discounted[0];
      credits = discounted[1];
    } else {
      const activation = activationPlan(plan);
      dollars = activation === null ? 0.0 : activation.dollars;
      credits = activation === null ? 0.0 : activation.credits;
    }
  } else {
    const pricing = resolvePricing(kind, plan);
    if (pricing === null) throw badRequest('unknown plan for this purchase type');
    dollars = pricing[0];
    credits = pricing[1];
  }
  if (!Number.isFinite(dollars) || dollars <= 0.0 || !Number.isFinite(credits) || credits <= 0.0) {
    throw badRequest('unknown plan for this purchase type');
  }

  const orderId = newId();
  const currency = normalizedProvider === 'nowpayments' ? 'USD' : cfg.paystackCurrency;
  const amountSubunit = currency.toUpperCase() === 'NGN'
    ? Math.round(dollars * cfg.usdNgnRate * 100.0)
    : Math.round(dollars * 100.0);

  const orderDoc: DocumentRow = {
    _id: orderId,
    user_id: auth.user_id,
    product: productAsStr(product),
    package_key: plan,
    credits,
    amount_usd: dollars,
    amount_subunit: amountSubunit,
    currency,
    provider: normalizedProvider,
    status: 'creating',
    provider_ref: orderId,
    kind,
    plan,
    created_at: new Date(),
  };
  if (sourcePlan !== null) orderDoc['source_plan'] = sourcePlan;

  // Persist BEFORE provider init so a crash never strands a charge with no row.
  await ordersWriteColl(db, product).insertOne(orderDoc);

  let devMode = false;
  let providerRef: string | null = orderId;
  let providerAccessCode: string | null = null;
  let authorizationUrl: string | null = null;
  let payAddress: string | null = null;
  let payAmount: number | null = null;
  let payCurrency: string | null = null;
  let network: string | null = null;
  let cryptoStatus: string | null = null;
  let orderCurrency = currency;
  let orderSubunit = amountSubunit;

  try {
    if (normalizedProvider === 'paystack') {
      if (cfg.paystackSecretKey === null) {
        throw badRequest('paystack payments are not configured on this host');
      }
      try {
        const init = await initializeTransaction(cfg, {
          email,
          amount_subunit: amountSubunit,
          currency,
          reference: orderId,
          order_id: orderId,
          package_key: kind,
          platform: productAsStr(product),
        });
        providerRef = init.reference;
        authorizationUrl = init.authorization_url;
        providerAccessCode = init.access_code;
      } catch (error) {
        if (!isProductionConfig(cfg)) {
          providerRef = orderId;
          devMode = true;
        } else {
          throw error;
        }
      }
    } else if (normalizedProvider === 'nowpayments') {
      const key = cfg.nowpaymentsApiKey;
      if (key === null || key === '') {
        throw badRequest('crypto payments are not configured on this host');
      }
      const payCur = cfg.nowpaymentsDefaultPayCurrency;
      const cents = Math.round(dollars * 100.0);
      const description = `${productAsStr(product)} ${kind} ${plan} ($${Math.trunc(cents / 100)})`;
      const invoice = await createInvoice(cfg, dollars, orderId, description, payCur);
      providerRef = invoice.payment_id;
      payAddress = invoice.pay_address;
      payAmount = invoice.pay_amount;
      payCurrency = invoice.pay_currency ?? payCur;
      network = invoice.network;
      cryptoStatus = invoice.payment_status;
      orderCurrency = 'USD';
      orderSubunit = cents;
    } else if (normalizedProvider === 'flutterwave') {
      const secret = cfg.flutterwaveSecretKey;
      if (secret === null || secret === '') {
        throw badRequest('flutterwave payments are not configured on this host');
      }
      const callback = cfg.paystackCallbackUrl;
      const redirectUrl =
        callback !== null && callback !== ''
          ? callback
          : `${cfg.publicBaseUrl.replace(/\/+$/, '')}/api/v1/payments/callback/paystack`;
      const init = await initializePayment(cfg, {
        email,
        amount_subunit: amountSubunit,
        currency,
        tx_ref: orderId,
        order_id: orderId,
        package_key: kind,
        platform: productAsStr(product),
        redirect_url: redirectUrl,
      } satisfies FlutterwaveInitRequest);
      providerRef = init.tx_ref ?? orderId;
      authorizationUrl = init.link;
    } else {
      throw badRequest(`unsupported provider: ${normalizedProvider}`);
    }
  } catch (error) {
    await ordersReadColl(db, product)
      .updateOne(
        idFilter({ _id: orderId, status: 'creating' }),
        upd({ $set: { status: 'failed', end_reason: 'provider_init_failed' } }),
      )
      .catch(() => 0);
    throw error;
  }

  await ordersReadColl(db, product).updateOne(
    idFilter({ _id: orderId, status: 'creating' }),
    upd({
      $set: {
        status: 'pending',
        provider_ref: providerRef,
        provider_access_code: providerAccessCode,
        authorization_url: authorizationUrl,
        pay_address: payAddress,
        pay_amount: payAmount,
        pay_currency: payCurrency,
        network,
        crypto_status: cryptoStatus,
        currency: orderCurrency,
        amount_subunit: orderSubunit,
        dev_mode: devMode ? true : null,
      },
    }),
  );

  return {
    order_id: orderId,
    kind,
    plan,
    credits,
    amount_usd: dollars,
    amount_subunit: orderSubunit,
    currency: orderCurrency,
    provider: normalizedProvider,
    status: 'pending',
    product: productAsStr(product),
    dev_mode: devMode,
    authorization_url: authorizationUrl,
    reference: providerRef,
    pay_address: payAddress,
    pay_amount: payAmount,
    pay_currency: payCurrency,
    network,
    crypto_status: cryptoStatus,
  };
}

/** `created_order_json(c)` — a `json!` body, literal keys. */
export function createdOrderJson(c: CreatedOrder): Record<string, unknown> {
  return {
    ok: true,
    order_id: c.order_id,
    kind: c.kind,
    plan: c.plan,
    credits: c.credits,
    amount_usd: c.amount_usd,
    amount_subunit: c.amount_subunit,
    currency: c.currency,
    provider: c.provider,
    status: c.status,
    product: c.product,
    dev_mode: c.dev_mode,
    authorization_url: c.authorization_url,
    reference: c.reference,
    pay_address: c.pay_address,
    pay_amount: c.pay_amount,
    pay_currency: c.pay_currency,
    network: c.network,
    crypto_status: c.crypto_status,
  };
}
