#!/usr/bin/env bash
# =============================================================================
# LiveMorph Platform — Unified Verification Gate
# Runs: backend unit + hardening tests, live integration suite, endpoint smoke.
# Usage: bash verify.sh [--quick]   (--quick skips a fresh build)
# =============================================================================
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKEND="$ROOT/backend"
BASE="${BASE:-http://127.0.0.1:3874}"
QUICK="${QUICK:-}"
if [[ "${1:-}" == "--quick" ]]; then QUICK=1; fi

GREEN='\033[0;32m'; RED='\033[0;31m'; CYAN='\033[0;36m'; NC='\033[0m'
FAILED=0

# Keep build/test deadlines explicit and aligned with Kaggle's one-hour build
# cap. Commands are never serialized through .build.lock/flock: stale lock files
# cannot strand this gate, and GNU timeout also bounds tool-internal lock waits.
CARGO_CHECK_TIMEOUT="${CARGO_CHECK_TIMEOUT:-900}"
CARGO_TEST_TIMEOUT="${CARGO_TEST_TIMEOUT:-3600}"
CARGO_BUILD_TIMEOUT="${CARGO_BUILD_TIMEOUT:-3600}"
export CARGO_BUILD_JOBS=1
CMAKE_CONFIGURE_TIMEOUT="${CMAKE_CONFIGURE_TIMEOUT:-600}"
FRONTEND_BUILD_TIMEOUT="${FRONTEND_BUILD_TIMEOUT:-3600}"
FRONTEND_TEST_TIMEOUT="${FRONTEND_TEST_TIMEOUT:-900}"
INTEGRATION_TEST_TIMEOUT="${INTEGRATION_TEST_TIMEOUT:-900}"
PYTHON_TEST_TIMEOUT="${PYTHON_TEST_TIMEOUT:-180}"
QML_TEST_TIMEOUT="${QML_TEST_TIMEOUT:-45}"
DEPLOYMENT_CHECK_TIMEOUT="${DEPLOYMENT_CHECK_TIMEOUT:-60}"
TIMEOUT_BIN="$(command -v timeout || command -v gtimeout || true)"

run_bounded() {
  local seconds="$1"
  shift
  case "$seconds" in
    ''|*[!0-9]*|0) echo "invalid hard timeout: $seconds" >&2; return 125 ;;
  esac
  if [ -z "$TIMEOUT_BIN" ]; then
    echo "GNU timeout (or gtimeout) is required for bounded verification" >&2
    return 127
  fi
  "$TIMEOUT_BIN" --signal=TERM --kill-after=30s "${seconds}s" "$@"
}

require_named_ctest() {
  local build_dir="$1" test_name="$2" listing
  if ! listing="$(run_bounded "$DEPLOYMENT_CHECK_TIMEOUT" ctest --test-dir "$build_dir" -N -R "^${test_name}$" 2>&1)"; then
    printf '%s\n' "$listing" >&2
    return 1
  fi
  if ! grep -Fq ": ${test_name}" <<<"$listing"; then
    echo "required CTest test is not registered: ${test_name} (qmltestrunner may be absent)" >&2
    return 1
  fi
  run_bounded "$FRONTEND_TEST_TIMEOUT" ctest --test-dir "$build_dir" \
    --no-tests=error --output-on-failure --parallel 1 -R "^${test_name}$"
}

count_motion_violations() {
  grep -rnE --include=*.qml --include=*.cpp --include=*.h "\b[A-Za-z]*(Animation|Animator)\b|\bBehavior\b|\bTransition\b|\b(PropertyAction|ScriptAction)\b|QPropertyAnimation|QAbstractAnimation" "$@" 2>/dev/null \
    | sed -E 's#(//|/\*|\*/).*##' \
    | sed -E 's/\bboundsBehavior\b//g' \
    | grep -vE '^[^:]+:[0-9]+:[[:space:]]*$' \
    | grep -vE '^[^:]+:[0-9]+:[[:space:]]*\*' \
    | wc -l
  return 0
}

step() { echo -e "\n${CYAN}════ $1 ════${NC}"; }
ok()   { echo -e "  ${GREEN}✓${NC} $1"; }
bad()  { echo -e "  ${RED}✗${NC} $1"; FAILED=1; }

APP_DIR="$ROOT/apps/livemorph"
OMEGA_APP_DIR="$ROOT/apps/omegamorph"
OMEGA_BUILD_DIR="${OMEGAMORPH_BUILD_DIR:-$OMEGA_APP_DIR/build}"
OMEGA_ENV_TMP=""

