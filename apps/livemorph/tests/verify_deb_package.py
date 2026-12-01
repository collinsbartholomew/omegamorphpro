#!/usr/bin/env python3
"""Build and verify DEB dependencies against packaged ELF/version metadata."""

import argparse
import io
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile


def ar_members(blob: bytes):
    if not blob.startswith(b"!<arch>\n"):
        raise ValueError("DEB is not an ar archive")
    offset = 8
    members = {}
    while offset + 60 <= len(blob):
        header = blob[offset : offset + 60]
        name = header[:16].decode("ascii").strip().rstrip("/")
        size = int(header[48:58].decode("ascii").strip())
        offset += 60
        members[name] = blob[offset : offset + size]
        offset += size + (size % 2)
    return members


def run(command, *, timeout=30, cwd=None, env=None):
    if env is None:
        env = os.environ.copy()
        env["LC_ALL"] = "C"
    return subprocess.run(
        command,
        cwd=cwd,
        env=env,
        capture_output=True,
        text=True,
        errors="replace",
        timeout=timeout,
    )


def parse_depends(metadata: str):
    raw = next((line.split(":", 1)[1] for line in metadata.splitlines()
                if line.startswith("Depends:")), "")
    groups = []
    for raw_group in raw.split(","):
        alternatives = []
        for raw_alternative in raw_group.split("|"):
            match = re.fullmatch(
                r"\s*([a-z0-9][a-z0-9+.-]*)\s*"
                r"(?:\(\s*(>=|<=|=|>>|<<|>|<)\s*([^\s)]+)\s*\))?\s*",
                raw_alternative,
            )
            if not match:
                raise ValueError(f"Invalid Debian dependency alternative: {raw_alternative!r}")
            alternatives.append(match.groups())
        if alternatives:
            groups.append(alternatives)
    return groups


def require_dependency(groups, package: str):
    if not any(any(alternative[0] == package for alternative in group) for group in groups):
        raise ValueError(f"DEB omits required dependency: {package}")


def require_openssl_dependency(groups, major: str):
    if major == "1.1":
        require_dependency(groups, "libssl1.1")
    elif major == "3":
        # Either Debian package name is valid, but it must be in the same
        # alternatives group rather than a coincidental substring elsewhere.
        for group in groups:
            names = {alternative[0] for alternative in group}
            if "libssl3" in names or "libssl3t64" in names:
                return
        raise ValueError("DEB omits OpenSSL 3 runtime dependency (libssl3 | libssl3t64)")
    elif major.isdigit() and int(major) >= 4:
        require_dependency(groups, f"libssl{major}")
    else:
        raise ValueError(f"Unsupported OpenSSL SONAME major: {major}")


def elf_metadata(executable: pathlib.Path):
    dynamic = run(["readelf", "-d", str(executable)], timeout=20)
    versions = run(["readelf", "--version-info", str(executable)], timeout=20)
    if dynamic.returncode != 0 or versions.returncode != 0:
        raise ValueError(f"Cannot inspect ELF metadata for {executable.name}: "
                         f"{dynamic.stderr}{versions.stderr}")
    needed = set(re.findall(r"Shared library: \[([^]]+)\]", dynamic.stdout))
    version_names = set(re.findall(r"Name: ([A-Za-z0-9_.]+)", versions.stdout))
    return dynamic.stdout, needed, version_names


def verify_openssl_elf(executable: pathlib.Path, needed, version_names, dependencies):
    majors = set()
    for soname in needed:
        match = re.fullmatch(r"lib(?:ssl|crypto)\.so\.(\d+(?:\.\d+)?)", soname)
        if match:
            majors.add(match.group(1))
    for major in sorted(majors):
        require_openssl_dependency(dependencies, major)

    symbol_majors = {match.group(1) for name in version_names
                     if (match := re.fullmatch(r"OPENSSL_(\d+)\..*", name))}
    for major in sorted(symbol_majors):
        if major not in majors:
            raise ValueError(f"{executable.name} uses OPENSSL_{major} symbols without a matching SONAME")
        require_openssl_dependency(dependencies, major)
    return majors, symbol_majors


