#!/usr/bin/env python3
"""Focused Android manifest/configure/static packaging audit.

This uses host-side XML and CMake script checks only. It does not build an APK/AAB,
launch an emulator, register a scheme at runtime, or verify a physical device.
"""

import argparse
import struct
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

ANDROID_NS = "{" + "http:" + "//schemas.android.com/apk/res/android}"
GENERATOR = "packaging/android/ConfigureManifest.cmake"
MANIFEST = "packaging/android/AndroidManifest.xml"
SUPPORTED_ABIS = {"arm64-v8a", "armeabi-v7a", "x86", "x86_64"}
URI_SCHEME_PATTERN = re.compile(r"^[a-z][a-z0-9+.-]*$")
PRODUCT_ID_METADATA = "org.omegamorph.app.configured_product_id"
PRODUCT_SCHEME_METADATA = "org.omegamorph.app.product_uri_scheme"
PRODUCT_POLICY_METADATA = "org.omegamorph.app.product_uri_policy"
ACTIVITY_CLASS = "org.omegamorph.app.OmegaMorphActivity"
ACTIVITY_JAVA = "packaging/android/src/org/omegamorph/app/OmegaMorphActivity.java"
JNI_RECEIVER = "Java_org_omegamorph_app_OmegaMorphActivity_nativeUrlReceived"
LAUNCHER_ICON = "@mipmap/ic_launcher"
LAUNCHER_ICON_BUCKETS = (
    ("mdpi", 48), ("hdpi", 72), ("xhdpi", 96), ("xxhdpi", 144), ("xxxhdpi", 192),
)


def require(condition, message):
    if not condition:
        raise AssertionError(message)


def configured_product(root):
    product = None
    env_path = root / ".env"
    if env_path.is_file():
        matches = []
        for line in env_path.read_text(encoding="utf-8").splitlines():
            match = re.match(r"^\s*(?:export\s+)?OMEGAMORPH_PRODUCT_ID\s*=\s*(.*?)\s*$", line)
            if match:
                value = re.sub(r"\s+#.*$", "", match.group(1)).strip()
                if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
                    value = value[1:-1]
                matches.append(value)
        require(len(matches) <= 1, "duplicate OMEGAMORPH_PRODUCT_ID in .env")
        if matches:
            product = matches[0]
    return product if product is not None else "secondary"


def generate(root, output, *, product=None, env_file=None, extra=()):
    cmake = shutil.which("cmake")
    require(cmake is not None, "cmake is required")
    command = [cmake]
    if product is not None:
        command.append(f"-DOMEGAMORPH_PRODUCT_ID={product}")
    else:
        require(env_file is not None, "an env file is required when product is omitted")
        command.append(f"-DOMEGAMORPH_ENV_FILE={Path(env_file).resolve()}")
    command.extend(f"-D{name}={value}" for name, value in extra)
    command.extend([
        f"-DOMEGAMORPH_ANDROID_MANIFEST={Path(output).resolve()}",
        "-P",
        str(root / GENERATOR),
    ])
    return subprocess.run(command, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False)


def generate_ok(root, output, **kwargs):
    result = generate(root, output, **kwargs)
    require(result.returncode == 0, f"manifest generation failed:\n{result.stdout}")
    require(Path(output).is_file(), "generator did not create AndroidManifest.xml")
    return result.stdout


def generate_rejected(root, output, expected, **kwargs):
    result = generate(root, output, **kwargs)
    require(result.returncode != 0, f"invalid configuration was accepted:\n{result.stdout}")
    require(expected in result.stdout, f"failure did not mention {expected!r}:\n{result.stdout}")
    require(not Path(output).exists(), "failed generation left a manifest behind")


def product_uri_scheme(product_id):
    normalized = product_id.lower()
    if len(normalized) <= 63 and URI_SCHEME_PATTERN.fullmatch(normalized):
        return normalized
    return ""


def product_uri_policy(product_id):
    scheme = product_uri_scheme(product_id)
    if scheme == "omegamorph":
        return "omegamorph-only-product-is-omegamorph"
    if scheme:
        return "omegamorph-and-product"
    return "omegamorph-only-product-uri-invalid"


