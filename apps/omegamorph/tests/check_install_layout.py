#!/usr/bin/env python3
"""Configure-time regressions for OmegaMorph relocatable install layouts."""

from __future__ import annotations

import argparse
import posixpath
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path, PurePosixPath
from unittest import mock

from check_packaging import (
    configured_product_id,
    expected_schemes,
    validate_desktop_file,
)

GUARD_MESSAGE = "CPack requires nonempty prefix-relative"
CUSTOM_LAYOUT = {
    "CMAKE_INSTALL_BINDIR": "opt/omegamorph/bin",
    "CMAKE_INSTALL_LIBDIR": "opt/omegamorph/lib64",
    "CMAKE_INSTALL_LIBEXECDIR": "opt/omegamorph/libexec",
    "CMAKE_INSTALL_DATADIR": "opt/omegamorph/share",
}
DEVELOPMENT_SUFFIXES = (".a", ".lib", ".la", ".h", ".hpp", ".prl", ".cmake", ".pc")
DEVELOPMENT_DIRECTORIES = ("include", "cmake", "pkgconfig", "mkspecs")


def normalize_relative(value: str) -> str:
    value = value.replace("\\", "/")
    if not value or PurePosixPath(value).is_absolute() or re.match(r"^[A-Za-z]:/", value):
        raise ValueError(f"install directory is not prefix-relative: {value!r}")
    normalized = posixpath.normpath(value)
    if normalized == ".." or normalized.startswith("../"):
        raise ValueError(f"install directory escapes the prefix: {value!r}")
    return normalized


def install_rpath(libexec_dir: str, libDir: str) -> str:
    libexec_dir = normalize_relative(libexec_dir)
    libDir = normalize_relative(libDir)
    relative = posixpath.relpath(libDir, libexec_dir)
    if relative == ".":
        return "$ORIGIN"
    return f"$ORIGIN/{relative}"


def runpath_components(value: str) -> list[str]:
    return value.split(":")


def runpath_violations(value: str) -> list[str]:
    violations: list[str] = []
    for component in runpath_components(value):
        if component == "":
            violations.append("empty RPATH/RUNPATH component performs a current-directory search")
        elif PurePosixPath(component).is_absolute() or re.match(r"^[A-Za-z]:/", component) or component.startswith("//"):
            violations.append(f"absolute RPATH/RUNPATH component breaks relocation: {component!r}")
        elif not component.startswith("$ORIGIN"):
            violations.append(f"non-relocatable RPATH/RUNPATH component: {component!r}")
        elif component != "$ORIGIN" and not component.startswith("$ORIGIN/"):
            violations.append(f"malformed $ORIGIN RPATH/RUNPATH component: {component!r}")
    return violations


def install_manifest_violations(manifest) -> list[str]:
    violations: list[str] = []
    for raw_line in str(manifest).splitlines():
        line = raw_line.strip()
        if not re.match(r"file\s*\(\s*INSTALL\b", line):
            continue
        # Handle quoted, bracket-quoted, and unquoted CMake arguments. Dependency
        # runtime staging uses bracket quotes for its symlink-preserving installs.
        arguments = re.findall(r'"([^"]*)"|\[\[(.*?)\]\]|([^\s()]+)', line)
        for quoted, bracketed, bare in arguments:
            source = quoted or bracketed or bare
            path = PurePosixPath(source.replace("\\", "/"))
            development = (
                any(part.lower() in DEVELOPMENT_DIRECTORIES for part in path.parts[:-1])
                or path.suffix.lower() in DEVELOPMENT_SUFFIXES
            )
            problem = f"dependency development file is installed: {source}" if development else None
            if problem and problem not in violations:
                violations.append(problem)
    return violations