VERIFY_BACKEND_PID_FILE="${TMPDIR:-/tmp}/verify_backend_$$.pid"
VERIFY_BACKEND_IDENTITY_FILE="${TMPDIR:-/tmp}/verify_backend_$$.identity"
VERIFY_BACKEND_LOG="${TMPDIR:-/tmp}/verify_backend_$$.log"
GATE_STARTED_BACKEND=0
GATE_CLEANUP_DONE=0
GATE_REGISTRATION_IN_PROGRESS=0
GATE_REGISTRATION_CLEANUP_TIMEOUT="${GATE_REGISTRATION_CLEANUP_TIMEOUT:-10}"

gate_process_identity() {
  local pid="$1" stat rest state start_time exe pgid
  [[ "$pid" =~ ^[0-9]+$ ]] || return 1
  IFS= read -r stat < "/proc/$pid/stat" 2>/dev/null || return 1
  rest="${stat##*) }"
  set -- $rest
  state="$1"
  [ "$state" != "Z" ] || return 1
  start_time="${20}"
  pgid="$3"
  exe="$(readlink "/proc/$pid/exe" 2>/dev/null)" || return 1
  exe="${exe% (deleted)}"
  printf '%s|%s|%s\n' "$start_time" "$exe" "$pgid"
}

record_gate_backend() {
  local attempts="${1:-50}"
  local pid expected identity start_time exe pgid attempt
  [ -f "$VERIFY_BACKEND_PID_FILE" ] || return 1
  pid="$(cat "$VERIFY_BACKEND_PID_FILE" 2>/dev/null || true)"
  [[ "$pid" =~ ^[0-9]+$ ]] || return 1
  expected="$(readlink -f "$BACKEND/target/debug/livemorph-backend")" || return 1
  for ((attempt=0; attempt<attempts; attempt++)); do
    identity="$(gate_process_identity "$pid")" || true
    if [ -n "$identity" ]; then
      IFS='|' read -r start_time exe pgid <<< "$identity"
      if [ "$exe" = "$expected" ] && [ "$pgid" = "$pid" ]; then
        printf '%s\n' "$identity" > "$VERIFY_BACKEND_IDENTITY_FILE"
        return 0
      fi
    fi
    kill -0 "$pid" 2>/dev/null || return 1
    sleep 0.1
  done
  return 1
}

gate_identity_matches() {
  local pid recorded current
  [ -f "$VERIFY_BACKEND_PID_FILE" ] && [ -f "$VERIFY_BACKEND_IDENTITY_FILE" ] || return 1
  pid="$(cat "$VERIFY_BACKEND_PID_FILE" 2>/dev/null || true)"
  recorded="$(cat "$VERIFY_BACKEND_IDENTITY_FILE" 2>/dev/null || true)"
  current="$(gate_process_identity "$pid")" || return 1
  [ -n "$recorded" ] && [ "$recorded" = "$current" ]
}

gate_process_group_alive() {
  local pgid="$1"
  [[ "$pgid" =~ ^[1-9][0-9]*$ ]] || return 1
  kill -0 -- "-$pgid" 2>/dev/null
}

probe_gate_backend_health() {
  local url="$1" status
  if [ "$GATE_STARTED_BACKEND" = 1 ] && ! gate_identity_matches; then
    return 2
  fi
  curl -sf --max-time 2 "$url" >/dev/null 2>&1
  status=$?
  # The owned process may exit while curl waits and a foreign listener may
  # answer. Never trust a response until identity is revalidated afterward.
  if [ "$GATE_STARTED_BACKEND" = 1 ] && ! gate_identity_matches; then
    return 2
  fi
  return "$status"
}

start_gate_backend() {
  GATE_STARTED_BACKEND=1
  GATE_REGISTRATION_IN_PROGRESS=1
  (umask 077 && : > "$VERIFY_BACKEND_LOG")
  (
    cd "$BACKEND" || exit 1
    # Background only the exec'd backend, not an async `cd && command`
    # wrapper that retains the caller's pipes and waits for the service.
    setsid python3 scripts/with_dotenv.py .env ./target/debug/livemorph-backend \
      >> "$VERIFY_BACKEND_LOG" 2>&1 < /dev/null &
    echo $! > "$VERIFY_BACKEND_PID_FILE"
    disown
  )
  local registration_status=0
  record_gate_backend || registration_status=$?
  if [ "$registration_status" = 0 ]; then
    GATE_REGISTRATION_IN_PROGRESS=0
  fi
  # On failure the wrapper may exec later. Preserve registration-in-progress
  # so EXIT cleanup keeps probing instead of abandoning the starting process.
  return "$registration_status"
}

