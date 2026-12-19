#include "BackendClient.h"
#include "core/DeviceIdentity.h"
#include "core/ConfigManager.h"
#include <QClipboard>
#include <QDesktopServices>
#include <QFileInfo>
#include <QGuiApplication>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonParseError>
#include <QNetworkRequest>
#include <QCryptographicHash>
#include <QRegularExpression>
#include <QSaveFile>
#include <QSettings>
#include <QStandardPaths>
#include <QSysInfo>
#include <QUuid>
#include <QTimer>
#include <QPointer>
#include <QFile>
#include <QDateTime>
#include <functional>

namespace {
// Cap for JSON API responses — anything bigger is a hostile/garbage body, not
// a legitimate payload (bootstrap/catalog are a few hundred KiB at most).
constexpr qint64 kMaxJsonBytes = 10LL * 1024 * 1024;

QJsonObject updateRequestBody()
{
	return {
		{QStringLiteral("version"), DeviceIdentity::appVersion()},
		{QStringLiteral("platform"), QSysInfo::productType()},
	};
}

QString accountIdForToken(const QString &token)
{
	if (token.isEmpty())
		return {};
	const QList<QByteArray> parts = token.toUtf8().split('.');
	if (parts.size() < 2)
		return token;
	const QByteArray payload = QByteArray::fromBase64(parts.at(1), QByteArray::Base64UrlEncoding);
	const QJsonObject object = QJsonDocument::fromJson(payload).object();
	return object.value(QStringLiteral("sub")).toString(token);
}

QString availableArtifactPath(const QString &path)
{
	if (!QFileInfo::exists(path))
		return path;
	const QFileInfo info(path);
	const QString base = info.completeBaseName();
	const QString suffix = info.suffix();
	for (int index = 1; index < 10000; ++index) {
		const QString candidate = info.absolutePath() + QLatin1Char('/') + base + QLatin1Char('-')
		                          + QString::number(index)
		                          + (suffix.isEmpty() ? QString() : QLatin1Char('.') + suffix);
		if (!QFileInfo::exists(candidate))
			return candidate;
	}
	return {};
}

// Abort the transfer as soon as the streamed body crosses the cap, so a huge
// response is dropped before it is fully buffered into memory.
void guardReplySize(QNetworkReply *reply, const QString &path)
{
	QObject::connect(reply, &QNetworkReply::downloadProgress, reply,
	                 [reply, path](qint64 received, qint64) {
		                 if (received > kMaxJsonBytes && !reply->property("lmSizeCap").toBool()) {
			                 reply->setProperty("lmSizeCap", true);
			                 qWarning() << "BackendClient: response over size cap, aborting" << path;
			                 reply->abort();
			         }
	                 });
}
} // namespace

BackendClient::BackendClient(QObject* parent) : QObject(parent) {
	m_nam.setTransferTimeout(30000);
	// Computed once: the env var either overrides the API URL for this whole
	// run or it doesn't — Settings UI uses this to mark the field read-only.
	m_envApiUrlOverride = ConfigManager::envApiUrlOverrideActive();

	// A failed update-manifest fetch must not wedge downloadUpdate() forever.
	connect(this, &BackendClient::requestFailed, this, [this](const QString& path, const QString&) {
		if (path.contains(QStringLiteral("update/check")))
			m_updateCheckInFlight = false;
		if (path == QLatin1String("/api/v1/webrtc/ice-servers") && !m_iceServersLoaded) {
			m_iceServersLoaded = true;
			emit iceServersChanged();
		}
	});

	// Periodic reachability probe — paused while the app is backgrounded.
	m_pingTimer.setInterval(15000);
	connect(&m_pingTimer, &QTimer::timeout, this, &BackendClient::ping);
	m_pingTimer.start();
	connect(qApp, &QGuiApplication::applicationStateChanged, this,
	        [this](Qt::ApplicationState state) {
		        if (state == Qt::ApplicationActive)
			        m_pingTimer.start();
		        else
			        m_pingTimer.stop();
	        });
	QTimer::singleShot(200, this, &BackendClient::ping);
	QTimer::singleShot(400, this, &BackendClient::fetchAppVersion);
}

void BackendClient::setBaseUrl(const QString& url) {
	QString u = ConfigManager::normalizeApiBaseUrl(url);
	if (u.isEmpty())
		u = QStringLiteral(LIVEMORPH_API_BASE_URL);
	if (m_baseUrl == u)
		return;
	m_baseUrl = u;
	// Cached WS endpoints belong to the OLD host — clear them so the balance
	// and realtime sockets are re-derived from the new base URL.
	m_balanceWsUrl.clear();
	m_realtimeWsUrl.clear();
	emit baseUrlChanged();
	ping();
}

bool BackendClient::isTrustedDownloadHost(const QString &host) const {
    static const QStringList kTrusted = {
        QStringLiteral("livemorph.com"), QStringLiteral("www.livemorph.com"),
    };
    const QString h = host.toLower();
    if (kTrusted.contains(h))
        return true;
    const QString apiHost = QUrl(m_baseUrl).host().toLower();
    return !apiHost.isEmpty() && h == apiHost;
}

bool BackendClient::isAllowedDownloadUrl(const QString &url) {
	// Downloads-list URLs come from operator env config, not from an
	// authenticated admin API — so https + a real host is the whole allowlist.
	// No userinfo, no query-token tricks, no non-web schemes (openExternal
	// would otherwise happily open http/mailto).
	const QUrl u(url.trimmed(), QUrl::StrictMode);
	if (!u.isValid() || u.scheme().toLower() != QLatin1String("https"))
		return false;
	if (u.host().isEmpty() || !u.userInfo().isEmpty())
		return false;
	return true;
}

void BackendClient::rememberProviderRef(const QJsonObject &payload) {
	const QString orderId = payload.value(QStringLiteral("order_id")).toString(
	    payload.value(QStringLiteral("id")).toString());
	if (orderId.isEmpty())
		return;
	// The create/status/verify responses all carry the server-stored
	// provider_ref under "reference" (NOWPayments also nests it as payment_id).
	QString ref = payload.value(QStringLiteral("reference")).toString();
	if (ref.isEmpty())
		ref = payload.value(QStringLiteral("provider_ref")).toString();
	if (ref.isEmpty())
		ref = payload.value(QStringLiteral("payment_id")).toString();
	if (ref.isEmpty())
		return;
	if (m_providerRefs.value(orderId) == ref)
		return;
	m_providerRefs.insert(orderId, ref);
}

QString BackendClient::providerRefForOrder(const QString &orderId) const {
	return m_providerRefs.value(orderId);
}

QString BackendClient::normalizeCreditKey(const QString &raw) {
	// Mirror the server (routes/credits.rs: trim + uppercase). Also strip
	// inner whitespace — users paste keys with spaces/newlines, and the
	// server would hash the spaced form and never match.
	QString k = raw.simplified();
	k.remove(QLatin1Char(' '));
	k.remove(QLatin1Char('\t'));
	return k.toUpper();
}

bool BackendClient::parseJsonObject(const QByteArray& raw, QJsonObject& out) {
	if (raw.trimmed().isEmpty())
		return false;
	QJsonParseError err{};
	const auto doc = QJsonDocument::fromJson(raw, &err);
	if (err.error != QJsonParseError::NoError || !doc.isObject())
		return false;
	out = doc.object();
	return true;
}

QString BackendClient::translatedServerError(int status, const QByteArray& body) {
	return translatedServerError(status, body, QString());
}