def main_install_runpaths(manifest: str, libexec_dir: str) -> list[str]:
    """Return only RPATH_CHANGE values targeting the installed main executable."""
    suffix = "/" + normalize_relative(libexec_dir).strip("/") + "/OmegaMorph"
    values: list[str] = []
    for match in re.finditer(r"file\s*\(\s*RPATH_CHANGE\b(.*?)\)", manifest, re.DOTALL):
        body = match.group(1)
        file_match = re.search(r'\bFILE\s+"([^"]+)"', body)
        if not file_match or not file_match.group(1).replace("\\", "/").endswith(suffix):
            continue
        rpath_match = re.search(r"NEW_RPATH\s+(?:\[\[(.*?)\]\]|\"([^\"]*)\")", body, re.DOTALL)
        values.append((rpath_match.group(1) or rpath_match.group(2)) if rpath_match else "")
    return values


def configure_case(source: Path, build_root: Path, name: str,
                   overrides: dict[str, str], expect_success: bool) -> tuple[bool, str]:
    build_dir = build_root / name
    shutil.rmtree(build_dir, ignore_errors=True)
    overrides = dict(overrides)
    product = overrides.get("OMEGAMORPH_PRODUCT_ID", "secondary")
    case_env = build_root / f"{name}.env"
    env_text = (build_root / "test.env").read_text(encoding="utf-8")
    env_text, replacements = re.subn(
        r"(?m)^OMEGAMORPH_PRODUCT_ID=.*$",
        f"OMEGAMORPH_PRODUCT_ID={product}", env_text,
    )
    if replacements != 1:
        return False, f"{name}: test env does not contain exactly one product id"
    case_env.write_text(env_text, encoding="utf-8")
    command = [
        "cmake", "-S", str(source), "-B", str(build_dir), "-G", "Ninja",
        "-DBUILD_TESTING=OFF",
        "-DOMEGAMORPH_ENV_FILE=" + str(case_env),
        "-DOMEGAMORPH_ENABLE_DECART_SDK=OFF",
        "-DOMEGAMORPH_ENABLE_STREAM_SERVER=OFF",
        "-DOMEGAMORPH_ENABLE_CPACK=ON",
    ]
    command.extend(
        f"-D{key}={value}" for key, value in overrides.items()
        if key != "OMEGAMORPH_PRODUCT_ID"
    )
    try:
        result = subprocess.run(command, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True,
                                timeout=120, check=False)
    except subprocess.TimeoutExpired as error:
        output = error.stdout or ""
        if isinstance(output, bytes):
            output = output.decode("utf-8", errors="replace")
        log_path = build_root / f"{name}.configure.log"
        log_path.write_text(output + "\nconfigure exceeded 120 seconds\n", encoding="utf-8")
        return False, f"{name}: configure exceeded 120 seconds; see {log_path}\n{output[-1000:]}"

    output = result.stdout or ""
    log_path = build_root / f"{name}.configure.log"
    log_path.write_text(output, encoding="utf-8")
    if expect_success and result.returncode != 0:
        return False, f"{name}: valid layout rejected\n{output[-4000:]}"
    if not expect_success:
        if result.returncode == 0:
            return False, f"{name}: invalid layout was accepted"
        if GUARD_MESSAGE not in output:
            return False, f"{name}: failed for an unrelated reason\n{output[-4000:]}"
    if not expect_success:
        return True, f"{name}: rejected as expected"

    generated_errors = validate_generated_layout(source, build_dir, overrides)
    if generated_errors:
        return False, f"{name}: generated relocatable layout is invalid: {'; '.join(generated_errors)}"
    return True, f"{name}: accepted and generated relocatable runtime metadata"


