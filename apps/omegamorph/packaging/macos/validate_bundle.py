#!/usr/bin/env python3
"""Fail closed on incomplete or build-host-dependent OmegaMorph app bundles."""

import argparse
import configparser
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import subprocess
import sys

MACHO_MAGICS = {
    b"\xfe\xed\xfa\xce", b"\xce\xfa\xed\xfe",
    b"\xfe\xed\xfa\xcf", b"\xcf\xfa\xed\xfe",
    b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca",
    b"\xca\xfe\xba\xbf", b"\xbf\xba\xfe\xca",
}
LIVEKIT_LIBRARIES = ("liblivekit.dylib", "liblivekit_ffi.dylib")
PRODUCT_IDENTIFIER_PATTERN = re.compile(r"[A-Za-z][A-Za-z0-9_-]{0,63}")
URI_SCHEME_PATTERN = re.compile(r"[a-z][a-z0-9+.-]{0,62}")
PRIMARY_PRODUCT_IDENTIFIERS = {"livemorph", "lm", "morph", "live-morph"}
# The QML deployment closure the Linux runtime validator requires, plus the
# Basic control style (which both packagers' offscreen QML verification forces
# with QT_QUICK_CONTROLS_STYLE=Basic). macdeployqt deploys this same
# qmlimportscanner closure as linuxdeployqt, so the proven Linux set is the
# static contract for the unverified targets too.
REQUIRED_QML_DIRECTORIES = (
    "QtCore", "QtQml", "QtQml/Models", "QtQml/WorkerScript",
    "QtQuick", "QtQuick/Window", "QtQuick/Controls", "QtQuick/Controls/Basic",
    "QtQuick/Templates", "QtQuick/Layouts", "QtQuick/Dialogs", "QtQuick/Shapes",
    "QtMultimedia",
)
SYSTEM_PREFIXES = ("/usr/lib/", "/System/Library/")
STRIPPED_ENVIRONMENT = (
    "DYLD_LIBRARY_PATH", "DYLD_FRAMEWORK_PATH", "DYLD_FALLBACK_LIBRARY_PATH",
    "DYLD_FALLBACK_FRAMEWORK_PATH", "DYLD_INSERT_LIBRARIES", "QT_PLUGIN_PATH",
    "QT_QPA_PLATFORM_PLUGIN_PATH", "QML_IMPORT_PATH", "QML2_IMPORT_PATH",
)


def fail(message):
    raise RuntimeError(message)


def command_output(command):
    result = subprocess.run(
        [str(part) for part in command], check=False, text=True,
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
    )
    if result.returncode != 0:
        fail(f"Command failed ({result.returncode}): {' '.join(map(str, command))}\n{result.stdout}")
    return result.stdout


def inside(path, directory):
    try:
        path.relative_to(directory)
        return True
    except ValueError:
        return False


def is_macho(path):
    if not path.is_file():
        return False
    with path.open("rb") as stream:
        return stream.read(4) in MACHO_MAGICS


def dependencies(path):
    output = command_output(["otool", "-L", path])
    result = []
    for line in output.splitlines()[1:]:
        line = line.strip()
        if not line:
            continue
        dependency = line.split(" (compatibility version ", 1)[0]
        if dependency == line and " (current version " in line:
            dependency = line.split(" (current version ", 1)[0]
        # Universal binaries have one architecture header per otool section.
        if dependency.endswith(":"):
            continue
        if not dependency:
            fail(f"Cannot parse otool dependency line for {path}: {line}")
        result.append(dependency)
    return result


def rpaths(path):
    output = command_output(["otool", "-l", path])
    result = []
    in_rpath = False
    for line in output.splitlines():
        stripped = line.strip()
        if stripped.startswith("cmd "):
            in_rpath = stripped == "cmd LC_RPATH"
        elif in_rpath and stripped.startswith("path "):
            match = re.fullmatch(r"path (.*) \(offset [0-9]+\)", stripped)
            if not match:
                fail(f"Cannot parse LC_RPATH in {path}: {stripped}")
            result.append(match.group(1))
    return result