def expected_schemes(product_id):
    scheme = product_uri_scheme(product_id)
    return ["omegamorph"] + ([scheme] if scheme and scheme != "omegamorph" else [])


def validate_manifest(path, product):
    violations = []

    def check(condition, message):
        if not condition:
            violations.append(message)

    try:
        root = ET.parse(path).getroot()
    except (ET.ParseError, OSError) as error:
        return [f"invalid manifest: {error}"]
    text = Path(path).read_text(encoding="utf-8")
    check(root.tag == "manifest", "root is not <manifest>")
    check(root.get("package") == "org.omegamorph.app", "wrong application package")
    check(root.get(ANDROID_NS + "versionCode") == "1", "wrong versionCode")
    check(root.get(ANDROID_NS + "versionName") == "1.0.0", "wrong versionName")
    sdk = root.find("uses-sdk")
    check(sdk is not None, "uses-sdk is missing")
    if sdk is not None:
        check(sdk.get(ANDROID_NS + "minSdkVersion") == "28", "minSdkVersion must be 28")
        check(sdk.get(ANDROID_NS + "targetSdkVersion") == "37", "targetSdkVersion must be 37")
    permissions = {item.get(ANDROID_NS + "name") for item in root.findall("uses-permission")}
    check(permissions == {
        "android.permission.CAMERA",
        "android.permission.RECORD_AUDIO",
        "android.permission.INTERNET",
    }, f"unexpected permission set: {sorted(permissions)}")
    features = {
        item.get(ANDROID_NS + "name"): item.get(ANDROID_NS + "required")
        for item in root.findall("uses-feature")
    }
    check(features == {
        "android.hardware.camera": "false",
        "android.hardware.camera.any": "false",
        "android.hardware.camera.autofocus": "false",
        "android.hardware.microphone": "false",
    }, f"camera/microphone features must be optional: {features}")
    for marker in ("<!-- %%INSERT_PERMISSIONS -->", "<!-- %%INSERT_FEATURES -->"):
        check(marker in text, f"Qt merge marker is missing: {marker}")

    applications = root.findall("application")
    check(len(applications) == 1, "expected one application")
    if len(applications) != 1:
        return violations
    application = applications[0]
    check(application.get(ANDROID_NS + "name") == "org.qtproject.qt.android.bindings.QtApplication", "wrong QtApplication")
    check(application.get(ANDROID_NS + "icon") == LAUNCHER_ICON,
          f"application icon must be {LAUNCHER_ICON}")
    check(application.get(ANDROID_NS + "usesCleartextTraffic") == "false", "cleartext traffic must be disabled")
    check(application.get(ANDROID_NS + "extractNativeLibs") == "true", "Qt native libraries must be extractable")
    check(application.get(ANDROID_NS + "hardwareAccelerated") == "true", "hardware acceleration is disabled")
    metadata = {
        item.get(ANDROID_NS + "name"): item.get(ANDROID_NS + "value")
        for item in application.findall("meta-data")
    }
    check(metadata.get("android.app.extract_android_style") == "minimal", "Qt Quick style extraction must be minimal")
    expected_product_scheme = product_uri_scheme(product)
    check(metadata.get(PRODUCT_ID_METADATA) == product,
          f"configured product ID metadata must preserve {product!r}")
    check(metadata.get(PRODUCT_SCHEME_METADATA) == expected_product_scheme,
          f"product URI scheme metadata must be {expected_product_scheme!r}")
    check(metadata.get(PRODUCT_POLICY_METADATA) == product_uri_policy(product),
          f"URI policy metadata must be {product_uri_policy(product)!r}")

    activities = application.findall("activity")
    check(len(activities) == 1, "expected exactly one activity")
    if len(activities) != 1:
        return violations
    activity = activities[0]
    check(activity.get(ANDROID_NS + "name") == ACTIVITY_CLASS,
          f"activity must be the packaged subclass {ACTIVITY_CLASS}")
    check(activity.get(ANDROID_NS + "exported") == "true", "QtActivity must be exported")
    check(activity.get(ANDROID_NS + "launchMode") == "singleTop", "QtActivity must use singleTop")
    config_changes = set((activity.get(ANDROID_NS + "configChanges") or "").split("|"))
    check({"mcc", "mnc", "density", "orientation", "screenSize"}.issubset(config_changes), "Qt configChanges are incomplete")
    activity_metadata = {
        item.get(ANDROID_NS + "name"): item.get(ANDROID_NS + "value")
        for item in activity.findall("meta-data")
    }
    check(activity_metadata.get("android.app.lib_name") == "OmegaMorph", "android.app.lib_name must be OmegaMorph")
    check(activity_metadata.get("android.app.background_running") == "false", "background_running must remain false")

    filters = activity.findall("intent-filter")
    launcher = [item for item in filters if any(
        action.get(ANDROID_NS + "name") == "android.intent.action.MAIN"
        for action in item.findall("action")
    )]
    check(len(launcher) == 1, "expected one MAIN/LAUNCHER filter")
    if launcher:
        categories = {item.get(ANDROID_NS + "name") for item in launcher[0].findall("category")}
        check("android.intent.category.LAUNCHER" in categories, "LAUNCHER category is missing")

    view_filters = []
    declared = []
    for intent_filter in filters:
        check(intent_filter.get(ANDROID_NS + "autoVerify") != "true", "custom schemes must not claim verified App Links")
        actions = {item.get(ANDROID_NS + "name") for item in intent_filter.findall("action")}
        if "android.intent.action.VIEW" not in actions:
            continue
        view_filters.append(intent_filter)
        categories = {item.get(ANDROID_NS + "name") for item in intent_filter.findall("category")}
        check(categories == {
            "android.intent.category.DEFAULT",
            "android.intent.category.BROWSABLE",
        }, f"VIEW categories are wrong: {sorted(categories)}")
        for data in intent_filter.findall("data"):
            scheme = data.get(ANDROID_NS + "scheme")
            if scheme:
                declared.append(scheme)

    schemes = expected_schemes(product)
    check(declared == schemes, f"scheme declarations must be {schemes}, found {declared}")

    def data_items(scheme=None, host=None):
        found = []
        for intent_filter in view_filters:
            filter_schemes = {
                data.get(ANDROID_NS + "scheme")
                for data in intent_filter.findall("data")
                if data.get(ANDROID_NS + "scheme")
            }
            if scheme is not None and scheme not in filter_schemes:
                continue
            for data in intent_filter.findall("data"):
                if host is not None and data.get(ANDROID_NS + "host") != host:
                    continue
                found.append(data)
        return found

    legacy = data_items("omegamorph", "payment")
    check(any(item.get(ANDROID_NS + "scheme") == "omegamorph"
              and item.get(ANDROID_NS + "pathPrefix") == "/" for item in legacy),
          "omegamorph legacy payment/{orderId} filter is missing")
    app_returns = data_items("omegamorph", "payments")
    check(any(item.get(ANDROID_NS + "path") == "/return" for item in app_returns),
          "omegamorph backend payments/return filter is missing")
    if expected_product_scheme:
        product_returns = data_items(expected_product_scheme, "payments")
        check(any(item.get(ANDROID_NS + "path") == "/return" for item in product_returns),
              f"{expected_product_scheme} backend payments/return filter is missing")
        if expected_product_scheme != "omegamorph":
            check(any(item.get(ANDROID_NS + "scheme") == expected_product_scheme
                      and item.get(ANDROID_NS + "path") == "/return" for item in product_returns),
                  "configured product must have an explicit backend-return scheme")
            check(not data_items(expected_product_scheme, "payment"),
                  "product scheme must not declare the legacy payment form")
    else:
        check(all(data.get(ANDROID_NS + "scheme") != product for data in root.findall(".//data")),
              "URI-invalid product ID must not produce a bogus scheme handler")
    check(all(data.get(ANDROID_NS + "scheme") not in {"http", "https"} for data in root.findall(".//data")),
          "HTTP(S) must not be registered as a custom payment scheme")
    return violations


