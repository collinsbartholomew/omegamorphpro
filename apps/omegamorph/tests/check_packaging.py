#!/usr/bin/env python3
"""Static, fail-closed checks for OmegaMorph packaging inputs.

This gate deliberately checks declarations and implementation safeguards only.  It
is not evidence that a non-host platform was built, launched, signed, or tested.
"""

import argparse
import configparser
import os
import plistlib
import re
import shutil
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

ANDROID = "packaging/android/AndroidManifest.xml"
APPLE = "packaging/Info.plist"
MACOS_PLIST = "packaging/macos/Info.plist"
LINUX_DESKTOP = "packaging/linux/omegamorph.desktop"
OPENBSD_DESKTOP = "packaging/openbsd/omegamorph.desktop"
LINUX_DESKTOP_INSTALLER = "packaging/linux/install-desktop.sh"
WINDOWS_VALIDATOR = "packaging/windows/validate-package.ps1"
LICENSES = ("Decart.txt", "LiveKit.txt", "Qt.txt", "OpenSSL.txt", "ICU.txt", "nlohmann_json.txt", "IXWebSocket.txt")
# The QML deployment closure the Linux runtime validator requires, plus the
# Basic control style the Windows validator forces during its QML verification.
WINDOWS_REQUIRED_QML_MODULES = (
    "QtCore", "QtQml", "QtQml\\Models", "QtQml\\WorkerScript", "QtQuick",
    "QtQuick\\Controls", "QtQuick\\Controls\\Basic", "QtQuick\\Templates",
    "QtQuick\\Layouts", "QtQuick\\Window", "QtQuick\\Dialogs",
    "QtQuick\\Shapes", "QtMultimedia",
)
ANDROID_NS = "{" + "http:" + "//schemas.android.com/apk/res/android}"
SCHEME_PATTERN = re.compile(r"^[a-z][a-z0-9+.-]{0,62}$")
PRODUCT_PATTERN = re.compile(r"^[A-Za-z][A-Za-z0-9_-]{0,63}$")
PRIMARY_PRODUCTS = {"livemorph", "lm", "morph", "live-morph"}
PRODUCT_PLACEHOLDER = "${" + "OMEGAMORPH_PRODUCT_ID}"


def read(root, relative):
    path = root / relative
    if not path.is_file():
        return None
    return path.read_text(encoding="utf-8", errors="replace")


def require_text(root, relative, needles, violations):
    text = read(root, relative)
    if text is None:
        violations.append(f"missing {relative}")
        return ""
    for needle in needles:
        if needle not in text:
            violations.append(f"{relative}: missing {needle!r}")
    return text


def validate_xml(root, relative, violations):
    path = root / relative
    if not path.is_file():
        violations.append(f"missing {relative}")
        return None
    try:
        return ET.parse(path).getroot()
    except (ET.ParseError, OSError) as error:
        violations.append(f"{relative}: invalid XML: {error}")
        return None


def configured_product_id(root, override=None):
    """Resolve the configured product using the same default as CMake.

    An explicit override is useful for checking a deployment before its .env is
    written.  Malformed or duplicate configuration is rejected, never silently
    replaced by the default product.
    """
    if override is not None:
        product = override.strip()
    elif os.environ.get("OMEGAMORPH_PRODUCT_ID"):
        # The actual CTest package target receives the configured value through
        # its environment; do not silently replace it with a source .env value.
        product = os.environ["OMEGAMORPH_PRODUCT_ID"].strip()
    else:
        product = None
        for env_name in (".env", ".env.example"):
            env_path = root / env_name
            if not env_path.is_file():
                continue
            matches = []
            for raw_line in env_path.read_text(encoding="utf-8", errors="replace").splitlines():
                match = re.match(r"^\s*(?:export\s+)?OMEGAMORPH_PRODUCT_ID\s*=\s*(.*?)\s*$", raw_line)
                if match:
                    value = re.sub(r"\s+#.*$", "", match.group(1)).strip()
                    if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
                        value = value[1:-1]
                    matches.append(value)
            if len(matches) > 1:
                raise ValueError(f"{env_name}: OMEGAMORPH_PRODUCT_ID is defined more than once")
            if matches:
                product = matches[0]
            break
        if product is None:
            product = "secondary"
    product = product.strip()
    if not PRODUCT_PATTERN.fullmatch(product):
        raise ValueError(
            "OMEGAMORPH_PRODUCT_ID must be a 1-64 character identifier matching "
            "[A-Za-z][A-Za-z0-9_-]*"
        )
    product = product.lower()
    if product in PRIMARY_PRODUCTS:
        raise ValueError("OMEGAMORPH_PRODUCT_ID must identify the secondary product slot")
    return product