cleanup_gate_backend() {
  [ "${GATE_CLEANUP_DONE:-0}" = 0 ] || return 0
  GATE_CLEANUP_DONE=1
  trap '' HUP INT TERM
  local pid recorded pgid attempt
  if [ "${GATE_REGISTRATION_IN_PROGRESS:-0}" = 1 ]; then
    # EXIT/TERM or the initial five-second timeout can precede exec. Retry in
    # bounded single steps while the recorded wrapper is still alive. Never
    # substitute a PID-only kill when identity cannot be established.
    local registration_deadline=$((SECONDS + GATE_REGISTRATION_CLEANUP_TIMEOUT))
    while [ "$SECONDS" -lt "$registration_deadline" ]; do
      if record_gate_backend 1; then
        break
      fi
      pid="$(cat "$VERIFY_BACKEND_PID_FILE" 2>/dev/null || true)"
      if ! [[ "$pid" =~ ^[0-9]+$ ]] || ! kill -0 "$pid" 2>/dev/null; then
        break
      fi
      sleep 0.1
    done
    GATE_REGISTRATION_IN_PROGRESS=0
  fi
  if [ -f "$VERIFY_BACKEND_PID_FILE" ] && [ -f "$VERIFY_BACKEND_IDENTITY_FILE" ]; then
    pid="$(cat "$VERIFY_BACKEND_PID_FILE" 2>/dev/null || true)"
    recorded="$(cat "$VERIFY_BACKEND_IDENTITY_FILE" 2>/dev/null || true)"
    IFS='|' read -r _ _ pgid <<< "$recorded"
    # A reused PID, different executable, or foreign PGID is never signaled.
    if gate_identity_matches && [ "$pgid" = "$pid" ]; then
      kill -TERM -- "-$pgid" 2>/dev/null || true
      for ((attempt=0; attempt<50; attempt++)); do
        gate_process_group_alive "$pgid" || break
        sleep 0.1
      done
      if gate_process_group_alive "$pgid"; then
        kill -KILL -- "-$pgid" 2>/dev/null || true
        for ((attempt=0; attempt<20; attempt++)); do
          gate_process_group_alive "$pgid" || break
          sleep 0.1
        done
      fi
    fi
  fi
  rm -f "$VERIFY_BACKEND_PID_FILE" "$VERIFY_BACKEND_IDENTITY_FILE"
  return 0
}

trap cleanup_gate_backend EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

step "1/7 Backend build (cargo check)"
if ( cd "$BACKEND" && run_bounded "$CARGO_CHECK_TIMEOUT" cargo check --locked ) >/tmp/verify_cargo.log 2>&1; then
  ok "cargo check"
else
  bad "cargo check"; tail -20 /tmp/verify_cargo.log
fi

step "2/7 Backend unit + hardening tests (cargo test)"
if ( cd "$BACKEND" && run_bounded "$CARGO_TEST_TIMEOUT" cargo test --locked ) >/tmp/verify_cargo_test.log 2>&1; then
  ok "cargo test"
  grep -E "test result: ok" /tmp/verify_cargo_test.log | sed 's/^/    /'
else
  bad "cargo test"; tail -20 /tmp/verify_cargo_test.log
fi

if [ -n "${LIVEMORPH_TEST_MONGODB_URI:-}" ]; then
  if ( cd "$BACKEND" && LIVEMORPH_TEST_MONGODB_URI="$LIVEMORPH_TEST_MONGODB_URI" run_bounded "$CARGO_TEST_TIMEOUT" cargo test --locked -- --ignored --test-threads=1 ) >/tmp/verify_cargo_mongo_test.log 2>&1; then
    ok "Mongo-backed ignored regressions"
    grep -E "test result: ok" /tmp/verify_cargo_mongo_test.log | sed 's/^/    /'
  else
    bad "Mongo-backed ignored regressions"; tail -30 /tmp/verify_cargo_mongo_test.log
  fi
else
  bad "Mongo-backed ignored regressions require LIVEMORPH_TEST_MONGODB_URI pointing to an isolated disposable MongoDB"
fi