def validate_generated_layout(source: Path, build_dir: Path, overrides: dict[str, str]) -> list[str]:
    errors: list[str] = []
    overrides = dict(overrides)
    for variable, default in {
        "CMAKE_INSTALL_BINDIR": "bin",
        "CMAKE_INSTALL_LIBDIR": "lib",
        "CMAKE_INSTALL_LIBEXECDIR": "libexec",
        "CMAKE_INSTALL_DATADIR": "share",
    }.items():
        overrides.setdefault(variable, default)

    try:
        binDir = normalize_relative(overrides["CMAKE_INSTALL_BINDIR"])
        libDir = normalize_relative(overrides["CMAKE_INSTALL_LIBDIR"])
        libexecDir = normalize_relative(overrides["CMAKE_INSTALL_LIBEXECDIR"])
    except ValueError as error:
        return [str(error)]
    expected_runpath = install_rpath(libexecDir, libDir)

    cmake_install = build_dir / "cmake_install.cmake"
    if not cmake_install.is_file():
        return [f"generated install rules are missing: {cmake_install}"]
    text = cmake_install.read_text(encoding="utf-8", errors="replace")
    new_runpaths = re.findall(r"NEW_RPATH\s+\[\[(.*?)\]\]", text)
    main_runpaths = main_install_runpaths(text, libexecDir)
    if not main_runpaths or any(value != expected_runpath for value in main_runpaths):
        errors.append(
            f"main install RPATH must be exactly {expected_runpath!r} in every main-executable "
            f"RPATH_CHANGE rule; found {main_runpaths!r}"
        )
    for value in new_runpaths:
        violations = runpath_violations(value)
        if violations:
            errors.extend(f"install {violation}" for violation in violations)
    manifest_violations = install_manifest_violations(text)
    if manifest_violations:
        errors.extend(manifest_violations)

    launcher = build_dir / "omegamorph-install-launcher.sh"
    qt_conf = build_dir / "omegamorph-install-qt.conf"
    is_custom = (
        binDir != "bin" or libDir != "lib" or libexecDir != "libexec"
    )
    if is_custom:
        if not launcher.is_file():
            errors.append("configured custom layout did not generate a relocatable launcher")
        if not qt_conf.is_file():
            errors.append("configured custom layout did not generate qt.conf")
    else:
        launcher = source / "packaging" / "linux" / "omegamorph.sh"
        qt_conf = source / "packaging" / "linux" / "qt.conf"
        if not launcher.is_file() or not qt_conf.is_file():
            errors.append("default Linux launcher or qt.conf is missing")

    if launcher.is_file():
        launcher_text = launcher.read_text(encoding="utf-8", errors="replace")
        generated_assignments = {}
        for key, single_quoted, double_quoted in re.findall(
            r"OMEGAMORPH_(LIBDIR|LIBEXECDIR)=(?:'([^']*)'|\"([^\"]*)\")", launcher_text
        ):
            generated_assignments[key] = single_quoted or double_quoted
        if is_custom:
            if generated_assignments.get("LIBDIR") != libDir:
                errors.append(
                    f"generated launcher LIBDIR must be {libDir!r}; got {generated_assignments.get('LIBDIR')!r}"
                )
            if generated_assignments.get("LIBEXECDIR") != libexecDir:
                errors.append(
                    f"generated launcher LIBEXECDIR must be {libexecDir!r}; got {generated_assignments.get('LIBEXECDIR')!r}"
                )
        launcher_lines = launcher_text.splitlines()
        lib_references = (
            ("$OMEGAMORPH_LIBDIR", "${OMEGAMORPH_LIBDIR}") if is_custom else (libDir,)
        )
        accepted_library_exports = {
            f'export LD_LIBRARY_PATH="$ROOT/{reference}'
            '${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"'
            for reference in lib_references
        }
        if not any(line in accepted_library_exports for line in launcher_lines):
            errors.append("launcher does not prepend exactly the configured packaged LD_LIBRARY_PATH")
        for name, relative in (
            ("QT_PLUGIN_PATH", "plugins"),
            ("QML2_IMPORT_PATH", "qml"),
            ("QML_IMPORT_PATH", "qml"),
        ):
            expected_line = f'export {name}="$ROOT/{relative}"'
            if expected_line not in launcher_lines:
                errors.append(
                    f"launcher must isolate {name} with exactly {expected_line!r}; "
                    "inherited or host paths are not accepted"
                )
        libexec_references = (
            ("$OMEGAMORPH_LIBEXECDIR", "${OMEGAMORPH_LIBEXECDIR}")
            if is_custom else (libexecDir,)
        )
        accepted_exec = {
            f'exec "$ROOT/{reference}/OmegaMorph" "$@"'
            for reference in libexec_references
        }
        if not any(line in accepted_exec for line in launcher_lines):
            errors.append(
                f"launcher does not execute exactly the configured libexec executable with {libexecDir!r}"
            )

    if qt_conf.is_file():
        qt_lines = qt_conf.read_text(encoding="utf-8", errors="replace").splitlines()
        if "[Paths]" not in qt_lines:
            errors.append("qt.conf is missing its [Paths] section")
        qt_values: dict[str, list[str]] = {}
        for raw_line in qt_lines:
            if "=" not in raw_line:
                continue
            key, value = raw_line.split("=", 1)
            if key not in {"Prefix", "Libraries", "Plugins", "Qml2Imports"}:
                continue
            qt_values.setdefault(key, []).append(value.strip())
            if not value.strip():
                errors.append(f"qt.conf {key} is empty")
            if value.startswith("/") or re.match(r"^[A-Za-z]:/", value):
                errors.append(f"qt.conf {key} is absolute: {value!r}")
        expected_prefix = posixpath.normpath(posixpath.relpath(".", libexecDir)) or "."
        expected_qt_values = {
            "Prefix": expected_prefix,
            "Libraries": posixpath.normpath(libDir),
            "Plugins": "plugins",
            "Qml2Imports": "qml",
        }
        for key, expected in expected_qt_values.items():
            values = qt_values.get(key, [])
            normalized = [posixpath.normpath(value) if value else "" for value in values]
            if normalized != [expected]:
                errors.append(
                    f"qt.conf {key} must occur once and normalize to {expected!r}; got {values!r}"
                )

    deployment_support = build_dir / ".qt" / "QtDeploySupport.cmake"
    if deployment_support.is_file():
        support_text = deployment_support.read_text(encoding="utf-8", errors="replace")
        if "set(__QT_DEPLOY_USE_PATCHELF ON)" in support_text:
            patchelf_match = re.search(r"set\(__QT_DEPLOY_PATCHELF_EXECUTABLE \"(.*)\"\)", support_text)
            if not patchelf_match or not Path(patchelf_match.group(1)).is_file():
                errors.append("Qt deployment declares patchelf scope but the executable is unavailable")
            if re.search(r"patchelf(\s+--|@)", text):
                errors.append("project install code invokes patchelf outside Qt's staged deployment scope")

    configured_override = overrides.get("OMEGAMORPH_PRODUCT_ID", "secondary")
    try:
        product = configured_product_id(source, configured_override)
    except (OSError, ValueError) as error:
        return errors + [f"configured product scheme: {error}"]
    validate_desktop_file(
        build_dir, "omegamorph-install.desktop",
        expected_schemes(product), errors,
    )
    return errors


