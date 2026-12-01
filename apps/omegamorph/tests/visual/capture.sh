#!/usr/bin/env bash
# Capture the 30 stage-6 states with the native --shot runner under strict
# resource limits (1 CPU, 2 GB RAM, no swap), then validate every PNG.
#
# usage: capture.sh <binary> <output-dir> [baseline-evidence.json]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BINARY="${1:-${ROOT}/build/bin/OmegaMorph}"
OUTPUT="${2:-${ROOT}/build/stage6-shots}"
BASELINE="${3:-}"
mkdir -p "${OUTPUT}"

# Cross-form-factor determinism and stale-capture guardrails.
export QT_QPA_PLATFORM=offscreen
export QT_QUICK_CONTROLS_STYLE=Basic
MAX_AGE="${OMEGAMORPH_SHOT_MAX_AGE:-86400}"

systemd-run --user --scope --quiet -p MemoryMax=2G -p MemorySwapMax=0 -p CPUQuota=100% \
  nice -n 10 ionice -c3 taskset -c 0 "${BINARY}" --shot "${OUTPUT}"

ARGS=(--images "${OUTPUT}"
      --evidence "${OUTPUT}/stage6-evidence.json"
      --max-age "${MAX_AGE}")
if [[ -n "${BASELINE}" && -f "${BASELINE}" ]]; then
  ARGS+=(--baseline "${BASELINE}")
fi
python3 "${ROOT}/tests/visual/verify_visual.py" "${ARGS[@]}"

# The capture states must stay semantically in parity with the manifest, the
# production shot matrix, the router, and the runtime QML assertions.
python3 "${ROOT}/tests/visual/check_state_expectations.py" --root "${ROOT}"