step "3/7 Ensure backend is running at $BASE"
# The integration suite makes many same-IP auth calls, so run the gate backend
# with test-scaled rate limits and a fresh in-memory limiter (restart if up).
SKIP_LIVE=0
if ( cd "$BACKEND" && run_bounded "$CARGO_BUILD_TIMEOUT" cargo build --locked ) >/tmp/verify_build.log 2>&1; then
  EXPLICIT_ADMIN_SECRET="${ADMIN_SECRET:-}"
  # Test-scale limits so the suites' repeated same-IP calls don't lock out.
  export AUTH_MAX_ATTEMPTS=500
  # The suites send the test admin secret; .env ships ADMIN_SECRET empty by
  # design, so take it from backend/.test.env (single source of truth) AFTER
  # the .env export loop above.
  if [ -n "${EXPLICIT_ADMIN_SECRET}" ]; then
    export ADMIN_SECRET="$EXPLICIT_ADMIN_SECRET"
  elif [ "$BASE" = "http://127.0.0.1:3874" ] && [ -z "${ADMIN_SECRET:-}" ] && [ -f "$BACKEND/.test.env" ]; then
    _ts=$(grep -E '^ADMIN_SECRET=' "$BACKEND/.test.env" | head -1 | cut -d= -f2- | sed 's/^"//; s/"$//')
    [ -n "$_ts" ] && export ADMIN_SECRET="$_ts"
  fi
  # Export BASE so the integration suite targets the same host we health-check
  # (integration_tests.sh honors BASE; endpoint_smoke.sh already does).
  export BASE
  if [ "$BASE" != "http://127.0.0.1:3874" ]; then
    if [ -n "${LIVEMORPH_TEST_MONGODB_URI:-}" ]; then
      export MONGODB_URI="$LIVEMORPH_TEST_MONGODB_URI"
    fi
    if [ -n "${LIVEMORPH_TEST_MONGODB_DB:-}" ]; then
      export MONGODB_DB="$LIVEMORPH_TEST_MONGODB_DB"
    fi
    if [ -n "${LIVEMORPH_TEST_MONGODB_DB_SECONDARY:-}" ]; then
      export MONGODB_DB_SECONDARY="$LIVEMORPH_TEST_MONGODB_DB_SECONDARY"
    fi
  fi
  # Only boot a local gate backend when BASE is the default; with a remote BASE
  # we must not kill or replace whatever is running there.
  if [ "$BASE" = "http://127.0.0.1:3874" ]; then
    GATE_DEAD=0
    sleep 1
    if [ -n "${LIVEMORPH_TEST_MONGODB_URI:-}" ]; then
      export MONGODB_URI="$LIVEMORPH_TEST_MONGODB_URI"
    fi
    export MONGODB_DB="${LIVEMORPH_TEST_MONGODB_DB:-livemorph_test}"
    export MONGODB_DB_SECONDARY="${LIVEMORPH_TEST_MONGODB_DB_SECONDARY:-secondary_test}"
    if curl -sf --max-time 2 "$BASE/api/v1/health" >/dev/null 2>&1; then
      FOREIGN_LISTENER=1
    else
      FOREIGN_LISTENER=0
    fi
    # The gate backend is a local development instance: force development mode
    # so a fresh shell (no RUST_ENV in env, .env without RUST_ENV) does not
    # default to production and fail closed on dev-only flags.
    export RUST_ENV=development
    if [ "$FOREIGN_LISTENER" = 0 ]; then
      if ! start_gate_backend; then
        GATE_DEAD=1
      fi
    else
      GATE_STARTED_BACKEND=0
    fi
  else
    GATE_STARTED_BACKEND=0
    FOREIGN_LISTENER=0
  fi
  for i in $(seq 1 20); do
    if [ "$GATE_STARTED_BACKEND" = 1 ] && ! gate_identity_matches; then
      GATE_DEAD=1
      break
    fi
    if probe_gate_backend_health "$BASE/api/v1/health"; then
      break
    else
      if [ "$?" = 2 ]; then
        GATE_DEAD=1
        break
      fi
    fi
    sleep 1
  done
else
  bad "cargo build"; tail -20 /tmp/verify_build.log
  GATE_STARTED_BACKEND=0
  FOREIGN_LISTENER=0
  GATE_DEAD=0
  SKIP_LIVE=1
fi
if [ "$BASE" != "http://127.0.0.1:3874" ] && [ "${LIVEMORPH_TEST_ALLOW_EXTERNAL_BACKEND:-0}" != "1" ]; then
  bad "non-default BASE requires LIVEMORPH_TEST_ALLOW_EXTERNAL_BACKEND=1 to confirm an isolated test backend and disposable databases"
  SKIP_LIVE=1