def product_uri_scheme(product_id):
    """Return the valid configured URI scheme, or None when CMake omits it."""
    product = product_id.strip().lower()
    if not SCHEME_PATTERN.fullmatch(product) or product in PRIMARY_PRODUCTS:
        return None
    return product


def expected_schemes(product_id):
    scheme = product_uri_scheme(product_id)
    if scheme:
        return tuple(dict.fromkeys(("omegamorph", scheme)))
    return ("omegamorph",)


def validate_android(root, schemes, violations):
    android = validate_xml(root, ANDROID, violations)
    if android is None:
        return
    permissions = {
        element.get(ANDROID_NS + "name")
        for element in android.findall("uses-permission")
    }
    for permission in ("android.permission.CAMERA", "android.permission.RECORD_AUDIO"):
        if permission not in permissions:
            violations.append(f"{ANDROID}: missing {permission!r}")

    # The packaged manifest declares the OmegaMorphActivity subclass, which
    # extends QtActivity in packaging/android/src and forwards warm VIEW
    # intents to the native JNI receiver. Accept the stock class name as well
    # so this shared gate stays valid for minimal manifest fixtures.
    packaged_activity = "org.omegamorph.app.OmegaMorphActivity"
    activities = [
        activity
        for activity in android.findall("./application/activity")
        if activity.get(ANDROID_NS + "name")
        in {"org.qtproject.qt.android.bindings.QtActivity", packaged_activity}
    ]
    if len(activities) != 1:
        violations.append(f"{ANDROID}: expected exactly one QtActivity or {packaged_activity}")
        return
    activity = activities[0]
    if activity.get(ANDROID_NS + "exported") != "true":
        violations.append(f"{ANDROID}: the packaged activity must be exported for URL delivery")

    declared = []
    payment_filters = 0
    for intent_filter in activity.findall("intent-filter"):
        actions = {item.get(ANDROID_NS + "name") for item in intent_filter.findall("action")}
        categories = {item.get(ANDROID_NS + "name") for item in intent_filter.findall("category")}
        data_items = intent_filter.findall("data")
        for data in data_items:
            scheme = data.get(ANDROID_NS + "scheme")
            if scheme:
                declared.append(scheme.lower())
        if "android.intent.action.VIEW" not in actions:
            continue
        if not {"android.intent.category.DEFAULT", "android.intent.category.BROWSABLE"}.issubset(categories):
            continue
        payment_data = [item for item in data_items if item.get(ANDROID_NS + "host") == "payment"]
        if payment_data:
            payment_filters += 1
            for item in payment_data:
                if not item.get(ANDROID_NS + "scheme"):
                    violations.append(f"{ANDROID}: payment VIEW data is missing its scheme")
    if payment_filters == 0:
        violations.append(f"{ANDROID}: missing exported payment VIEW/BROWSABLE intent filter")
    if sorted(set(declared)) != sorted(set(schemes)):
        violations.append(
            f"{ANDROID}: URL schemes must be exactly {list(schemes)!r}; found {sorted(set(declared))!r}"
        )


def load_plist(root, relative, violations):
    path = root / relative
    if not path.is_file():
        violations.append(f"missing {relative}")
        return None
    try:
        with path.open("rb") as handle:
            plist = plistlib.load(handle)
    except (OSError, plistlib.InvalidFileException, ValueError) as error:
        violations.append(f"{relative}: invalid property list: {error}")
        return None
    if not isinstance(plist, dict):
        violations.append(f"{relative}: property-list root must be a dictionary")
        return None
    return plist


