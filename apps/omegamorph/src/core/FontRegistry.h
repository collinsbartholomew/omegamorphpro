#pragma once

#include <QFont>
#include <QString>

class FontRegistry final
{
public:
    FontRegistry() = delete;

    static bool registerFonts();
    static bool registered();
    static bool embeddedFontsAvailable();
    static QString bodyFamily();
    static QString monoFamily();
    static QFont bodyFont(int pixelSize = 14, QFont::Weight weight = QFont::Normal);
    static QFont monoFont(int pixelSize = 13, QFont::Weight weight = QFont::Normal);
};