QString BackendClient::translatedServerError(int status, const QByteArray& body, const QString& endpoint) {
	QString code;
	QString rawMsg;
	const auto doc = QJsonDocument::fromJson(body);
	if (doc.isObject()) {
		const auto o = doc.object();
		rawMsg = o.value(QStringLiteral("message")).toString();
		code = o.value(QStringLiteral("error")).toString();
	}
	// Credit-key redemption has its own error contract: a 409 there means the
	// key is invalid or already used (not a generic replay conflict), and the
	// server message is written for end users, so prefer it over the generic
	// code mapping.
	const bool creditsAdd = endpoint.endsWith(QLatin1String("/credits/add"));
	if (creditsAdd && status == 409)
		return rawMsg.isEmpty() ? tr("CREDIT KEY IS INVALID OR ALREADY USED") : rawMsg;
	if (creditsAdd && (code == QLatin1String("bad_request") || status == 400))
		return rawMsg.isEmpty() ? tr("INVALID CREDIT KEY") : rawMsg;
	if (status == 429 || code == QLatin1String("rate_limited"))
		return creditsAdd ? tr("TOO MANY REDEMPTION ATTEMPTS — WAIT A MINUTE AND TRY AGAIN")
		                  : tr("TOO MANY ATTEMPTS — PLEASE WAIT");
	if (status == 402 || code == QLatin1String("insufficient_credits") || code == QLatin1String("payment_required"))
		return tr("INSUFFICIENT CREDITS");
	if (code == QLatin1String("unauthorized") || (status == 401 && code.isEmpty()))
		return tr("INVALID CREDENTIALS");
	if (code == QLatin1String("forbidden"))
		return tr("THIS ACTION IS NOT ALLOWED");
	if (code == QLatin1String("not_found"))
		return tr("NOT FOUND");
	if (code == QLatin1String("bad_request"))
		return tr("INVALID REQUEST");
	if (code == QLatin1String("conflict"))
		return tr("CONFLICT — PLEASE TRY AGAIN");
	if (code == QLatin1String("internal"))
		return tr("SERVER ERROR — PLEASE TRY AGAIN LATER");
	if (!rawMsg.isEmpty())
		return rawMsg; // unknown code: better the raw text than nothing
	return tr("REQUEST FAILED — HTTP %1").arg(status);
}

// Map raw QNetworkReply transport errors to user-friendly text — never show
// the socket-level string ("Connection refused") or an API path to the user.
QString BackendClient::friendlyTransportError(const QString &raw) {
	const QString l = raw.toLower();
	if (l.contains(QStringLiteral("connection refused")) || l.contains(QStringLiteral("host not found"))
	     || l.contains(QStringLiteral("network is unreachable")) || l.contains(QStringLiteral("network unreachable")))
		return tr("CANNOT REACH THE BACKEND — IS IT RUNNING?");
	if (l.contains(QStringLiteral("timed out")) || l.contains(QStringLiteral("timeout")))
		return tr("THE BACKEND DID NOT RESPOND IN TIME");
	if (l.contains(QStringLiteral("ssl")) || l.contains(QStringLiteral("tls")))
		return tr("SECURE CONNECTION TO THE BACKEND FAILED");
	if (l.contains(QStringLiteral("reset")))
		return tr("THE BACKEND DROPPED THE CONNECTION");
	return tr("NETWORK ERROR — PLEASE CHECK YOUR CONNECTION");
}

void BackendClient::setAccessToken(const QString& token) {
	const QString accountId = accountIdForToken(token);
	if (m_accountId != accountId) {
		++m_authEpoch;
		m_accountId = accountId;
	}
	m_accessToken = token;
	// Bump on every call with a non-empty token: a refresh that returns the
	// identical JWT is still a completed refresh, and 401-retries must reissue.
	if (!token.isEmpty())
		++m_tokenEpoch;
}

QString BackendClient::deviceId() const {
	return DeviceIdentity::deviceId();
}

QNetworkRequest BackendClient::makeRequest(const QString& path) const {
	QNetworkRequest req{QUrl(m_baseUrl + path)};
	req.setHeader(QNetworkRequest::ContentTypeHeader, QStringLiteral("application/json"));
	req.setRawHeader("Accept", "application/json");
	req.setRawHeader("X-Frontend-Id", "livemorph");
	req.setRawHeader("X-Client-Product", "livemorph");
	req.setRawHeader("X-Device-Id", DeviceIdentity::deviceId().toUtf8());
	req.setRawHeader("X-App-Version", DeviceIdentity::appVersion().toUtf8());
	req.setHeader(QNetworkRequest::UserAgentHeader, DeviceIdentity::userAgent());
	// Never follow redirects on authenticated API calls — a 3xx to another
	// host must not carry the Bearer token with it. The API does not redirect.
	req.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
	                 QNetworkRequest::ManualRedirectPolicy);
	if (!m_accessToken.isEmpty())
		req.setRawHeader("Authorization", QByteArray("Bearer ") + m_accessToken.toUtf8());
	return req;
}

void BackendClient::get(const QString& path, const std::function<void(const QJsonObject&)>& ok) {
    getAuth(path, ok, false);
}

// Electron parity: on 401, refresh the session then retry the request once
// (index lt(): auth.refreshSession() + one re-invoke) instead of failing it.
void BackendClient::getAuth(const QString& path, const std::function<void(const QJsonObject&)>& ok, bool retriedAuth,
                            bool allowAcrossAuthChange) {
	const quint64 requestId = 0;
	// Client-side rate limit (Electron getProfile 30/60s class) — read-only
	// GETs that hammer the proxy are dropped with a 429-style local failure.
	if (!retriedAuth && !bucketFor(path).tryAcquire()) {
		emit requestFailed(path, tr("TOO MANY REQUESTS — TRY AGAIN IN A MOMENT"));
		emit requestFailedWithStatus(path, 429, QStringLiteral("rate_limited"), tr("TOO MANY REQUESTS — TRY AGAIN IN A MOMENT"), requestId);
		return;
	}
	const quint64 authEpoch = m_authEpoch;
	QNetworkRequest req = makeRequest(path);
	req.setTransferTimeout(30000); // 30s — production hangs should fail fast
	auto* reply = m_nam.get(req);
	guardReplySize(reply, path);
	connect(reply, &QNetworkReply::finished, this,
	        [this, reply, path, ok, retriedAuth, authEpoch, requestId, allowAcrossAuthChange]() {
		reply->deleteLater();
		if (!allowAcrossAuthChange && authEpoch != m_authEpoch)
			return;
		const QByteArray raw = reply->readAll();
		const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
		if (reply->property("lmSizeCap").toBool()) {
			emit requestFailed(path, tr("RESPONSE TOO LARGE"));
			emit requestFailedWithStatus(path, 0, QStringLiteral("response_too_large"), tr("RESPONSE TOO LARGE"), requestId);
			return;
		}
		// Treat pure transport failures as offline; HTTP 3xx/4xx/5xx still mean host is reachable
		const bool transportFail = (status == 0 && reply->error() != QNetworkReply::NoError);
		if (transportFail) {
			setReachable(false);
			const QString error = friendlyTransportError(reply->errorString());
			emit requestFailed(path, error);
			emit requestFailedWithStatus(path, 0, QString(), error, requestId);
			return;
		}
		if (status == 401 && !retriedAuth) {
			emit authenticationExpired();
			retryOnTokenRotation(
			    [this, path, ok, allowAcrossAuthChange]() { getAuth(path, ok, true, allowAcrossAuthChange); },
			    [this, path, requestId]() { emit requestFailedWithStatus(path, 401, QStringLiteral("unauthorized"), tr("AUTHENTICATION EXPIRED — SIGN IN AGAIN"), requestId); }, authEpoch);
			return;
		}
		// (A retried 401 falls through to the generic error path below, which
		// reports it once — re-emitting authenticationExpired there would start
		// a refresh storm.)
		if (reply->error() != QNetworkReply::NoError || status >= 300) {
			const QString err = translatedServerError(status, raw, path);
			const QString code = QJsonDocument::fromJson(raw).object().value(QStringLiteral("error")).toString();
			if (!m_reachable) {
				setReachable(true);
			}
			emit requestFailed(path, err);
			emit requestFailedWithStatus(path, status, code, err, requestId);
			return;
		}
		if (!m_reachable) {
			setReachable(true);
		}
		QJsonObject obj;
		if (raw.trimmed().isEmpty()) {
			ok(QJsonObject{}); // 204-style empty success stays an empty object
		} else if (!parseJsonObject(raw, obj)) {
			emit requestFailed(path, tr("MALFORMED RESPONSE FROM SERVER"));
			emit requestFailedWithStatus(path, status, QStringLiteral("malformed_response"), tr("MALFORMED RESPONSE FROM SERVER"), requestId);
			return;
		} else {
			ok(obj);
		}
	});
}