def architectures(path):
    output = command_output(["lipo", "-archs", path]).strip()
    if " are: " in output:
        output = output.rsplit(" are: ", 1)[1]
    result = frozenset(output.split())
    if not result:
        fail(f"lipo reported no architectures for {path}")
    return result


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def collect_macho_files(app):
    files = {}
    for root, directories, names in os.walk(app, followlinks=False):
        root_path = Path(root)
        for name in directories + names:
            path = root_path / name
            if path.is_symlink():
                try:
                    target = path.resolve(strict=True)
                except OSError as error:
                    fail(f"Broken bundle symlink {path}: {error}")
                if not inside(target, app):
                    fail(f"Bundle symlink escapes the app: {path} -> {target}")
        for name in names:
            path = root_path / name
            try:
                if is_macho(path):
                    real_path = path.resolve(strict=True)
                    if not inside(real_path, app):
                        fail(f"Mach-O file resolves outside the app: {path}")
                    files[real_path] = real_path
            except OSError as error:
                fail(f"Cannot inspect {path}: {error}")
    if not files:
        fail("No Mach-O files found in the app bundle")
    return sorted(files)


def expand_rpath(value, binary, app, main_executable):
    if value.startswith("@loader_path"):
        expanded = binary.parent / value.removeprefix("@loader_path").lstrip("/")
    elif value.startswith("@executable_path"):
        expanded = main_executable.parent / value.removeprefix("@executable_path").lstrip("/")
    else:
        fail(f"Non-relocatable LC_RPATH in {binary}: {value}")
    expanded = Path(os.path.normpath(expanded))
    if not inside(expanded, app):
        fail(f"LC_RPATH escapes the app in {binary}: {value}")
    return expanded


def unique_paths(paths):
    result = []
    seen = set()
    for path in paths:
        normalized = Path(os.path.normpath(path))
        if normalized not in seen:
            seen.add(normalized)
            result.append(normalized)
    return result


def validate_dependency_graph(app, main_executable, macho_files):
    executable_path = main_executable.parent
    main_rpaths = [
        expand_rpath(value, main_executable, app, main_executable)
        for value in rpaths(main_executable)
    ]
    known_files = set(macho_files)
    all_dependencies = {path: dependencies(path) for path in macho_files}
    checked_edges = set()
    system_dependencies = set()

    def resolve(dependency, binary, search_paths):
        if dependency.startswith(SYSTEM_PREFIXES):
            system_dependencies.add(dependency)
            return None
        if dependency.startswith("/"):
            fail(f"Build-host/system-external dependency in {binary}: {dependency}")
        if dependency.startswith("@loader_path"):
            candidate = binary.parent / dependency.removeprefix("@loader_path").lstrip("/")
            candidates = [candidate]
        elif dependency.startswith("@executable_path"):
            candidates = [executable_path / dependency.removeprefix("@executable_path").lstrip("/")]
        elif dependency.startswith("@rpath/"):
            relative = dependency.removeprefix("@rpath/")
            candidates = [base / relative for base in search_paths]
        else:
            fail(f"Unsupported relative dependency in {binary}: {dependency}")

        existing = []
        for candidate in unique_paths(candidates):
            candidate = Path(os.path.normpath(candidate))
            if not inside(candidate, app):
                fail(f"Dependency escapes the app in {binary}: {dependency} -> {candidate}")
            if candidate.exists():
                existing.append(candidate.resolve())
        if not existing:
            searched = ", ".join(str(Path(os.path.normpath(path))) for path in candidates)
            fail(f"Unresolved bundled dependency in {binary}: {dependency}; searched: {searched}")
        resolved = existing[0]
        if resolved not in known_files:
            fail(f"Dependency is not a recognized bundled Mach-O file: {binary} -> {resolved}")
        return resolved

    def visit(binary, inherited_paths, active):
        local_paths = [
            expand_rpath(value, binary, app, main_executable)
            for value in rpaths(binary)
        ]
        search_paths = unique_paths(main_rpaths + inherited_paths + local_paths)
        edge_key = (binary, tuple(search_paths))
        if edge_key in checked_edges or binary in active:
            return
        checked_edges.add(edge_key)
        active = set(active)
        active.add(binary)
        for dependency in all_dependencies[binary]:
            resolved = resolve(dependency, binary, search_paths)
            if resolved is not None:
                visit(resolved, search_paths, active)

    # Start at every binary: QML and Qt plugins are runtime roots, not necessarily
    # reachable from the main executable's static dependency graph.
    for binary in macho_files:
        visit(binary, [], set())
    return all_dependencies, sorted(system_dependencies)