def verify_qt_elf(executable: pathlib.Path, version_names, dependencies, expected_version: str):
    expected = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", expected_version)
    if not expected:
        raise ValueError(f"Invalid Qt baseline argument: {expected_version}")
    expected_major, expected_minor, _ = (int(part) for part in expected.groups())
    required_minors = []
    for name in version_names:
        match = re.fullmatch(r"Qt_(\d+)\.(\d+)", name)
        if match:
            required_minors.append((int(match.group(1)), int(match.group(2))))
    if not required_minors:
        raise ValueError(f"{executable.name} has no Qt minor-version symbols to verify")
    required_major, required_minor = max(required_minors)
    if (expected_major, expected_minor) < (required_major, required_minor):
        raise ValueError(
            f"Qt build baseline {expected_version} is older than ELF symbol requirement "
            f"Qt_{required_major}.{required_minor}")

    constrained_packages = 0
    for group in dependencies:
        for package, operator, version in group:
            if package.startswith("libqt6") or package.startswith("qml6-module-"):
                constrained_packages += 1
                # The generator intentionally records the exact active Qt
                # baseline. A weaker/unversioned dependency is not sufficient.
                if operator != ">=" or version != expected_version:
                    raise ValueError(
                        f"Qt dependency {package} must be (>= {expected_version}), "
                        f"found {operator} {version}")
    if constrained_packages == 0:
        raise ValueError("DEB has no version-constrained Qt dependencies")
    return required_major, required_minor, constrained_packages