def validate_plist(root, relative, schemes, violations, require_microphone,
                   allow_product_template=False, product_scheme=None):
    plist = load_plist(root, relative, violations)
    if plist is None:
        return
    usage_keys = ["NSCameraUsageDescription"]
    if require_microphone:
        usage_keys.append("NSMicrophoneUsageDescription")
    for key in usage_keys:
        if not isinstance(plist.get(key), str) or not plist[key].strip():
            violations.append(f"{relative}: missing or empty {key}")
    url_types = plist.get("CFBundleURLTypes")
    if not isinstance(url_types, list) or any(not isinstance(entry, dict) for entry in url_types):
        violations.append(f"{relative}: CFBundleURLTypes must be an array of dictionaries")
        return
    declared = []
    for entry in url_types:
        entry_schemes = entry.get("CFBundleURLSchemes", [])
        if not isinstance(entry_schemes, list) or any(not isinstance(scheme, str) for scheme in entry_schemes):
            violations.append(f"{relative}: CFBundleURLSchemes must be an array of strings")
            return
        for scheme in entry_schemes:
            if allow_product_template and scheme == PRODUCT_PLACEHOLDER:
                if not product_scheme:
                    violations.append(
                        f"{relative}: product scheme template cannot expand for a URI-invalid product id"
                    )
                else:
                    declared.append(product_scheme)
            elif "${" in scheme or "@OMEGAMORPH_" in scheme:
                violations.append(f"{relative}: unexpanded URL-scheme placeholder {scheme!r}")
            else:
                declared.append(scheme.lower())
    if sorted(set(declared)) != sorted(set(schemes)):
        violations.append(
            f"{relative}: URL schemes must be exactly {list(schemes)!r}; found {sorted(set(declared))!r}"
        )


def validate_desktop_file(root, relative, schemes, violations):
    text = read(root, relative)
    if text is None:
        violations.append(f"missing {relative}")
        return
    parser = configparser.ConfigParser(interpolation=None, strict=True)
    parser.optionxform = str
    try:
        parser.read_string(text)
    except configparser.Error as error:
        violations.append(f"{relative}: invalid desktop entry: {error}")
        return
    if "Desktop Entry" not in parser:
        violations.append(f"{relative}: missing [Desktop Entry]")
        return
    entry = parser["Desktop Entry"]
    if entry.get("Type") != "Application":
        violations.append(f"{relative}: Type must be Application")
    if entry.get("Exec") != "omegamorph %u":
        violations.append(f"{relative}: Exec must accept exactly one URL with 'omegamorph %u'")
    mime_types = [item for item in entry.get("MimeType", "").split(";") if item]
    handlers = [
        item.removeprefix("x-scheme-handler/")
        for item in mime_types
        if item.startswith("x-scheme-handler/")
    ]
    if sorted(handlers) != sorted(schemes):
        violations.append(
            f"{relative}: MimeType URL handlers must be exactly {list(schemes)!r}; "
            f"found {sorted(handlers)!r}"
        )


def validate_linux_desktop_installer(root, schemes, violations):
    text = require_text(root, LINUX_DESKTOP_INSTALLER, (), violations)
    if not text:
        return
    registrations = re.findall(
        r"(?m)^\s*xdg-mime\s+default\s+omegamorph\.desktop\s+"
        r"x-scheme-handler/([a-z][a-z0-9+.-]{0,63})\s*$",
        text,
    )
    if sorted(registrations) != sorted(schemes):
        violations.append(
            f"{LINUX_DESKTOP_INSTALLER}: xdg-mime registrations must be exactly "
            f"{list(schemes)!r}; found {sorted(registrations)!r}"
        )


def linked_qt_components(root):
    """Return the Qt components the build links, or None when unreadable."""
    cmake = read(root, "CMakeLists.txt") or ""
    match = re.search(r"set\(OMEGAMORPH_QT_COMPONENTS\s+(.*?)\)", cmake, re.S)
    if not match:
        return None
    components = [token for token in match.group(1).split() if re.fullmatch(r"[A-Za-z0-9]+", token)]
    return components or None