void BackendClient::post(const QString& path, const QJsonObject& body,
                         const std::function<void(const QJsonObject&)>& ok) {
    postAuth(path, body, ok, false);
}

void BackendClient::postAuth(const QString& path, const QJsonObject& body,
                             const std::function<void(const QJsonObject&)>& ok, bool retriedAuth, quint64 requestId) {
	// Client-side rate limit (Electron initPayment 5/300s class).
	if (!retriedAuth && !bucketFor(path).tryAcquire()) {
		emit requestFailed(path, tr("TOO MANY REQUESTS — TRY AGAIN IN A MOMENT"));
		emit requestFailedWithStatus(path, 429, QStringLiteral("rate_limited"), tr("TOO MANY REQUESTS — TRY AGAIN IN A MOMENT"), requestId);
		return;
	}
	const quint64 authEpoch = m_authEpoch;
	QNetworkRequest req = makeRequest(path);
	req.setTransferTimeout(45000); // payments / verify may be slower
	auto* reply = m_nam.post(req, QJsonDocument(body).toJson(QJsonDocument::Compact));
	guardReplySize(reply, path);
	connect(reply, &QNetworkReply::finished, this, [this, reply, path, body, ok, retriedAuth, authEpoch, requestId]() {
		reply->deleteLater();
		if (authEpoch != m_authEpoch)
			return;
		const QByteArray raw = reply->readAll();
		const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
		if (reply->property("lmSizeCap").toBool()) {
			emit requestFailed(path, tr("RESPONSE TOO LARGE"));
			emit requestFailedWithStatus(path, 0, QStringLiteral("response_too_large"), tr("RESPONSE TOO LARGE"), requestId);
			return;
		}
		const bool transportFail = (status == 0 && reply->error() != QNetworkReply::NoError);
		if (transportFail) {
			setReachable(false);
			const QString error = friendlyTransportError(reply->errorString());
			emit requestFailed(path, error);
			emit requestFailedWithStatus(path, 0, QString(), error, requestId);
			return;
		}
		if (status == 401 && !retriedAuth) {
			emit authenticationExpired();
			retryOnTokenRotation(
			    [this, path, body, ok, requestId]() { postAuth(path, body, ok, true, requestId); },
			    [this, path, requestId]() { emit requestFailedWithStatus(path, 401, QStringLiteral("unauthorized"), tr("AUTHENTICATION EXPIRED — SIGN IN AGAIN"), requestId); }, authEpoch);
			return;
		}
		if (reply->error() != QNetworkReply::NoError || status >= 300) {
			const QString err = translatedServerError(status, raw, path);
			const QString code = QJsonDocument::fromJson(raw).object().value(QStringLiteral("error")).toString();
			if (!m_reachable) {
				setReachable(true);
			}
			emit requestFailed(path, err);
			emit requestFailedWithStatus(path, status, code, err, requestId);
			return;
		}
		if (!m_reachable) {
			setReachable(true);
		}
		QJsonObject obj;
		if (raw.trimmed().isEmpty()) {
			ok(QJsonObject{});
		} else if (!parseJsonObject(raw, obj)) {
			emit requestFailed(path, tr("MALFORMED RESPONSE FROM SERVER"));
			emit requestFailedWithStatus(path, status, QStringLiteral("malformed_response"), tr("MALFORMED RESPONSE FROM SERVER"), requestId);
			return;
		} else {
			ok(obj);
		}
	});
}

void BackendClient::fetchPaymentPackages() {
	QNetworkRequest req = makeRequest(QStringLiteral("/api/v1/payments/packages"));
	req.setTransferTimeout(15000);
	auto* reply = m_nam.get(req);
	guardReplySize(reply, QStringLiteral("/api/v1/payments/packages"));
	connect(reply, &QNetworkReply::finished, this, [this, reply]() {
		reply->deleteLater();
		const QByteArray raw = reply->readAll();
		const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
		if (reply->property("lmSizeCap").toBool()) {
			emit requestFailed(QStringLiteral("/api/v1/payments/packages"), tr("RESPONSE TOO LARGE"));
			return;
		}
		const bool transportFail = (status == 0 && reply->error() != QNetworkReply::NoError);
		if (transportFail) {
			// Same reachability semantics as get()/post(): transport failure ⇒
			// offline (these previously left m_reachable stale-true).
			setReachable(false);
			emit requestFailed(QStringLiteral("/api/v1/payments/packages"), reply->errorString());
			return;
		}
		if (status >= 300) {
			// HTTP error still proves the host is reachable.
			if (!m_reachable) {
				setReachable(true);
			}
			emit requestFailed(QStringLiteral("/api/v1/payments/packages"), reply->errorString());
			return;
		}
		if (!m_reachable) {
			setReachable(true);
		}
		const auto doc = QJsonDocument::fromJson(raw);
		QVariantList list;
		if (doc.isArray()) {
			for (const auto& v : doc.array())
				list.append(v.toVariant());
		} else if (doc.isObject()) {
			const auto obj = doc.object();
			const auto arr = obj.value(QStringLiteral("packages")).toArray();
			for (const auto& v : arr)
				list.append(v.toVariant());
			if (obj.contains(QStringLiteral("providers"))) {
				QStringList prov;
				for (const auto& v : obj.value(QStringLiteral("providers")).toArray())
					prov.append(v.toString());
				if (!prov.isEmpty() && prov != m_paymentProviders) {
					m_paymentProviders = prov;
					emit paymentProvidersChanged();
				}
			}
		}
		m_paymentPackages = list;
		emit paymentPackagesReceived(list);
		emit paymentPackagesChanged();
	});
}

void BackendClient::createPaymentOrder(const QString& packageKey, const QString& provider,
				       const QVariantMap& flutterwaveCard) {
	QJsonObject body{
	    {QStringLiteral("package_key"), packageKey},
	    {QStringLiteral("provider"), provider},
	    {QStringLiteral("product"), QStringLiteral("livemorph")},
	    {QStringLiteral("device_id"), DeviceIdentity::deviceId()},
	};
	// Flutterwave v4 has no hosted checkout: the order endpoint REQUIRES the
	// card fields when provider == "flutterwave". Attach them only after a
	// local shape check so an incomplete form fails here instead of burning a
	// server round-trip (the backend would 400 it anyway). The fields are
	// PLAINTEXT and travel over the existing TLS API call; the backend
	// encrypts them AES-256-GCM server-side under FLUTTERWAVE_ENCRYPTION_KEY
	// (the merchant key never ships to this device) and drops them after
	// forwarding — see backend/src/services/flutterwave_v4.rs.
	const QString normalizedProvider = provider.trimmed().toLower();
	if (normalizedProvider == QLatin1String("flutterwave")) {
		if (!CardFieldValidation::isWireReady(flutterwaveCard)) {
			emit requestFailed(QStringLiteral("/api/v1/payments/orders"),
					   QStringLiteral("flutterwave card details missing or malformed"));
			return;
		}
		QJsonObject card{
		    {QStringLiteral("card_number"), flutterwaveCard.value(QStringLiteral("card_number")).toString()},
		    {QStringLiteral("expiry_month"), flutterwaveCard.value(QStringLiteral("expiry_month")).toString()},
		    {QStringLiteral("expiry_year"), flutterwaveCard.value(QStringLiteral("expiry_year")).toString()},
		    {QStringLiteral("cvv"), flutterwaveCard.value(QStringLiteral("cvv")).toString()},
		};
		body.insert(QStringLiteral("flutterwave_card"), card);
	}
	post(QStringLiteral("/api/v1/payments/orders"), body,
	     [this](const QJsonObject& o) {
		rememberProviderRef(o); // order_id + reference (provider_ref)
		emit paymentOrderCreated(o.toVariantMap());
	     });
}