fi
if [ "${FOREIGN_LISTENER:-0}" = 1 ]; then
  bad "another backend already listens on $BASE — stop it (or run: BASE=http://127.0.0.1:3875 bash verify.sh) so the gate tests its own instance"
  SKIP_LIVE=1
elif [ "${GATE_DEAD:-0}" = 1 ]; then
  bad "gate backend died or failed identity verification (see $VERIFY_BACKEND_LOG)"
  tail -5 "$VERIFY_BACKEND_LOG"
  SKIP_LIVE=1
elif probe_gate_backend_health "$BASE/api/v1/health"; then
  ok "backend reachable"
else
  if [ "$?" = 2 ]; then
    GATE_DEAD=1
  fi
  bad "backend not reachable or owned identity changed (see $VERIFY_BACKEND_LOG)"
  SKIP_LIVE=1
fi

step "4/7 Integration suite + endpoint smoke"
if [ "$SKIP_LIVE" = 1 ]; then
  bad "integration_tests.sh (skipped: no trusted gate backend)"
  bad "endpoint_smoke.sh (skipped: no trusted gate backend)"
else
  if ( cd "$BACKEND" && run_bounded "$INTEGRATION_TEST_TIMEOUT" python3 scripts/with_dotenv.py .env bash tests/integration_tests.sh ) >/tmp/verify_integration.log 2>&1; then
    ok "integration_tests.sh"
    grep -E "Passed:|Failed:" /tmp/verify_integration.log | sed 's/^/    /'
  else
    bad "integration_tests.sh"; grep -E "✗|FAIL" /tmp/verify_integration.log | head -20
  fi
  if ( cd "$BACKEND" && BASE="$BASE" run_bounded "$INTEGRATION_TEST_TIMEOUT" python3 scripts/with_dotenv.py .env python3 tests/stale_slot_regression.py ) >/tmp/verify_slot.log 2>&1; then
    ok "stale slot regression"
  else
    bad "stale_slot_regression.py"; tail -20 /tmp/verify_slot.log
  fi
  if ( cd "$BACKEND" && run_bounded "$INTEGRATION_TEST_TIMEOUT" python3 scripts/with_dotenv.py .env bash scripts/endpoint_smoke.sh ) >/tmp/verify_smoke.log 2>&1; then
    ok "endpoint_smoke.sh"
    grep -E "Results:" /tmp/verify_smoke.log | sed 's/^/    /'
  else
    bad "endpoint_smoke.sh"; grep -E "FAIL" /tmp/verify_smoke.log | head -20
  fi
fi

step "5/7 Frontend CTest + QML load verification"
if [[ "$QUICK" != 1 ]]; then
  cmake_args=(-S . -B build)
  [[ -n "${CMAKE_PREFIX_PATH:-}" ]] && cmake_args+=(-DCMAKE_PREFIX_PATH="$CMAKE_PREFIX_PATH")
  [[ -n "${DECART_LIVEKIT_LOCAL_DIR:-}" ]] && cmake_args+=(-DDECART_LIVEKIT_LOCAL_DIR="$DECART_LIVEKIT_LOCAL_DIR")
  [[ -n "${LIVEMORPH_ENABLE_DECART_SDK:-}" ]] && cmake_args+=(-DLIVEMORPH_ENABLE_DECART_SDK="$LIVEMORPH_ENABLE_DECART_SDK")
  if ( cd "$APP_DIR" && run_bounded "$CMAKE_CONFIGURE_TIMEOUT" cmake "${cmake_args[@]}" ) >/tmp/verify_qml_build.log 2>&1; then
    if ( cd "$APP_DIR" && run_bounded "$FRONTEND_BUILD_TIMEOUT" cmake --build build --parallel 1 ) >>/tmp/verify_qml_build.log 2>&1; then
      ok "frontend build"
    else
      bad "frontend build"; tail -20 /tmp/verify_qml_build.log
    fi
  else
    bad "frontend configure"; tail -20 /tmp/verify_qml_build.log
  fi
fi
if [[ -x "$APP_DIR/build/bin/LiveMorph" ]]; then
  # QPA=offscreen required; the app sets it when --verify-qml is passed
  if ( cd "$APP_DIR" && run_bounded "$QML_TEST_TIMEOUT" env LIVEMORPH_API_URL="$BASE" ./build/bin/LiveMorph --verify-qml ) >/tmp/verify_qml_run.log 2>&1; then
    ok "QML load: PASS"
  else
    bad "QML load: FAIL (see /tmp/verify_qml_run.log)"
    tail -20 /tmp/verify_qml_run.log
  fi