def png_facts(path):
    """Return (width, height, depth, color_type) after verifying the chunk CRCs."""
    import binascii
    import struct
    data = path.read_bytes()
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        raise ValueError("not a PNG")
    offset = 8
    ihdr = None
    saw_end = False
    while offset < len(data):
        if offset + 12 > len(data):
            raise ValueError("truncated PNG chunk")
        length = struct.unpack_from(">I", data, offset)[0]
        end = offset + 12 + length
        if end > len(data):
            raise ValueError("truncated PNG payload")
        kind = data[offset + 4:offset + 8]
        payload = data[offset + 8:offset + 8 + length]
        expected_crc = struct.unpack_from(">I", data, offset + 8 + length)[0]
        actual_crc = binascii.crc32(kind)
        actual_crc = binascii.crc32(payload, actual_crc) & 0xFFFFFFFF
        if actual_crc != expected_crc:
            raise ValueError(f"bad {kind.decode('ascii', 'replace')} chunk CRC")
        if kind == b"IHDR":
            if ihdr is not None or length != 13:
                raise ValueError("invalid IHDR")
            ihdr = struct.unpack(">IIBBBBB", payload)
        elif kind == b"IEND":
            saw_end = True
            if end != len(data):
                raise ValueError("trailing data after IEND")
        offset = end
    if ihdr is None or not saw_end:
        raise ValueError("missing IHDR or IEND")
    width, height, depth, color = ihdr[0], ihdr[1], ihdr[2], ihdr[3]
    if ihdr[4] != 0 or ihdr[5] != 0 or ihdr[6] != 0:
        raise ValueError("unsupported PNG encoding")
    return width, height, depth, color