def verification_self_test():
    bad = parse_depends("Depends: libssl3 | libssl3t64, libqt6core6")
    try:
        require_openssl_dependency(bad, "4")
    except ValueError:
        pass
    else:
        raise ValueError("Verifier self-test accepted libssl3 for an OpenSSL 4 ELF")
    try:
        verify_qt_elf(pathlib.Path("synthetic"), {"Qt_6.12"}, bad, "6.12.1")
    except ValueError:
        pass
    else:
        raise ValueError("Verifier self-test accepted unversioned Qt dependencies")

    good = parse_depends("Depends: libssl4, libqt6core6 (>= 6.12.1)")
    require_openssl_dependency(good, "4")
    verify_qt_elf(pathlib.Path("synthetic"), {"Qt_6.12"}, good, "6.12.1")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--build-dir", required=True, type=pathlib.Path)
    parser.add_argument("--source-dir", required=True, type=pathlib.Path)
    parser.add_argument("--configuration", default="Release")
    parser.add_argument("--qt-version", required=True)
    parser.add_argument("--expect-livekit", action="store_true")
    args = parser.parse_args()
    args.build_dir = args.build_dir.resolve()
    args.source_dir = args.source_dir.resolve()
    try:
        verification_self_test()
    except ValueError as error:
        print(str(error), file=sys.stderr)
        return 1
    output_dir = args.build_dir / "_package-regression"
    if output_dir.exists():
        shutil.rmtree(output_dir)
    output_dir.mkdir(parents=True)

    package = run(
        ["cpack", "-G", "DEB", "-C", args.configuration, "-B", str(output_dir)],
        timeout=90,
        cwd=args.build_dir,
    )
    if package.returncode != 0:
        sys.stderr.write(package.stdout + package.stderr)
        return 1
    debs = sorted(output_dir.glob("*.deb"))
    if len(debs) != 1:
        print(f"Expected exactly one DEB, found: {debs}", file=sys.stderr)
        return 1

    try:
        members = ar_members(debs[0].read_bytes())
        control_name = next(name for name in members if name.startswith("control.tar"))
        data_name = next(name for name in members if name.startswith("data.tar"))
        with tarfile.open(fileobj=io.BytesIO(members[control_name]), mode="r:*") as control:
            control_member = next(m for m in control.getmembers() if m.name.lstrip("./") == "control")
            metadata = control.extractfile(control_member).read().decode("utf-8")
        dependencies = parse_depends(metadata)
        required_dependencies = (
            "libqt6core6", "libqt6qml6", "libqt6quick6", "libqt6multimedia6",
            "libqt6websockets6", "libgstreamer1.0-0", "libgstwebrtc-1.0-0",
            "gstreamer1.0-plugins-base", "gstreamer1.0-plugins-bad",
            "gstreamer1.0-plugins-good", "libnice10",
        )
        for package_name in required_dependencies:
            require_dependency(dependencies, package_name)

        with tempfile.TemporaryDirectory(prefix="lm-deb-root-", dir=args.build_dir) as temp:
            root = pathlib.Path(temp)
            executable = None
            livekit = set()
            elf_files = []
            notice_payloads = {}
            with tarfile.open(fileobj=io.BytesIO(members[data_name]), mode="r:*") as data:
                for member in data.getmembers():
                    normalized = member.name.lstrip("./")
                    if not member.isfile():
                        continue
                    destination = root / normalized
                    destination.parent.mkdir(parents=True, exist_ok=True)
                    source = data.extractfile(member)
                    with destination.open("wb") as output:
                        shutil.copyfileobj(source, output)
                    destination.chmod(member.mode)
                    if normalized.startswith("usr/share/doc/livemorph/"):
                        notice_payloads[normalized] = destination
                    if normalized.endswith("/bin/LiveMorph"):
                        executable = destination
                    if normalized.endswith("/liblivekit.so"):
                        livekit.add("liblivekit.so")
                        elf_files.append(destination)
                    elif normalized.endswith("/liblivekit_ffi.so"):
                        livekit.add("liblivekit_ffi.so")
                        elf_files.append(destination)
            if executable is None:
                raise ValueError("DEB does not contain the LiveMorph executable")
            if args.expect_livekit and livekit != {"liblivekit.so", "liblivekit_ffi.so"}:
                raise ValueError(f"DEB omits LiveKit runtime libraries: {sorted(livekit)}")

            doc_root = "usr/share/doc/livemorph"
            expected_notices = {
                f"{doc_root}/LICENSE": args.source_dir / "LICENSE",
                f"{doc_root}/copyright": args.source_dir / "LICENSE",
                f"{doc_root}/Decart.txt": args.source_dir / "packaging/licenses/Decart.txt",
                f"{doc_root}/LiveKit.txt": args.source_dir / "packaging/licenses/LiveKit.txt",
            }
            if args.expect_livekit:
                expected_notices.update({
                    f"{doc_root}/IXWebSocket.txt":
                        args.build_dir / "_deps/ixwebsocket-src/LICENSE.txt",
                    f"{doc_root}/NlohmannJson.txt":
                        args.build_dir / "_deps/nlohmann_json-src/LICENSE.MIT",
                })
            for package_path, source_notice in expected_notices.items():
                payload = notice_payloads.get(package_path)
                if payload is None:
                    raise ValueError(f"DEB omits required license notice: {package_path}")
                if not source_notice.is_file():
                    raise ValueError(f"Cannot read expected license notice: {source_notice}")
                if payload.read_bytes() != source_notice.read_bytes():
                    raise ValueError(f"License notice content differs from source: {package_path}")
            elf_files.append(executable)

            ssl_majors = set()
            openssl_symbols = set()
            for elf in elf_files:
                dynamic, needed, version_names = elf_metadata(elf)
                if elf == executable and args.expect_livekit and "$ORIGIN" not in dynamic:
                    raise ValueError("Installed executable lacks a relocatable LiveKit RUNPATH")
                majors, symbols = verify_openssl_elf(elf, needed, version_names, dependencies)
                ssl_majors.update(majors)
                openssl_symbols.update(symbols)
                linked = run(["ldd", str(elf)], timeout=20)
                if linked.returncode != 0 or "not found" in linked.stdout:
                    raise ValueError(f"Packaged ELF has unresolved runtime libraries: {elf.name}\n"
                                     f"{linked.stdout}{linked.stderr}")

            _, version_names = elf_metadata(executable)[1:]
            qt_major, qt_minor, qt_packages = verify_qt_elf(
                executable, version_names, dependencies, args.qt_version)

            home = root / "home"
            runtime = root / "runtime"
            home.mkdir()
            runtime.mkdir(mode=0o700)
            env = os.environ.copy()
            env.update({
                "LC_ALL": "C",
                "HOME": str(home),
                "XDG_CONFIG_HOME": str(home / "config"),
                "XDG_DATA_HOME": str(home / "data"),
                "XDG_CACHE_HOME": str(home / "cache"),
                "XDG_RUNTIME_DIR": str(runtime),
                "QT_QPA_PLATFORM": "offscreen",
                "QT_QUICK_CONTROLS_STYLE": "Basic",
                "NO_AT_BRIDGE": "1",
                "LIVEMORPH_API_URL": "http://127.0.0.1:9",
            })
            verified = run([str(executable), "--verify-qml"], timeout=25, env=env)
            if verified.returncode != 0:
                sys.stderr.write(verified.stdout + verified.stderr)
                raise ValueError("Packaged executable failed its QML/runtime verification")
    except (KeyError, StopIteration, ValueError, tarfile.TarError) as error:
        print(f"DEB verification failed: {error}", file=sys.stderr)
        return 1

    print(f"Verified DEB {debs[0].name}: OpenSSL SONAMEs={sorted(ssl_majors)}, "
          f"OPENSSL symbols={sorted(openssl_symbols)}, Qt ELF baseline={qt_major}.{qt_minor}, "
          f"Qt package baseline={args.qt_version} ({qt_packages} constrained packages), "
          f"license notices={len(expected_notices)}, all packaged ELF dependencies resolved, "
          "QML execution passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