else
  bad "LiveMorph binary not found — skip QML verify"
fi
if [[ -f "$APP_DIR/build/CTestTestfile.cmake" ]]; then
  if ( cd "$APP_DIR" && run_bounded "$FRONTEND_TEST_TIMEOUT" ctest --test-dir build --no-tests=error --output-on-failure --parallel 1 ) >/tmp/verify_frontend_smoke.log 2>&1; then
    ok "frontend CTest suite: PASS"
  else
    bad "frontend CTest suite: FAIL"
    tail -20 /tmp/verify_frontend_smoke.log
  fi
else
  bad "CTest metadata not found"
fi

OMEGA_ENV_FILE="${OMEGAMORPH_ENV_FILE:-}"
if [ -z "$OMEGA_ENV_FILE" ]; then
  OMEGA_ENV_TMP="/tmp/omegamorph_verify_$$.env"
  OMEGA_ENV_FILE="$OMEGA_ENV_TMP"
  RTC_ENABLED=0
  [ -n "${DECART_LIVEKIT_LOCAL_DIR:-}" ] && RTC_ENABLED=1
  if ! ( umask 077 && printf 'OMEGAMORPH_API_URL=%s\nOMEGAMORPH_PRODUCT_ID=secondary\nOMEGAMORPH_ENABLE_RTC=%s\n' "$BASE" "$RTC_ENABLED" >"$OMEGA_ENV_FILE" ); then
    bad "OmegaMorph test environment could not be created"
  fi
fi
if [[ "$QUICK" != 1 ]]; then
  if ( cd "$OMEGA_APP_DIR" && OMEGAMORPH_ENV_FILE="$OMEGA_ENV_FILE" BUILD_DIR="$OMEGA_BUILD_DIR" BUILD_TYPE=Debug JOBS=1 VERIFY=0 run_bounded "$FRONTEND_BUILD_TIMEOUT" ./build.sh ) >/tmp/verify_omegamorph_build.log 2>&1; then
    ok "OmegaMorph build"
  else
    bad "OmegaMorph build"; tail -20 /tmp/verify_omegamorph_build.log
  fi
fi
if ( cd "$OMEGA_APP_DIR" && require_named_ctest "$OMEGA_BUILD_DIR" omegamorph_qml_quick ) >/tmp/verify_omegamorph_qml_quick.log 2>&1; then
  ok "OmegaMorph required QML Quick test: PASS"
else
  bad "OmegaMorph required QML Quick test missing or failed"; tail -20 /tmp/verify_omegamorph_qml_quick.log
fi
if [[ -f "$OMEGA_BUILD_DIR/CTestTestfile.cmake" ]]; then
  if ( cd "$OMEGA_APP_DIR" && run_bounded "$FRONTEND_TEST_TIMEOUT" ctest --test-dir "$OMEGA_BUILD_DIR" --no-tests=error --output-on-failure --parallel 1 ) >/tmp/verify_omegamorph_tests.log 2>&1; then
    ok "OmegaMorph CTest suite: PASS"
  else
    bad "OmegaMorph CTest suite: FAIL"; tail -20 /tmp/verify_omegamorph_tests.log
  fi
else
  bad "OmegaMorph CTest metadata not found"
fi
if [[ -x "$OMEGA_BUILD_DIR/bin/OmegaMorph" ]]; then
  if ( cd "$OMEGA_APP_DIR" && run_bounded "$QML_TEST_TIMEOUT" env QT_QPA_PLATFORM=offscreen "$OMEGA_BUILD_DIR/bin/OmegaMorph" --verify-qml ) >/tmp/verify_omegamorph_qml.log 2>&1; then
    ok "OmegaMorph QML load: PASS"
  else
    bad "OmegaMorph QML load: FAIL"; tail -20 /tmp/verify_omegamorph_qml.log
  fi
else
  bad "OmegaMorph binary not found — skip QML verify"
fi
if ( cd "$OMEGA_APP_DIR" && run_bounded "$PYTHON_TEST_TIMEOUT" python3 tests/check_hygiene.py --root . && run_bounded "$PYTHON_TEST_TIMEOUT" python3 tests/check_assets.py --root . ) >/tmp/verify_omegamorph_hygiene.log 2>&1; then
  ok "OmegaMorph asset and hygiene gates"
else
  bad "OmegaMorph asset and hygiene gates"; tail -20 /tmp/verify_omegamorph_hygiene.log
