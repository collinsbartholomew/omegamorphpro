#!/usr/bin/env python3
"""Extract signing entitlements from an iOS provisioning profile.

The profile is treated as audit input only. The extracted entitlements are the
ones a native packaging run supplies to codesign; unsupported capabilities remain
a validator failure rather than being stripped silently.
"""

from __future__ import annotations

import argparse
from pathlib import Path
import plistlib
import subprocess
import sys


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    arguments = parser.parse_args()
    if not arguments.profile.is_file():
        print(f"error: provisioning profile not found: {arguments.profile}", file=sys.stderr)
        return 1
    decoded = subprocess.run(
        ["security", "cms", "-D", "-i", str(arguments.profile.resolve())],
        check=False,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if decoded.returncode != 0:
        print(
            f"error: cannot decode profile {arguments.profile}: "
            f"{decoded.stderr.decode(errors='replace').strip()}",
            file=sys.stderr,
        )
        return 1
    try:
        profile = plistlib.loads(decoded.stdout)
    except (plistlib.InvalidFileException, ValueError) as error:
        print(f"error: invalid provisioning profile: {error}", file=sys.stderr)
        return 1
    entitlements = profile.get("Entitlements")
    if not isinstance(entitlements, dict):
        print("error: provisioning profile has no Entitlements dictionary", file=sys.stderr)
        return 1
    arguments.output.parent.mkdir(parents=True, exist_ok=True)
    with arguments.output.open("wb") as stream:
        plistlib.dump(entitlements, stream, sort_keys=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())