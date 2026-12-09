#!/usr/bin/env python3
"""Real Linux package runtime integration for OmegaMorph.

This runner creates the native tarball from an existing, already-built binary,
inspects the extracted archive independently of the packager's own diagnostics,
and exercises the relocated packaged launcher in an isolated environment.
It never claims clean-machine dependency, hardware, provider, or OS URL
delivery verification.
"""

import argparse
import configparser
import hashlib
import io
import json
import os
import posixpath
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tarfile
import tempfile
import time
from pathlib import Path, PurePosixPath

from check_install_layout import validate_generated_layout
from check_packaging import (
    PRIMARY_PRODUCTS,
    PRODUCT_PATTERN,
    configured_product_id,
    expected_schemes,
    product_uri_scheme,
    validate_desktop_file,
)

QT_LIBRARIES = (
    "Core", "Gui", "Widgets", "Qml", "Quick", "QuickControls2", "QuickDialogs2",
    "QuickLayouts", "QuickShapes", "QuickTemplates2", "Multimedia", "Network",
    "WebSockets", "Concurrent", "Svg",
)
REQUIRED_PLUGINS = (
    "platforms/libqoffscreen.so",
    "imageformats/libqjpeg.so",
    "imageformats/libqwebp.so",
    "tls/libqopensslbackend.so",
)
REQUIRED_QML_MODULES = (
    "QtCore", "QtQml", "QtQml/Models", "QtQml/WorkerScript", "QtQuick",
    "QtQuick/Controls", "QtQuick/Templates", "QtQuick/Layouts", "QtQuick/Window",
    "QtQuick/Dialogs", "QtQuick/Shapes", "QtMultimedia",
)
REQUIRED_NOTICES = (
    "Qt.txt", "OpenSSL.txt", "ICU.txt",
    "Qt/LGPL-3.0-only.txt", "Qt/GPL-3.0-only.txt",
)
REALTIME_LIBRARIES = ("liblivekit.so", "liblivekit_ffi.so")
REALTIME_NOTICES = (
    "Decart.txt", "LiveKit.txt", "nlohmann_json.txt", "IXWebSocket.txt",
)
LIBSECRET_LIBRARIES = ("libsecret-1.so",)
LIBSECRET_NOTICES = ("Libsecret.txt", "Libgcrypt.txt", "Libgpg-error.txt")
BROWSER_ARTIFACTS = (
    "Qt" + "Web" + "Engine" + "Process",
    "chrome" + "-sandbox",
    "resources" + ".pak",
    "Qt6" + "Web" + "Engine" + "Process",
)
BROWSER_QML_MODULE = "Qt" + "Web" + "Engine"
DEVELOPMENT_SUFFIXES = (".a", ".lib", ".la", ".h", ".hpp", ".prl", ".cmake", ".pc")
DEVELOPMENT_DIRECTORIES = ("include", "cmake", "pkgconfig", "mkspecs")
MAIN_RUNPATH = "$ORIGIN/../lib"


class PackagingError(RuntimeError):
    pass


def command_text(command):
    return shlex.join(str(part) for part in command)


def log_description(log):
    name = getattr(log, "name", None)
    return str(name) if name else "the in-memory log"


def terminate_process_group(process):
    """Stop the command and its children, then escalate if TERM is ignored."""
    if os.name == "posix":
        try:
            os.killpg(process.pid, signal.SIGTERM)
        except ProcessLookupError:
            return
    elif process.poll() is None:
        process.terminate()
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        pass
    if os.name == "posix":
        # The group leader can exit while a child ignores TERM. Check the group,
        # not just the leader, before deciding that cleanup is complete.
        try:
            os.killpg(process.pid, 0)
        except ProcessLookupError:
            return
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            return
    elif process.poll() is None:
        process.kill()
    if process.poll() is None:
        process.wait()


def run_command(command, log, timeout, env=None, cwd=None):
    """Run one logged command with explicit, process-group-wide timeout reporting."""
    command = [str(part) for part in command]
    process = subprocess.Popen(
        command, stdout=log, stderr=subprocess.STDOUT, env=env, cwd=cwd,
        start_new_session=os.name == "posix",
    )
    try:
        returncode = process.wait(timeout=timeout)
    except subprocess.TimeoutExpired as error:
        terminate_process_group(process)
        log.flush()
        raise PackagingError(
            f"command exceeded {timeout} seconds and was terminated: "
            f"{command_text(command)}; see {log_description(log)}"
        ) from error
    if returncode != 0:
        raise PackagingError(
            f"command failed ({returncode}): {command_text(command)}; "
            f"see {log_description(log)}"
        )