def validate_java_activity_wiring(root):
    """Verify the manifest activity matches the packaged Java subclass and JNI
    receiver declared by the read-only native deep-link code."""
    violations = []

    def check(condition, message):
        if not condition:
            violations.append(message)

    java_path = root / ACTIVITY_JAVA
    check(java_path.is_file(), f"missing packaged activity subclass source: {ACTIVITY_JAVA}")
    if java_path.is_file():
        java_text = java_path.read_text(encoding="utf-8")
        check("package org.omegamorph.app;" in java_text,
              "activity subclass must use the application Java package org.omegamorph.app")
        check(re.search(r"class\s+OmegaMorphActivity\s+extends\s+[^\{]*QtActivity", java_text) is not None,
              "OmegaMorphActivity must extend QtActivity so the Qt binding is unchanged")
        check(re.search(r"native\s+void\s+nativeUrlReceived\s*\(\s*String", java_text) is not None,
              "activity subclass must declare the native nativeUrlReceived(String) receiver")
        check("onNewIntent" in java_text,
              "activity subclass must override onNewIntent for warm singleTop delivery")
        for needle in ("ACTION_VIEW", "getData", "nativeUrlReceived("):
            check(needle in java_text, f"warm-intent forwarding is missing {needle}")

    platform = root / "src/core/PlatformServices.cpp"
    if platform.is_file():
        platform_text = platform.read_text(encoding="utf-8")
        check(JNI_RECEIVER in platform_text,
              f"native JNI receiver symbol must remain {JNI_RECEIVER}")
    else:
        violations.append(f"native deep-link receiver source is missing: {platform}")
    return violations


def validate_launcher_icons(root):
    violations = []
    res_dir = root / "packaging/android/res"
    for density, pixels in LAUNCHER_ICON_BUCKETS:
        directory = res_dir / f"mipmap-{density}"
        path = directory / "ic_launcher.png"
        if not path.is_file():
            violations.append(f"missing launcher icon {path}")
            continue
        try:
            width, height, depth, color = png_facts(path)
            if (width, height) != (pixels, pixels):
                violations.append(f"{path}: expected {pixels}x{pixels} pixels, got {width}x{height}")
            if depth != 8 or color != 2:
                violations.append(f"{path}: expected opaque 8-bit RGB PNG (IHDR depth=8, color=2)")
        except (OSError, ValueError, struct.error) as error:
            violations.append(f"{path}: invalid PNG: {error}")
        extra = sorted(item.name for item in directory.iterdir() if item.name != "ic_launcher.png")
        if extra:
            violations.append(f"{directory}: undeclared launcher resources: {extra}")
    return violations


