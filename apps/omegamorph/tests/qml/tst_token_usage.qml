import QtQuick
import QtTest
import OmegaMorph

TestCase {
    id: root
    name: "TokenUsage"

    Component { id: documentComponent; TextEdit { visible: false } }

    // The token catalogs are the single source of truth for colours; they
    // are the only files allowed to declare literal colour values.
    readonly property var colorExemptions: ["theme/Colors.qml"]
    // The styled scroll bar wraps the Qt Quick Controls scroll bar, so the
    // bare control is only legal inside the component itself.
    readonly property var scrollBarExemptions: ["components/StyledScrollBar.qml"]
    readonly property var namedColors: ["aliceblue", "antiquewhite", "aqua",
        "aquamarine", "azure", "beige", "bisque", "black", "blanchedalmond",
        "blue", "blueviolet", "brown", "burlywood", "cadetblue", "chartreuse",
        "chocolate", "coral", "cornflowerblue", "cornsilk", "crimson", "cyan",
        "darkblue", "darkcyan", "darkgoldenrod", "darkgray", "darkgreen",
        "darkgrey", "darkkhaki", "darkmagenta", "darkolivegreen", "darkorange",
        "darkorchid", "darkred", "darksalmon", "darkseagreen", "darkslateblue",
        "darkslategray", "darkslategrey", "darkturquoise", "darkviolet",
        "deeppink", "deepskyblue", "dimgray", "dimgrey", "dodgerblue",
        "firebrick", "floralwhite", "forestgreen", "fuchsia", "gainsboro",
        "ghostwhite", "gold", "goldenrod", "gray", "green", "greenyellow",
        "grey", "honeydew", "hotpink", "indianred", "indigo", "ivory", "khaki",
        "lavender", "lavenderblush", "lawngreen", "lemonchiffon", "lightblue",
        "lightcoral", "lightcyan", "lightgoldenrodyellow", "lightgray",
        "lightgreen", "lightgrey", "lightpink", "lightsalmon", "lightseagreen",
        "lightskyblue", "lightslategray", "lightslategrey", "lightsteelblue",
        "lightyellow", "lime", "limegreen", "linen", "magenta", "maroon",
        "mediumaquamarine", "mediumblue", "mediumorchid", "mediumpurple",
        "mediumseagreen", "mediumslateblue", "mediumspringgreen",
        "mediumturquoise", "mediumvioletred", "midnightblue", "mintcream",
        "mistyrose", "moccasin", "navajowhite", "navy", "oldlace", "olive",
        "olivedrab", "orange", "orangered", "orchid", "palegoldenrod",
        "palegreen", "paleturquoise", "palevioletred", "papayawhip",
        "peachpuff", "peru", "pink", "plum", "powderblue", "purple",
        "rebeccapurple", "red", "rosybrown", "royalblue", "saddlebrown",
        "salmon", "sandybrown", "seagreen", "seashell", "sienna", "silver",
        "skyblue", "slateblue", "slategray", "slategrey", "snow",
        "springgreen", "steelblue", "tan", "teal", "thistle", "tomato",
        "turquoise", "violet", "wheat", "white", "whitesmoke", "yellow",
        "yellowgreen"]

    function readDocument(url) {
        const editor = createTemporaryObject(documentComponent, root)
        editor.textDocument.source = url
        tryVerify(function() { return editor.textDocument.status === 2 || editor.textDocument.status === 5 }, 2000)
        const result = { status: editor.textDocument.status, text: editor.text }
        editor.destroy()
        return result
    }

    function sourcePaths() {
        const qmldirResult = readDocument(Qt.resolvedUrl("../../qml/qmldir"))
        verify(qmldirResult.status === 2, "qml/qmldir read failed: " + qmldirResult.status)
        if (qmldirResult.status !== 2)
            return []
        const paths = []
        const lines = qmldirResult.text.split(/\r?\n/)
        for (let index = 0; index < lines.length; ++index) {
            const line = lines[index].trim()
            if (line.length === 0 || line.charAt(0) === "#")
                continue
            const parts = line.split(/\s+/)
            const relativePath = parts[parts.length - 1]
            if (relativePath.indexOf(".qml") > 0)
                paths.push(relativePath)
        }
        return paths
    }

    // Removes comments while preserving the line numbering of the source.
    function withoutComments(text) {
        let result = text.replace(/\/\*[\s\S]*?\*\//g, function (match) {
            return match.replace(/[^\n]/g, "")
        })
        result = result.replace(/\/\/[^\n]*/g, "")
        return result
    }

    function isExempt(path, exemptions) {
        return exemptions.indexOf(path) >= 0
    }

    function lastSegment(typeName) {
        const dot = typeName.lastIndexOf(".")
        return dot < 0 ? typeName : typeName.substring(dot + 1)
    }

    function checkColorLiterals(path, line, violations) {
        if (/#[0-9a-fA-F]{3,8}\b/.test(line))
            violations.push(path + ": hex color literal")
        if (/"transparent"/.test(line))
            violations.push(path + ": literal transparent color")
        if (/Qt\.(rgba|hsla|hsb)\s*\(\s*[0-9.]/.test(line))
            violations.push(path + ": numeric Qt color function")
        if (/Qt\.tint\s*\(/.test(line))
            violations.push(path + ": Qt.tint color function")
        const named = new RegExp(":\\s*\"(" + root.namedColors.join("|") + ")\"")
        if (named.test(line))
            violations.push(path + ": named CSS color literal")
    }

    function checkGeometryLiterals(path, line, violations) {
        if (/\b(?:radius|cornerRadius|topLeftRadius|topRightRadius|bottomLeftRadius|bottomRightRadius|leftRadius|rightRadius)\s*:\s*-?[0-9]+(?:\.[0-9]+)?/.test(line))
            violations.push(path + ": numeric radius literal")
        if (/(?:^|[^\w.])z\s*:\s*-?[0-9]+(?:\.[0-9]+)?/.test(line))
            violations.push(path + ": numeric z literal")
    }

    function checkScrollBars(path, line, violations) {
        const expression = /ScrollBar\s*\.\s*(?:vertical|horizontal)\s*:\s*([A-Za-z0-9_.]+)/g
        let match = expression.exec(line)
        while (match !== null) {
            if (lastSegment(match[1]) !== "StyledScrollBar")
                violations.push(path + ": default ScrollBar instead of StyledScrollBar")
            match = expression.exec(line)
        }
        if (!isExempt(path, root.scrollBarExemptions)
                && /(?:^|[^\w.])ScrollBar\s*\{/.test(line))
            violations.push(path + ": bare ScrollBar instantiation instead of StyledScrollBar")
    }

    function test_registered_qml_uses_visual_tokens() {
        const paths = sourcePaths()
        verify(paths.length >= 100, "qml/qmldir did not register a non-vacuous source set")
        const violations = []
        let scannedCount = 0
        for (let index = 0; index < paths.length; ++index) {
            const sourceResult = readDocument(Qt.resolvedUrl("../../qml/" + paths[index]))
            verify(sourceResult.status === 2, "registered QML source is unreadable: " + paths[index])
            if (sourceResult.status !== 2)
                continue
            ++scannedCount
            const lines = withoutComments(sourceResult.text).split(/\r?\n/)
            const colorExempt = isExempt(paths[index], root.colorExemptions)
            for (let lineIndex = 0; lineIndex < lines.length; ++lineIndex) {
                const line = lines[lineIndex]
                if (!colorExempt)
                    checkColorLiterals(paths[index], line, violations)
                checkGeometryLiterals(paths[index], line, violations)
                checkScrollBars(paths[index], line, violations)
            }
        }
        verify(scannedCount === paths.length,
               "visual token scan did not inspect every registered QML source")
        verify(scannedCount >= 100, "visual token scan did not inspect a non-vacuous source set")
        verify(violations.length === 0,
               "visual token violations (" + violations.length + "): "
               + violations.slice(0, 20).join(", "))
    }

    function test_token_catalog_exemptions_stay_minimal() {
        // Only the colour catalog may declare literal colours, and only the
        // styled scroll bar may instantiate the bare Qt scroll bar.
        const paths = sourcePaths()
        verify(paths.indexOf("theme/Colors.qml") >= 0,
               "qml/qmldir does not register the colour catalog")
        verify(paths.indexOf("components/StyledScrollBar.qml") >= 0,
               "qml/qmldir does not register the styled scroll bar")
        verify(root.colorExemptions.length === 1,
               "colour literal exemptions grew beyond the token catalog")
        verify(root.scrollBarExemptions.length === 1,
               "scroll bar exemptions grew beyond the styled scroll bar")
    }

    function test_new_alpha_and_size_tokens() {
        compare(Colors.secondaryMuted, Qt.rgba(24 / 255, 24 / 255, 24 / 255, 204 / 255))
        compare(Colors.destructiveStrongMuted, Qt.rgba(251 / 255, 113 / 255, 133 / 255, 191 / 255))
        compare(Colors.destructiveSoftMuted, Qt.rgba(251 / 255, 113 / 255, 133 / 255, 153 / 255))
        compare(Colors.blackHoverMuted, Qt.rgba(0, 0, 0, 20 / 255))
        compare(Colors.blackPressedMuted, Qt.rgba(0, 0, 0, 31 / 255))
        compare(Colors.blackSoftMuted, Qt.rgba(0, 0, 0, 140 / 255))
        compare(Colors.blackStrongMuted, Qt.rgba(0, 0, 0, 153 / 255))
        compare(Colors.whiteSubtleMuted, Qt.rgba(1, 1, 1, 26 / 255))
        compare(Colors.whiteMuted, Qt.rgba(1, 1, 1, 230 / 255))

        compare(Metrics.borderWidthStrong2, 3)
        compare(Metrics.scrollBarThumbWidth, 6)
        compare(Metrics.scrollBarThumbWidthThin, 4)
        compare(Metrics.menuWidth, 256)
        compare(Metrics.menuItemHeight, 56)
        compare(Metrics.comparisonSliderWidth, 400)
        compare(Metrics.comparisonSliderMinHeight, 160)
        compare(Metrics.accentDotSize, 34)
        compare(Metrics.fieldWidth, 220)
        compare(Metrics.emptyStateHeight, 96)
        compare(Metrics.placeholderHeight, 144)
        compare(Metrics.presetThumbnailSize, 112)
        compare(Metrics.multiSelectWidth, 320)
        compare(Metrics.checkIndicatorSize, 18)
        compare(Metrics.videoPreviewWidth, 640)
        compare(Metrics.videoPreviewHeight, 360)
        compare(Metrics.watermarkChipHeight, 22)
        compare(Metrics.presetPreviewWidth, 128)
        compare(Metrics.presetPreviewHeight, 72)
        compare(Metrics.referenceImageSize, 256)
        compare(Metrics.clipPreviewWidth, 393)
        compare(Metrics.clipPreviewHeight, 222)
        compare(Metrics.apiParamColumnWidth, 150)
        compare(Metrics.apiTypeColumnWidth, 110)
        compare(Metrics.apiNarrowColumnWidth, 80)
    }
}