def sha256_file(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def parse_runpaths(dynamic_output, label):
    values = []
    for line in dynamic_output.splitlines():
        match = re.match(r"\s*0x[0-9a-fA-F]+\s*\((?:RPATH|RUNPATH)\)\s*.*\[(.*)\]\s*$", line)
        if match:
            values.append(match.group(1))
    return values


def runpath_components(value):
    return value.split(":")


def file_preservation_fingerprint(path):
    path = Path(path)
    stat = path.stat()
    return {
        "sha256": sha256_file(path),
        "size": stat.st_size,
        "mtimeNs": stat.st_mtime_ns,
        "mode": stat.st_mode,
        "device": stat.st_dev,
        "inode": stat.st_ino,
    }


def assert_source_preserved(executable, before):
    """Hash and metadata must both survive every packaging/runtime phase."""
    try:
        after = file_preservation_fingerprint(executable)
    except FileNotFoundError as error:
        raise PackagingError(
            f"the packaging flow removed the build-tree executable: {executable}"
        ) from error
    if after != before:
        changed = sorted(key for key in before if before[key] != after[key])
        raise PackagingError(
            "the packaging flow modified or replaced the build-tree executable "
            f"({', '.join(changed)}); RUNPATH repair must be package-copy scope only"
        )


def output_signature(path):
    stat = path.stat()
    return (stat.st_mtime_ns, stat.st_ctime_ns, stat.st_size, stat.st_ino)


def snapshot_package_outputs(directory):
    return {
        path.name: output_signature(path)
        for pattern in ("*.tar.gz", "*.tar.gz.sha256")
        for path in directory.glob(pattern)
        if path.is_file()
    }


def newly_produced(directory, before, suffix):
    return [
        path for path in directory.glob(f"*{suffix}") if path.is_file()
        and before.get(path.name) != output_signature(path)
    ]


def runpath_violations(value, label):
    violations = []
    for index, component in enumerate(runpath_components(value)):
        if component == "":
            violations.append(f"{label}: empty RPATH/RUNPATH component performs a current-directory search")
        elif PurePosixPath(component).is_absolute() or re.match(r"^[A-Za-z]:/", component) or component.startswith("//"):
            violations.append(f"{label}: absolute RPATH/RUNPATH component breaks relocation: {component!r}")
        elif not component.startswith("$ORIGIN"):
            violations.append(f"{label}: non-relocatable RPATH/RUNPATH component: {component!r}")
        elif component not in ("$ORIGIN",) and not component.startswith("$ORIGIN/"):
            violations.append(f"{label}: malformed $ORIGIN RPATH/RUNPATH component: {component!r}")
    return violations


def dynamic_violations(dynamic_output, label, path=None, tree=None):
    """Reject host dependencies and $ORIGIN paths that leave the package."""
    violations = []
    for line in dynamic_output.splitlines():
        needed = re.search(r"\(NEEDED\).*\[([^]]*)\]", line)
        if needed and (
            needed.group(1).startswith(("/", "//"))
            or re.match(r"^[A-Za-z]:[/\\]", needed.group(1))
        ):
            violations.append(
                f"{label}: absolute DT_NEEDED dependency breaks relocation: {needed.group(1)!r}"
            )
    if path is not None and tree is not None:
        for value in parse_runpaths(dynamic_output, label):
            for component in runpath_components(value):
                if component != "$ORIGIN" and not component.startswith("$ORIGIN/"):
                    continue
                candidate = Path(
                    str(path.parent) + component.removeprefix("$ORIGIN")
                ).resolve()
                try:
                    candidate.relative_to(tree)
                except ValueError:
                    violations.append(
                        f"{label}: RPATH/RUNPATH component escapes the package: {component!r}"
                    )
    return violations


def readelf_dynamic(path):
    completed = subprocess.run(
        ["readelf", "-d", str(path)], check=False, text=True,
        capture_output=True, timeout=120,
    )
    if completed.returncode != 0:
        raise PackagingError(f"readelf failed for {path}: {completed.stderr.strip()}")
    return completed.stdout


def is_elf(path):
    try:
        with path.open("rb") as stream:
            return stream.read(4) == b"\x7fELF"
    except OSError:
        return False


def validate_symlinks(tree, violations):
    for path in tree.rglob("*"):
        if not path.is_symlink():
            continue
        target = Path(os.readlink(path))
        if target.is_absolute():
            violations.append(f"absolute symlink: {path.relative_to(tree)} -> {target}")
            continue
        try:
            resolved = path.resolve(strict=True)
        except OSError as error:
            violations.append(f"broken package symlink: {path.relative_to(tree)}: {error}")
            continue
        try:
            resolved.relative_to(tree)
        except ValueError:
            violations.append(f"symlink escapes the package: {path.relative_to(tree)} -> {target}")


def development_violation(path, tree):
    relative_parts = path.relative_to(tree).parts
    if any(part.lower() in DEVELOPMENT_DIRECTORIES for part in relative_parts[:-1]):
        return f"development-only file is packaged: {path.relative_to(tree)}"
    if path.suffix.lower() in DEVELOPMENT_SUFFIXES:
        return f"development-only file is packaged: {path.relative_to(tree)}"
    return None


def validate_launcher(launcher, layout, violations):
    if not launcher.is_file():
        return
    text = launcher.read_text(encoding="utf-8", errors="replace")
    lines = text.splitlines()
    custom = any(layout[key] != default for key, default in (
        ("bin", "bin"), ("lib", "lib"), ("libexec", "libexec"),
    ))
    lib_reference = "$OMEGAMORPH_LIBDIR" if custom else layout["lib"]
    libexec_reference = "$OMEGAMORPH_LIBEXECDIR" if custom else layout["libexec"]
    expected_exports = {
        "QT_PLUGIN_PATH": 'export QT_PLUGIN_PATH="$ROOT/plugins"',
        "QML2_IMPORT_PATH": 'export QML2_IMPORT_PATH="$ROOT/qml"',
        "QML_IMPORT_PATH": 'export QML_IMPORT_PATH="$ROOT/qml"',
    }
    for name, expected in expected_exports.items():
        if expected not in lines:
            violations.append(
                f"packaged launcher must isolate {name} to the relocated package: {expected!r}"
            )
    if not any(
        line.startswith('export LD_LIBRARY_PATH="$ROOT/')
        and lib_reference in line
        for line in lines
    ):
        violations.append("packaged launcher does not prepend its relocated private library directory")
    if not any(
        line.startswith('exec "$ROOT/')
        and libexec_reference in line
        and line.rstrip().endswith('"$@"')
        for line in lines
    ):
        violations.append("packaged launcher does not execute its relocated libexec/OmegaMorph")
    for line in lines:
        if re.match(r"^\s*exec\s+(?:/|[A-Za-z]:[/\\])", line):
            violations.append(f"packaged launcher executes an absolute host path: {line.strip()!r}")


def validate_qt_conf(qt_conf, layout, violations, require_complete=True):
    if not qt_conf.is_file():
        return
    lines = qt_conf.read_text(encoding="utf-8", errors="replace").splitlines()
    if "[Paths]" not in [line.strip() for line in lines]:
        violations.append("qt.conf is missing its [Paths] section")
    values = {}
    for raw_line in lines:
        key, separator, value = raw_line.partition("=")
        key = key.strip()
        if separator:
            if key in values:
                violations.append(f"qt.conf duplicates key: {key}")
            values[key] = value.strip()
    expected_keys = ("Prefix", "Libraries", "Plugins", "Qml2Imports")
    required_keys = expected_keys if require_complete else ("Prefix",)
    for key in expected_keys + ("Binaries",):
        value = values.get(key)
        if key in required_keys and not value:
            violations.append(f"qt.conf {key} is missing or empty")
        elif value and (PurePosixPath(value).is_absolute() or re.match(r"^[A-Za-z]:/", value)):
            violations.append(f"qt.conf {key} is absolute: {value!r}")
    import posixpath
    expected_values = {
        "Prefix": posixpath.normpath(posixpath.relpath(".", layout["libexec"])) or ".",
        "Libraries": layout["lib"],
        "Plugins": "plugins",
        "Qml2Imports": "qml",
        "Binaries": layout["libexec"],
    }
    for key, expected in expected_values.items():
        if values.get(key) and posixpath.normpath(values[key]) != posixpath.normpath(expected):
            violations.append(f"qt.conf {key} must be {expected!r}; found {values[key]!r}")


def validate_relocated_tree(tree, schemes, dynamic_loader=readelf_dynamic, audit=None,
                            package_kind="tarball", expected_product=None,
                            livekit_required=None, libsecret_required=None, layout=None):
    """Validate an extracted tarball or CPack tree, independent of its producer."""
    import posixpath

    if package_kind not in {"tarball", "cpack"}:
        raise ValueError(f"unknown package kind: {package_kind!r}")
    tree = tree.resolve()
    violations = []
    layout = dict(layout or {})
    for key, default in (("bin", "bin"), ("lib", "lib"),
                         ("libexec", "libexec"), ("data", "share")):
        value = str(layout.get(key, default)).replace("\\", "/")
        normalized = posixpath.normpath(value)
        if (not value or PurePosixPath(value).is_absolute()
                or re.match(r"^[A-Za-z]:/", value)
                or normalized == ".." or normalized.startswith("../")):
            raise ValueError(f"unsafe package {key} directory: {value!r}")
        layout[key] = normalized

    launcher = tree / layout["bin"] / "omegamorph"
    real_executable = tree / layout["libexec"] / "OmegaMorph"
    qt_conf = tree / layout["libexec"] / "qt.conf"
    for required in (launcher, real_executable, qt_conf):
        if not required.is_file():
            violations.append(f"packaged file is missing: {required.relative_to(tree)}")
    if launcher.is_file() and not os.access(launcher, os.X_OK):
        violations.append("packaged launcher is not executable")
    validate_launcher(launcher, layout, violations)
    validate_qt_conf(
        qt_conf, layout, violations, require_complete=package_kind == "tarball",
    )

    if package_kind == "tarball":
        link = tree / "OmegaMorph"
        if not link.is_symlink() or os.readlink(link) != "bin/omegamorph":
            violations.append("top-level OmegaMorph must be a relative symlink to bin/omegamorph")

    manifest_path = tree / layout["data"] / "omegamorph" / "package-info.conf"
    manifest = {}
    product = expected_product.lower() if expected_product else None
    if package_kind == "tarball":
        if not manifest_path.is_file():
            violations.append(
                f"package manifest is missing: {manifest_path.relative_to(tree).as_posix()}"
            )
        else:
            for raw_line in manifest_path.read_text(encoding="utf-8", errors="replace").splitlines():
                key, separator, value = raw_line.partition("=")
                if not separator or not key:
                    continue
                if key in manifest:
                    violations.append(f"package manifest duplicates key: {key}")
                manifest[key] = value
        product = manifest.get("OMEGAMORPH_PRODUCT_ID")
        if product is None:
            violations.append("package manifest does not declare OMEGAMORPH_PRODUCT_ID")
        elif not PRODUCT_PATTERN.fullmatch(product) or product.lower() in PRIMARY_PRODUCTS:
            violations.append(f"package manifest has an unusable product id: {product!r}")
        else:
            if expected_product is not None and product != expected_product.lower():
                violations.append(
                    f"package manifest product is {product!r}; configured product is "
                    f"{expected_product.lower()!r}"
                )
            scheme = product_uri_scheme(product)
            expected_product_scheme = product_uri_scheme(expected_product) if expected_product else None
            if expected_product is not None and scheme != expected_product_scheme:
                violations.append(
                    f"package manifest product scheme is {scheme!r}; expected {expected_product_scheme!r}"
                )
            elif expected_product is None and scheme is not None and scheme != schemes[-1]:
                violations.append(
                    f"package manifest product scheme is {product!r}; expected {schemes[-1]!r}"
                )
        livekit_value = manifest.get("OMEGAMORPH_LIVEKIT_REQUIRED")
        if livekit_value not in {"0", "1"}:
            violations.append("package manifest does not declare LIVEKIT_REQUIRED 0 or 1")
        elif livekit_required is not None and int(livekit_value) != int(livekit_required):
            violations.append(
                f"package manifest LiveKit policy is {livekit_value}; expected {int(livekit_required)}"
            )
        livekit_required = int(livekit_value) if livekit_value in {"0", "1"} else None
        libsecret_value = manifest.get("OMEGAMORPH_LIBSECRET_REQUIRED")
        if libsecret_value not in {"0", "1"}:
            violations.append("package manifest does not declare LIBSECRET_REQUIRED 0 or 1")
        elif libsecret_required is not None and int(libsecret_value) != int(libsecret_required):
            violations.append(
                f"package manifest libsecret policy is {libsecret_value}; expected {int(libsecret_required)}"
            )
        libsecret_required = int(libsecret_value) if libsecret_value in {"0", "1"} else None
    elif expected_product is None:
        violations.append("CPack validation requires the configured product id")
    if livekit_required not in {0, 1}:
        if package_kind == "cpack":
            violations.append("CPack validation requires the configured LiveKit policy")
    if libsecret_required not in {0, 1}:
        if package_kind == "cpack":
            violations.append("CPack validation requires the configured libsecret policy")
    elif libsecret_required == 1:
        for name in LIBSECRET_LIBRARIES:
            if not list(tree.glob(f"{layout['lib']}/{name}*")):
                violations.append(f"libsecret runtime library is missing: {name}")
        for notice in LIBSECRET_NOTICES:
            if not (tree / layout["data"] / "licenses" / "omegamorph" / notice).is_file():
                violations.append(f"libsecret license notice is missing: {notice}")
    else:
        for name in LIBSECRET_LIBRARIES:
            if list(tree.glob(f"{layout['lib']}/{name}*")):
                violations.append(f"package without libsecret linkage contains {name}")
        for notice in LIBSECRET_NOTICES:
            if (tree / layout["data"] / "licenses" / "omegamorph" / notice).exists():
                violations.append(f"package without libsecret linkage contains notice: {notice}")
    if livekit_required == 1:
        for name in REALTIME_LIBRARIES:
            if not list(tree.glob(f"{layout['lib']}/{name}*")):
                violations.append(f"realtime library is missing: {name}")
        for notice in REALTIME_NOTICES:
            if not (tree / layout["data"] / "licenses" / "omegamorph" / notice).is_file():
                violations.append(f"realtime license notice is missing: {notice}")
    else:
        for name in REALTIME_LIBRARIES:
            if list(tree.glob(f"{layout['lib']}/{name}*")):
                violations.append(f"non-realtime package contains {name}")
        for notice in REALTIME_NOTICES:
            if (tree / layout["data"] / "licenses" / "omegamorph" / notice).exists():
                violations.append(f"non-realtime package contains notice: {notice}")

    for notice in REQUIRED_NOTICES:
        if not (tree / layout["data"] / "licenses" / "omegamorph" / notice).is_file():
            violations.append(f"third-party license notice is missing: {notice}")

    desktop_relative = f"{layout['data']}/applications/omegamorph.desktop"
    validate_desktop_file(tree, desktop_relative, schemes, violations)
    desktop = tree / desktop_relative
    if package_kind == "tarball" and desktop.is_file():
        required_desktop_files = (
            f"{layout['data']}/icons/hicolor/scalable/apps/omegamorph.svg",
            f"{layout['bin']}/install-desktop.sh",
            f"{layout['libexec']}/validate-runtime.sh",
            "README.md",
        )
        for required in required_desktop_files:
            if not (tree / required).is_file():
                violations.append(f"packaged desktop file is missing: {required}")

    required_qml_modules = REQUIRED_QML_MODULES
    if package_kind == "cpack":
        # Qt's CPack deployment emits only modules reached by qmlimportscanner;
        # unlike the standalone tarball script it need not vendor unused QtCore.
        required_qml_modules = tuple(
            module for module in REQUIRED_QML_MODULES if module != "QtCore"
        )
    for module in required_qml_modules:
        module_file = tree / "qml" / module / "qmldir"
        if not module_file.is_file():
            violations.append(f"required QML module or qmldir is missing: {module}")
        elif module_file.stat().st_size == 0:
            violations.append(f"required QML module descriptor is empty: {module}")

    for plugin in REQUIRED_PLUGINS:
        if not (tree / "plugins" / plugin).is_file():
            violations.append(f"required Qt plugin is missing: {plugin}")
    if not list(tree.glob("plugins/platforms/libqxcb.so")) and not list(tree.glob("plugins/platforms/libqwayland*.so")):
        violations.append("no interactive xcb or Wayland platform plugin is packaged")
    if not list(tree.glob("plugins/multimedia/libffmpegmediaplugin.so")) and not list(tree.glob("plugins/multimedia/libgstreamermediaplugin.so")):
        violations.append("no supported Qt Multimedia backend plugin is packaged")

    for library in QT_LIBRARIES:
        if not list(tree.glob(f"{layout['lib']}/libQt6{library}.so*")):
            violations.append(f"required Qt runtime library is missing: libQt6{library}")

    objects = []
    for directory in (layout["libexec"], layout["lib"], "plugins", "qml"):
        for path in (tree / directory).rglob("*"):
            if path.is_symlink() or not path.is_file():
                continue
            name = path.name
            if ((directory == layout["libexec"] and name == "OmegaMorph")
                    or (directory != layout["libexec"] and ".so" in name)):
                objects.append(path)
    if not objects:
        violations.append("no packaged ELF runtime objects were found")

    expected_runpath_relative = posixpath.relpath(layout["lib"], layout["libexec"])
    expected_runpath = "$ORIGIN" if expected_runpath_relative == "." else f"$ORIGIN/{expected_runpath_relative}"
    main_runpaths = []
    for path in objects:
        label = path.relative_to(tree).as_posix()
        try:
            dynamic_output = dynamic_loader(path)
        except (PackagingError, subprocess.SubprocessError, OSError) as error:
            violations.append(f"{label}: ELF inspection failed: {error}")
            continue
        values = parse_runpaths(dynamic_output, label)
        if not values and path == real_executable:
            violations.append(f"{label}: packaged executable has no RPATH/RUNPATH")
        for value in values:
            violations.extend(runpath_violations(value, label))
        violations.extend(dynamic_violations(dynamic_output, label, path, tree))
        if path == real_executable:
            main_runpaths = values
    if main_runpaths != [expected_runpath]:
        violations.append(
            f"main executable RUNPATH must be exactly {[expected_runpath]!r}; found {main_runpaths!r}"
        )

    validate_symlinks(tree, violations)
    for path in tree.rglob("*"):
        if path.name in BROWSER_ARTIFACTS or path == tree / "qml" / BROWSER_QML_MODULE:
            violations.append(f"browser runtime artifact: {path.relative_to(tree)}")
        if path.is_file():
            if "libQt6WebEngine" in path.name and ".so" in path.name:
                violations.append(f"browser runtime artifact: {path.relative_to(tree)}")
            development_problem = development_violation(path, tree)
            if development_problem:
                violations.append(development_problem)

    if audit is not None:
        audit["runtimeObjects"] = len(objects)
        audit["mainExecutableRunpath"] = main_runpaths
        audit["packageProductId"] = product
        audit["packageLibsecretRequired"] = libsecret_required
        audit["packageKind"] = package_kind
    return launcher, violations


def launcher_environment(tree, temp_root=None):
    home = Path(tempfile.mkdtemp(suffix="-omegamorph-package", dir=temp_root))
    (home / "config").mkdir()
    (home / "data").mkdir()
    (home / "cache").mkdir()
    (home / "tmp").mkdir()
    (home / "runtime").mkdir(mode=0o700)
    environment = {
        "PATH": "/usr/bin:/bin",
        "HOME": str(home),
        "XDG_CONFIG_HOME": str(home / "config"),
        "XDG_DATA_HOME": str(home / "data"),
        "XDG_CACHE_HOME": str(home / "cache"),
        "XDG_RUNTIME_DIR": str(home / "runtime"),
        "TMPDIR": str(home / "tmp"),
        "LANG": "C",
        # Deliberately no LD_LIBRARY_PATH, QT_PLUGIN_PATH, or QML import path:
        # the shipped launcher must establish those from its own relocated root.
        "QT_QPA_PLATFORM": "offscreen",
        "QT_QPA_PLATFORMTHEME": "generic",
        "QT_QUICK_BACKEND": "software",
        "QT_QUICK_CONTROLS_STYLE": "Basic",
        "LIBGL_ALWAYS_SOFTWARE": "1",
        "LD_BIND_NOW": "1",
        "NO_AT_BRIDGE": "1",
    }
    return home, environment


def run_qml_verification(executable, log, command_runner=run_command, layout=None):
    """Run the relocated packaged launcher, not the real ELF directly."""
    executable = Path(executable)
    bin_dir = str((layout or {}).get("bin", "bin")).replace("\\", "/")
    normalized_bin = PurePosixPath(bin_dir)
    if (not bin_dir or normalized_bin.is_absolute()
            or re.match(r"^[A-Za-z]:/", bin_dir)
            or ".." in normalized_bin.parts):
        raise PackagingError(f"unsafe launcher directory for runtime verification: {bin_dir!r}")
    tree = executable.parent
    for _ in normalized_bin.parts:
        tree = tree.parent
    expected_launcher = tree.joinpath(*normalized_bin.parts) / "omegamorph"
    if executable != expected_launcher:
        raise PackagingError(
            "package runtime verification must invoke the packaged launcher "
            f"{normalized_bin}/omegamorph, not {executable}"
        )
    home, environment = launcher_environment(tree, tree.parent)
    try:
        command_runner(
            [executable, "--verify-qml"], log, 120, environment, cwd=home,
        )
    finally:
        shutil.rmtree(home, ignore_errors=True)


def read_desktop_handlers(path):
    parser = configparser.ConfigParser(interpolation=None, strict=True)
    parser.optionxform = str
    parser.read_string(path.read_text(encoding="utf-8", errors="replace"))
    handlers = []
    if "Desktop Entry" in parser:
        for entry in parser["Desktop Entry"].get("MimeType", "").split(";"):
            if entry.startswith("x-scheme-handler/"):
                handlers.append(entry.removeprefix("x-scheme-handler/"))
    return handlers


def verify_desktop_installer(tree, schemes, log):
    """Invoke the packaged installer with mocked xdg tools under an isolated HOME.

    This proves which handlers the shipped installer asks xdg-mime to register.
    It deliberately does not modify host MIME registrations and is not evidence
    of operating-system deep-link delivery.
    """
    installer = tree / "bin" / "install-desktop.sh"
    if not installer.is_file():
        raise PackagingError("packaged desktop installer is missing")
    temp_root = Path(tempfile.mkdtemp(suffix="-omegamorph-desktop-handler", dir=tree.parent))
    try:
        home = temp_root / "home"
        data_home = temp_root / "data"
        mock_bin = temp_root / "mockbin"
        mock_bin.mkdir()
        handler_log = temp_root / "handlers.log"
        (mock_bin / "xdg-mime").write_text(
            "#!/bin/sh\n"
            "printf '%s\\n' \"$*\" >> \"$HANDLER_LOG\"\n",
            encoding="utf-8",
        )
        (mock_bin / "update-desktop-database").write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        for helper in (mock_bin / "xdg-mime", mock_bin / "update-desktop-database"):
            helper.chmod(0o755)
        environment = dict(os.environ)
        environment["HOME"] = str(home)
        environment["XDG_DATA_HOME"] = str(data_home)
        environment["PATH"] = f"{mock_bin}:/usr/bin:/bin"
        environment["HANDLER_LOG"] = str(handler_log)
        environment.pop("OMEGAMORPH_PRODUCT_ID", None)
        run_command([installer], log, 120, environment)
        registered = []
        for line in handler_log.read_text(encoding="utf-8", errors="replace").splitlines():
            parts = line.split()
            if len(parts) != 3 or parts[0] != "default" or parts[1] != "omegamorph.desktop":
                continue
            if not parts[2].startswith("x-scheme-handler/"):
                continue
            registered.append(parts[2].removeprefix("x-scheme-handler/"))
        if registered != list(schemes):
            raise PackagingError(
                "packaged xdg-mime registrations must contain each declared handler exactly once; "
                f"expected={list(schemes)!r} found={registered!r}"
            )
        installed = data_home / "applications" / "omegamorph.desktop"
        if not installed.is_file():
            raise PackagingError("packaged installer did not create the per-user desktop entry")
        installed_text = installed.read_text(encoding="utf-8", errors="replace")
        if str(tree / "bin" / "omegamorph") not in installed_text or "%u" not in installed_text:
            raise PackagingError("installed desktop entry does not point at the relocated launcher")
        if read_desktop_handlers(installed) != list(schemes):
            raise PackagingError(
                f"installed desktop handlers must be exactly {list(schemes)!r}; "
                f"found {read_desktop_handlers(installed)!r}"
            )
    finally:
        shutil.rmtree(temp_root, ignore_errors=True)


def selftest_desktop_installer(project_root, case_root):
    """Run the shipped installer with mocked XDG tools, never host registrations."""
    if not sys.platform.startswith("linux"):
        return 0
    source = Path(project_root) / "packaging" / "linux"
    for product in ("secondary", "custom-product", "valid_product"):
        tree = case_root / f"desktop-installer-{product}"
        (tree / "bin").mkdir(parents=True)
        icon = tree / "share" / "icons" / "hicolor" / "scalable" / "apps"
        icon.mkdir(parents=True)
        (tree / "share" / "applications").mkdir(parents=True)
        (tree / "libexec").mkdir()
        (icon / "omegamorph.svg").write_text("<svg/>\n", encoding="utf-8")
        (tree / "bin" / "omegamorph").write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        installer = (source / "install-desktop.sh").read_text(encoding="utf-8")
        desktop = (source / "omegamorph.desktop").read_text(encoding="utf-8")
        if product == "valid_product":
            desktop = desktop.replace("x-scheme-handler/secondary;", "")
        elif product != "secondary":
            installer = installer.replace("secondary", product)
            desktop = desktop.replace("secondary", product)
        (tree / "bin" / "install-desktop.sh").write_text(installer, encoding="utf-8")
        (tree / "bin" / "install-desktop.sh").chmod(0o755)
        (tree / "share" / "applications" / "omegamorph.desktop").write_text(
            desktop, encoding="utf-8",
        )
        with (tree / "mocked-xdg.log").open("w", encoding="utf-8") as log:
            verify_desktop_installer(tree, expected_schemes(product), log)
    return 3


def build_inputs(root):
    root = Path(root).resolve()
    candidates = [root / "CMakeLists.txt", root / ".env", root / ".env.example"]
    for relative in ("src", "qml", "resources", "i18n", "cmake"):
        candidates.extend(sorted((root / relative).rglob("*")))
    candidates.extend(sorted((root.parent / "common").rglob("*")))
    return [path for path in candidates if path.is_file()]


def stale_build_inputs(executable, root):
    executable_mtime = executable.stat().st_mtime_ns
    newer = [
        candidate for candidate in build_inputs(root)
        if candidate.stat().st_mtime_ns > executable_mtime
    ]
    return max(newer, key=lambda path: path.stat().st_mtime_ns) if newer else None


def assert_fresh_build(root, build_dir, executable, log, runner=None):
    build_dir = Path(build_dir)
    source_dir = Path(root).resolve()
    build_ninja = build_dir / "build.ninja"
    cache = build_dir / "CMakeCache.txt"
    for required in (build_ninja, cache, executable):
        if not Path(required).exists():
            raise PackagingError(f"build freshness input is missing: {required}")
    cache_text = cache.read_text(encoding="utf-8", errors="replace")
    match = re.search(r"^CMAKE_HOME_DIRECTORY:INTERNAL=(.*)$", cache_text, re.MULTILINE)
    if not match or Path(match.group(1)).resolve() != source_dir:
        raise PackagingError(
            f"build directory does not belong to {source_dir}; refusing stale-binary checks against another project"
        )
    command = [shutil.which("ninja") or "ninja", "-C", str(build_dir), "-n", "OmegaMorph"]
    if runner is None and shutil.which("ninja") is None:
        raise PackagingError("Ninja is required to prove the packaged binary is not stale")
    runner = runner or subprocess.run
    try:
        completed = runner(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                           text=True, timeout=120, check=False)
    except subprocess.TimeoutExpired as error:
        output = error.stdout or ""
        if isinstance(output, bytes):
            output = output.decode("utf-8", errors="replace")
        log.write(output)
        raise PackagingError(
            "Ninja freshness dry-run exceeded 120 seconds; the packaged binary is "
            f"not verifiably fresh; see {log_description(log)}"
        ) from error
    output = completed.stdout or ""
    log.write(output)
    if completed.returncode != 0:
        raise PackagingError(
            "Ninja dry-run failed; the packaged build tree is not verifiably fresh: "
            + output[-1000:]
        )

    lines = [line for line in output.splitlines() if line.strip()]
    stale_input = stale_build_inputs(Path(executable), source_dir)
    if stale_input is not None:
        raise PackagingError(
            f"the packaged build executable is older than the build input {stale_input}; rebuild it before packaging"
        )
    if "ninja: no work to do." in output:
        return
    steps = [line for line in lines if line.startswith("[")]
    cmake_verification_only = (
        any("Re-running CMake..." in line for line in steps)
        and all(
            "Re-running CMake..." in line or "Re-checking globbed directories..." in line
            for line in steps
        )
    )
    if cmake_verification_only:
        # CMake's always-dirty VerifyGlobs edge makes `ninja -n` print a
        # regeneration that real Ninja can skip. Strict source mtimes above are
        # still mandatory; any actual compile/link dry-run line fails below.
        log.write(
            "Ninja reported only its CMake/VerifyGlobs regeneration edge; "
            "all build inputs are older than the executable.\n"
        )
        return
    pending = steps or lines
    raise PackagingError(
        "the packaged build executable is stale: Ninja reports pending compile/link work "
        "for OmegaMorph: " + "; ".join(pending[-8:])
    )


def unsupported_platform_evidence(reason, output_dir, filename="package-runtime-evidence.json"):
    evidence_path = output_dir / filename
    evidence = {
        "schemaVersion": 3,
        "status": "UNSUPPORTED_PLATFORM",
        "archive": None,
        "bytes": 0,
        "sha256": None,
        "relocatedQmlVerification": "NOT_RUN",
        "platform": sys.platform,
        "reason": reason,
        "limitations": [
            "Only a native Linux tarball package runtime integration is implemented.",
            "Every non-Linux target remains unverified by this Python gate.",
            "No host-side static packaging output was written as runtime verification evidence.",
        ],
    }
    evidence_path.parent.mkdir(parents=True, exist_ok=True)
    evidence_path.write_text(json.dumps(evidence, indent=2) + "\n", encoding="utf-8")
    return evidence_path


def write_evidence(path, evidence):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix(path.suffix + ".tmp")
    with temporary.open("w", encoding="utf-8") as stream:
        stream.write(json.dumps(evidence, indent=2, sort_keys=True) + "\n")
        stream.flush()
        os.fsync(stream.fileno())
    temporary.replace(path)


def base_evidence(package_kind, product, log_path):
    return {
        "schemaVersion": 3,
        "packageKind": package_kind,
        "status": "RUNNING",
        "stage": "initialization",
        "archive": None,
        "archiveName": None,
        "relocationPath": None,
        "bytes": 0,
        "sha256": None,
        "productId": product,
        "urlSchemes": list(expected_schemes(product)),
        "log": log_path.name,
        "relocatedQmlVerification": "NOT_RUN",
        "staticValidation": "NOT_RUN",
        "runtimeObjects": 0,
        "mainExecutableRunpath": None,
        "libsecretRequired": None,
        "checks": {
            "buildFreshness": "NOT_RUN",
            "sourceExecutableUnmodified": "NOT_RUN",
            "packageCreation": "NOT_RUN",
            "archiveChecksum": "NOT_RUN",
            "generatedInstallLayout": "NOT_RUN" if package_kind == "cpack" else "NOT_APPLICABLE_TARBALL",
            "packageLayout": "NOT_RUN",
            "requiredRuntimesAndQml": "NOT_RUN",
            "relocatableRunpath": "NOT_RUN",
            "developmentExclusions": "NOT_RUN",
            "launcherIsolation": "NOT_RUN",
            "desktopHandlerInvocation": "NOT_RUN" if package_kind == "tarball" else "NOT_APPLICABLE_NO_INSTALLER_IN_CPACK",
        },
        "evidenceLifetime": {
            "archiveLogAndJson": "persistent in the requested output directory",
            "relocationTree": "temporary; removed after archive-only verification",
            "stalePassEvidence": "removed before every run; failures atomically replace it",
        },
        "limitations": [
            "Host-side package validation is not clean-machine dependency certification.",
            "No physical camera, payment provider, or realtime Decart/LiveKit provider session was exercised.",
            "No OS URL handler was registered or delivered by this runtime gate.",
            "Non-Linux platforms remain unverified; no package runtime evidence was claimed for them.",
        ],
    }


def write_setup_failure(evidence_path, package_kind, product_id, log_path, error):
    evidence = {
        "schemaVersion": 3,
        "packageKind": package_kind,
        "status": "FAIL",
        "stage": "product configuration",
        "failureStage": "product configuration",
        "productId": product_id,
        "urlSchemes": [],
        "archive": None,
        "bytes": 0,
        "sha256": None,
        "log": log_path.name,
        "relocatedQmlVerification": "NOT_RUN",
        "error": str(error),
    }
    write_evidence(evidence_path, evidence)


def execute_with_evidence(evidence_path, evidence, operation):
    evidence_path.unlink(missing_ok=True)
    try:
        write_evidence(evidence_path, evidence)
        operation()
    except Exception as error:
        evidence.update({
            "status": "FAIL",
            "error": str(error),
            "failureStage": evidence.get("stage", "unknown"),
        })
        write_evidence(evidence_path, evidence)
        raise
    evidence.update({"status": "PASS", "stage": "complete"})
    evidence.pop("failureStage", None)
    evidence.pop("error", None)
    write_evidence(evidence_path, evidence)
    return evidence


def single_package_root(relocation_root):
    entries = list(relocation_root.iterdir())
    directories = [entry for entry in entries if entry.is_dir()]
    files = [entry for entry in entries if entry.is_file() or entry.is_symlink()]
    if not files and len(directories) == 1:
        return directories[0]
    raise PackagingError(
        "package archive must contain exactly one package directory; "
        f"found directories={len(directories)} loose entries={len(files)}"
    )


def cache_value(cache, key):
    match = re.search(
        rf"^{re.escape(key)}:[^=]*=(.*)$",
        cache.read_text(encoding="utf-8", errors="replace"), re.MULTILINE,
    )
    return match.group(1) if match else None


def cache_boolean(cache, key):
    value = cache_value(cache, key)
    if value is None:
        raise PackagingError(f"CMake cache does not declare {key}")
    if value.upper() in {"1", "ON", "YES", "TRUE", "Y"}:
        return 1
    if value.upper() in {"0", "OFF", "NO", "FALSE", "N", ""}:
        return 0
    raise PackagingError(f"CMake cache entry {key} is not boolean: {value!r}")


def cpack_install_layout(cache):
    layout = {}
    for key, variable, default in (
        ("bin", "CMAKE_INSTALL_BINDIR", "bin"),
        ("lib", "CMAKE_INSTALL_LIBDIR", "lib"),
        ("libexec", "CMAKE_INSTALL_LIBEXECDIR", "libexec"),
        ("data", "CMAKE_INSTALL_DATADIR", "share"),
    ):
        value = cache_value(cache, variable)
        # GNUInstallDirs can leave a cache entry empty while its generated
        # install rules use the documented default. Those rules are validated
        # independently below before CPack is invoked.
        layout[key] = value.strip() if value and value.strip() else default
    return layout


def verify_cpack_checksum(archive):
    sidecar = archive.with_name(archive.name + ".sha256")
    if not sidecar.is_file():
        raise PackagingError(f"CPack SHA-256 sidecar is missing: {sidecar}")
    fields = sidecar.read_text(encoding="utf-8", errors="replace").split()
    if len(fields) != 2 or fields[1].lstrip("*") != archive.name:
        raise PackagingError(f"CPack SHA-256 sidecar has an unexpected format: {sidecar}")
    if not re.fullmatch(r"[0-9a-fA-F]{64}", fields[0]):
        raise PackagingError(f"CPack SHA-256 sidecar has an invalid digest: {sidecar}")
    actual = sha256_file(archive)
    if fields[0].lower() != actual:
        raise PackagingError(
            f"CPack SHA-256 sidecar does not match {archive.name}: "
            f"declared={fields[0].lower()} actual={actual}"
        )
    return actual


def audit_archive(archive, package_kind, product, livekit_required, libsecret_required, layout,
                  output_dir, log, evidence):
    """Extract, move, inspect, and launch only the persistent archive's contents."""
    schemes = expected_schemes(product)
    with tempfile.TemporaryDirectory(prefix="OmegaMorph archive audit ", dir=output_dir) as temporary:
        temporary = Path(temporary)
        extraction_root = temporary / "original archive extraction"
        extraction_root.mkdir()
        with tarfile.open(archive, "r:gz") as bundle:
            bundle.extractall(extraction_root, filter="data")
        extracted = single_package_root(extraction_root)
        relocated_parent = temporary / "relocated parent with spaces"
        relocated_parent.mkdir()
        tree = relocated_parent / "renamed relocated OmegaMorph"
        shutil.move(str(extracted), tree)
        evidence["relocationPath"] = str(tree)
        evidence["archiveName"] = archive.name
        log.write(f"ARCHIVE_UNDER_TEST={archive}\nRELOCATION_PATH={tree}\n")
        log.flush()
        audit = {}
        launcher, violations = validate_relocated_tree(
            tree, schemes, audit=audit, package_kind=package_kind,
            expected_product=product, livekit_required=livekit_required,
            libsecret_required=libsecret_required, layout=layout,
        )
        for violation in violations:
            log.write(f"VIOLATION: {violation}\n")
        log.flush()
        runpath_problems = [
            value for value in violations
            if any(token in value.lower() for token in ("rpath", "runpath", "dt_needed", "elf inspection"))
        ]
        development_problems = [
            value for value in violations
            if "development-only" in value or "browser runtime" in value
        ]
        runtime_problems = [
            value for value in violations
            if value not in runpath_problems and value not in development_problems
            and any(token in value.lower() for token in (
                "qml", "qt runtime", "qt plugin", "realtime", "libsecret", "license notice",
                "multimedia backend", "interactive xcb", "runtime objects",
            ))
        ]
        categorized = set(runpath_problems + development_problems + runtime_problems)
        layout_problems = [value for value in violations if value not in categorized]
        for check, problems in (
            ("packageLayout", layout_problems),
            ("requiredRuntimesAndQml", runtime_problems),
            ("relocatableRunpath", runpath_problems),
            ("developmentExclusions", development_problems),
        ):
            evidence["checks"][check] = "FAIL" if problems else "PASS"
        evidence["staticValidation"] = "FAIL" if violations else "PASS"
        evidence["runtimeObjects"] = audit["runtimeObjects"]
        evidence["mainExecutableRunpath"] = audit["mainExecutableRunpath"]
        evidence["packageProductId"] = audit["packageProductId"]
        evidence["libsecretRequired"] = audit["packageLibsecretRequired"]

        # Do not execute a missing/unsafe launcher or a tree with unsafe links.
        # Other defects (for example a dependency RUNPATH) are still audited at
        # runtime, but can never be converted into a passing package result.
        critical = any(
            "packaged file is missing" in value
            or "packaged launcher" in value or "symlink" in value
            for value in violations
        )
        runtime_error = None
        qml_attempted = False
        if not critical:
            try:
                if package_kind == "tarball":
                    evidence["stage"] = "mocked desktop handler invocation"
                    verify_desktop_installer(tree, schemes, log)
                    evidence["checks"]["desktopHandlerInvocation"] = "PASS_WITH_MOCKED_XDG_HANDLERS"
                evidence["stage"] = "isolated relocated launcher QML verification"
                qml_attempted = True
                run_qml_verification(launcher, log, layout=layout)
                evidence["relocatedQmlVerification"] = "PASS"
                evidence["checks"]["launcherIsolation"] = "PASS"
            except Exception as error:  # noqa: BLE001 - re-raised after cleanup/evidence
                runtime_error = error
                if qml_attempted:
                    evidence["relocatedQmlVerification"] = "FAIL"
                log.write(f"RUNTIME_ERROR: {error}\n")
        packaged_executable = tree / layout["libexec"] / "OmegaMorph"
        if packaged_executable.is_file():
            evidence["packagedExecutableSha256"] = sha256_file(packaged_executable)
    evidence["relocationTreeRemoved"] = not tree.exists()
    log.write(
        f"RELOCATED_QML_VERIFICATION={evidence['relocatedQmlVerification']}\n"
        f"RELOCATION_TREE_REMOVED={int(evidence['relocationTreeRemoved'])}\n"
    )
    log.flush()
    if violations:
        preview = "; ".join(violations[:12])
        runtime_suffix = f"; runtime error: {runtime_error}" if runtime_error else ""
        raise PackagingError(
            f"{len(violations)} extracted {package_kind} package violation(s); "
            f"see {log_description(log)}: {preview}{runtime_suffix}"
        ) from runtime_error
    if runtime_error is not None:
        raise runtime_error


def run_package(root, build_dir, livekit_dir, output_dir, qmake, product_id=None):
    output_dir = Path(output_dir).resolve()
    output_dir.mkdir(parents=True, exist_ok=True)
    evidence_path = output_dir / "package-runtime-evidence.json"
    evidence_path.unlink(missing_ok=True)
    if not sys.platform.startswith("linux"):
        evidence = unsupported_platform_evidence(
            "Linux package runtime integration requires a native Linux host", output_dir
        )
        raise PackagingError(f"Linux host required; unsupported-platform evidence written: {evidence}")

    root = Path(root).resolve()
    build_dir = Path(build_dir).resolve()
    livekit_dir = Path(livekit_dir).resolve()
    qmake = Path(qmake).resolve()
    log_path = output_dir / "package-runtime.log"
    try:
        product = configured_product_id(root, product_id)
    except (OSError, ValueError) as error:
        write_setup_failure(evidence_path, "tarball", product_id, log_path, error)
        raise
    evidence = base_evidence("tarball", product, log_path)

    def operation():
        with log_path.open("w", encoding="utf-8") as log:
            executable = build_dir / "bin" / "OmegaMorph"
            packager = root / "packaging/linux/package.sh"
            for required in (executable, packager, qmake, livekit_dir):
                if not (required.is_dir() if required == livekit_dir else required.is_file()):
                    raise PackagingError(f"required package input is missing: {required}")
            evidence["stage"] = "build freshness"
            assert_fresh_build(root, build_dir, executable, log)
            evidence["checks"]["buildFreshness"] = "PASS"
            libsecret_required = cache_boolean(
                build_dir / "CMakeCache.txt", "OMEGAMORPH_HAVE_LIBSECRET",
            )
            source_fingerprint = file_preservation_fingerprint(executable)
            evidence["sourceExecutableSha256"] = source_fingerprint["sha256"]
            before = snapshot_package_outputs(output_dir)
            environment = dict(os.environ)
            environment.update({
                "QMAKE": str(qmake),
                "DECART_LIVEKIT_LOCAL_DIR": str(livekit_dir),
                "TMPDIR": str(output_dir),
                "OMEGAMORPH_PRODUCT_ID": product,
                "PRODUCT_ID": product,
                "REQUIRE_LIVEKIT": "1",
            })
            evidence["stage"] = "native tarball creation"
            run_command([packager, executable, output_dir], log, 900, environment)
            archives = newly_produced(output_dir, before, ".tar.gz")
            if len(archives) != 1:
                raise PackagingError(f"expected one newly produced tarball, found {len(archives)}")
            archive = archives[0]
            if archive.stat().st_size <= 0:
                raise PackagingError("packaged tarball is empty")
            evidence["checks"]["packageCreation"] = "PASS"
            evidence["archive"] = archive.relative_to(output_dir).as_posix()
            evidence["archiveName"] = archive.name
            evidence["bytes"] = archive.stat().st_size
            archive_signature = output_signature(archive)
            digest = sha256_file(archive)
            evidence["sha256"] = digest
            evidence["checks"]["archiveChecksum"] = "PASS"
            audit_archive(
                archive, "tarball", product, 1, libsecret_required,
                {"bin": "bin", "lib": "lib", "libexec": "libexec", "data": "share"},
                output_dir, log, evidence,
            )
            evidence["stage"] = "final source and archive preservation"
            assert_source_preserved(executable, source_fingerprint)
            evidence["checks"]["sourceExecutableUnmodified"] = "PASS"
            if output_signature(archive) != archive_signature or sha256_file(archive) != digest:
                raise PackagingError("the tarball changed during relocation/runtime verification")

    return execute_with_evidence(evidence_path, evidence, operation)


def run_cpack(root, build_dir, output_dir, product_id=None):
    """Create and audit the actual configured CPack TGZ, not a staging directory."""
    output_dir = Path(output_dir).resolve()
    output_dir.mkdir(parents=True, exist_ok=True)
    evidence_path = output_dir / "cpack-runtime-evidence.json"
    evidence_path.unlink(missing_ok=True)
    if not sys.platform.startswith("linux"):
        evidence = unsupported_platform_evidence(
            "Linux CPack runtime integration requires a native Linux host",
            output_dir, "cpack-runtime-evidence.json",
        )
        raise PackagingError(f"Linux host required; unsupported-platform evidence written: {evidence}")
    root = Path(root).resolve()
    build_dir = Path(build_dir).resolve()
    log_path = output_dir / "cpack-runtime.log"
    try:
        product = configured_product_id(root, product_id)
    except (OSError, ValueError) as error:
        write_setup_failure(evidence_path, "cpack", product_id, log_path, error)
        raise
    evidence = base_evidence("cpack", product, log_path)

    def operation():
        with log_path.open("w", encoding="utf-8") as log:
            executable = build_dir / "bin" / "OmegaMorph"
            config = build_dir / "CPackConfig.cmake"
            cache = build_dir / "CMakeCache.txt"
            cpack = shutil.which("cpack")
            if cpack is None:
                raise PackagingError("cpack is required for actual CPack runtime verification")
            for required in (executable, config, cache):
                if not required.is_file():
                    raise PackagingError(f"required CPack input is missing: {required}")
            evidence["stage"] = "build freshness"
            assert_fresh_build(root, build_dir, executable, log)
            evidence["checks"]["buildFreshness"] = "PASS"
            source_fingerprint = file_preservation_fingerprint(executable)
            evidence["sourceExecutableSha256"] = source_fingerprint["sha256"]
            config_text = config.read_text(encoding="utf-8", errors="replace")
            if not re.search(r'set\(CPACK_GENERATOR "TGZ"\)', config_text):
                raise PackagingError("the configured CPack generator is not TGZ")
            if not re.search(r'set\(CPACK_THREADS "1"\)', config_text):
                raise PackagingError("CPACK_THREADS must remain 1 for the capped package check")
            livekit_required = cache_boolean(cache, "OMEGAMORPH_ENABLE_DECART_SDK")
            libsecret_required = cache_boolean(cache, "OMEGAMORPH_HAVE_LIBSECRET")
            layout = cpack_install_layout(cache)
            layout_overrides = {
                "CMAKE_INSTALL_BINDIR": layout["bin"],
                "CMAKE_INSTALL_LIBDIR": layout["lib"],
                "CMAKE_INSTALL_LIBEXECDIR": layout["libexec"],
                "CMAKE_INSTALL_DATADIR": layout["data"],
                "OMEGAMORPH_PRODUCT_ID": product,
            }
            generated_layout_errors = validate_generated_layout(
                root, build_dir, layout_overrides,
            )
            if generated_layout_errors:
                raise PackagingError(
                    "configured CPack install rules are not relocatable: "
                    + "; ".join(generated_layout_errors)
                )
            evidence["configuredInstallLayout"] = layout
            evidence["checks"]["generatedInstallLayout"] = "PASS"
            generated_desktop_errors = []
            validate_desktop_file(
                build_dir, "omegamorph-install.desktop", expected_schemes(product),
                generated_desktop_errors,
            )
            if generated_desktop_errors:
                raise PackagingError(
                    "configured CPack desktop metadata does not match the requested product: "
                    + "; ".join(generated_desktop_errors)
                )
            package_dir = output_dir / "packages"
            package_dir.mkdir(exist_ok=True)
            before = snapshot_package_outputs(package_dir)
            environment = dict(os.environ)
            environment["TMPDIR"] = str(output_dir)
            build_type = cache_value(cache, "CMAKE_BUILD_TYPE") or "Release"
            command = [cpack, "--config", config, "-C", build_type, "-B", package_dir]
            evidence["stage"] = "actual CPack TGZ creation"
            run_command(command, log, 900, environment)
            archives = newly_produced(package_dir, before, ".tar.gz")
            sidecars = newly_produced(package_dir, before, ".tar.gz.sha256")
            if len(archives) != 1:
                raise PackagingError(f"expected one newly produced CPack TGZ, found {len(archives)}")
            if len(sidecars) != 1 or sidecars[0].name != archives[0].name + ".sha256":
                raise PackagingError("CPack did not newly produce exactly one matching SHA-256 sidecar")
            archive = archives[0]
            if archive.stat().st_size <= 0:
                raise PackagingError("CPack tarball is empty")
            evidence["checks"]["packageCreation"] = "PASS"
            evidence["archive"] = archive.relative_to(output_dir).as_posix()
            evidence["archiveName"] = archive.name
            evidence["bytes"] = archive.stat().st_size
            archive_signature = output_signature(archive)
            evidence["stage"] = "CPack checksum verification"
            evidence["sha256"] = verify_cpack_checksum(archive)
            evidence["checks"]["archiveChecksum"] = "PASS"
            audit_archive(
                archive, "cpack", product, livekit_required, libsecret_required, layout,
                output_dir, log, evidence,
            )
            evidence["stage"] = "final source and archive preservation"
            assert_source_preserved(executable, source_fingerprint)
            evidence["checks"]["sourceExecutableUnmodified"] = "PASS"
            if output_signature(archive) != archive_signature or sha256_file(archive) != evidence["sha256"]:
                raise PackagingError("the CPack tarball changed during relocation/runtime verification")

    return execute_with_evidence(evidence_path, evidence, operation)


def write_fixture(tree, product):
    (tree / "bin").mkdir(parents=True)
    (tree / "libexec").mkdir()
    (tree / "lib").mkdir()
    (tree / "plugins").mkdir()
    (tree / "qml").mkdir()
    (tree / "share").mkdir()
    launcher = tree / "bin" / "omegamorph"
    launcher.write_text(
        "#!/usr/bin/env bash\nset -euo pipefail\n"
        "SELF=\"$(readlink -f \"${BASH_SOURCE[0]}\")\"\n"
        "ROOT=\"$(cd \"$(dirname \"$SELF\")/..\" && pwd)\"\n"
        "export LD_LIBRARY_PATH=\"$ROOT/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}\"\n"
        "export QT_PLUGIN_PATH=\"$ROOT/plugins\"\n"
        "export QML2_IMPORT_PATH=\"$ROOT/qml\"\n"
        "export QML_IMPORT_PATH=\"$ROOT/qml\"\n"
        "exec \"$ROOT/libexec/OmegaMorph\" \"$@\"\n",
        encoding="utf-8",
    )
    launcher.chmod(0o755)
    main = tree / "libexec" / "OmegaMorph"
    main.write_bytes(b"\x7fELFvalid")
    main.chmod(0o755)
    (tree / "OmegaMorph").symlink_to("bin/omegamorph")
    (tree / "libexec" / "qt.conf").write_text(
        "[Paths]\nPrefix=..\nLibraries=lib\nPlugins=plugins\nQml2Imports=qml\n",
        encoding="utf-8",
    )
    (tree / "bin" / "install-desktop.sh").write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
    (tree / "libexec" / "validate-runtime.sh").write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
    (tree / "README.md").write_text("test package\n", encoding="utf-8")
    (tree / "share" / "omegamorph").mkdir()
    (tree / "share" / "omegamorph" / "package-info.conf").write_text(
        "OMEGAMORPH_PACKAGE_KIND=linux-tarball\n"
        "OMEGAMORPH_PRODUCT_ID=" + product + "\n"
        "OMEGAMORPH_LIVEKIT_REQUIRED=0\n"
        "OMEGAMORPH_LIBSECRET_REQUIRED=0\n",
        encoding="utf-8",
    )
    (tree / "share" / "applications").mkdir(parents=True)
    handlers = ";".join(f"x-scheme-handler/{scheme}" for scheme in expected_schemes(product))
    (tree / "share" / "applications" / "omegamorph.desktop").write_text(
        "[Desktop Entry]\nType=Application\nExec=omegamorph %u\n"
        f"MimeType={handlers};\n",
        encoding="utf-8",
    )
    icons = tree / "share" / "icons" / "hicolor" / "scalable" / "apps"
    icons.mkdir(parents=True)
    (icons / "omegamorph.svg").write_text("<svg/>\n", encoding="utf-8")
    licenses = tree / "share" / "licenses" / "omegamorph"
    (licenses / "Qt").mkdir(parents=True)
    for notice in ("Qt.txt", "OpenSSL.txt", "ICU.txt", "Qt/LGPL-3.0-only.txt", "Qt/GPL-3.0-only.txt"):
        (licenses / notice).write_text("notice\n", encoding="utf-8")
    for library in QT_LIBRARIES:
        path = tree / "lib" / f"libQt6{library}.so.6"
        path.write_bytes(b"\x7fELF")
    for plugin in REQUIRED_PLUGINS + (
        "platforms/libqxcb.so", "multimedia/libffmpegmediaplugin.so",
    ):
        path = tree / "plugins" / plugin
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(b"\x7fELF")
    for module in REQUIRED_QML_MODULES:
        path = tree / "qml" / module / "qmldir"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("module\n", encoding="utf-8")
    return main


def fake_dynamic(path):
    content = path.read_bytes()[4:]
    if content == b"absolute":
        return "\n0x000000000000001d (RUNPATH) Library runpath: [/build/sdk/lib:$ORIGIN/../lib]\n"
    if content == b"empty":
        return "\n0x000000000000001d (RUNPATH) Library runpath: [$ORIGIN/../lib:]\n"
    if content == b"relative":
        return "\n0x000000000000001d (RUNPATH) Library runpath: [relative]\n"
    if content == b"none":
        return "\n0x000000000000000c (INIT) 0x0\n"
    if content == b"escape":
        return "\n0x000000000000001d (RUNPATH) Library runpath: [$ORIGIN/../../../outside]\n"
    if content == b"needed":
        return "\n0x0000000000000001 (NEEDED) Shared library: [/build/sdk/libhost.so]\n"
    return "\n0x000000000000001d (RUNPATH) Library runpath: [$ORIGIN/../lib]\n" if path.name == "OmegaMorph" else ""


def selftest_scrub_runtime_paths(project_root, case_root):
    """Exercise the actual install scrubber only below isolated prefixes."""
    if not sys.platform.startswith("linux"):
        return 0
    tools = {name: shutil.which(name) for name in ("cmake", "patchelf")}
    if any(path is None for path in tools.values()):
        raise AssertionError(f"Linux scrubber selftest tools are missing: {tools}")
    scrubber = Path(project_root) / "cmake" / "ScrubRuntimePaths.cmake"
    guard = subprocess.run(
        [tools["cmake"], "-DCMAKE_INSTALL_PREFIX=/", "-P", str(scrubber)],
        check=False, text=True, capture_output=True, timeout=30,
    )
    if guard.returncode == 0 or "non-root install prefix" not in guard.stdout + guard.stderr:
        raise AssertionError(
            "root install prefix was not rejected before runtime traversal: "
            + guard.stdout + guard.stderr
        )

    layouts = (
        (
            "default",
            {},
            {
                "libexec/OmegaMorph": "$ORIGIN/../lib",
                "plugins/platforms/libprobe.so": "$ORIGIN/../../lib",
                "qml/Nested/Deep/libprobe.so": "$ORIGIN/../../../lib",
                "lib/libuntouched.so": None,
            },
        ),
        (
            "custom",
            {
                "QT_DEPLOY_BIN_DIR": "opt/app/libexec/nested",
                "QT_DEPLOY_LIB_DIR": "opt/app/lib64",
                "QT_DEPLOY_PLUGINS_DIR": "plugins",
                "QT_DEPLOY_QML_DIR": "qml",
            },
            {
                "opt/app/libexec/nested/OmegaMorph": "$ORIGIN/../../lib64",
                "opt/app/lib64/libexisting.so": "$ORIGIN",
                "plugins/platforms/libprobe.so": "$ORIGIN/../../opt/app/lib64",
            },
        ),
    )
    for name, variables, expected in layouts:
        tree = case_root / f"scrub-{name}"
        for relative in expected:
            path = tree / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2("/bin/true", path)
            if relative != "lib/libuntouched.so":
                subprocess.run(
                    [tools["patchelf"], "--set-rpath", "/build/sdk/lib", str(path)],
                    check=True, capture_output=True, timeout=30,
                )
        command = [tools["cmake"], f"-DCMAKE_INSTALL_PREFIX={tree}"]
        command.extend(f"-D{key}={value}" for key, value in variables.items())
        command.extend(("-P", str(scrubber)))
        completed = subprocess.run(
            command, check=False, text=True, capture_output=True, timeout=60,
        )
        if completed.returncode != 0:
            raise AssertionError(
                f"{name} isolated scrubber fixture failed: {completed.stdout}{completed.stderr}"
            )
        for relative, expected_runpath in expected.items():
            values = parse_runpaths(readelf_dynamic(tree / relative), relative)
            wanted = [] if expected_runpath is None else [expected_runpath]
            if values != wanted:
                raise AssertionError(
                    f"{name} scrubber RUNPATH for {relative}: expected {wanted}, found {values}"
                )
    return 3


def expect_case(case_root, name, mutate, expected, schemes, expected_product=None):
    case = case_root / name
    case.mkdir()
    write_fixture(case, schemes[-1])
    mutate(case)
    _, violations = validate_relocated_tree(
        case, schemes, dynamic_loader=fake_dynamic, expected_product=expected_product,
    )
    if not any(expected in violation for violation in violations):
        raise AssertionError(f"{name} was not caught by {expected!r}: {violations}")


def selftest():
    product = "secondary"
    schemes = expected_schemes(product)
    cases = 0
    with tempfile.TemporaryDirectory(prefix="omegamorph-package-selftest-") as temporary:
        case_root = Path(temporary) / "cases"
        case_root.mkdir()

        baseline = case_root / "baseline"
        baseline.mkdir()
        write_fixture(baseline, product)
        launcher, violations = validate_relocated_tree(
            baseline, schemes, dynamic_loader=fake_dynamic
        )
        if violations or launcher != baseline / "bin" / "omegamorph":
            raise AssertionError(f"valid package tree failed: {violations}")

        policy_cases = (
            ("uri-invalid-64-char", "p" * 64),
            ("uri-invalid-underscore", "valid_product"),
            ("uppercase-off-is-valid-scheme", "OFF"),
        )
        for name, product in policy_cases:
            fixture = case_root / name
            fixture.mkdir()
            write_fixture(fixture, product)
            package_schemes = expected_schemes(product)
            if package_schemes == ("omegamorph",):
                # URI-invalid product IDs must not manufacture a bogus handler.
                _, package_violations = validate_relocated_tree(
                    fixture, package_schemes, dynamic_loader=fake_dynamic
                )
                if package_violations:
                    raise AssertionError(
                        f"{name}: URI-invalid product fixture failed: {package_violations}"
                    )
                if "x-scheme-handler/" + product.lower() in (
                    fixture / "share" / "applications" / "omegamorph.desktop"
                ).read_text(encoding="utf-8"):
                    raise AssertionError(f"{name}: declared a URI-invalid product handler")
            else:
                _, package_violations = validate_relocated_tree(
                    fixture, package_schemes, dynamic_loader=fake_dynamic
                )
                if package_violations:
                    raise AssertionError(
                        f"{name}: valid-scheme package fixture failed: {package_violations}"
                    )
        default_root = Path(temporary) / "default-product"
        default_root.mkdir()
        if configured_product_id(default_root) != "secondary" or expected_schemes("secondary") != ("omegamorph", "secondary"):
            raise AssertionError("default secondary product policy fixture failed")
        cases += 1
        expect_case(case_root, "invalid-product-id", lambda tree: (tree / "share" / "omegamorph" / "package-info.conf").write_text(
            "OMEGAMORPH_PACKAGE_KIND=linux-tarball\n"
            "OMEGAMORPH_PRODUCT_ID=1bad\n"
            "OMEGAMORPH_LIVEKIT_REQUIRED=0\n", encoding="utf-8"),
            "package manifest has an unusable product id", schemes)

        expect_case(case_root, "absolute-symlink", lambda tree: (tree / "lib" / "external.so").symlink_to(case_root / "external-sdk.so"), "absolute symlink", schemes)
        expect_case(case_root, "missing-executable", lambda tree: (tree / "libexec" / "OmegaMorph").unlink(), "packaged file is missing: libexec/OmegaMorph", schemes)
        expect_case(case_root, "missing-runtime-lib", lambda tree: (tree / "lib" / "libQt6Core.so.6").unlink(), "required Qt runtime library is missing", schemes)
        expect_case(case_root, "missing-qml", lambda tree: (tree / "qml" / "QtQuick" / "Controls" / "qmldir").unlink(), "required QML module or qmldir is missing", schemes)
        expect_case(case_root, "absolute-runpath", lambda tree: (tree / "libexec" / "OmegaMorph").write_bytes(b"\x7fELFabsolute"), "absolute RPATH/RUNPATH component", schemes)
        expect_case(case_root, "empty-runpath", lambda tree: (tree / "libexec" / "OmegaMorph").write_bytes(b"\x7fELFempty"), "empty RPATH/RUNPATH component", schemes)
        expect_case(case_root, "relative-runpath", lambda tree: (tree / "libexec" / "OmegaMorph").write_bytes(b"\x7fELFrelative"), "non-relocatable RPATH/RUNPATH component", schemes)
        expect_case(case_root, "missing-runpath", lambda tree: (tree / "libexec" / "OmegaMorph").write_bytes(b"\x7fELFnone"), "has no RPATH/RUNPATH", schemes)
        expect_case(case_root, "missing-product-mime", lambda tree: (tree / "share" / "applications" / "omegamorph.desktop").write_text("[Desktop Entry]\nType=Application\nExec=omegamorph %u\nMimeType=x-scheme-handler/omegamorph;\n"), "MimeType URL handlers must be exactly", schemes)
        expect_case(case_root, "development-header", lambda tree: (tree / "include").mkdir(parents=True) or (tree / "include" / "livekit.h").write_text("dev\n"), "development-only file is packaged", schemes)
        expect_case(case_root, "missing-realtime-library", lambda tree: (tree / "share" / "omegamorph" / "package-info.conf").write_text("OMEGAMORPH_PACKAGE_KIND=linux-tarball\nOMEGAMORPH_PRODUCT_ID=" + product + "\nOMEGAMORPH_LIVEKIT_REQUIRED=1\nOMEGAMORPH_LIBSECRET_REQUIRED=0\n"), "realtime library is missing", schemes)
        expect_case(case_root, "missing-libsecret-library", lambda tree: (tree / "share" / "omegamorph" / "package-info.conf").write_text("OMEGAMORPH_PACKAGE_KIND=linux-tarball\nOMEGAMORPH_PRODUCT_ID=" + product + "\nOMEGAMORPH_LIVEKIT_REQUIRED=0\nOMEGAMORPH_LIBSECRET_REQUIRED=1\n"), "libsecret runtime library is missing", schemes)
        expect_case(case_root, "missing-libsecret-notice", lambda tree: (
            (tree / "share" / "omegamorph" / "package-info.conf").write_text("OMEGAMORPH_PACKAGE_KIND=linux-tarball\nOMEGAMORPH_PRODUCT_ID=" + product + "\nOMEGAMORPH_LIVEKIT_REQUIRED=0\nOMEGAMORPH_LIBSECRET_REQUIRED=1\n"),
            (tree / "lib" / "libsecret-1.so.0").write_bytes(b"\x7fELF"),
        ), "libsecret license notice is missing", schemes)
        expect_case(case_root, "browser-runtime", lambda tree: (tree / "lib" / BROWSER_ARTIFACTS[2]).write_text("browser\n"), "browser runtime artifact", schemes)
        expect_case(case_root, "escaping-runpath", lambda tree: (tree / "libexec" / "OmegaMorph").write_bytes(b"\x7fELFescape"), "RPATH/RUNPATH component escapes the package", schemes)
        expect_case(case_root, "absolute-needed", lambda tree: (tree / "libexec" / "OmegaMorph").write_bytes(b"\x7fELFneeded"), "absolute DT_NEEDED dependency", schemes)
        expect_case(case_root, "dependency-absolute-runpath", lambda tree: (tree / "lib" / "libQt6Core.so.6").write_bytes(b"\x7fELFabsolute"), "absolute RPATH/RUNPATH component", schemes)
        expect_case(case_root, "browser-qml-directory", lambda tree: (tree / "qml" / BROWSER_QML_MODULE).mkdir(), "browser runtime artifact", schemes)
        expect_case(case_root, "dependency-static-library", lambda tree: (tree / "lib" / "liblivekit.a").write_text("archive\n"), "development-only file is packaged", schemes)
        expect_case(case_root, "launcher-host-path", lambda tree: (tree / "bin" / "omegamorph").write_text("#!/bin/sh\nexec /build/omegamorph/bin/OmegaMorph \"$@\"\n"), "relocated", schemes)
        expect_case(case_root, "qt-conf-host-path", lambda tree: (tree / "libexec" / "qt.conf").write_text("[Paths]\nPrefix=..\nLibraries=/usr/lib\nPlugins=plugins\nQml2Imports=qml\n"), "qt.conf Libraries is absolute", schemes)
        expect_case(case_root, "wrong-configured-product", lambda tree: None, "configured product is", schemes, expected_product="other")
        expect_case(case_root, "wrong-uri-invalid-product", lambda tree: (tree / "share" / "omegamorph" / "package-info.conf").write_text("OMEGAMORPH_PRODUCT_ID=valid_product\nOMEGAMORPH_LIVEKIT_REQUIRED=0\n"), "configured product is", expected_schemes("p" * 64), expected_product="p" * 64)

        cpack = case_root / "cpack-without-tarball-manifest"
        cpack.mkdir()
        write_fixture(cpack, schemes[-1])
        (cpack / "share" / "omegamorph" / "package-info.conf").unlink()
        _, cpack_violations = validate_relocated_tree(
            cpack, schemes, dynamic_loader=fake_dynamic, package_kind="cpack",
            expected_product=schemes[-1], livekit_required=0, libsecret_required=0,
        )
        if cpack_violations:
            raise AssertionError(f"valid CPack fixture failed: {cpack_violations}")
        (cpack / "libexec" / "qt.conf").write_text(
            "[Paths]\nPrefix = ..\nBinaries = libexec\n", encoding="utf-8",
        )
        shutil.rmtree(cpack / "qml" / "QtCore")
        _, minimal_cpack_violations = validate_relocated_tree(
            cpack, schemes, dynamic_loader=fake_dynamic, package_kind="cpack",
            expected_product=schemes[-1], livekit_required=0, libsecret_required=0,
        )
        if minimal_cpack_violations:
            raise AssertionError(
                f"Qt-generated minimal CPack metadata was rejected: {minimal_cpack_violations}"
            )

        custom = case_root / "custom-cpack-layout"
        custom.mkdir()
        write_fixture(custom, schemes[-1])
        custom_layout = {
            "bin": "opt/app/bin",
            "lib": "opt/app/lib64",
            "libexec": "opt/app/libexec/nested",
            "data": "opt/app/share",
        }
        for key, default in (("bin", "bin"), ("lib", "lib"),
                             ("libexec", "libexec"), ("data", "share")):
            destination = custom / custom_layout[key]
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.move(str(custom / default), str(destination))
        (custom / "OmegaMorph").unlink()
        (custom / custom_layout["data"] / "omegamorph" / "package-info.conf").unlink()
        custom_launcher = custom / custom_layout["bin"] / "omegamorph"
        custom_launcher.write_text(
            "#!/usr/bin/env bash\nset -euo pipefail\n"
            "SELF=\"$(readlink -f \"${BASH_SOURCE[0]}\")\"\n"
            f"ROOT=\"$(cd \"$(dirname \"$SELF\")/{posixpath.relpath('.', custom_layout['bin'])}\" && pwd -P)\"\n"
            f"OMEGAMORPH_LIBDIR='{custom_layout['lib']}'\n"
            f"OMEGAMORPH_LIBEXECDIR='{custom_layout['libexec']}'\n"
            "export LD_LIBRARY_PATH=\"$ROOT/$OMEGAMORPH_LIBDIR${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}\"\n"
            "export QT_PLUGIN_PATH=\"$ROOT/plugins\"\n"
            "export QML2_IMPORT_PATH=\"$ROOT/qml\"\n"
            "export QML_IMPORT_PATH=\"$ROOT/qml\"\n"
            "exec \"$ROOT/$OMEGAMORPH_LIBEXECDIR/OmegaMorph\" \"$@\"\n",
            encoding="utf-8",
        )
        custom_launcher.chmod(0o755)
        (custom / custom_layout["libexec"] / "qt.conf").write_text(
            "[Paths]\n"
            f"Prefix={posixpath.relpath('.', custom_layout['libexec'])}\n"
            f"Libraries={custom_layout['lib']}\n"
            "Plugins=plugins\nQml2Imports=qml\n",
            encoding="utf-8",
        )
        custom_main_runpath = "$ORIGIN/" + posixpath.relpath(
            custom_layout["lib"], custom_layout["libexec"],
        )

        def custom_dynamic(path):
            if path.name == "OmegaMorph":
                return f"\n0x000000000000001d (RUNPATH) Library runpath: [{custom_main_runpath}]\n"
            return fake_dynamic(path)

        _, custom_violations = validate_relocated_tree(
            custom, schemes, dynamic_loader=custom_dynamic, package_kind="cpack",
            expected_product=schemes[-1], livekit_required=0, libsecret_required=0,
            layout=custom_layout,
        )
        if custom_violations:
            raise AssertionError(f"valid custom CPack layout failed: {custom_violations}")
        cases += 1
        cases += len([entry for entry in case_root.iterdir() if entry.is_dir()])

        # Pure RUNPATH parsing rejects absolute and empty components.
        invalid = runpath_violations("$ORIGIN/../lib:/build/sdk/lib:", "package")
        if not any("absolute RPATH/RUNPATH" in item for item in invalid) or not any("empty RPATH/RUNPATH" in item for item in invalid):
            raise AssertionError(f"absolute/empty RUNPATH parsing was not caught: {invalid}")
        cases += 1

        # Actual/selftest CTest package targets must support the documented
        # Ninja build-root form and prove the executable has no pending work.
        project_root = Path(__file__).resolve().parents[1]
        cases += selftest_desktop_installer(project_root, case_root)
        cases += selftest_scrub_runtime_paths(project_root, case_root)
        build_root = Path(temporary) / "build"
        build_root.mkdir()
        (build_root / "build.ninja").write_text("", encoding="utf-8")
        (build_root / "CMakeCache.txt").write_text(
            f"CMAKE_HOME_DIRECTORY:INTERNAL={project_root}\n", encoding="utf-8",
        )
        build_executable = build_root / "bin" / "OmegaMorph"
        build_executable.parent.mkdir()
        build_executable.write_bytes(b"\x7fELFvalid")

        def dry_runner(stdout):
            def runner(command, **kwargs):
                del command, kwargs
                return subprocess.CompletedProcess([], 0, stdout=stdout, stderr="")
            return runner

        fresh_log = io.StringIO()
        assert_fresh_build(project_root, build_root, build_executable, fresh_log, runner=dry_runner(
            "ninja: Entering directory\nninja: no work to do.\n"
        ))
        if "no work to do." not in fresh_log.getvalue():
            raise AssertionError("fresh-build dry-run evidence was not recorded")
        cases += 1

        stale_log = io.StringIO()
        try:
            assert_fresh_build(project_root, build_root, build_executable, stale_log, runner=dry_runner(
                "ninja: Entering directory\n[1/2] Re-running CMake...\n[2/2] Building CXX object CMakeFiles/OmegaMorph.dir/src/main.cpp.o\n"
            ))
        except PackagingError as error:
            if "stale" not in str(error):
                raise AssertionError(f"stale build failed for an unrelated reason: {error}")
        else:
            raise AssertionError("stale build was accepted")
        if "Building CXX object" not in stale_log.getvalue():
            raise AssertionError("stale-build dry-run evidence was not recorded")
        cases += 1

        regeneration_log = io.StringIO()
        assert_fresh_build(project_root, build_root, build_executable, regeneration_log, runner=dry_runner(
            "ninja: Entering directory\n[0/2] Re-checking globbed directories...\n"
            "[1/2] Re-running CMake...\n"
        ))
        if "all build inputs are older" not in regeneration_log.getvalue():
            raise AssertionError("CMake/VerifyGlobs-only dry-run evidence was not explained")
        cases += 1

        timestamp_root = Path(temporary) / "timestamp-source"
        timestamp_build = Path(temporary) / "timestamp-build"
        timestamp_root.mkdir()
        timestamp_build.mkdir()
        (timestamp_root / "CMakeLists.txt").write_text("# build input\n", encoding="utf-8")
        (timestamp_build / "build.ninja").write_text("", encoding="utf-8")
        (timestamp_build / "CMakeCache.txt").write_text(
            f"CMAKE_HOME_DIRECTORY:INTERNAL={timestamp_root}\n", encoding="utf-8",
        )
        timestamp_executable = timestamp_build / "bin" / "OmegaMorph"
        timestamp_executable.parent.mkdir()
        timestamp_executable.write_bytes(b"\x7fELFvalid")
        source_mtime = (timestamp_root / "CMakeLists.txt").stat().st_mtime_ns
        os.utime(timestamp_executable, ns=(source_mtime - 2, source_mtime - 2))
        try:
            assert_fresh_build(
                timestamp_root, timestamp_build, timestamp_executable, io.StringIO(),
                runner=dry_runner("ninja: no work to do.\n"),
            )
        except PackagingError as error:
            if "older than the build input" not in str(error):
                raise AssertionError(f"timestamp-stale binary failed for an unrelated reason: {error}")
        else:
            raise AssertionError("source newer than the executable by less than one second was accepted")
        cases += 1

        def timeout_runner(command, **kwargs):
            del kwargs
            raise subprocess.TimeoutExpired(command, 120, output="partial dry-run evidence\n")

        timeout_freshness_log = io.StringIO()
        try:
            assert_fresh_build(
                project_root, build_root, build_executable, timeout_freshness_log,
                runner=timeout_runner,
            )
        except PackagingError as error:
            if "exceeded 120 seconds" not in str(error):
                raise AssertionError(f"freshness timeout was not explicit: {error}")
        else:
            raise AssertionError("freshness dry-run timeout was accepted")
        if "partial dry-run evidence" not in timeout_freshness_log.getvalue():
            raise AssertionError("freshness timeout discarded partial output")
        cases += 1

        # QML evidence must come from the relocated launcher itself. The harness
        # starts from a scrubbed environment and never supplies its runtime paths.
        poisoned = "ORIGINAL_LIBRARY_PATH"
        poisoned_names = (
            "LD_LIBRARY_PATH", "QT_PLUGIN_PATH", "QML_IMPORT_PATH", "QML2_IMPORT_PATH",
        )
        saved_environment = {name: os.environ.get(name) for name in poisoned_names}
        captured = {}
        run_tree = case_root / "baseline"

        def capture_launch(command, log_file, timeout, environment, cwd=None):
            del log_file
            captured.update(
                command=[str(part) for part in command], timeout=timeout,
                environment=dict(environment), cwd=Path(cwd),
            )

        try:
            for name in poisoned_names:
                os.environ[name] = poisoned
            run_qml_verification(
                run_tree / "bin" / "omegamorph", io.StringIO(),
                command_runner=capture_launch,
            )
        finally:
            for name, value in saved_environment.items():
                if value is None:
                    os.environ.pop(name, None)
                else:
                    os.environ[name] = value
        expected_command = [str((run_tree / "bin" / "omegamorph").resolve()), "--verify-qml"]
        if captured.get("command") != expected_command or captured.get("timeout") != 120:
            raise AssertionError("launcher QML command, launcher path, or timeout is incorrect")
        for name in poisoned_names:
            if name in captured["environment"]:
                raise AssertionError(f"harness masked the launcher by supplying {name}")
        if poisoned in str(captured["environment"]):
            raise AssertionError("launcher inherited poisoned environment values")
        if captured["cwd"].exists() or captured["cwd"] == Path.cwd():
            raise AssertionError("launcher did not use a fresh, removed, non-source working directory")
        cases += 1

        # A direct real-ELF command is rejected: runtime evidence must use bin/omegamorph.
        try:
            run_qml_verification(run_tree / "libexec" / "OmegaMorph", io.StringIO())
        except PackagingError as error:
            if "bin/omegamorph" not in str(error):
                raise AssertionError("direct ELF runtime command failed for an unrelated reason")
        else:
            raise AssertionError("direct real-ELF runtime verification was accepted")
        cases += 1

        custom_captured = {}

        def capture_custom_launch(command, log_file, timeout, environment, cwd=None):
            del log_file
            custom_captured.update(
                command=[str(part) for part in command], timeout=timeout,
                environment=dict(environment), cwd=Path(cwd),
            )

        run_qml_verification(
            custom_launcher, io.StringIO(), command_runner=capture_custom_launch,
            layout=custom_layout,
        )
        if custom_captured.get("command") != [str(custom_launcher.resolve()), "--verify-qml"]:
            raise AssertionError("custom-layout launcher was not invoked at its configured bin path")
        if any(name in custom_captured["environment"] for name in poisoned_names):
            raise AssertionError("custom-layout launcher inherited host runtime paths")
        if custom_captured["cwd"].exists():
            raise AssertionError("custom-layout launcher did not use an isolated temporary HOME")
        cases += 1

        timeout_log_path = Path(temporary) / "reported-command-timeout.log"
        started = time.monotonic()
        try:
            with timeout_log_path.open("w", encoding="utf-8") as timeout_log:
                run_command([
                    sys.executable, "-c",
                    "import time; print('timeout-marker', flush=True); time.sleep(30)",
                ], timeout_log, 0.5)
        except PackagingError as error:
            message = str(error)
            if ("exceeded 0.5 seconds" not in message or "time.sleep(30)" not in message
                    or str(timeout_log_path) not in message):
                raise AssertionError(f"command timeout lacks duration, command, or log: {error}")
        else:
            raise AssertionError("command timeout was not enforced")
        if time.monotonic() - started > 7:
            raise AssertionError("timed-out command/process group was not terminated promptly")
        if "timeout-marker" not in timeout_log_path.read_text(encoding="utf-8"):
            raise AssertionError("command timeout did not preserve its persistent log")
        cases += 1

        evidence_root = Path(temporary) / "evidence-lifetime"
        evidence_root.mkdir()
        persistent_evidence = evidence_root / "package-runtime-evidence.json"
        persistent_evidence.write_text('{"status":"PASS","stale":true}\n', encoding="utf-8")
        failure_evidence = base_evidence(
            "tarball", product, evidence_root / "package-runtime.log",
        )

        def fail_operation():
            failure_evidence["stage"] = "synthetic failure"
            raise PackagingError("synthetic failure marker")

        try:
            execute_with_evidence(persistent_evidence, failure_evidence, fail_operation)
        except PackagingError as error:
            if "synthetic failure marker" not in str(error):
                raise
        else:
            raise AssertionError("synthetic evidence failure was accepted")
        recorded_failure = json.loads(persistent_evidence.read_text(encoding="utf-8"))
        if (recorded_failure["status"] != "FAIL"
                or recorded_failure["failureStage"] != "synthetic failure"
                or recorded_failure.get("stale")):
            raise AssertionError("failure did not atomically replace stale PASS evidence")
        if persistent_evidence.with_suffix(".json.tmp").exists():
            raise AssertionError("temporary evidence file survived atomic replacement")
        passed_evidence = execute_with_evidence(
            persistent_evidence,
            base_evidence("cpack", product, evidence_root / "cpack-runtime.log"),
            lambda: None,
        )
        if not persistent_evidence.is_file() or passed_evidence["status"] != "PASS":
            raise AssertionError("successful persistent evidence was not retained")
        cases += 1

        preserved_file = evidence_root / "source-binary"
        preserved_file.write_bytes(b"original-binary")
        preservation = file_preservation_fingerprint(preserved_file)
        assert_source_preserved(preserved_file, preservation)
        preserved_file.write_bytes(b"modified-binary")
        try:
            assert_source_preserved(preserved_file, preservation)
        except PackagingError as error:
            if "modified or replaced" not in str(error):
                raise AssertionError(f"source mutation failed for an unrelated reason: {error}")
        else:
            raise AssertionError("source binary mutation was not detected")
        cases += 1

        checksum_file = evidence_root / "archive.tar.gz"
        checksum_file.write_bytes(b"archive-fixture")
        checksum_file.with_name(checksum_file.name + ".sha256").write_text(
            f"{sha256_file(checksum_file)}  {checksum_file.name}\n", encoding="utf-8",
        )
        if verify_cpack_checksum(checksum_file) != sha256_file(checksum_file):
            raise AssertionError("valid CPack checksum sidecar was rejected")
        checksum_file.with_name(checksum_file.name + ".sha256").write_text(
            f"{'0' * 64}  {checksum_file.name}\n", encoding="utf-8",
        )
        try:
            verify_cpack_checksum(checksum_file)
        except PackagingError as error:
            if "does not match" not in str(error):
                raise AssertionError(f"bad CPack checksum failed for an unrelated reason: {error}")
        else:
            raise AssertionError("CPack checksum mismatch was accepted")
        unchanged_archive = evidence_root / "unchanged.tar.gz"
        unchanged_archive.write_bytes(b"same-size")
        before_outputs = snapshot_package_outputs(evidence_root)
        old_mtime = unchanged_archive.stat().st_mtime_ns
        unchanged_archive.write_bytes(b"same-size")
        os.utime(unchanged_archive, ns=(old_mtime, old_mtime))
        if unchanged_archive not in newly_produced(evidence_root, before_outputs, ".tar.gz"):
            raise AssertionError("same-size/same-mtime archive replacement was not detected")
        cases += 2

        # Unsupported platforms get honest evidence rather than a PASS-shaped artifact.
        with tempfile.TemporaryDirectory(prefix="omegamorph-unsupported-") as unsupported_temporary:
            unsupported_root = Path(unsupported_temporary)
            evidence_path = unsupported_platform_evidence("test non-Linux platform", unsupported_root)
            evidence = json.loads(evidence_path.read_text(encoding="utf-8"))
            if evidence["status"] != "UNSUPPORTED_PLATFORM" or evidence["relocatedQmlVerification"] != "NOT_RUN":
                raise AssertionError("unsupported-platform evidence is not honest")
        cases += 1
    return len(schemes) + cases + 3


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--build-dir", type=Path)
    parser.add_argument("--livekit-dir", type=Path)
    parser.add_argument("--output-dir", type=Path)
    parser.add_argument("--qmake", type=Path, default=Path("/usr/lib/qt6/bin/qmake"))
    parser.add_argument("--product-id")
    parser.add_argument(
        "--cpack", action="store_true",
        help="run the distinct configured CPack TGZ creation/relocation gate",
    )
    parser.add_argument("--selftest", action="store_true")
    arguments = parser.parse_args()
    if arguments.selftest:
        count = selftest()
        print(f"SELFTEST PASS: {count} package runtime validation classes verified")
        return 0
    required_arguments = [
        ("build-dir", arguments.build_dir),
        ("output-dir", arguments.output_dir),
    ]
    if not arguments.cpack:
        required_arguments.append(("livekit-dir", arguments.livekit_dir))
    missing = [name for name, value in required_arguments if value is None]
    if missing:
        parser.error("required arguments: " + ", ".join("--" + name for name in missing))
    try:
        if arguments.cpack:
            evidence = run_cpack(
                arguments.root, arguments.build_dir, arguments.output_dir,
                arguments.product_id,
            )
        else:
            evidence = run_package(
                arguments.root, arguments.build_dir, arguments.livekit_dir,
                arguments.output_dir, arguments.qmake, arguments.product_id,
            )
    except (PackagingError, OSError, subprocess.TimeoutExpired, tarfile.TarError, ValueError) as error:
        print(f"FAIL: {error}", file=sys.stderr)
        return 1
    print(
        f"PASS: {evidence['archive']} relocated launcher QML verification "
        f"({evidence['bytes']} bytes, product={evidence['productId']}, "
        f"RUNPATH={','.join(evidence['mainExecutableRunpath'])}, "
        f"relocation={evidence['relocationPath']})"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())