def validate_install_names(macho_files):
    for binary in macho_files:
        output = command_output(["otool", "-D", binary])
        for line in output.splitlines()[1:]:
            install_name = line.strip()
            if not install_name or install_name.endswith(":"):
                continue
            if install_name.startswith("/"):
                fail(f"Absolute install name in bundled library {binary}: {install_name}")
            if not install_name.startswith(("@rpath/", "@loader_path/", "@executable_path/")):
                fail(f"Non-relocatable install name in bundled library {binary}: {install_name}")


def product_uri_scheme(product_id):
    """Return the lowercase configured scheme, or an explicit empty value."""
    normalized = product_id.strip().lower()
    return normalized if URI_SCHEME_PATTERN.fullmatch(normalized) else ""


def expected_url_schemes(product_id):
    scheme = product_uri_scheme(product_id)
    if not scheme or scheme == "omegamorph":
        return ["omegamorph"]
    return ["omegamorph", scheme]


def validate_plist(app):
    plist_path = app / "Contents" / "Info.plist"
    if not plist_path.is_file():
        fail(f"Missing {plist_path}")
    command_output(["plutil", "-lint", plist_path])
    with plist_path.open("rb") as stream:
        info = plistlib.load(stream)
    if not isinstance(info, dict):
        fail("Contents/Info.plist must contain a dictionary at its root")
    expected = {
        "CFBundleExecutable": "OmegaMorph",
        "CFBundleName": "OmegaMorph",
        "CFBundleDisplayName": "OmegaMorph",
        "CFBundlePackageType": "APPL",
    }
    for key, value in expected.items():
        if info.get(key) != value:
            fail(f"Info.plist {key} must be {value!r}, got {info.get(key)!r}")
    for key in ("CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion"):
        value = info.get(key)
        if not isinstance(value, str) or not value or "${" in value or "@MACOSX" in value:
            fail(f"Info.plist {key} is missing or contains an unexpanded CMake placeholder")
    if not re.fullmatch(r"[A-Za-z0-9.-]+", info["CFBundleIdentifier"]):
        fail("CFBundleIdentifier contains invalid characters")
    for key in ("NSCameraUsageDescription", "NSMicrophoneUsageDescription"):
        if not isinstance(info.get(key), str) or not info[key].strip():
            fail(f"Info.plist lacks a non-empty {key} string")
    product_id = info.get("OmegaMorphProductIdentifier")
    if not isinstance(product_id, str) or not product_id or "${" in product_id:
        fail("Info.plist OmegaMorphProductIdentifier is missing or contains an unexpanded CMake placeholder")
    if not PRODUCT_IDENTIFIER_PATTERN.fullmatch(product_id):
        fail("Info.plist OmegaMorphProductIdentifier must be a 1-64 character configured product identifier")
    if product_id.lower() in PRIMARY_PRODUCT_IDENTIFIERS:
        fail("Info.plist OmegaMorphProductIdentifier must identify the secondary product slot")
    url_types = info.get("CFBundleURLTypes", [])
    if not isinstance(url_types, list) or any(not isinstance(entry, dict) for entry in url_types):
        fail("Info.plist CFBundleURLTypes must be an array of dictionaries")
    schemes = []
    for entry in url_types:
        entry_schemes = entry.get("CFBundleURLSchemes", [])
        if not isinstance(entry_schemes, list) or any(not isinstance(scheme, str) for scheme in entry_schemes):
            fail("Info.plist CFBundleURLSchemes must be an array of strings")
        for scheme in entry_schemes:
            if not re.fullmatch(r"[A-Za-z][A-Za-z0-9+.-]{0,62}", scheme):
                fail(f"Info.plist declares an invalid or unexpanded URL scheme: {scheme!r}")
        schemes.extend(entry_schemes)
    normalized_schemes = [scheme.lower() for scheme in schemes]
    if len(set(normalized_schemes)) != len(normalized_schemes):
        fail(f"Info.plist declares duplicate URL schemes: {normalized_schemes!r}")
    expected_schemes = expected_url_schemes(product_id)
    if set(normalized_schemes) != set(expected_schemes):
        fail(
            f"Info.plist URL schemes must be exactly {expected_schemes!r}; "
            f"URI-invalid product ids are explicitly omegamorph-only, got {normalized_schemes!r}"
        )
    return info


