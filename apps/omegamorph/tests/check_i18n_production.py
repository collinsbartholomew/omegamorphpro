#!/usr/bin/env python3
"""Hermetic non-English production-UI regression gate for OmegaMorph.

This gate builds and runs ``tests/i18n_production_ui_harness.cpp`` against the
*real* production localization stack:

* ``apps/common/i18n/I18nManager.{h,cpp}`` is compiled unmodified,
* ``apps/omegamorph/i18n/omegamorph_en.ts`` is embedded unmodified through the
  same Qt resource mechanism the application uses (``PREFIX "/i18n"`` ->
  ``:/i18n/omegamorph_en.ts``),
* ``apps/omegamorph/qml/components/ErrorState.qml`` is loaded unmodified and
  renders the translated strings.

The only translation peer is a loopback HTTP server started inside the harness,
so the regression never touches an external network.  The translation cache is
written below the scratch directory; the repository is never modified.

The harness also covers the stale-cache and cache-containment semantics of the
production manager: a TTL-expired cache commits the language instantly and
triggers exactly one background refresh; a poisoned cache renders as plain text
(tags stripped); a structurally unusable cache is refused and the manager falls
back to an online translation.

Nothing in the production build system has to change for this gate: the
harness is compiled on demand by this script.

The gate also runs a negative control: a sandbox copy of the tree whose
translation catalog no longer covers the production UI string must make the
harness fail.  A gate that cannot fail is worthless, so the control is part of
the default run (``--skip-negative-control`` turns it off).

Usage:
    python3 tests/check_i18n_production.py [--root DIR] [--build-dir DIR]
                                            [--json] [--keep-build]
                                            [--skip-negative-control]

Exit codes: 0 = pass, 1 = regression failed, 2 = usage/environment error.
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
from pathlib import Path

TOOL_NAME = "omegamorph-i18n-production"
HARNESS_SOURCE = "i18n_production_ui_harness.cpp"

# The production UI string the regression asserts on and the catalog context it
# lives in (both come from the real production sources).
UI_STRING = "SOMETHING WENT WRONG"
UI_CONTEXT = "ErrorState"


class EnvironmentError_(RuntimeError):
    """Raised when the toolchain needed for the harness is unavailable."""


def find_tool(candidates: list[str], version_check=None) -> str:
    for candidate in candidates:
        path = candidate
        if not os.path.isabs(path):
            found = shutil.which(path)
            if not found:
                continue
            path = found
        if not os.path.isfile(path) or not os.access(path, os.X_OK):
            continue
        if version_check is not None and not version_check(path):
            continue
        return path
    raise EnvironmentError_(
        "required tool not found: " + ", ".join(candidates))


def qt6_version(tool: str) -> str:
    try:
        result = subprocess.run([tool, "-v"], capture_output=True, text=True,
                                timeout=60)
    except (OSError, subprocess.SubprocessError) as error:
        raise EnvironmentError_(f"cannot run {tool} -v: {error}") from error
    output = (result.stdout + result.stderr).strip()
    for token in output.replace("version", " ").split():
        if token[:1].isdigit():
            return token
    return output


def pkg_config(*packages: str) -> tuple[list[str], list[str]]:
    try:
        result = subprocess.run(
            ["pkg-config", "--cflags", "--libs", *packages],
            capture_output=True, text=True, timeout=120)
    except (OSError, subprocess.SubprocessError) as error:
        raise EnvironmentError_(f"pkg-config failed: {error}") from error
    if result.returncode != 0:
        raise EnvironmentError_(
            "pkg-config could not resolve " + " ".join(packages) + ": "
            + result.stderr.strip())
    tokens = result.stdout.split()
    includes = [t for t in tokens if t.startswith("-I")]
    libs = [t for t in tokens if t.startswith("-l") or t.startswith("-L")]
    others = [t for t in tokens if t not in includes and t not in libs]
    return includes + others, libs


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


def run(command: list[str], cwd: Path | None = None,
        env: dict[str, str] | None = None,
        timeout: int = 900) -> subprocess.CompletedProcess:
    return subprocess.run(command, cwd=str(cwd) if cwd else None, env=env,
                          capture_output=True, text=True, timeout=timeout)


def parse_summary(stdout: str) -> dict[str, str]:
    summary: dict[str, str] = {}
    for line in stdout.splitlines():
        if line.startswith("SUMMARY "):
            for token in line.split()[1:]:
                if "=" in token:
                    key, value = token.split("=", 1)
                    summary[key] = value
    return summary


def mutate_component(component: Path, destination: Path) -> bool:
    """Turn the production UI string into a non-translatable literal.

    The result simulates the regression this gate exists for: a production UI
    string stops being wrapped in ``qsTr()``, so a language switch leaves that
    string in English even though the catalog still contains it.
    """
    text = component.read_text(encoding="utf-8")
    needle = f'qsTr("{UI_STRING}")'
    if needle not in text:
        return False
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_text(text.replace(needle, f'"{UI_STRING}"'), encoding="utf-8")
    return True


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="check_i18n_production.py",
        description="Hermetic non-English production-UI regression gate.")
    default_root = Path(__file__).resolve().parent.parent
    parser.add_argument("--root", type=Path, default=default_root,
                        help=f"app root (default: {default_root})")
    parser.add_argument("--build-dir", type=Path, default=None,
                        help="scratch directory for the harness build "
                             "(default: $TMPDIR/omegamorph-i18n-production)")
    parser.add_argument("--json", action="store_true",
                        help="emit a machine-readable JSON report")
    parser.add_argument("--keep-build", action="store_true",
                        help="keep the scratch directory after the run")
    parser.add_argument("--skip-negative-control", action="store_true",
                        help="do not run the catalog-drift negative control")
    args = parser.parse_args(argv)

    root = args.root.resolve()
    if not root.is_dir():
        print(f"error: root is not a directory: {root}", file=sys.stderr)
        return 2
    repo_root = root.parent.parent
    common_i18n = repo_root / "apps" / "common" / "i18n"
    harness_source = root / "tests" / HARNESS_SOURCE
    catalog = root / "i18n" / "omegamorph_en.ts"
    for required in (harness_source, catalog, common_i18n / "I18nManager.cpp",
                     common_i18n / "I18nManager.h"):
        if not required.is_file():
            print(f"error: missing required file: {required}", file=sys.stderr)
            return 2

    scratch_base = args.build_dir
    if scratch_base is None:
        scratch_base = Path(os.environ.get("TMPDIR", tempfile.gettempdir())) \
            / "omegamorph-i18n-production"
    scratch_base = scratch_base.resolve()
    scratch_base.mkdir(parents=True, exist_ok=True)
    build = scratch_base / "build"
    if build.exists():
        shutil.rmtree(build)
    build.mkdir(parents=True)

    commands: list[list[str]] = []
    try:
        moc = find_tool(["/usr/lib/qt6/moc", "moc-qt6", "moc"],
                        version_check=lambda p: qt6_version(p).startswith("6."))
        rcc = find_tool(["/usr/lib/qt6/rcc", "rcc-qt6", "rcc"],
                        version_check=lambda p: qt6_version(p).startswith("6."))
        compiler = find_tool(["g++", "clang++", "c++"])
        includes, libs = pkg_config("Qt6Core", "Qt6Qml", "Qt6Quick", "Qt6Network")
        plugin_dir = Path(moc).parent / "plugins"
        if not plugin_dir.is_dir():
            plugin_dir = Path("/usr/lib/qt6/plugins")
    except EnvironmentError_ as error:
        print(f"error: {error}", file=sys.stderr)
        return 2

    # The moc output only depends on the production header and is shared by
    # every harness variant built below.
    moc_command = [moc, str(common_i18n / "I18nManager.h"),
                   "-o", str(build / "moc_I18nManager.cpp")]
    commands.append(moc_command)
    moc_result = run(moc_command)
    if moc_result.returncode != 0:
        print(f"error: {' '.join(moc_command)} failed:\n{moc_result.stderr}",
              file=sys.stderr)
        return 2

    def build_harness(catalog_file: Path, variant: str, endpoint: str) -> Path:
        resource_dir = build / variant / "res"
        (resource_dir / "i18n").mkdir(parents=True, exist_ok=True)
        shutil.copyfile(catalog_file, resource_dir / "i18n" / "omegamorph_en.ts")
        qrc = resource_dir / "omegamorph_i18n_catalog.qrc"
        qrc.write_text(
            "<RCC>\n"
            "  <qresource prefix=\"/i18n\">\n"
            "    <file alias=\"omegamorph_en.ts\">i18n/omegamorph_en.ts</file>\n"
            "  </qresource>\n"
            "</RCC>\n", encoding="utf-8")
        rcc_command = [rcc, "-name", "omegamorph_i18n_catalog",
                       "-o", str(build / variant / "qrc_omegamorph_i18n_catalog.cpp"),
                       str(qrc)]
        commands.append(rcc_command)
        rcc_result = run(rcc_command)
        if rcc_result.returncode != 0:
            raise EnvironmentError_(
                f"rcc failed:\n{rcc_result.stderr}")
        binary = build / variant / "i18n_production_ui_harness"
        # The resource translation unit is pure data: compile it on its own
        # without optimisation so the embedded catalog does not dominate the
        # build time of the gate.
        rcc_object = build / variant / "qrc_omegamorph_i18n_catalog.o"
        rcc_compile = [compiler, "-std=c++20", "-fPIC", "-O0", "-g0", "-w",
                       "-c", str(build / variant / "qrc_omegamorph_i18n_catalog.cpp"),
                       "-o", str(rcc_object)]
        commands.append(rcc_compile)
        rcc_compile_result = run(rcc_compile)
        if rcc_compile_result.returncode != 0:
            raise EnvironmentError_(
                f"resource compilation failed:\n{rcc_compile_result.stderr}")
        compile_command = [
            compiler, "-std=c++20", "-fPIC", "-O0", "-g0", "-w",
            f'-DLIVEMORPH_TRANSLATE_ENDPOINT="{endpoint}"',
            f'-DOMEGAMORPH_I18N_MANAGER_SOURCE="{common_i18n / "I18nManager.cpp"}"',
            f"-I{common_i18n}",
            *includes,
            str(harness_source),
            str(common_i18n / "I18nManager.cpp"),
            str(build / "moc_I18nManager.cpp"),
            str(rcc_object),
            "-o", str(binary),
            *libs,
        ]
        commands.append(compile_command)
        compile_result = run(compile_command)
        if compile_result.returncode != 0:
            raise EnvironmentError_(
                f"harness compilation failed:\n{compile_result.stderr}")
        return binary

    def hermetic_env(scratch: Path) -> dict[str, str]:
        for name in ("config", "data", "cache", "state", "home", "tmp"):
            (scratch / name).mkdir(parents=True, exist_ok=True)
        env = os.environ.copy()
        env.update({
            "QT_QPA_PLATFORM": "offscreen",
            "QT_PLUGIN_PATH": str(plugin_dir),
            "XDG_CONFIG_HOME": str(scratch / "config"),
            "XDG_DATA_HOME": str(scratch / "data"),
            "XDG_CACHE_HOME": str(scratch / "cache"),
            "XDG_STATE_HOME": str(scratch / "state"),
            "HOME": str(scratch / "home"),
            "TMPDIR": str(scratch / "tmp"),
            "LANG": "C.UTF-8",
            "LC_ALL": "C.UTF-8",
            "no_proxy": "*",
            "NO_PROXY": "*",
        })
        for proxy in ("http_proxy", "https_proxy", "all_proxy", "ftp_proxy"):
            env.pop(proxy, None)
        return env

    def link_module(tree_root: Path, imports: Path) -> Path:
        imports.mkdir(parents=True, exist_ok=True)
        module_link = imports / "OmegaMorph"
        if module_link.is_symlink() or module_link.exists():
            if module_link.is_symlink() or module_link.is_file():
                module_link.unlink()
            else:
                shutil.rmtree(module_link)
        os.symlink(tree_root / "qml", module_link)
        return imports

    # -- positive run: the real tree -----------------------------------------
    print("phase: building the positive harness", flush=True)
    port = free_port()
    endpoint = f"http://127.0.0.1:{port}/t"
    imports = link_module(root, scratch_base / "imports")
    try:
        binary = build_harness(catalog, "positive", endpoint)
    except EnvironmentError_ as error:
        print(f"error: {error}", file=sys.stderr)
        return 2
    run_command = [str(binary), str(root), str(imports)]
    commands.append(run_command)
    print("phase: running the positive harness", flush=True)
    try:
        run_result = run(run_command, env=hermetic_env(scratch_base))
    except subprocess.TimeoutExpired:
        print("error: harness timed out", file=sys.stderr)
        return 2

    summary = parse_summary(run_result.stdout)
    failures = int(summary.get("failures", "1")) if summary else 1
    checks = int(summary.get("checks", "0")) if summary else 0
    passed = run_result.returncode == 0 and failures == 0

    # -- negative control: a production UI string that is no longer translated --
    negative = None
    if not args.skip_negative_control:
        sandbox = scratch_base / "negative-control"
        if sandbox.exists():
            shutil.rmtree(sandbox)
        shutil.copytree(root / "qml", sandbox / "qml")
        (sandbox / "i18n").mkdir(parents=True)
        shutil.copyfile(catalog, sandbox / "i18n" / "omegamorph_en.ts")
        mutated = sandbox / "qml" / "components" / "ErrorState.qml"
        if not mutate_component(root / "qml" / "components" / "ErrorState.qml",
                                mutated):
            print("error: negative control could not mutate the component copy",
                  file=sys.stderr)
            return 2
        neg_imports = link_module(sandbox, scratch_base / "negative-imports")
        neg_command = [str(binary), str(sandbox), str(neg_imports)]
        commands.append(neg_command)
        print("phase: running the negative-control harness", flush=True)
        try:
            neg_result = run(neg_command,
                             env=hermetic_env(scratch_base / "negative"))
        except subprocess.TimeoutExpired:
            neg_result = None
        negative = {
            "detected": bool(neg_result is not None
                             and neg_result.returncode != 0
                             and "FAIL CACHE-RENDER" in neg_result.stdout),
            "exit_code": None if neg_result is None else neg_result.returncode,
            "stdout": "" if neg_result is None else neg_result.stdout,
        }

    negative_ok = negative is None or negative["detected"]
    passed = passed and negative_ok

    if not args.json:
        print(f"{TOOL_NAME}: hermetic non-English production UI regression")
        print(f"root: {root}")
        print(f"catalog: {catalog}")
        print(f"manager: {common_i18n / 'I18nManager.cpp'}")
        print(f"component: {root / 'qml/components/ErrorState.qml'}")
        print(f"endpoint: {endpoint} (loopback only)")
        print(f"build dir: {scratch_base}")
        for command in commands:
            print("CMD " + " ".join(command))
        print(run_result.stdout.rstrip())
        if run_result.stderr.strip():
            print("--- harness stderr ---")
            print(run_result.stderr.rstrip())
        print(("PASS" if passed else "FAIL")
              + f" ({checks} checks, {failures} failures)")
        if negative is not None:
            print("NEGATIVE CONTROL (the production UI string is no longer "
                  "wrapped in qsTr): "
                  + ("detected as expected" if negative["detected"]
                     else "NOT DETECTED -- the gate cannot fail"))
            for line in negative["stdout"].splitlines():
                if line.startswith("FAIL"):
                    print("  " + line)
    else:
        print(json.dumps({
            "tool": TOOL_NAME,
            "root": str(root),
            "pass": passed,
            "checks": checks,
            "failures": failures,
            "exit_code": run_result.returncode,
            "endpoint": endpoint,
            "stdout": run_result.stdout,
            "stderr": run_result.stderr,
            "negative_control": negative,
            "commands": [" ".join(c) for c in commands],
        }, indent=2, sort_keys=True))

    if not args.keep_build:
        shutil.rmtree(build, ignore_errors=True)
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