def validate_windows_declarations(root, violations):
    """Keep the Windows runtime declarations complete for the linked build.

    The validator is the only static gate for a windeployqt failure, so every
    component DLL the build links and every QML module the runtime needs must
    be declared there.
    """
    script = read(root, WINDOWS_VALIDATOR)
    if script is None:
        violations.append(f"missing {WINDOWS_VALIDATOR}")
        return
    components = linked_qt_components(root)
    if components is None:
        violations.append("CMakeLists.txt: OMEGAMORPH_QT_COMPONENTS could not be read")
        return
    for component in components:
        entry = f'"Qt6{component}.dll"'
        if entry not in script:
            violations.append(
                f"{WINDOWS_VALIDATOR}: missing required runtime declaration {entry} "
                "(CMake links this component; a partial windeployqt must not pass)"
            )
    for module in WINDOWS_REQUIRED_QML_MODULES:
        entry = f'"qml\\{module}"'
        if entry not in script:
            violations.append(f"{WINDOWS_VALIDATOR}: missing deployed QML module declaration {entry}")


def validate(root, product_id=None):
    root = root.resolve()
    violations = []
    if not (root / "packaging").is_dir():
        return ["packaging directory is missing"]
    try:
        product = configured_product_id(root, product_id)
    except (OSError, ValueError) as error:
        violations.append(f"configured product scheme: {error}")
        product = "secondary"
    schemes = expected_schemes(product)

    validate_android(root, schemes, violations)
    validate_plist(root, APPLE, schemes, violations, require_microphone=True)
    validate_plist(
        root, MACOS_PLIST, schemes, violations,
        require_microphone=False, allow_product_template=True,
        product_scheme=product_uri_scheme(product),
    )
    validate_desktop_file(root, LINUX_DESKTOP, schemes, violations)
    validate_desktop_file(root, OPENBSD_DESKTOP, schemes, violations)
    validate_linux_desktop_installer(root, schemes, violations)

    platform_rules = {
        "windows": (
            "packaging/windows/package.ps1",
            "packaging/windows/validate-package.ps1",
            ("windeployqt", "livekit.dll", "livekit_ffi.dll", "--verify-qml", "UNVERIFIED", "relocation"),
            "packaging/windows/README.md",
            ("No Windows build, package run, signing step, or device verification has been performed", "not production-verified"),
        ),
        "macos": (
            "packaging/macos/package.sh",
            "packaging/macos/validate_bundle.py",
            ("macdeployqt", "liblivekit.dylib", "liblivekit_ffi.dylib", "--verify-qml", "notarytool", "@rpath"),
            "packaging/macos/README.md",
            ("implemented but not verified on macOS", "not proof of clean-machine"),
        ),
        "linux": (
            "packaging/linux/package.sh",
            "packaging/linux/validate-runtime.sh",
            ("liblivekit_ffi", "--verify-qml", "relocat", "QtQuick/Controls", "libqoffscreen.so"),
            "packaging/linux/README.md",
            ("Same-host relocation is not clean-machine evidence", "not"),
        ),
        "openbsd": (
            "packaging/openbsd/package.sh",
            "packaging/openbsd/README.md",
            ("pkg_create", "--verify-qml", "not an official OpenBSD port", "dependency-incomplete"),
            "packaging/openbsd/README.md",
            ("unsigned", "not", "no automatic source build"),
        ),
    }
    for platform, (script, companion, needles, readme, evidence_needles) in platform_rules.items():
        script_text = require_text(root, script, (), violations)
        companion_text = require_text(root, companion, (), violations)
        combined = script_text + "\n" + companion_text
        for needle in needles:
            if needle not in combined:
                violations.append(f"{platform}: missing {needle!r}")
        readme_text = require_text(root, readme, (), violations)
        for needle in evidence_needles:
            if needle not in readme_text:
                violations.append(f"{platform}: unsupported-platform evidence is missing {needle!r}")
        for relative in (script, companion):
            text = read(root, relative) or ""
            for placeholder in ("TODO", "FIXME", "PLACEHOLDER"):
                if placeholder in text:
                    violations.append(f"{relative}: unresolved {placeholder}")
        for license_name in LICENSES:
            license_path = root / "packaging" / platform / "licenses" / license_name
            if not license_path.is_file() or license_path.stat().st_size < 128:
                violations.append(f"{platform}: missing or truncated license {license_name}")
        for qt_notice in ("LGPL-3.0-only.txt", "GPL-3.0-only.txt", "Qt-GPL-exception-1.0.txt"):
            qt_path = root / "packaging" / platform / "licenses" / "Qt" / qt_notice
            if not qt_path.is_file() or qt_path.stat().st_size < 128:
                violations.append(f"{platform}: missing or truncated Qt notice {qt_notice}")

    linux_packager = read(root, "packaging/linux/package.sh") or ""
    validate_windows_declarations(root, violations)
    for needle in ("patchelf", "$ORIGIN/../lib", "$PACKAGE_ROOT/libexec/OmegaMorph"):
        if needle not in linux_packager:
            violations.append(
                "packaging/linux/package.sh: packaged executable RUNPATH rewrite is missing "
                f"{needle!r}; LD_LIBRARY_PATH must not hide a build-host RUNPATH"
            )

    forbidden_artifacts = {"Qt" + "Web" + "Engine" + "Process", "chrome" + "-sandbox", "resources" + ".pak"}
    for path in (root / "packaging").rglob("*"):
        if path.is_file() and path.name in forbidden_artifacts:
            violations.append(f"browser runtime artifact: {path.relative_to(root)}")
        if path.is_file() and path.suffix == ".sh" and path.stat().st_mode & 0o111 == 0:
            violations.append(f"non-executable packaging script: {path.relative_to(root)}")

    cmake = read(root, "CMakeLists.txt") or ""
    for needle in ("packaging/android/AndroidManifest.xml", "packaging/macos/Info.plist"):
        if needle not in cmake:
            violations.append(f"CMakeLists.txt: missing integration for {needle}")
    for setting in ("DECART_INSTALL OFF", "IXWEBSOCKET_INSTALL OFF", "JSON_Install OFF"):
        if setting not in cmake:
            violations.append(
                f"CMakeLists.txt: dependency development installs must be disabled ({setting})"
            )
    return violations


