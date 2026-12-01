#!/usr/bin/env python3
"""Execute --dev until hot reload is confirmed, then terminate the GUI."""

import argparse
import os
import pathlib
import selectors
import subprocess
import sys
import tempfile
import time


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--binary", required=True, type=pathlib.Path)
    parser.add_argument("--timeout", type=float, default=15.0)
    args = parser.parse_args()

    with tempfile.TemporaryDirectory(prefix="lm-dev-mode-", dir=args.binary.parent.parent) as temp:
        root = pathlib.Path(temp)
        runtime = root / "runtime"
        runtime.mkdir(mode=0o700)
        for name in ("config", "data", "cache"):
            (root / name).mkdir()
        env = os.environ.copy()
        env.update({
            "HOME": str(root),
            "XDG_CONFIG_HOME": str(root / "config"),
            "XDG_DATA_HOME": str(root / "data"),
            "XDG_CACHE_HOME": str(root / "cache"),
            "XDG_RUNTIME_DIR": str(runtime),
            "QT_QPA_PLATFORM": "offscreen",
            "QT_QUICK_CONTROLS_STYLE": "Basic",
            "NO_AT_BRIDGE": "1",
            "LIVEMORPH_API_URL": "http://127.0.0.1:9",
        })
        process = subprocess.Popen(
            [str(args.binary), "--dev"],
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            bufsize=1,
            env=env,
        )
        output = []
        try:
            selector = selectors.DefaultSelector()
            selector.register(process.stdout, selectors.EVENT_READ)
            deadline = time.monotonic() + args.timeout
            while time.monotonic() < deadline:
                if process.poll() is not None:
                    break
                for key, _ in selector.select(timeout=min(0.25, max(0.0, deadline - time.monotonic()))):
                    line = key.fileobj.readline()
                    if not line:
                        continue
                    output.append(line)
                    if "[dev] hot reload ON" in line:
                        print("Debug --dev loaded QML from the source tree and enabled hot reload")
                        return 0
            print("--dev did not confirm hot reload before the hard timeout", file=sys.stderr)
            return 1
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=2)
            remainder = process.stdout.read() if process.stdout else ""
            if remainder:
                output.append(remainder)
            if output:
                sys.stderr.write("".join(output[-80:]))


if __name__ == "__main__":
    raise SystemExit(main())