def validate_qt_configuration(app, qt_conf):
    parser = configparser.RawConfigParser(strict=True)
    try:
        parser.read_string(qt_conf.read_text(encoding="utf-8"), source=str(qt_conf))
    except (OSError, UnicodeError, configparser.Error) as error:
        fail(f"Cannot parse relocatable Qt configuration {qt_conf}: {error}")
    if "Paths" not in parser:
        fail(f"Qt configuration lacks its [Paths] section: {qt_conf}")

    contents = app / "Contents"
    paths = parser["Paths"]

    def resolve_path(key, value):
        value = value.strip()
        if not value or "," in value or "$" in value:
            fail(f"Qt configuration Paths/{key} must be one literal path without environment expansion: {value!r}")
        if Path(value).is_absolute():
            fail(f"Qt configuration Paths/{key} is build-host dependent: {value}")
        resolved = Path(os.path.normpath(contents / value))
        if not inside(resolved, app):
            fail(f"Qt configuration Paths/{key} escapes the app: {value}")
        return resolved

    prefix = resolve_path("Prefix", paths.get("Prefix", paths.get("prefix", ".")))
    if prefix != contents:
        fail(f"Qt configuration Prefix must resolve to the bundle Contents directory, got {prefix}")
    # Qt reads Prefix, Plugins, Imports, and QmlImports (with the deprecated
    # Qml2Imports spelling as a fallback). Keys are compared case-insensitively
    # so no decoy spelling of the QML import path can reach a deployed bundle.
    qml_import_keys = {"imports", "qmlimports", "qml2imports"}
    for key, value in paths.items():
        normalized = key.lower()
        if normalized == "prefix":
            continue
        resolved = resolve_path(key, value)
        if normalized == "plugins" and resolved != contents / "PlugIns":
            fail(f"Qt configuration Paths/{key} does not select Contents/PlugIns: {value}")
        if normalized in qml_import_keys and resolved != contents / "Resources" / "qml":
            fail(f"Qt configuration Paths/{key} does not select Contents/Resources/qml: {value}")


def validate_qt_layout(app):
    platform_plugin = app / "Contents" / "PlugIns" / "platforms" / "libqcocoa.dylib"
    if not platform_plugin.is_file():
        fail(f"macdeployqt layout is incomplete; missing {platform_plugin}")
    # Qt 6.12 macdeployqt no longer writes a qt.conf into the bundle: the
    # bundle-aware QLibraryInfo resolves Contents/PlugIns, Contents/Frameworks,
    # and Contents/Resources/qml directly. A qt.conf is therefore optional, but
    # when one is present (Qt 6.11 or older kits, or a hand-deployed bundle) it
    # must still be relocatable rather than build-host dependent.
    qt_conf = app / "Contents" / "Resources" / "qt.conf"
    if qt_conf.is_file():
        validate_qt_configuration(app, qt_conf)
    qml_root = app / "Contents" / "Resources" / "qml"
    for relative in REQUIRED_QML_DIRECTORIES:
        path = qml_root / relative
        if not path.is_dir():
            fail(f"Required QML module directory is missing: {path}")


