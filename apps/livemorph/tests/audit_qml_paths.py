#!/usr/bin/env python3
"""Fail on absolute developer QML paths embedded in non-Debug binaries."""

import argparse
import pathlib
import subprocess
import sys


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", required=True, type=pathlib.Path)
    parser.add_argument("--source-dir", required=True, type=pathlib.Path)
    parser.add_argument("--build-dir", required=True, type=pathlib.Path)
    parser.add_argument("--configuration", required=True)
    args = parser.parse_args()

    if not args.binary.is_file():
        print(f"Missing binary: {args.binary}", file=sys.stderr)
        return 2
    lines = []
    # QStringLiteral stores paths as UTF-16 on ELF, so ASCII-only strings scans
    # produce a false sense of security. Audit both byte representations.
    for encoding_args in ([], ["-e", "l"]):
        result = subprocess.run(
            ["strings", "-a", *encoding_args, str(args.binary)],
            check=True,
            capture_output=True,
            text=True,
            errors="replace",
            timeout=120,
        )
        lines.extend(result.stdout.splitlines())
    source_qml = str((args.source_dir / "qml").resolve())
    roots = tuple(str(path.resolve()) for path in (args.source_dir, args.build_dir))

    if args.configuration == "Debug":
        if source_qml not in lines:
            print("Debug binary lost LIVEMORPH_QML_SOURCE_DIR; --dev hot reload is broken", file=sys.stderr)
            return 1
        print("Debug binary retains its source QML directory for --dev")
        return 0

    leaked = []
    for line in lines:
        if not line.startswith("/") or not line.startswith(roots):
            continue
        lower = line.lower()
        if "/qml/" in lower or lower.endswith(("/qml", ".qml", ".qmlcache")):
            leaked.append(line)
    if leaked:
        print("Absolute source/build QML paths leaked into release binary:", file=sys.stderr)
        for path in sorted(set(leaked)):
            print(path, file=sys.stderr)
        return 1
    if source_qml in lines:
        print("Release binary still contains LIVEMORPH_QML_SOURCE_DIR", file=sys.stderr)
        return 1
    print(f"{args.configuration} binary contains no absolute source/build QML paths")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