def selftest(project_root, product_id=None):
    product = configured_product_id(project_root, product_id)
    baseline = validate(project_root, product)
    if baseline:
        raise AssertionError(f"clean tree failed: {baseline}")

    def copy_fixture(destination):
        destination.mkdir(parents=True)
        shutil.copytree(project_root / "packaging", destination / "packaging")
        shutil.copy2(project_root / "CMakeLists.txt", destination / "CMakeLists.txt")
        source_env = project_root / ".env"
        if source_env.is_file():
            shutil.copy2(source_env, destination / ".env")

    def replace(relative, old, new):
        def mutate(fixture):
            path = fixture / relative
            text = path.read_text(encoding="utf-8")
            if old not in text:
                raise AssertionError(f"self-test fixture lacks mutation token {old!r} in {relative}")
            path.write_text(text.replace(old, new, 1), encoding="utf-8")
        return mutate

    def replace_last(relative, old, new):
        def mutate(fixture):
            path = fixture / relative
            text = path.read_text(encoding="utf-8")
            if old not in text:
                raise AssertionError(f"self-test fixture lacks mutation token {old!r} in {relative}")
            head, separator, tail = text.rpartition(old)
            path.write_text(head + new + tail, encoding="utf-8")
        return mutate

    cases = [
        ("missing-microphone", replace(ANDROID, "android.permission.RECORD_AUDIO", "android.permission.REMOVED"), "RECORD_AUDIO"),
        ("placeholder", lambda fixture: (fixture / "packaging/windows/package.ps1").write_text(
            (fixture / "packaging/windows/package.ps1").read_text(encoding="utf-8") + "\nTODO\n", encoding="utf-8"), "TODO"),
        ("windows-undeclared-qt-component", lambda fixture: (fixture / WINDOWS_VALIDATOR).write_text(
            (fixture / WINDOWS_VALIDATOR).read_text(encoding="utf-8").replace(
                '"Qt6Concurrent.dll",', '"Qt6ConcurrentREMOVED.dll",', 1), encoding="utf-8"),
         "missing required runtime declaration \"Qt6Concurrent.dll\""),
        ("windows-undeclared-qml-module", lambda fixture: (fixture / WINDOWS_VALIDATOR).write_text(
            (fixture / WINDOWS_VALIDATOR).read_text(encoding="utf-8").replace(
                '"qml\\QtQuick\\Controls\\Basic",', '"qml\\QtQuick\\Controls\\BasicREMOVED",', 1),
            encoding="utf-8"),
         "missing deployed QML module declaration \"qml\\QtQuick\\Controls\\Basic\""),
        ("truncated-license", lambda fixture: (fixture / "packaging/linux/licenses/Decart.txt").write_text("short", encoding="utf-8"), "truncated license"),
        ("missing-qt-notice", lambda fixture: (fixture / "packaging/linux/licenses/Qt/LGPL-3.0-only.txt").unlink(), "missing or truncated Qt notice"),
        ("malformed-plist", lambda fixture: (fixture / APPLE).write_text("not xml", encoding="utf-8"), "invalid property list"),
        ("missing-plist", lambda fixture: (fixture / APPLE).unlink(), APPLE),
        ("missing-configured-android-scheme", replace(ANDROID, f'android:scheme="{product}"', 'android:scheme="foreign"'), "URL schemes must be exactly"),
        ("missing-configured-apple-scheme", replace_last(APPLE, f"<string>{product}</string>", "<string>foreign</string>"), "URL schemes must be exactly"),
        ("missing-configured-macos-scheme", replace_last(MACOS_PLIST, "<string>${OMEGAMORPH_PRODUCT_ID}</string>", "<string>foreign</string>"), "URL schemes must be exactly"),
        ("missing-configured-linux-mime", replace(LINUX_DESKTOP, f"x-scheme-handler/{product};", ""), "MimeType URL handlers must be exactly"),
        ("missing-configured-openbsd-mime", replace(OPENBSD_DESKTOP, f"x-scheme-handler/{product};", ""), "MimeType URL handlers must be exactly"),
        ("missing-configured-xdg-registration", replace(
            LINUX_DESKTOP_INSTALLER,
            f"xdg-mime default omegamorph.desktop x-scheme-handler/{product}",
            "xdg-mime default omegamorph.desktop x-scheme-handler/foreign",
        ), "xdg-mime registrations must be exactly"),
        ("missing-runpath-rewrite", lambda fixture: (fixture / "packaging/linux/package.sh").write_text(
            (fixture / "packaging/linux/package.sh").read_text(encoding="utf-8")
            .replace("patchelf", "patchelf-unavailable")
            .replace("$ORIGIN/../lib", "build-host/lib"),
            encoding="utf-8"), "RUNPATH rewrite"),
        ("dependency-development-install", replace("CMakeLists.txt", "DECART_INSTALL OFF", "DECART_INSTALL ON"), "development installs"),
        ("unsupported-platform-claim", replace("packaging/macos/README.md", "implemented but not verified on macOS", "verified on macOS"), "unsupported-platform evidence"),
        ("invalid-product-id", lambda fixture: (fixture / ".env").write_text(
            "OMEGAMORPH_PRODUCT_ID=1bad\n", encoding="utf-8"), "configured product"),
    ]

    def omit_product_scheme(fixture):
        android = fixture / ANDROID
        android_text = android.read_text(encoding="utf-8")
        start = android_text.find("<!-- Backend return for the configured product;")
        end = android_text.find("</intent-filter>", start)
        if start >= 0 and end >= 0:
            android_text = android_text[:start] + android_text[end + len("</intent-filter>"):]
        android.write_text(android_text, encoding="utf-8")
        for relative, token in ((APPLE, "<string>secondary</string>"),
                                 (MACOS_PLIST, f"<string>{PRODUCT_PLACEHOLDER}</string>")):
            path = fixture / relative
            if relative == MACOS_PLIST:
                path.write_text(
                    path.read_text(encoding="utf-8").replace(f"        {token}\n", ""),
                    encoding="utf-8",
                )
                continue
            text = path.read_text(encoding="utf-8")
            url_block_position = text.find("<key>CFBundleURLTypes</key>")
            token_position = text.find(token, url_block_position)
            if url_block_position >= 0 and token_position >= 0:
                block_start = text.rfind("<dict>", url_block_position, token_position)
                block_end = text.find("</dict>", token_position)
                if block_start >= 0 and block_end >= 0:
                    text = text[:block_start] + text[block_end + len("</dict>"):]
            path.write_text(text, encoding="utf-8")
        for relative in (LINUX_DESKTOP, OPENBSD_DESKTOP):
            path = fixture / relative
            path.write_text(path.read_text(encoding="utf-8").replace(
                "x-scheme-handler/omegamorph;x-scheme-handler/secondary;",
                "x-scheme-handler/omegamorph;",
            ), encoding="utf-8")
        installer = fixture / LINUX_DESKTOP_INSTALLER
        installer.write_text("\n".join(
            line for line in installer.read_text(encoding="utf-8").splitlines()
            if "x-scheme-handler/secondary" not in line
        ) + "\n", encoding="utf-8")

    def render_product_scheme(fixture, scheme):
        for path in (fixture / "packaging").rglob("*"):
            if not path.is_file() or path.suffix not in {".sh", ".xml", ".plist", ".desktop"}:
                continue
            try:
                path.write_text(path.read_text(encoding="utf-8").replace("secondary", scheme), encoding="utf-8")
            except UnicodeDecodeError:
                pass

    product_policy_cases = (
        ("uri-invalid-64-char", "p" * 64, ("omegamorph",), False),
        ("uri-invalid-underscore", "valid_product", ("omegamorph",), False),
        ("uppercase-off-is-valid-scheme", "OFF", ("omegamorph", "off"), True),
        ("default-secondary", None, ("omegamorph", "secondary"), True),
    )
    with tempfile.TemporaryDirectory(prefix="omegamorph-packaging-selftest-") as temporary:
        fixture_root = Path(temporary)
        for name, mutate, expected in cases:
            fixture = fixture_root / name
            copy_fixture(fixture)
            mutate(fixture)
            # The invalid-configuration case deliberately supplies no override;
            # all other cases retain the resolved deployment configuration.
            override = None if name == "invalid-product-id" else product
            found = validate(fixture, override)
            if not any(expected in violation for violation in found):
                raise AssertionError(f"{name} was not caught by {expected!r}: {found}")

        for name, product, schemes, uses_product_declarations in product_policy_cases:
            fixture = fixture_root / name
            copy_fixture(fixture)
            if product is None:
                (fixture / ".env").unlink(missing_ok=True)
                (fixture / ".env.example").unlink(missing_ok=True)
            else:
                (fixture / ".env").write_text(
                    f"OMEGAMORPH_PRODUCT_ID={product}\n", encoding="utf-8",
                )
            if uses_product_declarations:
                render_product_scheme(fixture, schemes[-1])
            else:
                omit_product_scheme(fixture)
            expected_product = "secondary" if product is None else product.lower()
            resolved = configured_product_id(fixture)
            if resolved != expected_product or expected_schemes(resolved) != schemes:
                raise AssertionError(
                    f"{name}: product policy mismatch: product={resolved!r} "
                    f"schemes={expected_schemes(resolved)!r} expected={schemes!r}"
                )
            found = validate(fixture)
            if found:
                raise AssertionError(f"{name}: URI policy fixture failed: {found}")
    return len(cases) + len(product_policy_cases)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path)
    parser.add_argument("--product-id", help="configured product URL scheme (defaults to .env/.env.example, then secondary)")
    parser.add_argument("--selftest", action="store_true")
    arguments = parser.parse_args()
    project_root = Path(__file__).resolve().parents[1]
    if arguments.selftest:
        count = selftest(project_root, arguments.product_id)
        print(f"SELFTEST PASS: {count} packaging validation classes verified")
        return 0
    if arguments.root is None:
        parser.error("--root is required unless --selftest is used")
    root = arguments.root.resolve()
    violations = validate(root, arguments.product_id)
    print(f"omegamorph-packaging: {root}")
    for violation in violations:
        print(f"VIOLATION: {violation}")
    if violations:
        print(f"FAIL: {len(violations)} packaging violations")
        return 1
    product = configured_product_id(root, arguments.product_id)
    print(f"PASS: packaging metadata and safeguards; URL schemes={','.join(expected_schemes(product))}; static host-side evidence only")
    return 0


if __name__ == "__main__":
    sys.exit(main())