QVariantMap BackendClient::validateFlutterwaveCard(const QString& cardNumber,
						   const QString& expiryMonth,
						   const QString& expiryYear, const QString& cvv) {
	// Plaintext exists only inside this call: validate + normalize in C++ and
	// hand back the plaintext field map (or a stable error code). Nothing here
	// is logged, persisted, or echoed back as card data. Encryption is the
	// backend's job — no key material exists in this process.
	QString errorCode;
	const QVariantMap card =
	    CardFieldValidation::collectCard(cardNumber, expiryMonth, expiryYear, cvv, &errorCode);
	QVariantMap result;
	if (card.isEmpty()) {
		result.insert(QStringLiteral("ok"), false);
		result.insert(QStringLiteral("error"),
			       errorCode.isEmpty() ? QStringLiteral("card_number") : errorCode);
		return result;
	}
	result.insert(QStringLiteral("ok"), true);
	result.insert(QStringLiteral("card"), card);
	return result;
}

void BackendClient::verifyPaymentOrder(const QString& orderId, const QString& reference) {
	QJsonObject body{{QStringLiteral("order_id"), orderId}};
	// Prefer the caller-supplied reference; fall back to the provider_ref we
	// stored when the order was created/status-polled, so a verify after a
	// deep-link return still addresses the right upstream transaction.
	QString ref = reference;
	if (ref.isEmpty())
		ref = m_providerRefs.value(orderId);
	if (!ref.isEmpty())
		body.insert(QStringLiteral("reference"), ref);
	post(QStringLiteral("/api/v1/payments/orders/verify"), body,
	     [this](const QJsonObject& o) {
		rememberProviderRef(o);
		const QVariantMap result = o.toVariantMap();
		emit paymentOrderStatusReceived(result);
		if (o.value(QStringLiteral("status")).toString() == QLatin1String("provisioned")
		    || o.value(QStringLiteral("provisioned")).toBool())
			emit paymentOrderVerified(result);
	     });
}

void BackendClient::fetchOrderStatus(const QString& orderId) {
	if (orderId.isEmpty())
		return;
	const QString enc = QString::fromUtf8(QUrl::toPercentEncoding(orderId));
	get(QStringLiteral("/api/v1/payments/orders/%1").arg(enc), [this](const QJsonObject& o) {
		rememberProviderRef(o);
		emit paymentOrderStatusReceived(o.toVariantMap());
		// Also surface as verified when already provisioned so existing handlers work
		const QString st = o.value(QStringLiteral("status")).toString();
		if (st == QLatin1String("provisioned") || o.value(QStringLiteral("provisioned")).toBool())
			emit paymentOrderVerified(o.toVariantMap());
	});
}

void BackendClient::cancelPaymentOrder(const QString& orderId) {
	if (orderId.isEmpty())
		return;
	QJsonObject body{{QStringLiteral("order_id"), orderId}};
	post(QStringLiteral("/api/v1/payments/orders/cancel"), body,
	     [this](const QJsonObject& o) { emit paymentOrderCancelled(o.toVariantMap()); });
}

void BackendClient::fetchCreditsBalance() {
	get(QStringLiteral("/api/v1/credits/balance"),
	    [this](const QJsonObject& o) { emit creditsBalanceReceived(o.toVariantMap()); });
}

quint64 BackendClient::startStreamingSession(const QString &model, const QString &characterId,
                                             const QString &tier, const QString &intentSessionId) {
	const quint64 requestId = ++m_streamingSessionReqGen;
	QJsonObject body{
		{QStringLiteral("model"), model},
		{QStringLiteral("character_id"), characterId},
		{QStringLiteral("tier"), tier},
	};
	if (!intentSessionId.isEmpty())
		body.insert(QStringLiteral("session_id"), intentSessionId);
	if (m_streamingFailureConnection)
		disconnect(m_streamingFailureConnection);
	m_streamingFailureConnection = connect(this, &BackendClient::requestFailedWithStatus, this,
	                                      [this, requestId](const QString &endpoint, int, const QString &,
	                                                        const QString &error, quint64 failedRequestId) {
		if (endpoint == QLatin1String("/api/v1/streaming/session-start") && failedRequestId == requestId)
			emit streamingSessionStartFailed(requestId, error);
	});
	QTimer::singleShot(0, this, [this, requestId, body]() {
		postAuth(QStringLiteral("/api/v1/streaming/session-start"), body,
		     [this, requestId](const QJsonObject &object) {
			emit streamingSessionStarted(requestId, object.toVariantMap());
		}, false, requestId);
	});
	return requestId;
}

void BackendClient::endStreamingSession(const QString &sessionId, const QString &reason) {
	QJsonObject body{{QStringLiteral("reason"), reason}};
	if (!sessionId.isEmpty())
		body.insert(QStringLiteral("session_id"), sessionId);
	post(QStringLiteral("/api/v1/streaming/end"), body,
	     [this](const QJsonObject &object) { emit streamingSessionEnded(object.toVariantMap()); });
}

void BackendClient::fetchUserCharacters() {
	get(QStringLiteral("/api/v1/characters/mine"), [this](const QJsonObject& o) {
		emit userCharactersReceived(
		    o.value(QStringLiteral("characters")).toArray().toVariantList());
	});
}

void BackendClient::createUserCharacter(const QString& name, const QString& prompt,
                                        const QString& imageUrl) {
	QJsonObject body{{QStringLiteral("name"), name}, {QStringLiteral("prompt"), prompt}};
	if (!imageUrl.isEmpty())
		body.insert(QStringLiteral("image_url"), imageUrl);
	post(QStringLiteral("/api/v1/characters/mine"), body, [this](const QJsonObject& o) {
		emit userCharacterCreated(o.value(QStringLiteral("character")).toObject().toVariantMap());
	});
}

void BackendClient::updateUserCharacter(const QString& id, const QString& name,
                                        const QString& prompt, bool isFavorite) {
	QJsonObject body;
	if (!name.isEmpty())
		body.insert(QStringLiteral("name"), name);
	if (!prompt.isEmpty())
		body.insert(QStringLiteral("prompt"), prompt);
	body.insert(QStringLiteral("is_favorite"), isFavorite);
	const QString enc = QString::fromUtf8(QUrl::toPercentEncoding(id));
	put(QStringLiteral("/api/v1/characters/mine/%1").arg(enc), body, [this](const QJsonObject& o) {
		emit userCharacterUpdated(o.value(QStringLiteral("character")).toObject().toVariantMap());
	});
}

void BackendClient::deleteUserCharacter(const QString& id) {
	const QString enc = QString::fromUtf8(QUrl::toPercentEncoding(id));
	del(QStringLiteral("/api/v1/characters/mine/%1").arg(enc),
	    [this](const QJsonObject& o) { emit userCharacterDeleted(o.toVariantMap()); });
}

void BackendClient::put(const QString& path, const QJsonObject& body,
                        const std::function<void(const QJsonObject&)>& ok) {
    putAuth(path, body, ok, false);
}

void BackendClient::putAuth(const QString& path, const QJsonObject& body,
                            const std::function<void(const QJsonObject&)>& ok, bool retriedAuth) {
	const quint64 authEpoch = m_authEpoch;
	const quint64 requestId = 0;
	QNetworkRequest req = makeRequest(path);
	req.setTransferTimeout(30000);
	auto* reply =
	    m_nam.sendCustomRequest(req, "PUT", QJsonDocument(body).toJson(QJsonDocument::Compact));
	guardReplySize(reply, path);
	connect(reply, &QNetworkReply::finished, this, [this, reply, path, body, ok, retriedAuth, authEpoch, requestId]() {
		reply->deleteLater();
		if (authEpoch != m_authEpoch)
			return;
		const QByteArray raw = reply->readAll();
		const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
		if (reply->property("lmSizeCap").toBool()) {
			emit requestFailed(path, tr("RESPONSE TOO LARGE"));
			emit requestFailedWithStatus(path, 0, QStringLiteral("response_too_large"), tr("RESPONSE TOO LARGE"), requestId);
			return;
		}
		const bool transportFail = (status == 0 && reply->error() != QNetworkReply::NoError);
		if (transportFail) {
			setReachable(false);
			const QString error = friendlyTransportError(reply->errorString());
			emit requestFailed(path, error);
			emit requestFailedWithStatus(path, 0, QString(), error, requestId);
			return;
		}
		if (status == 401 && !retriedAuth) {
			emit authenticationExpired();
			retryOnTokenRotation(
			    [this, path, body, ok]() { putAuth(path, body, ok, true); },
			    [this, path, requestId]() { emit requestFailedWithStatus(path, 401, QStringLiteral("unauthorized"), tr("AUTHENTICATION EXPIRED — SIGN IN AGAIN"), requestId); }, authEpoch);
			return;
		}
		if (reply->error() != QNetworkReply::NoError || status >= 300) {
			const QString err = translatedServerError(status, raw, path);
			const QString code = QJsonDocument::fromJson(raw).object().value(QStringLiteral("error")).toString();
			if (!m_reachable) {
				setReachable(true);
			}
			emit requestFailed(path, err);
			emit requestFailedWithStatus(path, status, code, err, requestId);
			return;
		}
		if (!m_reachable) {
			setReachable(true);
		}
		QJsonObject obj;
		if (raw.trimmed().isEmpty()) {
			ok(QJsonObject{});
		} else if (!parseJsonObject(raw, obj)) {
			emit requestFailed(path, tr("MALFORMED RESPONSE FROM SERVER"));
			emit requestFailedWithStatus(path, status, QStringLiteral("malformed_response"), tr("MALFORMED RESPONSE FROM SERVER"), requestId);
			return;
		} else {
			ok(obj);
		}
	});
}