fi

if PYTHONDONTWRITEBYTECODE=1 run_bounded "$PYTHON_TEST_TIMEOUT" python3 -m unittest backend/tests/test_with_dotenv.py backend/tests/test_deploy_kaggle.py backend/tests/test_deployment_scripts.py >/tmp/verify_dotenv.log 2>&1; then
  ok "dotenv parser and Kaggle build/deploy regressions"
else
  bad "dotenv parser and Kaggle build/deploy regressions"; tail -20 /tmp/verify_dotenv.log
fi

step "6/7 Frontend hygiene (no-motion directive + i18n catalog sync)"
# No time-based animation elements are allowed anywhere in QML/C++ (project directive).
# Comment lines are excluded (Theme.qml's header comment names the banned types);
# boundsBehavior (a Flickable enum, not an animation) is excluded explicitly.
# Strip full-line AND trailing comments before matching, then match any
# *Animation/*Animator/Behavior/Transition/Action type name (covers
# SpringAnimation, PathAnimation, UniformAnimator, ... too).
ANIM=$(count_motion_violations "$APP_DIR/qml" "$APP_DIR/src")
if [ "$ANIM" -eq 0 ]; then
  ok "no animation elements in QML"
else
  bad "animation elements found in QML ($ANIM) — motion is banned project-wide"
fi
# The embedded English catalog must be in sync with qsTr()/tr() sources.
LUPDATE_BIN="$(command -v lupdate || command -v lupdate6 || true)"
[ -z "$LUPDATE_BIN" ] && [ -x /usr/lib/qt6/bin/lupdate ] && LUPDATE_BIN=/usr/lib/qt6/bin/lupdate
if [ -z "$LUPDATE_BIN" ]; then
  bad "lupdate not found — cannot verify i18n catalog sync"
else
  TMP="/tmp/lm_i18n_check_$$.ts"
  rm -f "$TMP"
  # Run from the app dir with RELATIVE source paths: some lupdate builds emit
  # a 0-byte .ts when handed absolute source dirs, which would false-fail here.
  (cd "$APP_DIR" && run_bounded "$DEPLOYMENT_CHECK_TIMEOUT" "$LUPDATE_BIN" qml src -ts "$TMP" -no-obsolete >/dev/null 2>&1)
  # Compare sorted (context,source) pairs, not just counts — a missing and a
  # stale string would cancel out in a pure count comparison.
  pairs() { python3 - "$1" <<'PYEOF'
import sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    sys.exit(0)
for m in root.iter('message'):
    ctx = m.findtext('name') or ''
    src = m.findtext('source') or ''
    print(ctx + '\x01' + src)
PYEOF
  }
  if [ -s "$TMP" ]; then
    pairs "$TMP" | sort > "/tmp/lm_i18n_src_$$.txt"
    pairs "$APP_DIR/i18n/livemorph_en.ts" | sort > "/tmp/lm_i18n_ts_$$.txt"
    rm -f "$TMP"
    N=$(wc -l < "/tmp/lm_i18n_ts_$$.txt")
    if diff -q "/tmp/lm_i18n_src_$$.txt" "/tmp/lm_i18n_ts_$$.txt" >/dev/null 2>&1; then
      ok "i18n catalog in sync ($N messages)"
    else
      bad "i18n catalog out of sync — diff (sources vs ts):"
      diff "/tmp/lm_i18n_src_$$.txt" "/tmp/lm_i18n_ts_$$.txt" | head -10 | sed 's/^/    /'
      echo "    run: lupdate qml src -ts i18n/livemorph_en.ts -no-obsolete (from apps/livemorph)"
    fi
    rm -f "/tmp/lm_i18n_src_$$.txt" "/tmp/lm_i18n_ts_$$.txt"
  else
    rm -f "$TMP"
    bad "lupdate produced no output — cannot verify i18n catalog sync"
  fi
fi

step "7/7 Deployment assets"
DEPLOY_SYNTAX_OK=1
for script in "$BACKEND/run.sh" "$BACKEND/scripts/check-config.sh" "$APP_DIR/build.sh" "$APP_DIR/deploy-linux.sh" "$APP_DIR/packaging/deploy-linux.sh" "$APP_DIR/packaging/deploy-macos.sh"; do
  if ! bash -n "$script"; then
    bad "shell syntax: $script"
    DEPLOY_SYNTAX_OK=0
  fi
done
if [ "$DEPLOY_SYNTAX_OK" = 1 ]; then
  ok "backend and desktop launch script syntax"
