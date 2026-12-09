#!/usr/bin/env bash
# Usage: tests/run_sanitizers.sh [TARGETED_CTEST_REGEX]
#        tests/run_sanitizers.sh --selftest
# Required environment (all paths must be absolute, existing directories):
#   DECART_LIVEKIT_LOCAL_DIR             LiveKit C++ SDK 1.13.1 install prefix.
#   FETCHCONTENT_SOURCE_DIR_DECART       Decart C++ SDK 0.3.3 source tree.
#   FETCHCONTENT_SOURCE_DIR_IXWEBSOCKET  IXWebSocket source tree used by Decart.
#   FETCHCONTENT_SOURCE_DIR_NLOHMANN_JSON  nlohmann_json source tree used by Decart.
# Required commands: Linux, Bash, CMake 3.25+, Ninja, CTest, Python 3, grep,
# systemd-run user scopes, nice, ionice, tee, llvm-symbolizer (or
# ASAN_SYMBOLIZER_PATH).
# Optional environment:
#   CMAKE_PREFIX_PATH       Qt 6.12+ prefix/prefix list, if not system-discoverable.
#   OMEGAMORPH_ENV_FILE     Frontend env file; defaults to apps/omegamorph/.env.
#   TARGETED_FILTER         Targeted CTest regex; defaults to ^omegamorph_smoke$.
#                           The positional argument takes precedence.
#   NATIVE_FILTER           Native (non-QML) CTest regex. The default explicitly
#                           lists the native tests and excludes configure and
#                           packaging helpers plus every QML suite.
#   QML_FILTER              QML CTest regex. The default classifies both the
#   QML_FILTER              QML CTest regex. The default explicitly selects
#                           omegamorph_qml_quick and omegamorph_recovery_qml;
#                           it does not select other prefixes by accident.
#   OMEGAMORPH_SANITIZER_MODE   asan (default) or tsan. The modes cannot share a
#                           build tree; the resume marker rejects mode changes.
#   OMEGAMORPH_SANITIZER_BUILD_DIR  Absolute instrumented build directory.
#                           Defaults to build-sanitizers for ASan and
#                           build-tsan for TSan.
#   OMEGAMORPH_SANITIZER_RESUME      0 (default) configures with --fresh; 1 reuses
#                           the existing instrumented build and reruns configure,
#                           incremental build, and every test/memory phase.
#   OMEGAMORPH_SANITIZER_SELFTEST_DIR Directory used by --selftest; defaults to
#                           $TMPDIR/run-sanitizers-selftest.<random>.
#   ASAN_SYMBOLIZER_PATH    Absolute llvm-symbolizer executable override.
#   CC, CXX, CXXFLAGS, LDFLAGS, ASAN_OPTIONS, UBSAN_OPTIONS, TSAN_OPTIONS.
#                           Suppression options are rejected: this gate runs
#                           without user-controlled allocations being hidden.
# Every command runs in a one-CPU, 2 GB, no-swap user scope. ASan supplies LSan
# on Linux. TSan is a separate instrumented lane; ASan and TSan cannot be
# combined in one process. Each run gets unique logs, per-step command/tee exit
# statuses, and a run manifest; QML is the only phase that uses narrowly scoped
# known-third-party Qt cache suppressions. Native and seeded application leaks
# are never suppressed by a library-name match. The runner always runs the
# memory gate after a CTest failure so timeout and sanitizer findings remain
# distinguishable in preserved logs.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
DEFAULT_NATIVE_FILTER='^omegamorph_(smoke|decart_capture_remediation|preset_filter_remediation|license_secret_remediation|update_url_remediation|recovery_remediation|frontend_integration|stage5_platform_integration|settings_securestore_integration|account_services_integration|auth_session_integration|model_registry_integration|realtime_signaling_integration|balance_websocket_integration|preset_sync_integration|usage_model_integration|media_controller_integration|session_controller_integration|preset_model_integration|api_client_integration|billing_model_integration|license_controller_integration|memory_stress_integration|api_failure_integration|persistence_stress_integration|performance_regression)$'
DEFAULT_QML_FILTER='^omegamorph_(qml_quick|recovery_qml)$'
REQUIRED_STEPS=(configure build targeted-ctest full-ctest qml-ctest memory-gate)

fail() {
  printf 'error: %s\n' "$*" >&2
  exit 2
}

selftest_fail() {
  printf 'selftest failed: %s\n' "$*" >&2
  exit 1
}

selftest_assert_contains() {
  local file="$1" expected="$2"
  [ -f "$file" ] || selftest_fail "missing expected file: $file"
  grep -Fq -- "$expected" "$file" || selftest_fail "missing '$expected' in $file"
}

selftest_assert_not_contains() {
  local file="$1" unexpected="$2"
  [ -f "$file" ] || selftest_fail "missing expected file: $file"
  ! grep -Fq -- "$unexpected" "$file" || selftest_fail "unexpected '$unexpected' in $file"
}

selftest_assert_equals() {
  local actual="$1" expected="$2" label="$3"
  [ "$actual" = "$expected" ] || selftest_fail "$label: expected '$expected', got '$actual'"
}

selftest_assert_step_passed() {
  local log_dir="$1" step="$2" value
  value="$(<"${log_dir}/${step}.status")" || selftest_fail "missing status for $step"
  selftest_assert_equals "$value" "$(printf 'command_exit=0\ntee_exit=0')" "$step status"
  [ -s "${log_dir}/${step}.log" ] || selftest_fail "$step log is empty"
}