def validate_static_wiring(root):
    violations = []

    def check(condition, message):
        if not condition:
            violations.append(message)

    cmake = (root / "CMakeLists.txt").read_text(encoding="utf-8")
    check("QT_ANDROID_PACKAGE_SOURCE_DIR" in cmake and "packaging/android" in cmake,
          "Qt Android package-source overlay is not wired")
    # The top-level Android branch copies the packaged Java activity subclass
    # into the build-tree overlay and reconfigures when it changes. The
    # launcher icon res/ tree is mirrored by ConfigureManifest.cmake.
    check('file(COPY "${CMAKE_CURRENT_SOURCE_DIR}/packaging/android/src"' in cmake
          and 'DESTINATION "${OMEGAMORPH_ANDROID_PACKAGE_SOURCE_DIR}")' in cmake,
          "top-level Android branch must copy packaging/android/src into the package overlay")
    check("CMAKE_CONFIGURE_DEPENDS" in cmake and "packaging/android/src" in cmake
          and "packaging/android/res" in cmake,
          "Android src and res trees must be tracked via CMAKE_CONFIGURE_DEPENDS")
    configure = (root / GENERATOR).read_text(encoding="utf-8")
    check("foreach(_OMEGAMORPH_ANDROID_OVERLAY_ITEM res)" in configure
          and "file(COPY \"${_OMEGAMORPH_ANDROID_DIR}/${_OMEGAMORPH_ANDROID_OVERLAY_ITEM}\"" in configure,
          "ConfigureManifest.cmake must mirror the launcher icon res/ tree into the package overlay")
    check(re.search(r"target_sources\(OmegaMorph\s+PRIVATE\s+resources/resources\.qrc\s*\)", cmake) is not None,
          "resources.qrc is not compiled into OmegaMorph")
    check("qt_add_qml_module(OmegaMorph" in cmake, "QML module is not compiled into OmegaMorph")

    qrc_path = root / "resources/resources.qrc"
    try:
        qrc = ET.parse(qrc_path).getroot()
        files = qrc.findall(".//file")
        check(len(files) > 0, "resources.qrc is empty")
        for item in files:
            relative = item.text or ""
            check(bool(relative) and not relative.startswith("/") and ".." not in Path(relative).parts,
                  f"unsafe qrc path: {relative!r}")
            check((qrc_path.parent / relative).is_file(), f"missing local qrc asset: {relative}")
            check(bool(item.get("alias")), f"qrc asset lacks a stable alias: {relative}")
    except (ET.ParseError, OSError) as error:
        violations.append(f"invalid resources.qrc: {error}")

    platform = (root / "src/core/PlatformServices.cpp").read_text(encoding="utf-8")
    for needle in (
        'host == QLatin1String("payment")',
        'host == QLatin1String("payments")',
        'url.path(QUrl::FullyEncoded) != QLatin1String("/return")',
        'scheme != QLatin1String("omegamorph")',
        'key == QLatin1String("order_id")',
        'key == QLatin1String("reference")',
    ):
        check(needle in platform, f"native payment parser is missing {needle}")
    check("does not register OmegaMorph with the operating system" in platform,
          "runtime code no longer states that setUrlHandler is not OS registration")

    backend = root.parents[1] / "backend/src/routes/payments.rs"
    check(backend.is_file(), f"backend return source is missing: {backend}")
    if backend.is_file():
        backend_text = backend.read_text(encoding="utf-8")
        check('format!("{scheme}://payments/return")' in backend_text,
              "backend bare payments/return form changed")
        check('format!("{scheme}://payments/return?reference={out}&order_id={oid}")' in backend_text,
              "backend order_id/reference return form changed")
    return violations