def validate_notices(app, mode):
    notices = app / "Contents" / "Resources" / "Licenses"
    for name in ("Qt.txt", "OpenSSL.txt", "ICU.txt", "Qt/LGPL-3.0-only.txt", "Qt/GPL-3.0-only.txt"):
        if not (notices / name).is_file():
            fail(f"Required third-party license notice is missing: {notices / name}")
    realtime_notices = ("Decart.txt", "LiveKit.txt", "nlohmann_json.txt", "IXWebSocket.txt")
    if mode == "required":
        for name in realtime_notices:
            if not (notices / name).is_file():
                fail(f"Required realtime license notice is missing: {notices / name}")
    else:
        for name in realtime_notices:
            if (notices / name).exists():
                fail(f"Non-realtime app contains an inapplicable notice: {notices / name}")


def validate_livekit(app, macho_files, all_dependencies, mode):
    frameworks = app / "Contents" / "Frameworks"
    bundled = {name: frameworks / name for name in LIVEKIT_LIBRARIES}
    referenced = {
        Path(dependency).name
        for deps in all_dependencies.values()
        for dependency in deps
        if Path(dependency).name in LIVEKIT_LIBRARIES
    }
    if mode == "off":
        if referenced or any(path.exists() for path in bundled.values()):
            fail("LIVEKIT=off conflicts with LiveKit references/files in this app")
        return {"status": "not-applicable", "libraries": {}}

    for name, path in bundled.items():
        if not path.is_file() or path.resolve() not in macho_files:
            fail(f"Required LiveKit runtime is missing or not Mach-O: {path}")
    if "liblivekit.dylib" not in referenced:
        fail("No bundled Mach-O references liblivekit.dylib; use LIVEKIT=off only for a no-RTC build")
    return {
        "status": "passed",
        "referencedLibraries": sorted(referenced),
        "libraries": {name: {"sha256": sha256(path)} for name, path in bundled.items()},
    }


def validate_signature(app, mode):
    command_output(["codesign", "--verify", "--deep", "--strict", "--verbose=4", app])
    details = command_output(["codesign", "-dvvv", app])
    if mode == "developer-id":
        if "Authority=Developer ID Application:" not in details:
            fail("Developer ID validation requested, but the app has no Developer ID Application authority")
        if "TeamIdentifier=" not in details or "TeamIdentifier=not set" in details:
            fail("Developer ID validation requested, but TeamIdentifier is not set")
    elif "Signature=adhoc" not in details:
        fail("Ad-hoc validation requested, but the main app is not ad-hoc signed")