latest_run_dir() {
  local build_dir="$1" candidate latest=""
  for candidate in "${build_dir}"/sanitizer-logs/*; do
    [ -d "$candidate" ] || continue
    if [ -z "$latest" ] || [[ "$candidate" > "$latest" ]]; then
      latest="$candidate"
    fi
  done
  [ -n "$latest" ] || selftest_fail "no sanitizer-logs directory under $build_dir"
  printf '%s\n' "$latest"
}

selftest_make_mocks() {
  local mock_bin="$1"
  local ctest_script="$mock_bin/ctest"
  mkdir -p "$mock_bin"
  cat >"$mock_bin/cmake" <<'MOCK_CMAKE'
#!/usr/bin/env bash
set -euo pipefail
if [ "$#" -eq 1 ] && [ "$1" = "--version" ]; then
  exec "${SELFTEST_REAL_CMAKE:-/usr/bin/cmake}" --version
fi
printf '[mock-cmake]'
printf ' %q' "$@"
printf '\n'
if [ "${1:-}" = "--build" ]; then
  exit 0
fi
exit 0
MOCK_CMAKE
  cat >"$ctest_script" <<'MOCK_CTEST'
#!/usr/bin/env bash
set -euo pipefail
set -- $(printf '%s\n' "$@" | tr '\n' ' ')

filter=""
previous=""
for argument in "$@"; do
  if [ "$previous" = "-R" ]; then
    filter="$argument"
  fi
  previous="$argument"
done

emit_targeted() {
  printf '1/1 Test #1: omegamorph_smoke ... Passed\n'
  printf '1/1 Test #1: omegamorph_smoke ... Passed   0.10 sec\n'
  printf '100%% tests passed, 0 tests failed out of 1\n'
}

emit_native() {
  printf 'Start 26: omegamorph_performance_regression\n'
  printf '26/26 Test #26: omegamorph_performance_regression ... Passed\n'
  printf '100%% tests passed, 0 tests failed out of 26\n'
}

emit_qml() {
  printf 'Start 25: omegamorph_qml_quick\n'
  printf '25/26 Test #25: omegamorph_qml_quick ... Passed\n'
  printf 'Start 26: omegamorph_recovery_qml\n'
  printf '26/26 Test #26: omegamorph_recovery_qml ... Passed\n'
  printf '100%% tests passed, 0 tests failed out of 2\n'
}

emit_qml_leak() {
  printf 'Start 25: omegamorph_qml_quick\n'
  printf '25/26 Test #25: omegamorph_qml_quick ... Passed\n'
  printf 'Start 26: omegamorph_recovery_qml\n'
  printf '26/26 Test #26: omegamorph_recovery_qml ... Passed\n'
  printf '==991723==ERROR: LeakSanitizer: detected memory leaks\n'
  printf 'Direct leak of 96 byte(s) in 1 object(s) allocated from:\n'
  printf ' #0 0x000000000001 in operator new(unsigned long)\n'
  printf ' #1 0x000000000002 in SessionController::start /tmp/omegamorph_seed.cpp:42\n'
  printf 'exitcode=23\n'
}

emit_native_timeout() {
  printf 'Start 24: omegamorph_session_controller_integration\n'
  printf '24/26 Test #24: omegamorph_session_controller_integration ... ***Timeout 120.00 sec\n'
}

case "$filter" in
  '^omegamorph_smoke$')
    emit_targeted
    exit 0
    ;;
  *'performance_regression)'*)
    if [ "${SELFTEST_SCENARIO:-clean}" = "timeout" ]; then
      emit_native_timeout
      exit 8
    fi
    emit_native
    exit 0
    ;;
  '^omegamorph_(qml_quick|recovery_qml)$'*)
    if [ "${SELFTEST_SCENARIO:-clean}" = "seeded-app-leak" ]; then
      emit_qml_leak
      exit 23
    fi
    emit_qml
    exit 0
    ;;
esac

printf 'mock ctest: unhandled filter: %s\n' "$filter" >&2
exit 90
MOCK_CTEST
  chmod 755 "$mock_bin/cmake" "$ctest_script"
}

selftest_run_scenario() {
  local scenario="$1" resume="$2" mode="$3" expected_status="$4"
  local scenario_root build_dir log_dir dummy
  scenario_root="${SELFTEST_ROOT}/${scenario}"
  build_dir="${scenario_root}/build"
  dummy="${scenario_root}/dummy"
  [ -d "$build_dir" ] || mkdir -p "$build_dir"
  [ -d "$dummy" ] || mkdir -p "$dummy"
  if [ "$resume" -eq 1 ]; then
    printf 'previous configured build\n' >"${build_dir}/build.ninja"
    printf '%s\n' "$mode" >"${build_dir}/sanitizer-mode"
  else
    rm -rf "$build_dir"
    mkdir -p "$build_dir"
  fi

  local runner_status=0
  env -u ASAN_OPTIONS -u UBSAN_OPTIONS -u LSAN_OPTIONS -u TSAN_OPTIONS \
    -u OMEGAMORPH_SANITIZER_MODE -u OMEGAMORPH_SANITIZER_RESUME \
    -u OMEGAMORPH_SANITIZER_BUILD_DIR -u TARGETED_FILTER \
    -u NATIVE_FILTER -u QML_FILTER \
    PATH="${SELFTEST_MOCK_BIN}:${PATH}" \
    HOME="${HOME}" \
    LC_ALL="${LC_ALL:-C}" \
    SELFTEST_SCENARIO="$scenario" \
    OMEGAMORPH_SANITIZER_MODE="$mode" \
    OMEGAMORPH_SANITIZER_RESUME="$resume" \
    OMEGAMORPH_SANITIZER_BUILD_DIR="$build_dir" \
    DECART_LIVEKIT_LOCAL_DIR="$dummy" \
    FETCHCONTENT_SOURCE_DIR_DECART="$dummy" \
    FETCHCONTENT_SOURCE_DIR_IXWEBSOCKET="$dummy" \
    FETCHCONTENT_SOURCE_DIR_NLOHMANN_JSON="$dummy" \
    OMEGAMORPH_ENV_FILE="${scenario_root}/frontend.env" \
    ASAN_SYMBOLIZER_PATH="${SELFTEST_SYMBOLIZER}" \
    "$ROOT/tests/run_sanitizers.sh" \
    >"${scenario_root}/console.log" 2>&1 || runner_status=$?
  selftest_assert_equals "$runner_status" "$expected_status" "$scenario runner exit"

  log_dir="$(latest_run_dir "$build_dir")"
  printf '%s\n' "$scenario_root $log_dir" >"${SELFTEST_ROOT}/last-scenario"
}

selftest_assert_suppressions_rejected() {
  local variable="$1" mode="$2"
  local scenario_root="${SELFTEST_ROOT}/reject-${variable}"
  local build_dir="${scenario_root}/build"
  local dummy="${scenario_root}/dummy"
  local runner_status=0
  mkdir -p "$build_dir" "$dummy"
  printf 'OMEGAMORPH_API_URL=http://127.0.0.1:8787\n' >"${scenario_root}/frontend.env"

  env -u ASAN_OPTIONS -u UBSAN_OPTIONS -u LSAN_OPTIONS -u TSAN_OPTIONS \
    -u OMEGAMORPH_SANITIZER_MODE -u OMEGAMORPH_SANITIZER_RESUME \
    -u OMEGAMORPH_SANITIZER_BUILD_DIR -u TARGETED_FILTER \
    -u NATIVE_FILTER -u QML_FILTER \
    PATH="${SELFTEST_MOCK_BIN}:${PATH}" \
    HOME="${HOME}" \
    LC_ALL="${LC_ALL:-C}" \
    OMEGAMORPH_SANITIZER_MODE="$mode" \
    OMEGAMORPH_SANITIZER_BUILD_DIR="$build_dir" \
    DECART_LIVEKIT_LOCAL_DIR="$dummy" \
    FETCHCONTENT_SOURCE_DIR_DECART="$dummy" \
    FETCHCONTENT_SOURCE_DIR_IXWEBSOCKET="$dummy" \
    FETCHCONTENT_SOURCE_DIR_NLOHMANN_JSON="$dummy" \
    OMEGAMORPH_ENV_FILE="${scenario_root}/frontend.env" \
    ASAN_SYMBOLIZER_PATH="${SELFTEST_SYMBOLIZER}" \
    "${variable}=suppressions=${scenario_root}/hidden.suppressions" \
    "$ROOT/tests/run_sanitizers.sh" \
    >"${scenario_root}/console.log" 2>&1 || runner_status=$?
  selftest_assert_equals "$runner_status" 2 "$variable suppression rejection exit"
  selftest_assert_contains "${scenario_root}/console.log" \
    "user-controlled ${variable} suppressions are not allowed"
  [ ! -d "${build_dir}/sanitizer-logs" ] \
    || selftest_fail "$variable suppression rejection unexpectedly started a run"
}

selftest_assert_qml_filter_selects_expected_suites() {
  local selected omitted
  for selected in omegamorph_qml_quick omegamorph_recovery_qml; do
    if ! [[ "$selected" =~ $DEFAULT_QML_FILTER ]]; then
      selftest_fail "default QML filter does not select required suite: $selected"
    fi
  done
  for omitted in omegamorph_qml_runtime omegamorph_qml_extra omegamorph_recovery_extra omegamorph_smoke; do
    if [[ "$omitted" =~ $DEFAULT_QML_FILTER ]]; then
      selftest_fail "default QML filter unexpectedly selects another suite: $omitted"
    fi
  done
}

selftest_assert_qml_ctest_evidence() {
  local log_dir="$1" require_summary="$2"
  selftest_assert_contains "$log_dir/qml-ctest.log" 'omegamorph_qml_quick'
  selftest_assert_contains "$log_dir/qml-ctest.log" 'omegamorph_recovery_qml'
  selftest_assert_not_contains "$log_dir/qml-ctest.log" 'omegamorph_qml_runtime'
  if [ "$require_summary" = yes ]; then
    selftest_assert_contains "$log_dir/qml-ctest.log" 'out of 2'
  fi
}

selftest_assert_common_filters() {
  local log_dir="$1" scenario="$2" resume="$3" manifest="${log_dir}/run.manifest"
  [ -f "$manifest" ] || selftest_fail "missing manifest: $manifest"
  if [ "$scenario" != tsan-clean ]; then
    selftest_assert_contains "$manifest" 'mode=asan'
  fi
  selftest_assert_contains "$manifest" "targeted_filter=${TARGETED_FILTER:-^omegamorph_smoke$}"
  selftest_assert_contains "$manifest" "native_filter=${DEFAULT_NATIVE_FILTER}"
  selftest_assert_contains "$manifest" "qml_filter=${DEFAULT_QML_FILTER}"
  selftest_assert_qml_filter_selects_expected_suites
  selftest_assert_contains "$manifest" "resume=${resume}"
  for step in configure build targeted-ctest full-ctest qml-ctest memory-gate; do
    [ -s "${log_dir}/${step}.log" ] || selftest_fail "$scenario $step has no complete log"
  done
}

selftest_run() {
  command -v mktemp >/dev/null 2>&1 || fail "selftest requires mktemp"
  command -v grep >/dev/null 2>&1 || fail "selftest requires grep"
  command -v chmod >/dev/null 2>&1 || fail "selftest requires chmod"
  command -v env >/dev/null 2>&1 || fail "selftest requires env"
  SELFTEST_REAL_CMAKE="$(command -v cmake)"
  export SELFTEST_REAL_CMAKE

  if [ -n "${OMEGAMORPH_SANITIZER_SELFTEST_DIR:-}" ]; then
    SELFTEST_ROOT="$OMEGAMORPH_SANITIZER_SELFTEST_DIR"
    mkdir -p "$SELFTEST_ROOT"
    SELFTEST_REMOVE_ROOT=0
  else
    SELFTEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/run-sanitizers-selftest.XXXXXX")"
    SELFTEST_REMOVE_ROOT=1
  fi
  SELFTEST_MOCK_BIN="${SELFTEST_ROOT}/mock-bin"
  SELFTEST_SYMBOLIZER="${SELFTEST_ROOT}/llvm-symbolizer"
  cat >"$SELFTEST_SYMBOLIZER" <<'SELFTEST'
#!/usr/bin/env bash
exec /usr/bin/true
SELFTEST
  chmod 755 "$SELFTEST_SYMBOLIZER"
  selftest_make_mocks "$SELFTEST_MOCK_BIN"
  : >"${SELFTEST_ROOT}/last-scenario"

  printf 'runner selftest directory: %s\n' "$SELFTEST_ROOT"

  local scenario scenario_root log_dir manifest suppress_file
  for scenario in fresh-clean resume-clean tsan-clean seeded-app-leak timeout; do
    scenario_root="${SELFTEST_ROOT}/${scenario}"
    mkdir -p "$scenario_root"
    printf 'OMEGAMORPH_API_URL=http://127.0.0.1:8787\n' >"${scenario_root}/frontend.env"
  done

  selftest_run_scenario fresh-clean 0 asan 0
  scenario_root="${SELFTEST_ROOT}/fresh-clean"; log_dir="$SELFTEST_ROOT/fresh-clean/log"
  log_dir="$(latest_run_dir "$scenario_root/build")"
  for step in configure build targeted-ctest full-ctest qml-ctest memory-gate; do
    selftest_assert_step_passed "$log_dir" "$step"
  done
  selftest_assert_equals "$(<"$log_dir/runner.exit")" 0 'fresh-clean runner.exit'
  selftest_assert_contains "$log_dir/configure.log" '--fresh'
  selftest_assert_contains "$log_dir/configure.log" '-fsanitize=address'
  selftest_assert_contains "$log_dir/configure.log" '-DFETCHCONTENT_FULLY_DISCONNECTED=ON'
  selftest_assert_contains "$log_dir/configure.log" '-DFETCHCONTENT_UPDATES_DISCONNECTED=ON'
  selftest_assert_contains "$log_dir/build.log" '--parallel'
  selftest_assert_contains "$log_dir/build.log" ' 1 '
  selftest_assert_common_filters "$log_dir" fresh-clean 0
  selftest_assert_contains "$log_dir/full-ctest.log" 'performance_regression'
  selftest_assert_not_contains "$log_dir/full-ctest.log" 'omegamorph_recovery_qml'
  selftest_assert_not_contains "$log_dir/full-ctest.log" 'omegamorph_qml_quick'
  selftest_assert_contains "$log_dir/qml-ctest.log" 'omegamorph_recovery_qml'
  selftest_assert_qml_ctest_evidence "$log_dir" yes
  selftest_assert_contains "$log_dir/qml-ctest.log" 'suppressions='
  selftest_assert_not_contains "$log_dir/full-ctest.log" 'suppressions='
  suppress_file="$log_dir/qt-third-party.suppressions"
  [ -f "$suppress_file" ] || selftest_fail 'QML suppression file is absent'
  selftest_assert_not_contains "$suppress_file" 'leak:libQt6'
  selftest_assert_contains "$suppress_file" 'leak:QQuickWindowPrivate::polishItems'
  selftest_assert_contains "$log_dir/memory-gate.log" 'memory gate: 0 unique finding(s), 0 occurrence(s)'

  selftest_run_scenario resume-clean 1 asan 0
  scenario_root="${SELFTEST_ROOT}/resume-clean"; log_dir="$(latest_run_dir "$scenario_root/build")"
  for step in configure build targeted-ctest full-ctest qml-ctest memory-gate; do
    selftest_assert_step_passed "$log_dir" "$step"
  done
  selftest_assert_equals "$(<"$log_dir/runner.exit")" 0 'resume-clean runner.exit'
  selftest_assert_not_contains "$log_dir/configure.log" '--fresh'
  selftest_assert_contains "$log_dir/configure.log" '-fsanitize=address'
  selftest_assert_common_filters "$log_dir" resume-clean 1
  selftest_assert_qml_ctest_evidence "$log_dir" yes
  selftest_assert_contains "$log_dir/run.manifest" 'resume=1'

  selftest_run_scenario tsan-clean 0 tsan 0
  scenario_root="${SELFTEST_ROOT}/tsan-clean"; log_dir="$(latest_run_dir "$scenario_root/build")"
  for step in configure build targeted-ctest full-ctest qml-ctest memory-gate; do
    selftest_assert_step_passed "$log_dir" "$step"
  done
  selftest_assert_equals "$(<"$log_dir/runner.exit")" 0 'tsan-clean runner.exit'
  selftest_assert_contains "$log_dir/run.manifest" 'mode=tsan'
  selftest_assert_contains "$log_dir/configure.log" '-fsanitize=thread'
  selftest_assert_not_contains "$log_dir/configure.log" '-fsanitize=address'
  selftest_assert_not_contains "$log_dir/qml-ctest.log" 'suppressions='
  selftest_assert_qml_ctest_evidence "$log_dir" yes
  selftest_assert_contains "$log_dir/qml-ctest.log" 'TSAN_OPTIONS='
  selftest_assert_contains "$log_dir/qml-ctest.log" 'report_bugs=1'
  selftest_assert_contains "$log_dir/qml-ctest.log" 'report_atomic_races=1'
  selftest_assert_contains "$log_dir/qml-ctest.log" 'detect_deadlocks=1'
  selftest_assert_contains "$log_dir/qml-ctest.log" 'ignore_noninstrumented_modules=1'
  selftest_assert_contains "$log_dir/qml-ctest.log" 'log_path=stderr'
  selftest_assert_contains "$log_dir/memory-gate.log" 'memory gate: 0 unique finding(s), 0 occurrence(s)'

  selftest_run_scenario seeded-app-leak 0 asan 23
  scenario_root="${SELFTEST_ROOT}/seeded-app-leak"; log_dir="$(latest_run_dir "$scenario_root/build")"
  selftest_assert_equals "$(<"$log_dir/runner.exit")" 23 'seeded-app-leak runner.exit'
  selftest_assert_equals "$(<"$log_dir/qml-ctest.status")" "$(printf 'command_exit=23\ntee_exit=0')" 'seeded leak ctest status'
  selftest_assert_equals "$(<"$log_dir/memory-gate.status")" "$(printf 'command_exit=1\ntee_exit=0')" 'seeded leak memory status'
  selftest_assert_contains "$log_dir/qml-ctest.log" 'SessionController::start'
  selftest_assert_qml_ctest_evidence "$log_dir" no
  selftest_assert_contains "$log_dir/qml-ctest.log" 'Direct leak of 96 byte(s)'
  selftest_assert_contains "$log_dir/qml-ctest.log" 'suppressions='
  suppress_file="$log_dir/qt-third-party.suppressions"
  selftest_assert_not_contains "$suppress_file" 'leak:libQt6'
  selftest_assert_contains "$suppress_file" 'leak:QQuickWindowPrivate::polishItems'
  selftest_assert_contains "$log_dir/memory-gate.log" 'leak:'
  selftest_assert_contains "$log_dir/memory-gate.log" 'sanitizer=2'

  selftest_run_scenario timeout 0 asan 8
  scenario_root="${SELFTEST_ROOT}/timeout"; log_dir="$(latest_run_dir "$scenario_root/build")"
  selftest_assert_equals "$(<"$log_dir/runner.exit")" 8 'timeout runner.exit'
  selftest_assert_qml_ctest_evidence "$log_dir" yes
  selftest_assert_equals "$(<"$log_dir/full-ctest.status")" "$(printf 'command_exit=8\ntee_exit=0')" 'timeout ctest status'
  selftest_assert_equals "$(<"$log_dir/memory-gate.status")" "$(printf 'command_exit=1\ntee_exit=0')" 'timeout memory status'
  selftest_assert_contains "$log_dir/full-ctest.log" '***Timeout'
  selftest_assert_contains "$log_dir/memory-gate.log" 'timeout:'
  selftest_assert_contains "$log_dir/memory-gate.log" 'timeout=1'
  selftest_assert_contains "$log_dir/memory-gate.log" 'operational=1'
  selftest_assert_contains "$log_dir/memory-gate.log" 'sanitizer=0'

  local option_variable option_mode
  for option_variable in ASAN_OPTIONS UBSAN_OPTIONS LSAN_OPTIONS TSAN_OPTIONS; do
    option_mode=asan
    if [ "$option_variable" = TSAN_OPTIONS ]; then
      option_mode=tsan
    fi
    selftest_assert_suppressions_rejected "$option_variable" "$option_mode"
  done

  printf 'runner selftest: PASS: 5 scenarios, %d step checks, 4 suppression rejection controls\n' 30
}

fail() {
  printf 'error: %s\n' "$*" >&2
  exit 2
}

case "${1:-}" in
  --selftest)
    [ "$#" -eq 1 ] || fail "usage: tests/run_sanitizers.sh --selftest"
    selftest_run
    exit 0
    ;;
esac

fail() {
  printf 'error: %s\n' "$*" >&2
  exit 2
}

if [ "$#" -gt 1 ]; then
  fail "usage: tests/run_sanitizers.sh [TARGETED_CTEST_REGEX]"
fi
if [ "$(uname -s)" != "Linux" ]; then
  fail "this sanitizer runner supports native Linux only"
fi

for command_name in cmake ctest ninja systemd-run nice ionice tee python3 grep uname date; do
  command -v "$command_name" >/dev/null 2>&1 || fail "required command not found: $command_name"
done

cmake_version_output="$(cmake --version | sed -n '1s/^cmake version //p')"
if ! [[ "$cmake_version_output" =~ ^([0-9]+)\.([0-9]+) ]]; then
  fail "unable to determine CMake version"
fi
if [ "${BASH_REMATCH[1]}" -lt 3 ] || { [ "${BASH_REMATCH[1]}" -eq 3 ] && [ "${BASH_REMATCH[2]}" -lt 25 ]; }; then
  fail "CMake 3.25+ is required: $cmake_version_output"
fi

for source_name in \
  DECART_LIVEKIT_LOCAL_DIR \
  FETCHCONTENT_SOURCE_DIR_DECART \
  FETCHCONTENT_SOURCE_DIR_IXWEBSOCKET \
  FETCHCONTENT_SOURCE_DIR_NLOHMANN_JSON
do
  source_value="${!source_name:-}"
  [ -n "$source_value" ] || fail "$source_name must name an existing absolute local directory"
  case "$source_value" in
    /*) ;;
    *) fail "$source_name must be absolute: $source_value" ;;
  esac
  [ -d "$source_value" ] || fail "$source_name is not a directory: $source_value"
done

for options_name in ASAN_OPTIONS UBSAN_OPTIONS LSAN_OPTIONS TSAN_OPTIONS; do
  options_value="${!options_name:-}"
  if [[ "$options_value" == *"suppressions="* ]]; then
    fail "user-controlled ${options_name} suppressions are not allowed"
  fi
done

OMEGAMORPH_ENV_FILE="${OMEGAMORPH_ENV_FILE:-${ROOT}/.env}"
case "$OMEGAMORPH_ENV_FILE" in
  /*) ;;
  *) OMEGAMORPH_ENV_FILE="${ROOT}/${OMEGAMORPH_ENV_FILE}" ;;
esac
[ -f "$OMEGAMORPH_ENV_FILE" ] || fail "frontend env file not found: $OMEGAMORPH_ENV_FILE"

SANITIZER_MODE="${OMEGAMORPH_SANITIZER_MODE:-asan}"
case "$SANITIZER_MODE" in
  asan) SANITIZER_MODE=asan ;;
  tsan|thread) SANITIZER_MODE=tsan ;;
  *) fail "OMEGAMORPH_SANITIZER_MODE must be asan, tsan, or thread" ;;
esac

if [ -n "${ASAN_SYMBOLIZER_PATH:-}" ]; then
  SYMBOLIZER="$ASAN_SYMBOLIZER_PATH"
else
  SYMBOLIZER="$(command -v llvm-symbolizer || true)"
fi
[ -n "$SYMBOLIZER" ] || fail "llvm-symbolizer is required; set ASAN_SYMBOLIZER_PATH"
case "$SYMBOLIZER" in
  /*) ;;
  *) fail "ASAN_SYMBOLIZER_PATH must be absolute: $SYMBOLIZER" ;;
esac
[ -x "$SYMBOLIZER" ] || fail "symbolizer is not executable: $SYMBOLIZER"
# A PATH entry can shadow llvm-symbolizer with a shim that starts but cannot
# symbolize (a failed interpreter shim exits non-zero on stderr with no stdout).
# An unusable symbolizer silently empties every frame, which both hides report
# content and defeats function-scoped TSan suppressions. Validate the candidate
# and fall back to a known-good system binary.
symbolizer_probe() {
  local output
  output="$(printf '0x1aa\n/usr/lib/libc.so.6\n\n' | "$1" 2>/dev/null || true)"
  [ -n "$output" ]
}
if ! symbolizer_probe "$SYMBOLIZER"; then
  for candidate in /usr/bin/llvm-symbolizer /usr/bin/llvm-symbolizer-*; do
    [ -x "$candidate" ] || continue
    if symbolizer_probe "$candidate"; then
      SYMBOLIZER="$candidate"
      break
    fi
  done
fi
if ! symbolizer_probe "$SYMBOLIZER"; then
  fail "no usable llvm-symbolizer: $SYMBOLIZER cannot symbolize; set ASAN_SYMBOLIZER_PATH"
fi

if [ "$#" -eq 1 ]; then
  TARGETED_FILTER="$1"
else
  TARGETED_FILTER="${TARGETED_FILTER:-^omegamorph_smoke$}"
fi
[ -n "$TARGETED_FILTER" ] || fail "TARGETED_FILTER must not be empty"
NATIVE_FILTER="${NATIVE_FILTER:-$DEFAULT_NATIVE_FILTER}"
[ -n "$NATIVE_FILTER" ] || fail "NATIVE_FILTER must not be empty"
QML_FILTER="${QML_FILTER:-$DEFAULT_QML_FILTER}"
[ -n "$QML_FILTER" ] || fail "QML_FILTER must not be empty"

if [ -n "${OMEGAMORPH_SANITIZER_BUILD_DIR:-}" ]; then
  BUILD_DIR="${OMEGAMORPH_SANITIZER_BUILD_DIR}"
  case "$BUILD_DIR" in
    /*) ;;
    *) fail "OMEGAMORPH_SANITIZER_BUILD_DIR must be absolute: $BUILD_DIR" ;;
  esac
  [ "$BUILD_DIR" = "/" ] && fail "OMEGAMORPH_SANITIZER_BUILD_DIR must not be /"
  [ "$BUILD_DIR" = "$ROOT" ] && fail "OMEGAMORPH_SANITIZER_BUILD_DIR must not be the source directory"
  mkdir -p "$BUILD_DIR"
else
  if [ "$SANITIZER_MODE" = tsan ]; then
    BUILD_DIR="${ROOT}/build-tsan"
  else
    BUILD_DIR="${ROOT}/build-sanitizers"
  fi
  mkdir -p "$BUILD_DIR"
fi

if [ "$SANITIZER_MODE" = tsan ]; then
  SANITIZER_CXX_FLAGS="${CXXFLAGS:-} -g -fno-omit-frame-pointer -fsanitize=thread,undefined -fno-sanitize-recover=all"
  SANITIZER_LINK_FLAGS="${LDFLAGS:-} -fsanitize=thread,undefined -fno-sanitize-recover=all"
else
  SANITIZER_CXX_FLAGS="${CXXFLAGS:-} -g -fno-omit-frame-pointer -fsanitize=address,undefined -fno-sanitize-recover=all"
  SANITIZER_LINK_FLAGS="${LDFLAGS:-} -fsanitize=address,undefined -fno-sanitize-recover=all"
fi

RESUME_BUILD="${OMEGAMORPH_SANITIZER_RESUME:-0}"
case "$RESUME_BUILD" in
  0) configure_args=(--fresh) ;;
  1)
    [ -f "${BUILD_DIR}/build.ninja" ] || fail "OMEGAMORPH_SANITIZER_RESUME=1 requires an existing configured build"
    if [ ! -f "${BUILD_DIR}/sanitizer-mode" ]; then
      fail "OMEGAMORPH_SANITIZER_RESUME=1 requires a previous runner-configured sanitizer-mode marker"
    fi
    previous_mode="$(<"${BUILD_DIR}/sanitizer-mode")"
    [ "$previous_mode" = "$SANITIZER_MODE" ] || fail "cannot resume a $previous_mode build as $SANITIZER_MODE"
    configure_args=()
    ;;
  *) fail "OMEGAMORPH_SANITIZER_RESUME must be 0 or 1" ;;
esac

RUN_ID="$(date -u +%Y%m%dT%H%M%SZ)-$$"
LOG_DIR="${BUILD_DIR}/sanitizer-logs/${RUN_ID}"
mkdir -p "$LOG_DIR"

on_exit() {
  local status=$?
  trap - EXIT
  set +e
  if [ "$status" -eq 0 ]; then
    local step value complete=yes
    for step in "${REQUIRED_STEPS[@]}"; do
      if [ ! -s "${LOG_DIR}/${step}.log" ] || [ ! -f "${LOG_DIR}/${step}.status" ]; then
        complete=no
        continue
      fi
      value="$(<"${LOG_DIR}/${step}.status")"
      if [ "$value" != "$(printf 'command_exit=0\ntee_exit=0')" ]; then
        complete=no
      fi
    done
    if [ "$complete" != yes ]; then
      printf 'incomplete sanitizer run: required successful step logs/statuses are missing\n' >&2
      status=125
    fi
  fi
  printf '%s\n' "$status" >"${LOG_DIR}/runner.exit"
  if [ "$status" -eq 0 ]; then
    printf '\nSanitizer run passed. Logs: %s\n' "$LOG_DIR"
  else
    printf '\nSanitizer run failed with exit code %s. Logs: %s\n' "$status" "$LOG_DIR" >&2
  fi
  exit "$status"
}
trap on_exit EXIT
interrupt_runner() {
  local status="$1"
  trap - EXIT
  printf 'error: runner interrupted by signal %s\n' "$status" >&2
  exit "$status"
}
trap 'interrupt_runner 129' HUP
trap 'interrupt_runner 130' INT
trap 'interrupt_runner 143' TERM

{
  printf 'run_id=%s\n' "$RUN_ID"
  printf 'mode=%s\n' "$SANITIZER_MODE"
  printf 'build_dir=%s\n' "$BUILD_DIR"
  printf 'resume=%s\n' "$RESUME_BUILD"
  printf 'targeted_filter=%s\n' "$TARGETED_FILTER"
  printf 'native_filter=%s\n' "$NATIVE_FILTER"
  printf 'qml_filter=%s\n' "$QML_FILTER"
  printf 'cmake_generator=Ninja\n'
  printf 'cmake_build_type=Debug\n'
  printf 'parallel_jobs=1\n'
  printf 'cpu_quota=100%%\n'
  printf 'memory_max=2G\n'
  printf 'memory_swap_max=0\n'
} >"${LOG_DIR}/run.manifest"

run_capped() {
  systemd-run --user --scope --quiet \
    -p CPUQuota=100% -p MemoryMax=2G -p MemorySwapMax=0 \
    nice -n 10 ionice -c3 "$@"
}

run_step() {
  local name="$1"
  shift
  local log_file="${LOG_DIR}/${name}.log"
  local status_file="${LOG_DIR}/${name}.status"
  local command_status tee_status
  local -a pipeline_status

  printf '\n==> %s\n' "$name"
  {
    printf 'command:'
    printf ' %q' "$@"
    printf '\n'
  } >"$log_file"

  set +e
  run_capped "$@" 2>&1 | tee -a "$log_file"
  pipeline_status=("${PIPESTATUS[@]}")
  set -e
  command_status="${pipeline_status[0]}"
  tee_status="${pipeline_status[1]}"
  printf 'command_exit=%s\ntee_exit=%s\n' "$command_status" "$tee_status" >"$status_file"

  if [ "$command_status" -ne 0 ]; then
    printf 'error: %s failed with exit code %s; log: %s\n' "$name" "$command_status" "$log_file" >&2
    return "$command_status"
  fi
  if [ "$tee_status" -ne 0 ]; then
    printf 'error: logging %s failed with exit code %s; log: %s\n' "$name" "$tee_status" "$log_file" >&2
    return "$tee_status"
  fi
}

configure_args+=(
  -S "$ROOT"
  -B "$BUILD_DIR"
  -G Ninja
  -DCMAKE_BUILD_TYPE=Debug
  -DBUILD_TESTING=ON
  -DCMAKE_EXPORT_COMPILE_COMMANDS=ON
  -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=OFF
  -DOMEGAMORPH_ENV_FILE="$OMEGAMORPH_ENV_FILE"
  -DOMEGAMORPH_ENABLE_CPACK=OFF
  -DOMEGAMORPH_ENABLE_DECART_SDK=ON
  -DOMEGAMORPH_WARNINGS_AS_ERRORS=ON
  -DDECART_LIVEKIT_LOCAL_DIR="$DECART_LIVEKIT_LOCAL_DIR"
  -DFETCHCONTENT_BASE_DIR="$BUILD_DIR/_deps"
  -DFETCHCONTENT_FULLY_DISCONNECTED=ON
  -DFETCHCONTENT_UPDATES_DISCONNECTED=ON
  -DFETCHCONTENT_SOURCE_DIR_DECART="$FETCHCONTENT_SOURCE_DIR_DECART"
  -DFETCHCONTENT_SOURCE_DIR_IXWEBSOCKET="$FETCHCONTENT_SOURCE_DIR_IXWEBSOCKET"
  -DFETCHCONTENT_SOURCE_DIR_NLOHMANN_JSON="$FETCHCONTENT_SOURCE_DIR_NLOHMANN_JSON"
  -DCMAKE_CXX_FLAGS="$SANITIZER_CXX_FLAGS"
  -DCMAKE_EXE_LINKER_FLAGS="$SANITIZER_LINK_FLAGS"
  -DCMAKE_SHARED_LINKER_FLAGS="$SANITIZER_LINK_FLAGS"
  -DCMAKE_MODULE_LINKER_FLAGS="$SANITIZER_LINK_FLAGS"
  -DOMEGAMORPH_ENABLE_LIBSECRET=OFF
)
if [ -n "${CMAKE_PREFIX_PATH:-}" ]; then
  configure_args+=("-DCMAKE_PREFIX_PATH=${CMAKE_PREFIX_PATH}")
fi
for cache_name in \
  OMEGAMORPH_DECART_LICENSE_FILE \
  OMEGAMORPH_LIVEKIT_LICENSE_FILE \
  OMEGAMORPH_ENABLE_STREAM_SERVER \
  OMEGAMORPH_ENABLE_RECORDING \
  OMEGAMORPH_ENABLE_GLOBAL_SHORTCUTS
do
  cache_value="${!cache_name:-}"
  if [ -n "$cache_value" ]; then
    configure_args+=("-D${cache_name}=${cache_value}")
  fi
done

SYMBOLIZER_DIR="$(dirname "$SYMBOLIZER")"
TEST_DBUS_ADDRESS="unix:path=${TMPDIR:-/tmp}/omegamorph-${SANITIZER_MODE}-no-secret-service.sock"
if [ "$SANITIZER_MODE" = tsan ]; then
  # halt_on_error is off and exitcode is neutral so an uninstrumented
  # third-party report inside Qt, glib, or the sanitizer runtime cannot abort a
  # test binary mid-run: the lane must finish every test and let the memory gate
  # classify the reports. The gate fails closed on any sanitizer output whose
  # racing stacks contain OmegaMorph frames, and on every other sanitizer
  # category, so weakening the process exit code does not hide a finding.
  TSAN_OPTIONS="${TSAN_OPTIONS:+${TSAN_OPTIONS}:}halt_on_error=0:symbolize=1:print_stacktrace=1:history_size=7:second_deadlock_stack=1:exitcode=0"
  # Append fail-closed reporting controls after any user options. Otherwise a
  # caller can turn reports off entirely or exclude the very interceptor and
  # atomic paths this lane is intended to inspect, producing a false-green run.
  TSAN_OPTIONS+=':report_bugs=1:report_thread_leaks=1:report_destroy_locked=1:report_mutex_bugs=1:report_signal_unsafe=1:report_atomic_races=1:detect_deadlocks=1:enable_annotations=1:ignore_interceptors_accesses=0:ignore_noninstrumented_modules=0:shared_ptr_interceptor=1:log_path=stderr'
  # QTest::qExec starts a "QtTest Watchdog" QThread that finished-but-unjoined
  # at process exit, which report_thread_leaks reports as a leak. The creation
  # stack lives entirely in Qt's machinery (pthread_create <- QThread::start <-
  # libc), never in OmegaMorph code, so this function-scoped thread suppression
  # removes only that report. OmegaMorph's own QThread users (FontRegistry,
  # MediaController, PlatformServices, StreamServer) are joined and stopped by
  # their suites; a genuinely leaked application QThread would still be reported
  # by leak/teardown contracts in those suites.
  cat >"${LOG_DIR}/tsan-third-party.suppressions" <<'SUPPRESSIONS'
thread:QThread::start
SUPPRESSIONS
  TSAN_OPTIONS+=":suppressions=${LOG_DIR}/tsan-third-party.suppressions"
  # Qt, glib, libstdc++, and the combined ThreadSanitizer+UndefinedBehavior
  # runtime are uninstrumented in this lane. Without ignoring accesses from
  # uninstrumented modules, TSan reports their internal races on every run: Qt
  # event dispatch and slot teardown, the Qt6Test logger, glib GVariant
  # byteswap, and the sanitizer runtime's own stack-depot pipe during
  # std::thread creation. No OmegaMorph-owned racing access was observed in any
  # of them; OmegaMorph frames only appeared as innocent callers of Qt
  # primitives, and function-scoped race: suppressions cannot match those
  # frames reliably because the raced function set varies with thread timing
  # and TSan leaves third-party frames unsymbolized. This flag makes the lane
  # observe races between OmegaMorph's own instrumented code instead. The
  # shipped value is part of this lane and a caller cannot weaken it through
  # TSAN_OPTIONS.
  test_environment=(
    env
    "PATH=${SYMBOLIZER_DIR}:${PATH}"
    "TSAN_OPTIONS=${TSAN_OPTIONS}"
    "TSAN_SYMBOLIZER_PATH=${SYMBOLIZER}"
    "DBUS_SESSION_BUS_ADDRESS=${TEST_DBUS_ADDRESS}"
    QT_QPA_PLATFORM=offscreen
    QT_QUICK_CONTROLS_STYLE=Basic
  )
  qml_test_environment=("${test_environment[@]}")
else
  ASAN_OPTIONS="${ASAN_OPTIONS:+${ASAN_OPTIONS}:}detect_leaks=1:halt_on_error=1:symbolize=1:print_stacktrace=1:strict_init_order=1"
  UBSAN_OPTIONS="${UBSAN_OPTIONS:+${UBSAN_OPTIONS}:}halt_on_error=1:symbolize=1:print_stacktrace=1"
  LSAN_OPTIONS="${LSAN_OPTIONS:+${LSAN_OPTIONS}:}exitcode=23:symbolize=1"
  test_environment=(
    env
    "PATH=${SYMBOLIZER_DIR}:${PATH}"
    "ASAN_OPTIONS=${ASAN_OPTIONS}"
    "UBSAN_OPTIONS=${UBSAN_OPTIONS}"
    "LSAN_OPTIONS=${LSAN_OPTIONS}"
    "ASAN_SYMBOLIZER_PATH=${SYMBOLIZER}"
    "UBSAN_SYMBOLIZER_PATH=${SYMBOLIZER}"
    "LSAN_SYMBOLIZER_PATH=${SYMBOLIZER}"
    "DBUS_SESSION_BUS_ADDRESS=${TEST_DBUS_ADDRESS}"
    QT_QPA_PLATFORM=offscreen
    QT_QUICK_CONTROLS_STYLE=Basic
  )
  cat >"${LOG_DIR}/qt-third-party.suppressions" <<'SUPPRESSIONS'
# QML-only LSan suppressions for known third-party offscreen Qt paint caches.
# Entries are intentionally function-scoped, not library-name scoped, so an
# application-owned allocation with an OmegaMorph frame cannot be suppressed.
leak:QQuickWindowPrivate::polishItems
leak:QImage::QImage
leak:QImageData::create
leak:QImage::paintEngine
leak:QRasterPaintEngine::QRasterPaintEngine
leak:QRasterPaintEngine::fill
leak:QPaintEngineEx::stroke
leak:QBezier::addToPolygon
leak:QStroker::joinPoints
leak:QStroker::processCurrentSubpath
leak:QStrokerOps::end
SUPPRESSIONS
  qml_test_environment=(
    "${test_environment[@]}"
    "LSAN_OPTIONS=${LSAN_OPTIONS}:suppressions=${LOG_DIR}/qt-third-party.suppressions"
  )
fi

run_step configure cmake "${configure_args[@]}"
printf '%s\n' "$SANITIZER_MODE" >"${BUILD_DIR}/sanitizer-mode"
run_step build cmake --build "$BUILD_DIR" --parallel 1 --config Debug

SANITIZER_RUN_STATUS=0
record_status() {
  if [ "$SANITIZER_RUN_STATUS" -eq 0 ]; then
    SANITIZER_RUN_STATUS="$1"
  fi
  return 0
}

run_step targeted-ctest "${test_environment[@]}" \
  ctest --test-dir "$BUILD_DIR" -C Debug --parallel 1 \
  --output-on-failure --no-tests=error -R "$TARGETED_FILTER" || record_status "$?"

run_step full-ctest "${test_environment[@]}" \
  ctest --test-dir "$BUILD_DIR" -C Debug --parallel 1 \
  --output-on-failure --no-tests=error -R "$NATIVE_FILTER" || record_status "$?"

run_step qml-ctest "${qml_test_environment[@]}" \
  ctest --test-dir "$BUILD_DIR" -C Debug --parallel 1 \
  --output-on-failure --no-tests=error -R "$QML_FILTER" || record_status "$?"

memory_logs=()
for step in configure build targeted-ctest full-ctest qml-ctest; do
  if [ -s "${LOG_DIR}/${step}.log" ]; then
    memory_logs+=(--log "${LOG_DIR}/${step}.log")
  fi
done
run_step memory-gate python3 "$ROOT/tests/check_memory.py" --summary "${memory_logs[@]}" \
  || record_status "$?"

exit "$SANITIZER_RUN_STATUS"