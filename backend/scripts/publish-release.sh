#!/usr/bin/env bash
# Build the backend for the Oracle VM's architecture and publish it as a
# GitHub release that the VM's update agent will pick up within 15 minutes.
#
# Usage:
#   backend/scripts/publish-release.sh            # tag vX.Y.Z from backend/Cargo.toml
#   backend/scripts/publish-release.sh --tag v1.8.1 [--note "message"]
#
# Requires: gh CLI (authenticated), cargo, x86_64 Linux host with glibc <= the
# VM's. For maximum portability, build with the shipped Dockerfile instead:
#   docker build -f backend/Dockerfile -t livemorph-backend-builder backend
# and point --binary at the extracted binary.
set -euo pipefail

REPO="${LM_REPO:-collinsbartholomew/omegamorphpro}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BACKEND="$ROOT/backend"
ASSET="livemorph-backend-x86_64.tar.gz"
TAG=""
NOTE=""
BINARY=""

while [ $# -gt 0 ]; do
    case "$1" in
        --tag) TAG="$2"; shift 2 ;;
        --note) NOTE="$2"; shift 2 ;;
        --binary) BINARY="$2"; shift 2 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done

if [ -z "$TAG" ]; then
    version="$(sed -n 's/^version[[:space:]]*=[[:space:]]*"\(.*\)"/\1/p' "$BACKEND/Cargo.toml" | head -n1)"
    [ -n "$version" ] || { echo "cannot read version from Cargo.toml" >&2; exit 1; }
    TAG="v$version"
fi

if [ -z "$BINARY" ]; then
    echo "==> cargo build --release (this machine, x86_64)"
    ( cd "$BACKEND" && cargo build --release --locked )
    BINARY="$BACKEND/target/release/livemorph-backend"
fi
[ -x "$BINARY" ] || { echo "missing binary: $BINARY" >&2; exit 1; }
file "$BINARY" | grep -q 'x86-64\|x86_64' || { echo "binary is not x86_64" >&2; exit 1; }

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
cp "$BINARY" "$stage/livemorph-backend"
tar -czf "$stage/$ASSET" -C "$stage" livemorph-backend
( cd "$stage" && sha256sum "$ASSET" > "$ASSET.sha256" )

echo "==> publishing release $TAG to $REPO"
if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
    gh release upload "$TAG" --repo "$REPO" \
        "$stage/$ASSET" "$stage/$ASSET.sha256" --clobber
else
    if [ -n "$NOTE" ]; then
        gh release create "$TAG" --repo "$REPO" --title "$TAG" --notes "$NOTE" \
            "$stage/$ASSET" "$stage/$ASSET.sha256"
    else
        gh release create "$TAG" --repo "$REPO" --generate-notes \
            "$stage/$ASSET" "$stage/$ASSET.sha256"
    fi
fi

echo "published $TAG; the VM update agent picks it up within ~15 minutes"