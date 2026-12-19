// Focused regressions for the Flutterwave v4 card-field validation
// (CardFieldValidation): Luhn/expiry/CVV validation and the plaintext wire
// normalization the order call posts to the backend.
//
// Client-side card encryption was REMOVED on purpose: the merchant encryption
// key lives only in the backend environment (FLUTTERWAVE_ENCRYPTION_KEY) and
// is never compiled into this binary. This suite therefore contains no crypto
// and no key material — the wire format itself is proven byte-for-byte by the
// backend's known-answer tests (backend/src/services/flutterwave_v4.rs),
// which pin the same NIST/Python reference vectors the retired client-side
// implementation used.
//
// SECURITY: the test cards below are synthetic fixtures, never real card
// data, and nothing here logs field values.
#include <QtTest>

#include "services/CardFieldValidation.h"

#include <QDate>

class FlutterwaveCardTest : public QObject
{
    Q_OBJECT

private slots:
    void luhnKnownVectors();
    void validateCardErrorCodes();
    void validateCardExpiryUsesCurrentDate();
    void collectCardNormalizesWireShape();
    void collectCardFailsClosedWithStableCodes();
    void wireReadyShapeCheck();
};

void FlutterwaveCardTest::luhnKnownVectors()
{
    // Classic test numbers (synthetic fixtures).
    QVERIFY(CardFieldValidation::luhnValid(QStringLiteral("4242424242424242")));
    QVERIFY(CardFieldValidation::luhnValid(QStringLiteral("79927398713")));
    QVERIFY(CardFieldValidation::luhnValid(QStringLiteral("4242424242424242998"))); // 19-digit
    QVERIFY(CardFieldValidation::luhnValid(QStringLiteral("7992739871391")));       // 13-digit
    QVERIFY(!CardFieldValidation::luhnValid(QStringLiteral("4242424242424241")));
    QVERIFY(!CardFieldValidation::luhnValid(QStringLiteral("1234567890123456")));
    QVERIFY(!CardFieldValidation::luhnValid(QStringLiteral("4242424242424242999"))); // wrong check digit
    QVERIFY(!CardFieldValidation::luhnValid(QString()));
    QVERIFY(!CardFieldValidation::luhnValid(QStringLiteral("424242424242424A")));
    // normalizedCardNumber strips separators users paste in.
    QVERIFY(CardFieldValidation::normalizedCardNumber(QStringLiteral("4242 4242-4242 4242"))
            == QStringLiteral("4242424242424242"));
}

