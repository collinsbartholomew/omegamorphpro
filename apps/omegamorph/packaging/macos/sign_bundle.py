#!/usr/bin/env python3
"""Sign bundled Mach-O code inside-out, then verify the resulting signatures."""

import argparse
import os
from pathlib import Path
import subprocess
import sys

MACHO_MAGICS = {
    b"\xfe\xed\xfa\xce", b"\xce\xfa\xed\xfe",
    b"\xfe\xed\xfa\xcf", b"\xcf\xfa\xed\xfe",
    b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca",
    b"\xca\xfe\xba\xbf", b"\xbf\xba\xfe\xca",
}
BUNDLE_SUFFIXES = {".app", ".appex", ".bundle", ".framework", ".xpc"}


def fail(message):
    raise RuntimeError(message)


def is_macho(path):
    if not path.is_file():
        return False
    with path.open("rb") as stream:
        return stream.read(4) in MACHO_MAGICS


def require_contained(path, app):
    if path != app and app not in path.parents:
        fail(f"Refusing to sign a path outside the app: {path}")


def run(command, capture=False):
    result = subprocess.run(
        [str(part) for part in command],
        check=False,
        text=True,
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.STDOUT if capture else None,
    )
    if result.returncode != 0:
        detail = f"\n{result.stdout}" if capture and result.stdout else ""
        fail(f"Command failed ({result.returncode}): {' '.join(map(str, command))}{detail}")
    return result.stdout or ""


def signing_candidates(app, main_executable):
    """Return real paths, with contained code before its containing bundles."""
    candidates = {}
    for root, directories, files in os.walk(app, followlinks=False):
        root_path = Path(root)
        for name in directories + files:
            path = root_path / name
            if path.is_symlink():
                try:
                    require_contained(path.resolve(strict=True), app)
                except OSError as error:
                    fail(f"Broken bundle symlink {path}: {error}")
        for name in directories:
            path = root_path / name
            if path.suffix in BUNDLE_SUFFIXES and path != app:
                real_path = path.resolve(strict=True)
                require_contained(real_path, app)
                candidates[real_path] = real_path
        for name in files:
            path = root_path / name
            try:
                if is_macho(path):
                    real_path = path.resolve(strict=True)
                    require_contained(real_path, app)
                    if real_path != main_executable:
                        candidates[real_path] = real_path
            except OSError as error:
                fail(f"Cannot inspect {path}: {error}")
    ordered = sorted(candidates, key=lambda path: (len(path.parts), str(path)), reverse=True)
    return ordered


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--mode", choices=("adhoc", "developer-id"), required=True)
    parser.add_argument("--identity", help="Developer ID Application identity or SHA-1 hash")
    parser.add_argument("--entitlements", type=Path)
    parser.add_argument("--keychain", type=Path)
    args = parser.parse_args()

    if sys.platform != "darwin":
        fail("Signing is supported only on macOS")
    app = args.app.resolve(strict=True)
    main_executable = app / "Contents" / "MacOS" / "OmegaMorph"
    if not app.is_dir() or not is_macho(main_executable):
        fail(f"Not an OmegaMorph app bundle: {app}")
    main_real = main_executable.resolve(strict=True)
    require_contained(main_real, app)
    if args.mode == "developer-id" and not args.identity:
        fail("Developer ID mode requires --identity")
    if args.entitlements and not args.entitlements.is_file():
        fail(f"Entitlements file does not exist: {args.entitlements}")
    if args.keychain and not args.keychain.is_file():
        fail(f"Keychain does not exist: {args.keychain}")

    identity = args.identity if args.mode == "developer-id" else "-"
    common = ["codesign", "--force", "--sign", identity]
    if args.mode == "developer-id":
        common += ["--options", "runtime", "--timestamp"]
    else:
        common += ["--timestamp=none"]
    if args.keychain:
        common += ["--keychain", args.keychain.resolve()]

    candidates = signing_candidates(app, main_real)
    for candidate in candidates:
        run(common + ["--verbose=2", candidate])
    main_command = common + ["--verbose=2"]
    if args.entitlements:
        main_command += ["--entitlements", args.entitlements.resolve()]
    run(main_command + [app])

    for candidate in candidates:
        run(["codesign", "--verify", "--strict", "--verbose=2", candidate])
    run(["codesign", "--verify", "--deep", "--strict", "--verbose=4", app])
    details = run(["codesign", "-dvvv", app], capture=True)
    if args.mode == "developer-id":
        if "Authority=Developer ID Application:" not in details:
            fail("The final app signature is not a Developer ID Application signature")
        if "TeamIdentifier=" not in details or "TeamIdentifier=not set" in details:
            fail("The final app signature has no TeamIdentifier")
    elif "Signature=adhoc" not in details:
        fail("The final app does not have the requested ad-hoc signature")

    print(f"Signed and verified {len(candidates)} nested Mach-O/bundle items plus {app.name}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, subprocess.SubprocessError) as error:
        print(f"error: {error}", file=sys.stderr)
        sys.exit(1)