void BackendClient::del(const QString& path, const std::function<void(const QJsonObject&)>& ok) {
    delAuth(path, ok, false);
}

void BackendClient::delAuth(const QString& path, const std::function<void(const QJsonObject&)>& ok,
                            bool retriedAuth) {
	const quint64 authEpoch = m_authEpoch;
	const quint64 requestId = 0;
	QNetworkRequest req = makeRequest(path);
	req.setTransferTimeout(15000);
	auto* reply = m_nam.sendCustomRequest(req, "DELETE");
	guardReplySize(reply, path);
	connect(reply, &QNetworkReply::finished, this, [this, reply, path, ok, retriedAuth, authEpoch, requestId]() {
		reply->deleteLater();
		if (authEpoch != m_authEpoch)
			return;
		const QByteArray raw = reply->readAll();
		const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
		if (reply->property("lmSizeCap").toBool()) {
			emit requestFailed(path, tr("RESPONSE TOO LARGE"));
			emit requestFailedWithStatus(path, 0, QStringLiteral("response_too_large"), tr("RESPONSE TOO LARGE"), requestId);
			return;
		}
		const bool transportFail = (status == 0 && reply->error() != QNetworkReply::NoError);
		if (transportFail) {
			setReachable(false);
			const QString error = friendlyTransportError(reply->errorString());
			emit requestFailed(path, error);
			emit requestFailedWithStatus(path, 0, QString(), error, requestId);
			return;
		}
		if (status == 401 && !retriedAuth) {
			emit authenticationExpired();
			retryOnTokenRotation(
			    [this, path, ok]() { delAuth(path, ok, true); },
			    [this, path, requestId]() { emit requestFailedWithStatus(path, 401, QStringLiteral("unauthorized"), tr("AUTHENTICATION EXPIRED — SIGN IN AGAIN"), requestId); }, authEpoch);
			return;
		}
		if (reply->error() != QNetworkReply::NoError || status >= 300) {
			const QString err = translatedServerError(status, raw, path);
			const QString code = QJsonDocument::fromJson(raw).object().value(QStringLiteral("error")).toString();
			if (!m_reachable) {
				setReachable(true);
			}
			emit requestFailed(path, err);
			emit requestFailedWithStatus(path, status, code, err, requestId);
			return;
		}
		if (!m_reachable) {
			setReachable(true);
		}
		QJsonObject obj;
		if (raw.trimmed().isEmpty()) {
			ok(QJsonObject{});
		} else if (!parseJsonObject(raw, obj)) {
			emit requestFailed(path, tr("MALFORMED RESPONSE FROM SERVER"));
			emit requestFailedWithStatus(path, status, QStringLiteral("malformed_response"), tr("MALFORMED RESPONSE FROM SERVER"), requestId);
			return;
		} else {
			ok(obj);
		}
	});
}

// Wait for AuthManager to rotate the access token (it calls setAccessToken on
// refresh, triggered by authenticationExpired) and re-issue the request once.
// Polls every 200ms; gives up after 10s and fires giveUp so callers still see
// a terminal failure instead of hanging.
void BackendClient::retryOnTokenRotation(const std::function<void()>& reissue,
                                         const std::function<void()>& giveUp, quint64 authEpoch) {
	// Watch the token epoch, not just the token string: a refresh that returns
	// the identical JWT still completed, and the retry must go through.
	const quint64 staleEpoch = m_tokenEpoch;
	auto* poll = new QTimer(this);
	poll->setInterval(200);
	QTimer* killer = new QTimer(this);
	killer->setSingleShot(true);

	connect(poll, &QTimer::timeout, this, [this, poll, killer, staleEpoch, reissue, authEpoch]() {
		if (authEpoch != m_authEpoch) {
			poll->stop();
			poll->deleteLater();
			killer->stop();
			killer->deleteLater();
			return;
		}
		if (!m_accessToken.isEmpty() && m_tokenEpoch != staleEpoch && authEpoch == m_authEpoch) {
			poll->stop();
			poll->deleteLater();
			// Kill the bounded-wait timer too — otherwise it fires on the
			// freed poll (use-after-free on every successful 401 retry).
			killer->stop();
			killer->deleteLater();
			reissue();
		}
	});
	// Bounded wait: a dead refresh must not leak the poll timer forever.
	// Use a QPointer: the success branch deleteLater()s the poll, so a raw
	// capture here would dereference freed memory when the killer fires.
	QPointer<QTimer> pollGuard = poll;
	connect(killer, &QTimer::timeout, this, [this, pollGuard, giveUp, killer, authEpoch]() {
		killer->deleteLater();
		if (pollGuard && pollGuard->isActive()) {
			pollGuard->stop();
			pollGuard->deleteLater();
			if (authEpoch == m_authEpoch)
				giveUp();
		}
	});
	poll->start();
	killer->start(10000);
}

bool BackendClient::RateBucket::tryAcquire() {
	const qint64 now = QDateTime::currentMSecsSinceEpoch();
	const qint64 cutoff = now - windowMs;
	for (int i = 0; i < stamps.size();) {
		if (stamps[i] <= cutoff)
			stamps.removeAt(i);
		else
			++i;
	}
	if (stamps.size() >= limit)
		return false;
	stamps.append(now);
	return true;
}

BackendClient::RateBucket &BackendClient::bucketFor(const QString &path) {
	// Creation/mutation endpoints keep Electron's initPayment limit: 5 per
	// 5 minutes. Status polls (GET /orders/{id}) use the default bucket —
	// routing them through the creation bucket made the 5s checkout pollers
	// self-throttle after ~25s and silently kill payment auto-detection.
	if (path == QLatin1String("/api/v1/payments/orders")
	    || path.endsWith(QLatin1String("/verify"))
	    || path.endsWith(QLatin1String("/cancel")))
		return m_payBucket;
	// Order-status polling gets its own bucket (60/60s) so a 5s poll cadence
	// never starves the default bucket shared by catalog/balance/profile GETs.
	if (path.startsWith(QLatin1String("/api/v1/payments/orders/")))
		return m_pollBucket;
	return m_defaultBucket;
}

void BackendClient::ping() {
	get(QStringLiteral("/api/v1/health"), [this](const QJsonObject& obj) {
		if (!m_reachable) {
			setReachable(true);
		}
		const QString v = obj.value(QStringLiteral("version")).toString();
		if (!v.isEmpty() && v != m_appVersion) {
			m_appVersion = v;
			emit appVersionChanged();
		}
		// Secondary: refresh catalog/version endpoints can lag — health is authoritative for up
		Q_UNUSED(obj);
	});
}

void BackendClient::setReachable(bool v) {
	const bool changed = m_reachable != v;
	m_reachable = v;
	m_reachableKnown = true;
	if (changed)
		emit reachableChanged();
}

void BackendClient::fetchAppVersion() {
	ping();
}