fi
if [[ -f "$ROOT/deploy_kaggle.py" ]]; then
  if run_bounded "$DEPLOYMENT_CHECK_TIMEOUT" python3 - "$ROOT/deploy_kaggle.py" >/tmp/verify_kaggle.log 2>&1 <<'PY'
import ast
import sys
from pathlib import Path

source = Path(sys.argv[1]).read_text(encoding="utf-8")
tree = ast.parse(source, filename=sys.argv[1])
managed = None
for node in ast.walk(tree):
    if isinstance(node, ast.Assign) and any(isinstance(target, ast.Name) and target.id == "ENV_VARS" for target in node.targets):
        if not isinstance(node.value, ast.Dict):
            raise SystemExit("ENV_VARS must be a dictionary literal")
        managed = {key.value for key in node.value.keys if isinstance(key, ast.Constant) and isinstance(key.value, str)}
        break
if managed is None:
    raise SystemExit("ENV_VARS dictionary not found")
required = {
    "MONGODB_URI", "MONGODB_DB", "MONGODB_DB_SECONDARY", "JWT_SECRET",
    "DECART_API_KEY", "DECART_SIGNALING_URL", "DECART_DEFAULT_MODEL",
    "GOOGLE_CLIENT_ID", "GOOGLE_CLIENT_SECRET", "GOOGLE_REDIRECT_URI",
    "PAYSTACK_SECRET_KEY", "PAYSTACK_PUBLIC_KEY", "SMTP_HOST",
    "SMTP_USERNAME", "SMTP_PASSWORD", "SMTP_FROM", "ADMIN_SECRET",
}
missing = sorted(required - managed)
if missing:
    raise SystemExit("ENV_VARS missing required keys: " + ", ".join(missing))
print(f"Kaggle static deployment structure: PASS ({len(managed)} managed vars)")
PY
  then
    ok "Kaggle static deployment config"
  else
    bad "Kaggle static deployment config (see /tmp/verify_kaggle.log)"
    tail -20 /tmp/verify_kaggle.log
  fi
else
  echo "  - deploy_kaggle.py not present; local Kaggle check skipped"
fi
PWSH_BIN="$(command -v pwsh || command -v powershell || true)"
if [ -n "$PWSH_BIN" ]; then
  if POWERSHELL_SCRIPT_TO_PARSE="$APP_DIR/packaging/deploy-windows.ps1" run_bounded "$DEPLOYMENT_CHECK_TIMEOUT" "$PWSH_BIN" -NoProfile -NonInteractive -Command '
    $tokens = $null
    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile(
      $env:POWERSHELL_SCRIPT_TO_PARSE, [ref]$tokens, [ref]$errors
    )
    if ($null -ne $errors -and $errors.Count -gt 0) {
      $errors | ForEach-Object { Write-Error $_.Message }
      exit 1
    }
  ' >/tmp/verify_powershell.log 2>&1; then
    ok "Windows PowerShell packaging syntax"
  else
    bad "Windows PowerShell packaging syntax (see /tmp/verify_powershell.log)"
    tail -20 /tmp/verify_powershell.log
  fi
else
  echo "  - PowerShell unavailable; deploy-windows.ps1 parser check skipped"
fi
if command -v docker >/dev/null 2>&1; then
  if ( cd "$ROOT" && run_bounded "$DEPLOYMENT_CHECK_TIMEOUT" docker compose config --quiet ) >/tmp/verify_compose.log 2>&1; then
    ok "Compose config"
  else
    bad "Compose config"
    tail -20 /tmp/verify_compose.log
  fi
else
  echo "  - docker unavailable; Compose runtime config check skipped"
fi
if command -v desktop-file-validate >/dev/null 2>&1; then
  if desktop-file-validate "$APP_DIR/packaging/livemorph.desktop"; then
    ok "Linux desktop entry"
  else
    bad "Linux desktop entry"
  fi
fi

echo ""
if [ $FAILED -eq 0 ]; then
  echo -e "${GREEN}═══ ALL VERIFY GATES PASSED ═══${NC}"
else
  echo -e "${RED}═══ VERIFY FAILURES — see logs above ═══${NC}"
fi
# EXIT/HUP/INT/TERM traps reap the owned backend process group with bounded
# TERM/KILL cleanup. Each invocation has independent identity files.
[ -n "$OMEGA_ENV_TMP" ] && rm -f "$OMEGA_ENV_TMP"
exit $FAILED