def run_audit(root, work_parent, selftest):
    require((root / GENERATOR).is_file(), f"missing {GENERATOR}")
    require((root / MANIFEST).is_file(), f"missing {MANIFEST}")
    work_parent.mkdir(parents=True, exist_ok=True)
    classes = 0
    with tempfile.TemporaryDirectory(prefix="omegamorph-android-", dir=work_parent) as temporary:
        work = Path(temporary)
        product = configured_product(root)
        generated = work / "current/AndroidManifest.xml"
        generate_ok(root, generated, env_file=root / ".env")
        require(generated.read_bytes() == (root / MANIFEST).read_bytes(),
                "checked-in AndroidManifest.xml is stale; run ConfigureManifest.cmake")
        violations = validate_manifest(root / MANIFEST, product)
        require(not violations, f"configured manifest violations: {violations}")
        classes += 1
        print(f"PASS: configured manifest and exact schemes ({', '.join(expected_schemes(product))})")

        violations = validate_java_activity_wiring(root)
        require(not violations, f"activity/JNI wiring violations: {violations}")
        classes += 1
        print("PASS: packaged OmegaMorphActivity subclass matches the native JNI receiver")

        violations = validate_launcher_icons(root)
        require(not violations, f"launcher icon violations: {violations}")
        classes += 1
        print("PASS: launcher icon is declared and every mipmap bucket is opaque and size-exact")

        violations = validate_static_wiring(root)
        require(not violations, f"static wiring violations: {violations}")
        classes += 1
        print("PASS: backend return forms, native parser, qrc assets, and QML package wiring")

        if not selftest:
            return classes

        renamed_env = work / "renamed.env"
        renamed_env.write_text(
            "OMEGAMORPH_API_URL=http://127.0.0.1:3874\nexport OMEGAMORPH_PRODUCT_ID=\"RENAMED-SLOT\"\n",
            encoding="utf-8",
        )
        renamed = work / "renamed/AndroidManifest.xml"
        generate_ok(root, renamed, env_file=renamed_env)
        violations = validate_manifest(renamed, "RENAMED-SLOT")
        require(not violations, f"renamed product violations: {violations}")
        classes += 1
        print("PASS: all-uppercase product normalization (RENAMED-SLOT -> renamed-slot)")

        duplicate = work / "duplicate/AndroidManifest.xml"
        generate_ok(root, duplicate, product="omegamorph")
        violations = validate_manifest(duplicate, "omegamorph")
        require(not violations, f"duplicate-scheme violations: {violations}")
        classes += 1
        print("PASS: omegamorph product de-duplication")

        underscore = work / "underscore/AndroidManifest.xml"
        generate_ok(root, underscore, product="not_valid")
        violations = validate_manifest(underscore, "not_valid")
        require(not violations, f"underscore URI-ineligible product violations: {violations}")
        classes += 1
        print("PASS: valid underscore product generates explicit omegamorph-only metadata")

        scheme_63 = "a" * 63
        product_64 = "b" * 64
        length_63 = work / "length-63/AndroidManifest.xml"
        length_64 = work / "length-64/AndroidManifest.xml"
        generate_ok(root, length_63, product=scheme_63)
        generate_ok(root, length_64, product=product_64)
        require(not validate_manifest(length_63, scheme_63), "63-character URI scheme was rejected")
        require(not validate_manifest(length_64, product_64), "64-character product did not fall back cleanly")
        classes += 1
        print("PASS: 63-character scheme is included; 64-character product is omegamorph-only")

        default_env = work / "default.env"
        default_env.write_text("OMEGAMORPH_API_URL=http://127.0.0.1:3874\n", encoding="utf-8")
        default_manifest = work / "default/AndroidManifest.xml"
        generate_ok(root, default_manifest, env_file=default_env)
        require(not validate_manifest(default_manifest, "secondary"), "missing product did not default to secondary")
        classes += 1
        print("PASS: default product configuration")

        abi_manifest = work / "abis/AndroidManifest.xml"
        generate_ok(root, abi_manifest, product="secondary", extra=(
            ("QT_ANDROID_ABIS", ";".join(sorted(SUPPORTED_ABIS))),
            ("ANDROID_ABI", "arm64-v8a"),
            ("ANDROID_STL", "c++_shared"),
            ("ANDROID_PLATFORM", "android-28"),
            ("ANDROID_NATIVE_API_LEVEL", "28"),
        ))
        require(not validate_manifest(abi_manifest, "secondary"), "valid ABI/API settings failed")
        classes += 1
        print("PASS: supported ABI, shared-STL, and API-28 configure settings")

        for index, invalid in enumerate(("9lives", "a" * 65, "bad.scheme", "")):
            generate_rejected(root, work / f"invalid-{index}/AndroidManifest.xml", "1-64", product=invalid)
        for index, foreign in enumerate(("livemorph", "LM", "morph", "live-morph")):
            generate_rejected(root, work / f"foreign-{index}/AndroidManifest.xml",
                              "secondary product slot", product=foreign)
        classes += 1
        print("PASS: malformed, primary/foreign, and over-64 product IDs fail closed")

        duplicate_env = work / "duplicate.env"
        duplicate_env.write_text("OMEGAMORPH_PRODUCT_ID=secondary\nOMEGAMORPH_PRODUCT_ID=renamed\n", encoding="utf-8")
        generate_rejected(root, work / "duplicate-env/AndroidManifest.xml", "at most once", env_file=duplicate_env)
        classes += 1
        print("PASS: duplicate product configuration rejection")

        generate_rejected(root, work / "bad-abi/AndroidManifest.xml", "unsupported ABI",
                          product="secondary", extra=(("QT_ANDROID_ABIS", "arm64-v8a;mips"),))
        generate_rejected(root, work / "bad-stl/AndroidManifest.xml", "c++_shared",
                          product="secondary", extra=(("ANDROID_STL", "c++_static"),))
        generate_rejected(root, work / "bad-api/AndroidManifest.xml", "API 28",
                          product="secondary", extra=(("ANDROID_PLATFORM", "android-26"),))
        classes += 1
        print("PASS: unsupported ABI/STL/API settings fail closed")

        mutations = (
            ("payment-host", 'android:host="payments"', 'android:host="removed"', "backend payments/return"),
            ("minimum-sdk", 'android:minSdkVersion="28"', 'android:minSdkVersion="26"', "minSdkVersion"),
            ("exported", 'android:exported="true"', 'android:exported="false"', "must be exported"),
            ("microphone", "android.permission.RECORD_AUDIO", "android.permission.REMOVED", "permission set"),
            ("product-scheme-metadata", PRODUCT_SCHEME_METADATA, "org.omegamorph.app.removed_uri_scheme",
             "product URI scheme metadata"),
            ("activity-class", f'android:name="{ACTIVITY_CLASS}"',
             'android:name="org.qtproject.qt.android.bindings.QtActivity"',
             f"packaged subclass {ACTIVITY_CLASS}"),
            ("launcher-icon", f'android:icon="{LAUNCHER_ICON}"', 'android:icon="@mipmap/removed"',
             f"application icon must be {LAUNCHER_ICON}"),
        )
        for name, old, new, expected in mutations:
            mutated = work / f"mutation-{name}.xml"
            text = (root / MANIFEST).read_text(encoding="utf-8")
            require(old in text, f"mutation token is absent: {old}")
            mutated.write_text(text.replace(old, new, 1), encoding="utf-8")
            violations = validate_manifest(mutated, product)
            require(any(expected in violation for violation in violations),
                    f"mutation {name} was not caught by {expected!r}: {violations}")
        classes += 1
        print("PASS: negative XML fixtures catch return/SDK/export/microphone/URI-metadata/activity/icon regressions")
    return classes


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--work-dir", type=Path, help="parent for temporary configure fixtures")
    parser.add_argument("--selftest", action="store_true")
    arguments = parser.parse_args()
    root = arguments.root.resolve()
    try:
        if arguments.work_dir:
            work_parent = arguments.work_dir.resolve()
            count = run_audit(root, work_parent, arguments.selftest)
        else:
            with tempfile.TemporaryDirectory(prefix="omegamorph-android-parent-") as temporary:
                count = run_audit(root, Path(temporary), arguments.selftest)
    except (AssertionError, OSError) as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1
    print(f"ANDROID PACKAGING PASS: {count} validation classes; static/configure evidence only")
    return 0


if __name__ == "__main__":
    sys.exit(main())