void BackendClient::fetchIceServers() {
	get(QStringLiteral("/api/v1/webrtc/ice-servers"), [this](const QJsonObject& o) {
		const QJsonArray arr = o.value(QStringLiteral("iceServers")).toArray();
		QStringList urls;
		QString turnUser, turnCred;
		for (const QJsonValue &v : arr) {
			const QJsonObject e = v.toObject();
			QStringList entryUrls;
			const QJsonValue rawUrls = e.value(QStringLiteral("urls"));
			if (rawUrls.isString()) {
				entryUrls.append(rawUrls.toString());
			} else if (rawUrls.isArray()) {
				for (const QJsonValue &entry : rawUrls.toArray()) {
					if (entry.isString())
						entryUrls.append(entry.toString());
				}
			}
			for (QString u : entryUrls) {
				if (u.isEmpty())
					continue;
				// Never expose embedded credentials in the QML-visible URL list —
				// strip any userinfo so turn:user:pass@host becomes turn:host.
				const QUrl parsed(u);
				if (parsed.scheme().startsWith(QLatin1String("turn")) && !parsed.userInfo().isEmpty()) {
					QUrl clean = parsed;
					clean.setUserInfo(QString());
					u = clean.toString();
				}
				urls.append(u);
				if ((u.startsWith(QLatin1String("turn")))
				&& !e.value(QStringLiteral("username")).toString().isEmpty()) {
					turnUser = e.value(QStringLiteral("username")).toString();
					turnCred = e.value(QStringLiteral("credential")).toString();
				}
			}
		}
		m_iceServerUrls = urls;
		m_turnUser = turnUser;
		m_turnCredential = turnCred;
		m_iceServersLoaded = true;
		emit iceServersChanged();
	});
}

void BackendClient::selectBackground(const QString& presetId, const QString& prompt) {
	QJsonObject body;
	body.insert(QStringLiteral("preset_id"), presetId);
	if (!prompt.isEmpty())
		body.insert(QStringLiteral("prompt"), prompt);
	post(QStringLiteral("/api/v1/streaming/background-select"), body, [](const QJsonObject&) {});
}

void BackendClient::fetchBackgroundPresets() {
	get(QStringLiteral("/api/v1/streaming/background-presets"), [this](const QJsonObject& o) {
		const QVariantList presets = o.value(QStringLiteral("presets")).toArray().toVariantList();
		if (m_backgroundPresets == presets)
			return;
		m_backgroundPresets = presets;
		emit backgroundPresetsChanged();
	});
}

void BackendClient::fetchStreamingAvailability() {
	get(QStringLiteral("/api/v1/settings/streaming-availability"), [this](const QJsonObject& o) {
		const bool available = o.value(QStringLiteral("available")).toBool(true);
		const bool unavailable = !available;
		if (m_streamingUnavailable == unavailable)
			return;
		m_streamingUnavailable = unavailable;
		emit streamingAvailabilityChanged();
	});
}

void BackendClient::fetchMaintenance() {
	get(QStringLiteral("/api/v1/settings/dashboard-maintenance"), [this](const QJsonObject& o) {
		const bool v = o.value(QStringLiteral("maintenance")).toBool(false);
		if (m_maintenance == v)
			return;
		m_maintenance = v;
		emit maintenanceChanged();
	});
}

void BackendClient::fetchFeatureFlags() {
	get(QStringLiteral("/api/v1/public/feature-flags"), [this](const QJsonObject& o) {
		// Backend nests flags under {"flags": {...}, "product": "livemorph"}
		const QJsonObject flags = o.value(QStringLiteral("flags")).toObject();
		const bool enabled = flags.value(QStringLiteral("free_credits_enabled")).toBool(false);
		const double amount = flags.value(QStringLiteral("free_credits_amount")).toDouble(0.0);
		bool changed = false;
		if (m_freeCreditsEnabled != enabled) { m_freeCreditsEnabled = enabled; changed = true; }
		if (qAbs(m_freeCreditsAmount - amount) > 0.01) { m_freeCreditsAmount = amount; changed = true; }
		if (changed) emit featureFlagsChanged();
	});
}

void BackendClient::startVirtualCamera(const QString& streamId) {
	QJsonObject body;
	if (!streamId.isEmpty())
		body.insert(QStringLiteral("stream_id"), streamId);
	post(QStringLiteral("/api/v1/vc/start"), body,
	     [this](const QJsonObject& o) { emit virtualCameraStarted(o.toVariantMap()); });
}

void BackendClient::stopVirtualCamera() {
	post(QStringLiteral("/api/v1/vc/stop"), {},
	     [this](const QJsonObject& o) { emit virtualCameraStopped(o.toVariantMap()); });
}

void BackendClient::getVirtualCameraStatus() {
	get(QStringLiteral("/api/v1/vc/status"),
	    [this](const QJsonObject& o) { emit virtualCameraStatusReceived(o.toVariantMap()); });
}

void BackendClient::startRecording(const QVariantMap& payload) {
	post(QStringLiteral("/api/v1/recording/start"), QJsonObject::fromVariantMap(payload),
	     [this](const QJsonObject& o) { emit recordingStarted(o.toVariantMap()); });
}

void BackendClient::stopRecording(const QString& reason) {
	QJsonObject body{{QStringLiteral("reason"), reason}};
	post(QStringLiteral("/api/v1/recording/stop"), body,
	     [this](const QJsonObject& o) { emit recordingStopped(o.toVariantMap()); });
}

void BackendClient::finalizeRecording() {
	post(QStringLiteral("/api/v1/recording/finalize"), {},
	     [this](const QJsonObject& o) { emit recordingFinalized(o.toVariantMap()); });
}

void BackendClient::getRecordingsDirectory() {
	get(QStringLiteral("/api/v1/recordings/directory"), [this](const QJsonObject& o) {
		emit recordingsDirectoryReceived(o.value(QStringLiteral("directory")).toString());
	});
}

void BackendClient::clearAuthSession() {
	++m_authEpoch;
	m_accountId.clear();
	m_accessToken.clear();
}

void BackendClient::checkUpdates() {
	post(QStringLiteral("/api/v1/update/check"), updateRequestBody(),
	     [this](const QJsonObject& o) { emit updateCheckResult(o.toVariantMap()); });
}

void BackendClient::installUpdate() {
	if (!m_updateDownloadedPath.isEmpty() && QFileInfo::exists(m_updateDownloadedPath)) {
		if (!QDesktopServices::openUrl(QUrl::fromLocalFile(QFileInfo(m_updateDownloadedPath).absolutePath())))
			emit updateDownloadFailed(tr("COULD NOT OPEN THE UPDATE DIRECTORY"));
		return;
	}
	post(QStringLiteral("/api/v1/update/check"), updateRequestBody(), [this](const QJsonObject& o) {
		const QString url = o.value(QStringLiteral("download_url"))
		                        .toString(o.value(QStringLiteral("url")).toString());
		// The URL comes from the server — only ever hand the OS an https URL,
		// never plain http or a registered-handler scheme.
		const QUrl qurl(url);
		if (!url.isEmpty() && qurl.scheme() == QLatin1String("https") && isTrustedDownloadHost(qurl.host()))
			openExternal(url);
		else if (!url.isEmpty())
			emit requestFailed(QStringLiteral("update/install"),
			                    tr("REFUSING UNTRUSTED UPDATE URL"));
		emit updateCheckResult(o.toVariantMap());
	});
}

void BackendClient::fetchCatalog() {
	QNetworkRequest req = makeRequest(QStringLiteral("/api/v1/catalog"));
	req.setTransferTimeout(15000);
	auto* reply = m_nam.get(req);
	guardReplySize(reply, QStringLiteral("/api/v1/catalog"));
	connect(reply, &QNetworkReply::finished, this, [this, reply]() {
		reply->deleteLater();
		const QByteArray raw = reply->readAll();
		const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
		if (reply->property("lmSizeCap").toBool()) {
			emit requestFailed(QStringLiteral("/api/v1/catalog"), tr("RESPONSE TOO LARGE"));
			return;
		}
		const bool transportFail = (status == 0 && reply->error() != QNetworkReply::NoError);
		if (transportFail) {
			setReachable(false);
			emit requestFailed(QStringLiteral("/api/v1/catalog"), reply->errorString());
			return;
		}
		if (status >= 300) {
			// HTTP error still proves the host is reachable.
			if (!m_reachable) {
				setReachable(true);
			}
			emit requestFailed(QStringLiteral("/api/v1/catalog"), reply->errorString());
			return;
		}
		if (!m_reachable) {
			setReachable(true);
		}
		const auto doc = QJsonDocument::fromJson(raw);
		QVariantList list;
		if (doc.isArray()) {
			for (const auto& v : doc.array())
				list.append(v.toObject().toVariantMap());
		} else if (doc.isObject()) {
			const auto arr = doc.object().value(QStringLiteral("characters")).toArray();
			for (const auto& v : arr)
				list.append(v.toObject().toVariantMap());
		}
		emit catalogReceived(list);
	});
}