def run_qml_check(main_executable, log_path, timeout):
    environment = os.environ.copy()
    for name in STRIPPED_ENVIRONMENT:
        environment.pop(name, None)
    log_path.parent.mkdir(parents=True, exist_ok=True)
    with log_path.open("w", encoding="utf-8") as log:
        try:
            result = subprocess.run(
                [main_executable, "--verify-qml"], check=False, env=environment,
                stdout=log, stderr=subprocess.STDOUT, timeout=timeout,
            )
        except subprocess.TimeoutExpired as error:
            fail(f"Packaged --verify-qml exceeded {timeout} seconds; see {log_path}: {error}")
    if result.returncode != 0:
        fail(f"Packaged --verify-qml failed with exit {result.returncode}; see {log_path}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--livekit", choices=("required", "off"), default="required")
    parser.add_argument("--signature", choices=("adhoc", "developer-id"), required=True)
    parser.add_argument("--qml-check", action="store_true")
    parser.add_argument("--qml-timeout", type=int, default=90)
    parser.add_argument("--qml-log", type=Path)
    parser.add_argument("--report", type=Path)
    args = parser.parse_args()

    if sys.platform != "darwin":
        fail("Bundle validation uses Apple tools and must run on macOS")
    app = args.app.resolve(strict=True)
    main_executable = app / "Contents" / "MacOS" / "OmegaMorph"
    if not app.is_dir() or not is_macho(main_executable):
        fail(f"Not an OmegaMorph app bundle: {app}")
    if args.qml_timeout < 1:
        fail("--qml-timeout must be positive")

    info = validate_plist(app)
    validate_qt_layout(app)
    macho_files = collect_macho_files(app)
    if main_executable.resolve() not in macho_files:
        fail("Main executable was not found in the Mach-O inventory")
    main_architectures = architectures(main_executable)
    for binary in macho_files:
        missing = main_architectures - architectures(binary)
        if missing:
            fail(f"{binary} lacks main executable architectures: {', '.join(sorted(missing))}")
    all_dependencies, system_dependencies = validate_dependency_graph(app, main_executable, macho_files)
    validate_install_names(macho_files)
    validate_notices(app, args.livekit)
    livekit = validate_livekit(app, macho_files, all_dependencies, args.livekit)
    validate_signature(app, args.signature)

    qml_status = "not-requested"
    qml_log = args.qml_log or (app.parent / "OmegaMorph.qml-check.log")
    if args.qml_check:
        run_qml_check(main_executable, qml_log.resolve(), args.qml_timeout)
        qml_status = "passed"

    report = {
        "schemaVersion": 1,
        "createdAt": datetime.now(timezone.utc).isoformat(),
        "bundle": str(app),
        "host": {
            "system": platform.system(),
            "release": platform.release(),
            "machine": platform.machine(),
        },
        "bundleIdentifier": info["CFBundleIdentifier"],
        "bundleVersion": info["CFBundleVersion"],
        "productIdentifier": info["OmegaMorphProductIdentifier"],
        "productUriScheme": product_uri_scheme(info["OmegaMorphProductIdentifier"]),
        "urlSchemes": sorted({
            scheme.lower()
            for entry in info["CFBundleURLTypes"]
            for scheme in entry["CFBundleURLSchemes"]
        }),
        "checks": {
            "plist": "passed",
            "urlSchemes": "passed",
            "qtAndQmlLayout": "passed",
            "architectures": "passed",
            "relocatableDependencyGraph": "passed",
            "installNames": "passed",
            "liveKit": livekit["status"],
            "signature": args.signature,
            "qmlRuntime": qml_status,
        },
        "mainExecutableArchitectures": sorted(main_architectures),
        "machOFileCount": len(macho_files),
        "systemDependencies": system_dependencies,
        "liveKit": livekit,
        "limitations": [
            "Same-host checks do not prove clean-machine compatibility.",
            "The QML check uses Qt's offscreen platform and is not a native Cocoa UI test.",
            "No camera, microphone, provider session, TURN/CGNAT, payment, or deep-link workflow is exercised.",
            "Ad-hoc signing is not Apple Developer ID distribution or notarization.",
        ],
    }
    if args.qml_check:
        report["qmlLog"] = str(qml_log.resolve())
    if args.report:
        report_path = args.report.resolve()
        report_path.parent.mkdir(parents=True, exist_ok=True)
        report_path.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(
        f"Validated {app}: {len(macho_files)} Mach-O files, "
        f"architectures={','.join(sorted(main_architectures))}, "
        f"URL schemes={','.join(expected_url_schemes(info['OmegaMorphProductIdentifier']))}, "
        f"LiveKit={args.livekit}, signature={args.signature}, QML={qml_status}"
    )


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, subprocess.SubprocessError) as error:
        print(f"error: {error}", file=sys.stderr)
        sys.exit(1)
