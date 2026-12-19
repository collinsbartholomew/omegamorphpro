#include "CardFieldValidation.h"

#include <QDate>

// Pure validation/normalization only — NO crypto, NO key material, NO OpenSSL.
// Card encryption is a backend concern now (FLUTTERWAVE_ENCRYPTION_KEY lives
// in the server environment and is never compiled into this binary).

namespace {

/// Strip everything except digits (spaces/dashes users paste in).
QString digitsOnly(const QString &raw)
{
    QString out;
    out.reserve(raw.size());
    for(const QChar c : raw) {
        if(c >= QLatin1Char('0') && c <= QLatin1Char('9'))
            out.append(c);
    }
    return out;
}

/// Zero-pad a 1-2 digit numeric field ("8" → "08"). "" stays "".
QString pad2(const QString &digits)
{
    if(digits.isEmpty())
        return {};
    return digits.length() == 1 ? QLatin1Char('0') + digits : digits;
}

} // namespace

QString CardFieldValidation::normalizedCardNumber(const QString &raw)
{
    return digitsOnly(raw);
}

bool CardFieldValidation::luhnValid(const QString &digits)
{
    // Luhn over a digits-only string; the empty string is NOT a valid card.
    if(digits.isEmpty() || digits.size() > 19)
        return false;
    int sum = 0;
    bool doubleDigit = false;
    for(int i = digits.size() - 1; i >= 0; --i) {
        const QChar c = digits.at(i);
        if(c < QLatin1Char('0') || c > QLatin1Char('9'))
            return false;
        int d = c.unicode() - '0';
        if(doubleDigit) {
            d *= 2;
            if(d > 9)
                d -= 9;
        }
        sum += d;
        doubleDigit = !doubleDigit;
    }
    return sum % 10 == 0;
}

QString CardFieldValidation::validateCard(const QString &number, const QString &month,
                                          const QString &year, const QString &cvv)
{
    const QString digits = digitsOnly(number);
    if(digits.isEmpty() || digits.size() < 12 || digits.size() > 19)
        return QStringLiteral("card_number");
    if(!luhnValid(digits))
        return QStringLiteral("card_number_luhn");

    const QString m = digitsOnly(month);
    if(!(m.length() == 1 || m.length() == 2))
        return QStringLiteral("expiry_month");
    const int monthNum = m.toInt();
    if(monthNum < 1 || monthNum > 12)
        return QStringLiteral("expiry_month");

    QString y = digitsOnly(year);
    if(y.length() == 4 && y.startsWith(QLatin1String("20")))
        y.remove(0, 2);
    if(y.length() != 2)
        return QStringLiteral("expiry_year");
    const int yearNum = y.toInt();

    // Expiry sanity: the card must not be expired at the start of the current
    // month. A card ending 12/<curYear> is still valid during <curYear>-12.
    const QDate now = QDate::currentDate();
    const int absCard = 2000 + yearNum;
    if(absCard < now.year() || (absCard == now.year() && monthNum < now.month()))
        return QStringLiteral("expiry_past");
    // Never accept an absurd far-future year (typo guard, e.g. "99").
    if(yearNum > (now.year() % 100) + 25)
        return QStringLiteral("expiry_year");

    const QString c = digitsOnly(cvv);
    if(!(c.length() == 3 || c.length() == 4))
        return QStringLiteral("cvv");

    return {};
}

QVariantMap CardFieldValidation::collectCard(const QString &number, const QString &month,
                                             const QString &year, const QString &cvv,
                                             QString *errorCode)
{
    if(errorCode)
        errorCode->clear();
    const QString invalid = validateCard(number, month, year, cvv);
    if(!invalid.isEmpty()) {
        if(errorCode)
            *errorCode = invalid;
        return {};
    }
    // Normalized plaintext per field for the backend contract (the same shapes
    // the retired client-side encryption produced before sealing):
    //  - card number: 12-19 digits
    //  - expiry month: zero-padded 2 digits ("01"-"12")
    //  - expiry year:  2 digits ("2032" → "32")
    //  - cvv:          3-4 digits
    QVariantMap card;
    card.insert(QStringLiteral("card_number"), digitsOnly(number));
    card.insert(QStringLiteral("expiry_month"), pad2(digitsOnly(month)));
    QString y = digitsOnly(year);
    if(y.length() == 4 && y.startsWith(QLatin1String("20")))
        y.remove(0, 2);
    card.insert(QStringLiteral("expiry_year"), y);
    card.insert(QStringLiteral("cvv"), digitsOnly(cvv));
    return card;
}

bool CardFieldValidation::isWireReady(const QVariantMap &card)
{
    // Mirror of the backend CardDetails shape rules — fail fast client-side
    // instead of burning a server round-trip on a 400.
    static const char *kFields[] = {
        "card_number", "expiry_month", "expiry_year", "cvv",
    };
    for(const char *field : kFields) {
        const QString value = card.value(QLatin1String(field)).toString();
        if(value.isEmpty())
            return false;
        for(const QChar c : value) {
            if(c < QLatin1Char('0') || c > QLatin1Char('9'))
                return false;
        }
    }
    const QString number = card.value(QStringLiteral("card_number")).toString();
    const QString month = card.value(QStringLiteral("expiry_month")).toString();
    const QString year = card.value(QStringLiteral("expiry_year")).toString();
    const QString cvv = card.value(QStringLiteral("cvv")).toString();
    return number.size() >= 12 && number.size() <= 19
        && month.size() == 2 && month.toInt() >= 1 && month.toInt() <= 12
        && year.size() == 2
        && (cvv.size() == 3 || cvv.size() == 4);
}