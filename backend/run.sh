#!/usr/bin/env bash
# Run the LiveMorph backend in the foreground with all logs on stdout.
# Usage:
#   ./run.sh              # debug build (target/debug/livemorph-backend)
#   ./run.sh release      # release build (target/release/livemorph-backend)
# Env: .env in this directory is loaded automatically by the backend (dotenvy).
# Override anything inline, e.g.:  AUTH_MAX_ATTEMPTS=500 ./run.sh
set -euo pipefail
cd "$(dirname "$0")"

CARGO_BUILD_TIMEOUT="${CARGO_BUILD_TIMEOUT:-3600}"
export CARGO_BUILD_JOBS=1
case "$CARGO_BUILD_TIMEOUT" in
    ''|*[!0-9]*|0)
        echo "CARGO_BUILD_TIMEOUT must be a positive number of seconds" >&2
        exit 2
        ;;
esac

run_cargo_build() {
    local timeout_bin
    timeout_bin="$(command -v timeout || command -v gtimeout || true)"
    if [ -z "$timeout_bin" ]; then
        echo "GNU timeout (or gtimeout) is required for bounded Cargo builds" >&2
        return 127
    fi
    # Do not acquire or wait on a repository lock file. The hard deadline also
    # bounds Cargo's own package-cache/build-directory lock waits.
    "$timeout_bin" --signal=TERM --kill-after=30 "${CARGO_BUILD_TIMEOUT}s" \
        cargo build --locked "$@"
}

PROFILE="${1:-debug}"
if [ "$#" -gt 0 ]; then
    shift
fi
if [ "$PROFILE" = "release" ]; then
    BIN="target/release/livemorph-backend"
elif [ "$PROFILE" = "debug" ]; then
    BIN="target/debug/livemorph-backend"
else
    echo "profile must be 'debug' or 'release', got: $PROFILE" >&2
    exit 2
fi

if [ ! -x "$BIN" ]; then
    echo "binary $BIN not found — building ($PROFILE)..." >&2
    if [ "$PROFILE" = "release" ]; then
        run_cargo_build --release
    else
        run_cargo_build
    fi
fi

echo "starting $BIN (Ctrl-C to stop, logs stream below)" >&2
exec "$BIN" "$@"