void BackendClient::openExternal(const QString& url) {
	const QUrl u(url.trimmed());
	const QString scheme = u.scheme().toLower();
	// Allow web + mailto only. The omegarevelation:// scheme is deliberately NOT
	// openable here — opening it via the OS handler spawns a second instance;
	// deep links arrive via argv / the single-instance socket instead.
	if (scheme != QLatin1String("http") && scheme != QLatin1String("https") &&
	    scheme != QLatin1String("mailto")) {
		emit requestFailed(QStringLiteral("openExternal"),
		                   tr("BLOCKED URL SCHEME: %1").arg(scheme));
		return;
	}
	QDesktopServices::openUrl(u);
}

void BackendClient::copyToClipboard(const QString& text) {
	if (auto* clip = QGuiApplication::clipboard())
		clip->setText(text);
}

void BackendClient::revealRecording(const QString& path) {
	if (path.isEmpty())
		return;
	QDesktopServices::openUrl(QUrl::fromLocalFile(QFileInfo(path).absolutePath()));
}

void BackendClient::fetchBootstrap() {
	getAuth(QStringLiteral("/api/v1/bootstrap"), [this](const QJsonObject& o) {
		m_lastBootstrap = o.toVariantMap();
		const QJsonObject ep = o.value(QStringLiteral("endpoints")).toObject();
		// Adopt bootstrap api_base ONLY when neither the env override nor a
		// saved Settings URL exists AND the pushed URL is a real remote TLS
		// endpoint. A loopback default from the backend config must never
		// silently repoint desktop clients away from the user's saved setting
		// (which ConfigManager owns), and a compromised backend must not be
		// able to repoint the client (and its JWT) at an attacker host.
		const bool envOverride = ConfigManager::envApiUrlOverrideActive();
		const bool hasSavedUrl = !QSettings(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph"))
		                             .value(QStringLiteral("api/baseUrl")).toString().isEmpty();
		if (!envOverride && !hasSavedUrl) {
			QString api = ep.value(QStringLiteral("api_base")).toString();
			const bool loopback = api.contains(QLatin1String("127.0.0.1"))
			                    || api.contains(QLatin1String("localhost"));
			// Only adopt a TLS remote endpoint — never plaintext, never loopback.
			if (!api.isEmpty() && !loopback && api.startsWith(QLatin1String("https://")))
				setBaseUrl(api);
		}
		m_balanceWsUrl = ep.value(QStringLiteral("balance_ws")).toString();
		m_realtimeWsUrl = ep.value(QStringLiteral("realtime_ws")).toString();
		m_configRevision = o.value(QStringLiteral("config_revision")).toString();
		// Cache credit-rate config from bootstrap. Guard against NaN/inf:
		// a hostile or buggy value must never reach the credits gate math
		// (NaN comparisons are always false, which would disable the gate).
		const QJsonObject credits = o.value(QStringLiteral("credits")).toObject();
		auto finiteOr = [](const QJsonValue &v, double fallback) {
			const double d = v.toDouble(fallback);
			return qIsFinite(d) && d >= 0.0 ? d : fallback;
		};
		m_creditsPerSecond = finiteOr(credits.value(QStringLiteral("credits_per_second")), 0.0);
		m_minCreditsToStart = finiteOr(credits.value(QStringLiteral("min_credits_to_start")), 0.0);
		m_hdMultiplier = finiteOr(credits.value(QStringLiteral("hd_multiplier")), 1.0);
		// Maintenance flag from bootstrap (replaces separate /dashboard-maintenance call)
		const QJsonObject ui = o.value(QStringLiteral("ui")).toObject();
		const bool maint = ui.value(QStringLiteral("maintenance")).toBool(false);
		if (m_maintenance != maint) { m_maintenance = maint; emit maintenanceChanged(); }
		emit bootstrapChanged();
		emit bootstrapLoaded(m_lastBootstrap);
	}, false, true);
}

void BackendClient::fetchDownloads() {
	if (!m_downloadsLoading) {
		m_downloadsLoading = true;
		emit downloadsLoadingChanged();
	}
	// A new fetch clears the previous error — the UI must never show a stale
	// failure after a successful refresh.
	if (!m_downloadsError.isEmpty()) {
		m_downloadsError.clear();
		emit downloadsErrorChanged();
	}
	const quint64 gen = ++m_downloadsReqGen;
	get(QStringLiteral("/api/v1/downloads/list"), [this, gen](const QJsonObject& o) {
		if (gen != m_downloadsReqGen)
			return;
		QVariantList items = o.value(QStringLiteral("downloads")).toArray().toVariantList();
		// URL allowlist: entries whose url is not plain https with a real host
		// keep their row but lose the url, so the UI renders them as
		// non-openable instead of handing an arbitrary scheme to the OS.
		for (QVariant &v : items) {
			QVariantMap m = v.toMap();
			const QString url = m.value(QStringLiteral("url")).toString();
			if (!url.isEmpty() && !isAllowedDownloadUrl(url))
				m.insert(QStringLiteral("url"), QString());
			v = m;
		}
		m_downloadsLoading = false;
		emit downloadsLoadingChanged();
		if (!m_downloadsError.isEmpty()) {
			m_downloadsError.clear();
			emit downloadsErrorChanged();
		}
		if (m_downloadsModel == items)
			return;
		m_downloadsModel = items;
		emit downloadsChanged();
	});
	if (m_downloadsFailureConnection)
		disconnect(m_downloadsFailureConnection);
	m_downloadsFailureConnection = connect(this, &BackendClient::requestFailed, this,
	                                      [this, gen](const QString &endpoint, const QString &error) {
		if (gen == m_downloadsReqGen && endpoint == QLatin1String("/api/v1/downloads/list")) {
			m_downloadsLoading = false;
			emit downloadsLoadingChanged();
			// Real error state for the downloads screen (it distinguishes
			// this from "reachable but empty").
			if (m_downloadsError != error) {
				m_downloadsError = error;
				emit downloadsErrorChanged();
			}
		}
	});
	QTimer::singleShot(30000, this, [this, gen]() {
		if (gen == m_downloadsReqGen && m_downloadsLoading) {
			m_downloadsLoading = false;
			emit downloadsLoadingChanged();
			const QString msg = tr("THE DOWNLOADS REQUEST TIMED OUT");
			if (m_downloadsError != msg) {
				m_downloadsError = msg;
				emit downloadsErrorChanged();
			}
		}
	});
}

void BackendClient::redeemCreditKey(const QString& key) {
	// Normalize exactly like the server (trim + uppercase + no inner spaces)
	// so the stored hash matches even when the key is pasted with spaces.
	const QString normalized = normalizeCreditKey(key);
	if (normalized.isEmpty()) {
		QVariantMap err;
		err.insert(QStringLiteral("error"), tr("ENTER A VALID CREDIT KEY"));
		emit creditKeyRedeemed(err);
		return;
	}
	QJsonObject body{{QStringLiteral("credit_key"), normalized}};
	post(QStringLiteral("/api/v1/credits/add"), body,
	     [this](const QJsonObject& o) { emit creditKeyRedeemed(o.toVariantMap()); });
}

void BackendClient::cancelUpdateDownload() {
	if (m_downloadReply) {
		QNetworkReply *r = m_downloadReply;
		m_downloadReply = nullptr; // clear first — abort() can re-enter finished()
		r->abort();
		r->deleteLater();
	}
	if (m_updateDownloading || m_updateProgress != 0) {
		m_updateDownloading = false;
		m_updateProgress = 0;
		emit updateProgressChanged();
	}
}

void BackendClient::downloadUpdate() {
	if (m_updateDownloading || m_updateCheckInFlight)
		return;
	m_updateDownloadedPath.clear();
	emit updateProgressChanged();
	// Set synchronously: a double-click before the manifest reply arrives must
	// not start two concurrent downloads to the same destination file.
	m_updateCheckInFlight = true;
	// First query the update manifest so we know the URL
	post(QStringLiteral("/api/v1/update/check"), updateRequestBody(), [this](const QJsonObject& o) {
		m_updateCheckInFlight = false;
		const QString url = o.value(QStringLiteral("download_url"))
		                        .toString(o.value(QStringLiteral("url")).toString());
		if (url.isEmpty()) {
			emit updateDownloadFailed(QStringLiteral("NO DOWNLOAD URL AVAILABLE"));
			return;
		}
		// Updates must come over TLS only — a plaintext URL lets a MITM serve a
		// malicious binary; the app never executes it, but still.
		const QUrl qurl(url);
		if (qurl.scheme() != QLatin1String("https") || !isTrustedDownloadHost(qurl.host())) {
			emit updateDownloadFailed(QStringLiteral("REFUSING UNTRUSTED UPDATE DOWNLOAD URL"));
			return;
		}
		constexpr qint64 kMaxUpdateBytes = 512LL * 1024 * 1024; // hard cap: 512 MiB
		// Manifest sha256 — the client refuses to install an update whose digest
		// doesn't match. Absent = warn loudly (operator hasn't set APP_UPDATE_SHA256).
		const QString expectedSha = o.value(QStringLiteral("sha256")).toString().trimmed().toLower();
		static const QRegularExpression shaRe(QStringLiteral("^[0-9a-f]{64}$"));
		if (!shaRe.match(expectedSha).hasMatch()) {
			emit updateDownloadFailed(tr("UPDATE MANIFEST HAS NO VALID SHA-256 DIGEST"));
			return;
		}
		// DownloadLocation can be empty on minimal systems (no XDG dirs) —
		// fall back to Documents, then Home, instead of writing to "/" (as
		// root) or a relative path in the process working directory.
		QString dir = QStandardPaths::writableLocation(QStandardPaths::DownloadLocation);
		if (dir.isEmpty())
			dir = QStandardPaths::writableLocation(QStandardPaths::DocumentsLocation);
		if (dir.isEmpty())
			dir = QStandardPaths::writableLocation(QStandardPaths::HomeLocation);
		if (dir.isEmpty()) {
			emit updateDownloadFailed(QStringLiteral("NO WRITABLE DOWNLOAD FOLDER AVAILABLE"));
			return;
		}
		// Sanitize the filename: basename only, allowlist charset — never let the
		// server steer a path, and never remove a pre-existing file up front.
		QString fname = QUrl::fromPercentEncoding(qurl.fileName().toUtf8());
		fname = QFileInfo(fname).fileName();
		static const QRegularExpression fnameRe(QStringLiteral("^[A-Za-z0-9._-]+$"));
		if (fname.isEmpty() || !fnameRe.match(fname).hasMatch())
			fname = QStringLiteral("livemorph-update.bin");
		const QString finalPath = availableArtifactPath(
		    dir + QStringLiteral("/") + expectedSha.left(12) + QStringLiteral("-") + fname);
		if (finalPath.isEmpty()) {
			emit updateDownloadFailed(tr("COULD NOT ALLOCATE AN UPDATE DESTINATION"));
			return;
		}
		const QString partPath = finalPath + QStringLiteral("-") + QUuid::createUuid().toString(QUuid::WithoutBraces)
		                         + QStringLiteral(".part");
		const QString outPath = partPath;

		m_updateDownloading = true;
		m_updateProgress = 0;
		emit updateProgressChanged();

		QNetworkRequest dlReq(qurl);
		dlReq.setTransferTimeout(600000); // 10 min — large update binaries on slow links
		// Manual redirects: the trusted-host check on the original URL is
		// defeated if Qt silently follows an https→https cross-host redirect,
		// so never auto-follow on the update download.
		dlReq.setAttribute(QNetworkRequest::RedirectPolicyAttribute, QNetworkRequest::ManualRedirectPolicy);
		m_downloadReply = m_nam.get(dlReq);
		QSaveFile *f = new QSaveFile(outPath, this);
		if (!f->open(QIODevice::WriteOnly)) {
			emit updateDownloadFailed(tr("COULD NOT OPEN DESTINATION FILE"));
			cancelUpdateDownload();
			f->deleteLater();
			return;
		}
		// Not executable until the digest verifies and the rename lands.
		f->setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);

		QNetworkReply *reply = m_downloadReply;
		// Enforce the byte cap on the raw stream too — downloadProgress can
		// lag readyRead on fast local mirrors. Hash as we go for the digest check.
		auto *received = new qint64(0);
		auto *hasher = new QCryptographicHash(QCryptographicHash::Sha256);
		connect(reply, &QNetworkReply::readyRead, this, [reply, f, received, hasher, outPath, this]() {
			const QByteArray chunk = reply->readAll();
			*received += chunk.size();
			hasher->addData(chunk);
			if (*received > kMaxUpdateBytes) {
				emit updateDownloadFailed(tr("UPDATE FILE EXCEEDS THE 512 MIB CAP — ABORTED"));
				cancelUpdateDownload();
				QFile::remove(outPath);
				return;
			}
			if (f->write(chunk) != chunk.size())
				qWarning() << "BackendClient: short write to" << outPath;
		});
		connect(m_downloadReply, &QNetworkReply::downloadProgress, this,
		        [this, outPath](qint64 got, qint64 total) {
			if (got > kMaxUpdateBytes) {
				emit updateDownloadFailed(tr("UPDATE FILE EXCEEDS THE 512 MIB CAP — ABORTED"));
				cancelUpdateDownload();
				QFile::remove(outPath);
				return;
			}
			if (total > 0) {
				const int pct = int((got * 100) / total);
				if (pct != m_updateProgress) {
					m_updateProgress = pct;
					emit updateProgressChanged();
				}
			}
		});
		connect(reply, &QNetworkReply::finished, this, [this, f, reply, outPath, received, hasher, expectedSha, finalPath]() {
			// One QSaveFile per attempt leaked until app exit — free it on every
			// exit path. Capture `reply`: cancelUpdateDownload() nulls the member.
			// NOTE: do NOT call cancelWriting() unconditionally — it sets a sticky
			// WriteError and makes the later commit() fail, breaking every download.
			// On error paths the .part is removed explicitly below instead.
			f->deleteLater();
			delete received;
			const int status = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute).toInt();
			if (reply->error() != QNetworkReply::NoError) {
				emit updateDownloadFailed(reply->errorString());
				cancelUpdateDownload();
				QFile::remove(outPath);
				delete hasher;
				return;
			}
			if (status >= 300) {
				emit updateDownloadFailed(tr("HTTP %1").arg(status));
				cancelUpdateDownload();
				QFile::remove(outPath);
				delete hasher;
				return;
			}
			// Integrity gate: verify the sha256 from the manifest before the
			// rename. A missing digest is a config bug — warn, and do NOT mark the
			// file executable, so an unverified binary can't be run by accident.
			const QString got = QString::fromLatin1(hasher->result().toHex());
			delete hasher;
			if (got != expectedSha) {
				emit updateDownloadFailed(tr("UPDATE CHECKSUM MISMATCH — DOWNLOAD REJECTED"));
				cancelUpdateDownload();
				QFile::remove(outPath);
				return;
			}
			if (!f->commit()) {
				emit updateDownloadFailed(tr("COULD NOT FINALIZE UPDATE FILE"));
				cancelUpdateDownload();
				QFile::remove(outPath);
				return;
			}
			if (!QFile::rename(outPath, finalPath)) {
				emit updateDownloadFailed(tr("COULD NOT MOVE UPDATE INTO PLACE"));
				cancelUpdateDownload();
				return;
			}
			QFile finalF(finalPath);
			finalF.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
			m_updateDownloadedPath = finalPath;
			emit updateProgressChanged();
			emit updateDownloaded(finalPath);
			cancelUpdateDownload();
		});
	});
}
