#pragma once

#include <QString>
#include <QVariantMap>

/**
 * Flutterwave v4 card-field validation + normalization (NO crypto).
 *
 * Card ENCRYPTION moved to the backend: the merchant encryption key now lives
 * ONLY in the server environment (FLUTTERWAVE_ENCRYPTION_KEY) and is never
 * compiled into this binary. The client's job is limited to collecting the
 * card fields, validating them here (Luhn / expiry / CVV / shape — kept from
 * the retired FlutterwaveCardCrypto), and posting the PLAINTEXT fields over
 * the existing TLS API call; the backend encrypts them AES-256-GCM server-side
 * before the Flutterwave payment-methods call (see
 * backend/src/services/flutterwave_v4.rs for the contract).
 *
 * SECURITY: nothing here logs, persists, or echoes card data; error paths
 * return stable machine codes, never field values.
 */
class CardFieldValidation
{
public:
    /// Digits-only view of a card number (spaces/dashes stripped).
    static QString normalizedCardNumber(const QString &raw);

    /// Luhn checksum over a digits-only string.
    static bool luhnValid(const QString &digits);

    /// Validate the whole card set. Returns "" when valid, otherwise a stable
    /// machine code ("card_number", "card_number_luhn", "expiry_month",
    /// "expiry_year", "expiry_past", "cvv"). QML maps codes to messages; no
    /// user-facing string and no card data is returned here.
    static QString validateCard(const QString &number, const QString &month,
                                const QString &year, const QString &cvv);

    /// Validate + normalize into the backend's plaintext wire shape
    /// {card_number, expiry_month, expiry_year, cvv}: digits-only number
    /// (12–19), zero-padded month ("8" → "08"), 2-digit year ("2032" → "32"),
    /// 3–4 digit CVV. Returns the map on success; on failure returns an empty
    /// map and sets *errorCode to a stable validateCard() code. Never logs or
    /// returns plaintext in an error.
    static QVariantMap collectCard(const QString &number, const QString &month,
                                   const QString &year, const QString &cvv,
                                   QString *errorCode = nullptr);

    /// Cheap final shape check before the order request leaves the device:
    /// all four fields present, non-empty, digits-only, with the v4 contract
    /// lengths. The backend re-validates everything; this just avoids burning
    /// a round-trip on an obviously incomplete form.
    static bool isWireReady(const QVariantMap &card);
};