void FlutterwaveCardTest::validateCardErrorCodes()
{
    // A valid 16-digit Luhn card; the expiry year must be computed relative
    // to today so the suite never rots (a hardcoded year would eventually
    // become "expired" or trip the far-future guard).
    const QString okNumber = QStringLiteral("4242424242424242");
    const int dynYear = (QDate::currentDate().year() + 3) % 100;
    const QString dynYearStr = QString::number(dynYear).rightJustified(2, QLatin1Char('0'));
    QVERIFY(CardFieldValidation::validateCard(okNumber, QStringLiteral("06"),
                                              dynYearStr, QStringLiteral("123")).isEmpty());
    // Spaces/dashes in the number are tolerated (digits-only normalization).
    QVERIFY(CardFieldValidation::validateCard(QStringLiteral("4242 4242-4242 4242"),
                                              QStringLiteral("6"), dynYearStr,
                                              QStringLiteral("123")).isEmpty());

    QVERIFY(CardFieldValidation::validateCard(QString(), QStringLiteral("06"), dynYearStr,
                                              QStringLiteral("123")) == QLatin1String("card_number"));
    QVERIFY(CardFieldValidation::validateCard(QStringLiteral("42424242424"), QStringLiteral("06"),
                                              dynYearStr, QStringLiteral("123"))
            == QLatin1String("card_number")); // 11 digits — too short
    QVERIFY(CardFieldValidation::validateCard(QStringLiteral("42424242424242424242"),
                                              QStringLiteral("06"), dynYearStr,
                                              QStringLiteral("123"))
            == QLatin1String("card_number")); // 20 digits — too long
    QVERIFY(CardFieldValidation::validateCard(QStringLiteral("4242424242424241"),
                                              QStringLiteral("06"), dynYearStr,
                                              QStringLiteral("123"))
            == QLatin1String("card_number_luhn"));
    QVERIFY(CardFieldValidation::validateCard(okNumber, QStringLiteral("00"), dynYearStr,
                                              QStringLiteral("123"))
            == QLatin1String("expiry_month"));
    QVERIFY(CardFieldValidation::validateCard(okNumber, QStringLiteral("13"), dynYearStr,
                                              QStringLiteral("123"))
            == QLatin1String("expiry_month"));
    QVERIFY(CardFieldValidation::validateCard(okNumber, QStringLiteral("x"), dynYearStr,
                                              QStringLiteral("123"))
            == QLatin1String("expiry_month"));
    QVERIFY(CardFieldValidation::validateCard(okNumber, QStringLiteral("06"),
                                              QStringLiteral("203"), QStringLiteral("123"))
            == QLatin1String("expiry_year"));
    QVERIFY(CardFieldValidation::validateCard(okNumber, QStringLiteral("06"),
                                              QStringLiteral("99"), QStringLiteral("123"))
            == QLatin1String("expiry_year")); // far-future typo guard
    QVERIFY(CardFieldValidation::validateCard(okNumber, QStringLiteral("06"), dynYearStr,
                                              QStringLiteral("12"))
            == QLatin1String("cvv"));
    QVERIFY(CardFieldValidation::validateCard(okNumber, QStringLiteral("06"), dynYearStr,
                                              QStringLiteral("12345"))
            == QLatin1String("cvv"));
    // Amex-style 4-digit CVV is valid.
    QVERIFY(CardFieldValidation::validateCard(okNumber, QStringLiteral("06"), dynYearStr,
                                              QStringLiteral("1234")).isEmpty());
}

void FlutterwaveCardTest::validateCardExpiryUsesCurrentDate()
{
    const QDate now = QDate::currentDate();
    const QString number = QStringLiteral("4242424242424242");
    // Last month ⇒ expired.
    const QDate lastMonth = now.addMonths(-1);
    const QString pastYear = QString::number(lastMonth.year() % 100).rightJustified(2, QLatin1Char('0'));
    QVERIFY(CardFieldValidation::validateCard(number,
                                              QString::number(lastMonth.month()).rightJustified(2, QLatin1Char('0')),
                                              pastYear, QStringLiteral("123"))
            == QLatin1String("expiry_past"));
    // 4-digit "20xx" input reduces to YY and is judged the same way.
    QVERIFY(CardFieldValidation::validateCard(number,
                                              QString::number(lastMonth.month()).rightJustified(2, QLatin1Char('0')),
                                              QString::number(lastMonth.year()),
                                              QStringLiteral("123"))
            == QLatin1String("expiry_past"));
    // This month ⇒ still valid (card ends at the END of the expiry month).
    const QString curYear = QString::number(now.year() % 100).rightJustified(2, QLatin1Char('0'));
    QVERIFY(CardFieldValidation::validateCard(number,
                                              QString::number(now.month()).rightJustified(2, QLatin1Char('0')),
                                              curYear, QStringLiteral("123")).isEmpty());
    // Next month ⇒ valid.
    const QDate nextMonth = now.addMonths(1);
    const QString nextYear = QString::number(nextMonth.year() % 100).rightJustified(2, QLatin1Char('0'));
    QVERIFY(CardFieldValidation::validateCard(number,
                                              QString::number(nextMonth.month()).rightJustified(2, QLatin1Char('0')),
                                              nextYear, QStringLiteral("123")).isEmpty());
}

