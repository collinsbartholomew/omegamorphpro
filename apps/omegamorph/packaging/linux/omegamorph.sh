#!/usr/bin/env bash
# Relocatable launcher; all application-owned runtime paths stay inside the tarball.
set -euo pipefail

SELF="$(readlink -f "${BASH_SOURCE[0]}")"
ROOT="$(cd "$(dirname "$SELF")/.." && pwd)"

export LD_LIBRARY_PATH="$ROOT/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export QT_PLUGIN_PATH="$ROOT/plugins"
export QML2_IMPORT_PATH="$ROOT/qml"
export QML_IMPORT_PATH="$ROOT/qml"

exec "$ROOT/libexec/OmegaMorph" "$@"