def selftest():
    checks = 0

    if install_rpath("libexec", "lib") != "$ORIGIN/../lib":
        raise AssertionError("default install RPATH is incorrect")
    if install_rpath("opt/omegamorph/libexec", "opt/omegamorph/lib64") != "$ORIGIN/../lib64":
        raise AssertionError("same-level sibling install RPATH is incorrect")
    if install_rpath("opt/app/libexec/nested", "opt/app/lib64") != "$ORIGIN/../../lib64":
        raise AssertionError("nested executable install RPATH is incorrect")
    checks += 3

    valid = runpath_violations("$ORIGIN/../lib:$ORIGIN")
    if valid:
        raise AssertionError(f"valid install RUNPATH was rejected: {valid}")
    for value, expected in (
        ("$ORIGIN/../lib:/build/sdk/lib", "absolute RPATH/RUNPATH component"),
        ("$ORIGIN/../lib:", "empty RPATH/RUNPATH component"),
        ("build/lib", "non-relocatable RPATH/RUNPATH component"),
        ("$ORIGINevil/lib", "malformed $ORIGIN RPATH/RUNPATH component"),
    ):
        violations = runpath_violations(value)
        if not any(expected in violation for violation in violations):
            raise AssertionError(f"{value!r} was not caught by {expected!r}: {violations}")
    checks += 4

    main_rpath_rules = '''file(RPATH_CHANGE
 FILE "$ENV{DESTDIR}${CMAKE_INSTALL_PREFIX}/libexec/OmegaMorph"
 OLD_RPATH [[/build/host/lib]] NEW_RPATH [[$ORIGIN/../lib]])
file(RPATH_CHANGE
 FILE "$ENV{DESTDIR}${CMAKE_INSTALL_PREFIX}/lib/libdependency.so"
 OLD_RPATH [[/build/host/lib]] NEW_RPATH [[$ORIGIN]])'''
    if main_install_runpaths(main_rpath_rules, "libexec") != ["$ORIGIN/../lib"]:
        raise AssertionError("main-executable install RUNPATH extraction is incorrect")
    if main_install_runpaths(main_rpath_rules + '''
file(RPATH_CHANGE
 FILE "$ENV{DESTDIR}${CMAKE_INSTALL_PREFIX}/libexec/OmegaMorph"
 OLD_RPATH [[/build/host/lib]] NEW_RPATH [[$ORIGIN/../lib:/build/host/lib]])''', "libexec") == ["$ORIGIN/../lib"]:
        raise AssertionError("additional host RUNPATH on the main executable was hidden")
    checks += 2

    valid_manifest = 'file(INSTALL DESTINATION "lib" FILES "/sdk/lib/liblivekit.so")'
    if install_manifest_violations(valid_manifest):
        raise AssertionError("valid runtime library install rule was rejected")
    for manifest, expected in (
        ('file(INSTALL DESTINATION "include" FILES "/sdk/include/livekit/livekit.h")', "dependency development file"),
        ('file(INSTALL DESTINATION "lib/cmake" FILES "/sdk/cmake/LiveKitConfig.cmake")', "dependency development file"),
        ('file(INSTALL DESTINATION "lib" FILES "/sdk/lib/liblivekit.a")', "dependency development file"),
        ('file(INSTALL [[/sdk/include/livekit/livekit.hpp]] DESTINATION "${CMAKE_INSTALL_PREFIX}/include")', "dependency development file"),
        ('file(INSTALL /sdk/lib/liblivekit.la DESTINATION "lib")', "dependency development file"),
    ):
        violations = install_manifest_violations(manifest)
        if not any(expected.split()[0] in violation for violation in violations):
            raise AssertionError(f"development install was not caught: {manifest}: {violations}")
    checks += 5
    bracket_runtime = 'file(INSTALL [[/sdk/lib/liblivekit.so]] DESTINATION "${CMAKE_INSTALL_PREFIX}/lib")'
    if install_manifest_violations(bracket_runtime):
        raise AssertionError("bracket-quoted runtime dependency was rejected")
    checks += 1

    for invalid in ("", "/opt/omegamorph", "stage/../../escape"):
        try:
            normalize_relative(invalid)
        except ValueError:
            continue
        raise AssertionError(f"non-relocatable install directory was accepted: {invalid!r}")
    checks += 1

    product_policies = (
        ("p" * 64, ("omegamorph",)),
        ("valid_product", ("omegamorph",)),
        ("OFF", ("omegamorph", "off")),
    )
    with tempfile.TemporaryDirectory(prefix="omegamorph-product-policy-") as temporary:
        default_root = Path(temporary) / "default-secondary"
        default_root.mkdir()
        if configured_product_id(default_root) != "secondary":
            raise AssertionError("default secondary product fixture failed")
        if expected_schemes("secondary") != ("omegamorph", "secondary"):
            raise AssertionError("default secondary URL-scheme fixture failed")
        for product, wanted_schemes in product_policies:
            product_root = Path(temporary) / product
            product_root.mkdir()
            (product_root / ".env").write_text(
                f"OMEGAMORPH_PRODUCT_ID={product}\n", encoding="utf-8",
            )
            resolved = configured_product_id(product_root)
            if resolved != product.lower() or expected_schemes(resolved) != wanted_schemes:
                raise AssertionError(
                    f"product policy fixture failed for {product!r}: "
                    f"product={resolved!r} schemes={expected_schemes(resolved)!r}"
                )
        invalid_root = Path(temporary) / "invalid-product"
        invalid_root.mkdir()
        (invalid_root / ".env").write_text(
            "OMEGAMORPH_PRODUCT_ID=1bad\n", encoding="utf-8",
        )
        try:
            configured_product_id(invalid_root)
        except ValueError:
            pass
        else:
            raise AssertionError("CMake-invalid product id was accepted")
    checks += len(product_policies) + 2

    with tempfile.TemporaryDirectory(prefix="omegamorph-configure-timeout-") as temporary:
        timeout_root = Path(temporary)
        (timeout_root / "test.env").write_text(
            "OMEGAMORPH_PRODUCT_ID=secondary\n", encoding="utf-8",
        )
        with mock.patch(
            "subprocess.run",
            side_effect=subprocess.TimeoutExpired(
                ["cmake"], 120, output=b"partial configure evidence\n",
            ),
        ):
            passed, message = configure_case(
                Path("/unused-source"), timeout_root, "timeout-case", {}, True,
            )
        timeout_log = timeout_root / "timeout-case.configure.log"
        if (passed or "exceeded 120 seconds" not in message
                or str(timeout_log) not in message or not timeout_log.is_file()
                or "partial configure evidence" not in timeout_log.read_text(encoding="utf-8")):
            raise AssertionError(f"configure timeout did not preserve explicit evidence: {message}")
    checks += 1
    return checks


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", type=Path)
    parser.add_argument("--build-root", type=Path)
    parser.add_argument("--selftest", action="store_true")
    arguments = parser.parse_args()
    if arguments.selftest:
        count = selftest()
        print(f"SELFTEST PASS: {count} install-layout validation classes verified")
        return 0
    if arguments.source is None or arguments.build_root is None:
        parser.error("--source and --build-root are required unless --selftest is used")
    source = arguments.source.resolve()
    build_root = arguments.build_root.resolve()
    build_root.mkdir(parents=True, exist_ok=True)
    (build_root / "test.env").write_text(
        "OMEGAMORPH_API_URL=http://127.0.0.1:3874\n"
        "OMEGAMORPH_PRODUCT_ID=secondary\n"
        "OMEGAMORPH_ENABLE_RTC=0\n"
        "OMEGAMORPH_UPDATE_HOSTS=\n",
        encoding="utf-8",
    )

    variables = (
        "CMAKE_INSTALL_BINDIR",
        "CMAKE_INSTALL_LIBDIR",
        "CMAKE_INSTALL_LIBEXECDIR",
        "CMAKE_INSTALL_DATADIR",
    )
    cases: list[tuple[str, dict[str, str], bool]] = [
        ("valid-default", {}, True),
        ("valid-normalized-relative", {"CMAKE_INSTALL_LIBEXECDIR": "libexec/../libexec"}, True),
        ("valid-configured-custom-layout", dict(CUSTOM_LAYOUT), True),
        ("valid-configured-product-scheme", {"OMEGAMORPH_PRODUCT_ID": "OFF"}, True),
        ("valid-uri-invalid-underscore", {"OMEGAMORPH_PRODUCT_ID": "valid_product"}, True),
        ("valid-uri-64-char", {"OMEGAMORPH_PRODUCT_ID": "p" * 64}, True),
    ]
    for variable in variables:
        short_name = variable.removeprefix("CMAKE_INSTALL_").lower()
        cases.append((f"absolute-{short_name}", {variable: "/opt/omegamorph/escape"}, False))
        cases.append((f"parent-{short_name}", {variable: "stage/../../escape"}, False))
    cases.append(("absolute-windows-drive", {"CMAKE_INSTALL_BINDIR": "C:/omegamorph/bin"}, False))
    cases.append(("parent-backslash", {"CMAKE_INSTALL_LIBEXECDIR": "stage\\..\\..\\escape"}, False))
    cases.append(("empty-bindir", {"CMAKE_INSTALL_BINDIR": ""}, False))

    failures: list[str] = []
    for name, overrides, expected in cases:
        passed, message = configure_case(source, build_root, name, overrides, expected)
        print(message, flush=True)
        if not passed:
            failures.append(message)

    if failures:
        print(f"FAIL: {len(failures)} install-layout configure regression(s)", file=sys.stderr)
        return 1
    print(f"PASS: {len(cases)} install-layout configure cases")
    return 0


if __name__ == "__main__":
    sys.exit(main())