void FlutterwaveCardTest::collectCardNormalizesWireShape()
{
    // The plaintext map posted to the backend: digits-only number, zero-padded
    // month, 2-digit year (4-digit "20xx" reduced), 3–4 digit CVV — the exact
    // shapes the backend CardDetails normalization expects.
    const int dynYear = QDate::currentDate().year() + 3;
    QString errorCode;
    const QVariantMap card = CardFieldValidation::collectCard(
        QStringLiteral("4242 4242-4242 4242"), QStringLiteral("8"),
        QString::number(dynYear), QStringLiteral("1234"), &errorCode);
    QVERIFY2(errorCode.isEmpty(), qPrintable(errorCode));
    QCOMPARE(card.value(QStringLiteral("card_number")).toString(),
             QStringLiteral("4242424242424242"));
    QCOMPARE(card.value(QStringLiteral("expiry_month")).toString(), QStringLiteral("08"));
    QCOMPARE(card.value(QStringLiteral("expiry_year")).toString(),
             QString::number(dynYear % 100).rightJustified(2, QLatin1Char('0')));
    QCOMPARE(card.value(QStringLiteral("cvv")).toString(), QStringLiteral("1234"));
    QVERIFY(CardFieldValidation::isWireReady(card));
}

void FlutterwaveCardTest::collectCardFailsClosedWithStableCodes()
{
    // Invalid inputs never produce a map; the error code is one of the stable
    // validation codes (never card data).
    struct Case {
        QString number;
        QString month;
        QString year;
        QString cvv;
        const char *code;
    };
    const int dynYear = (QDate::currentDate().year() + 3) % 100;
    const QString dynYearStr = QString::number(dynYear).rightJustified(2, QLatin1Char('0'));
    const Case cases[] = {
        {QString(), QStringLiteral("06"), dynYearStr, QStringLiteral("123"), "card_number"},
        {QStringLiteral("4242424242424241"), QStringLiteral("06"), dynYearStr,
         QStringLiteral("123"), "card_number_luhn"},
        {QStringLiteral("4242424242424242"), QStringLiteral("13"), dynYearStr,
         QStringLiteral("123"), "expiry_month"},
        {QStringLiteral("4242424242424242"), QStringLiteral("06"), QStringLiteral("99"),
         QStringLiteral("123"), "expiry_year"},
        {QStringLiteral("4242424242424242"), QStringLiteral("06"), dynYearStr,
         QStringLiteral("12"), "cvv"},
    };
    for(const Case &c : cases) {
        QString errorCode;
        const QVariantMap card =
            CardFieldValidation::collectCard(c.number, c.month, c.year, c.cvv, &errorCode);
        QVERIFY(card.isEmpty());
        QVERIFY2(errorCode == QLatin1String(c.code), qPrintable(errorCode));
    }
}

void FlutterwaveCardTest::wireReadyShapeCheck()
{
    // The pre-flight check in createPaymentOrder: only complete, digits-only,
    // correctly-shaped field maps may leave the device for the flutterwave
    // rail. Everything else fails locally instead of burning a server 400.
    QVariantMap good;
    good.insert(QStringLiteral("card_number"), QStringLiteral("4242424242424242"));
    good.insert(QStringLiteral("expiry_month"), QStringLiteral("08"));
    good.insert(QStringLiteral("expiry_year"), QStringLiteral("32"));
    good.insert(QStringLiteral("cvv"), QStringLiteral("123"));
    QVERIFY(CardFieldValidation::isWireReady(good));

    QVariantMap bad = good;
    bad.remove(QStringLiteral("cvv"));
    QVERIFY(!CardFieldValidation::isWireReady(bad));
    bad = good;
    bad.insert(QStringLiteral("card_number"), QStringLiteral("4242 4242"));
    QVERIFY(!CardFieldValidation::isWireReady(bad)); // non-digit + too short
    bad = good;
    bad.insert(QStringLiteral("expiry_month"), QStringLiteral("9"));
    QVERIFY(!CardFieldValidation::isWireReady(bad)); // must be zero-padded 2 digits
    bad = good;
    bad.insert(QStringLiteral("expiry_year"), QStringLiteral("2032"));
    QVERIFY(!CardFieldValidation::isWireReady(bad)); // must be 2 digits
    QVERIFY(!CardFieldValidation::isWireReady({}));
}

QTEST_MAIN(FlutterwaveCardTest)
#include "flutterwave_card.moc"