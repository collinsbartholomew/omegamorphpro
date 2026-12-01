#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd -P)"
BUILD_TYPE="${BUILD_TYPE:-Release}"
VERIFY="${VERIFY:-1}"
PACKAGE="${PACKAGE:-0}"
HOST_OS="$(uname -s 2>/dev/null || printf 'unknown')"

fail() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

make_absolute() {
  local path="$1"
  case "$path" in
    /*|[A-Za-z]:[\\/]*|\\\\*) printf '%s\n' "$path" ;;
    *) printf '%s/%s\n' "$ROOT" "$path" ;;
  esac
}

case "$BUILD_TYPE" in
  Debug)
    PRESET="debug"
    DEFAULT_BUILD_DIR="${ROOT}/build"
    ;;
  Release)
    PRESET="release"
    DEFAULT_BUILD_DIR="${ROOT}/build-release"
    ;;
  RelWithDebInfo)
    PRESET="relwithdebinfo"
    DEFAULT_BUILD_DIR="${ROOT}/build-relwithdeb"
    ;;
  *)
    fail "BUILD_TYPE must be Debug, Release, or RelWithDebInfo (received '$BUILD_TYPE')"
    ;;
esac

for boolean_name in VERIFY PACKAGE; do
  boolean_value="${!boolean_name}"
  case "$boolean_value" in
    0|1) ;;
    *) fail "$boolean_name must be 0 or 1 (received '$boolean_value')" ;;
  esac
done

BUILD_DIR="$(make_absolute "${BUILD_DIR:-$DEFAULT_BUILD_DIR}")"
PACKAGE_DIR="$(make_absolute "${PACKAGE_DIR:-${BUILD_DIR}/packages}")"
OMEGAMORPH_ENV_FILE="$(make_absolute "${OMEGAMORPH_ENV_FILE:-${ROOT}/.env}")"

if [ ! -f "$OMEGAMORPH_ENV_FILE" ]; then
  fail "missing $OMEGAMORPH_ENV_FILE; copy .env.example to .env and set OMEGAMORPH_API_URL before compiling"
fi

command -v cmake >/dev/null 2>&1 || fail "CMake 3.25 or newer is required"
if [ "$VERIFY" = "1" ]; then
  command -v ctest >/dev/null 2>&1 || fail "ctest is required when VERIFY=1"
fi
if [ "$PACKAGE" = "1" ]; then
  command -v cpack >/dev/null 2>&1 || fail "cpack is required when PACKAGE=1"
fi

if [ "$HOST_OS" = "Linux" ]; then
  command -v systemd-run >/dev/null 2>&1 || fail "Linux builds require systemd-run user scopes for the one-CPU/2 GB cap"
  command -v nice >/dev/null 2>&1 || fail "Linux builds require nice for the resource-capped build scope"
  command -v ionice >/dev/null 2>&1 || fail "Linux builds require ionice"
  run_capped() {
    systemd-run --user --scope --quiet -p MemoryMax=2G -p MemorySwapMax=0 -p CPUQuota=100% nice -n 10 ionice -c3 "$@"
  }
else
  # Native Windows builds can use CMake presets directly; this Bash helper also
  # remains usable from macOS, BSD, and Windows POSIX environments without a
  # Linux-specific resource controller.
  run_capped() {
    "$@"
  }
fi

run_step() {
  local label="$1"
  shift
  printf '\n==> %s\n' "$label"
  local status=0
  run_capped "$@" || status=$?
  if [ "$status" -ne 0 ]; then
    printf 'error: %s failed with exit code %s\n' "$label" "$status" >&2
    if [ "$HOST_OS" = "Linux" ]; then
      printf 'The step ran in the required one-CPU, 2 GB, no-swap systemd user scope. Check both the command output and user-scope availability.\n' >&2
    fi
    return "$status"
  fi
}

if [ -z "${JOBS:-}" ]; then
  if [ "$HOST_OS" = "Linux" ]; then
    JOBS=1
  elif command -v getconf >/dev/null 2>&1; then
    JOBS="$(getconf _NPROCESSORS_ONLN 2>/dev/null || printf '1')"
  elif command -v sysctl >/dev/null 2>&1; then
    JOBS="$(sysctl -n hw.ncpu 2>/dev/null || printf '1')"
  else
    JOBS=1
  fi
fi
if [[ ! "$JOBS" =~ ^[1-9][0-9]*$ ]]; then
  fail "JOBS must be a positive integer (received '$JOBS')"
fi

if [ "$VERIFY" = "1" ] && [ -n "${CMAKE_TOOLCHAIN_FILE:-}" ]; then
  printf 'note: a toolchain file is selected; verification executes target binaries on this host. Use VERIFY=0 when they require a device or emulator.\n' >&2
fi

configure_args=(
  -S "$ROOT"
  -B "$BUILD_DIR"
  --preset "$PRESET"
  -DOMEGAMORPH_ENV_FILE="$OMEGAMORPH_ENV_FILE"
)
if [ -n "${CMAKE_PREFIX_PATH:-}" ]; then
  configure_args+=(-DCMAKE_PREFIX_PATH="$CMAKE_PREFIX_PATH")
fi

# Forward explicit local/offline SDK inputs and platform settings without
# changing CMake's existing download defaults. Empty values retain preset defaults.
cache_environment_names=(
  DECART_LIVEKIT_LOCAL_DIR
  FETCHCONTENT_BASE_DIR
  FETCHCONTENT_FULLY_DISCONNECTED
  FETCHCONTENT_UPDATES_DISCONNECTED
  FETCHCONTENT_SOURCE_DIR_DECART
  FETCHCONTENT_SOURCE_DIR_IXWEBSOCKET
  FETCHCONTENT_SOURCE_DIR_NLOHMANN_JSON
  OMEGAMORPH_DECART_LICENSE_FILE
  OMEGAMORPH_LIVEKIT_LICENSE_FILE
  OMEGAMORPH_ENABLE_CPACK
  OMEGAMORPH_ENABLE_DECART_SDK
  OMEGAMORPH_ENABLE_STREAM_SERVER
  OMEGAMORPH_ENABLE_RECORDING
  OMEGAMORPH_ENABLE_GLOBAL_SHORTCUTS
  OMEGAMORPH_ENABLE_ASAN
  OMEGAMORPH_ENABLE_UBSAN
  OMEGAMORPH_ENABLE_LSAN
  OMEGAMORPH_WARNINGS_AS_ERRORS
  CMAKE_TOOLCHAIN_FILE
  CMAKE_SYSROOT
  CMAKE_OSX_ARCHITECTURES
  CMAKE_OSX_DEPLOYMENT_TARGET
  CMAKE_INSTALL_PREFIX
  CPACK_GENERATOR
)
for cache_name in "${cache_environment_names[@]}"; do
  cache_value="${!cache_name:-}"
  if [ -n "$cache_value" ]; then
    configure_args+=("-D${cache_name}=${cache_value}")
  fi
done
if [ "$PACKAGE" = "1" ]; then
  configure_args+=(-DOMEGAMORPH_ENABLE_CPACK=ON)
fi

run_step "CMake configure ($BUILD_TYPE)" cmake "${configure_args[@]}"
run_step "Build ($BUILD_TYPE, $JOBS job(s))" cmake --build "$BUILD_DIR" --parallel "$JOBS" --config "$BUILD_TYPE"

if [ "$VERIFY" = "1" ]; then
  run_step "CTest ($BUILD_TYPE)" ctest --test-dir "$BUILD_DIR" -C "$BUILD_TYPE" --no-tests=error --output-on-failure --parallel 1 -E '^omegamorph_qml_runtime$'

  APP_BIN=""
  for candidate in \
    "$BUILD_DIR/bin/OmegaMorph" \
    "$BUILD_DIR/bin/OmegaMorph.exe" \
    "$BUILD_DIR/bin/$BUILD_TYPE/OmegaMorph" \
    "$BUILD_DIR/bin/$BUILD_TYPE/OmegaMorph.exe" \
    "$BUILD_DIR/bin/OmegaMorph.app/Contents/MacOS/OmegaMorph" \
    "$BUILD_DIR/bin/$BUILD_TYPE/OmegaMorph.app/Contents/MacOS/OmegaMorph"
  do
    if [ -x "$candidate" ]; then
      APP_BIN="$candidate"
      break
    fi
  done

  if [ -z "$APP_BIN" ]; then
    fail "OmegaMorph binary not found under $BUILD_DIR/bin; check the target platform, configuration, and build output"
  fi
  run_step "QML runtime verification" env QT_QPA_PLATFORM=offscreen "$APP_BIN" --verify-qml
fi

if [ "$PACKAGE" = "1" ]; then
  if [ ! -f "$BUILD_DIR/CPackConfig.cmake" ]; then
    fail "CPackConfig.cmake was not generated; reconfigure with PACKAGE=1 on a supported desktop target"
  fi
  run_step "CPack desktop package ($BUILD_TYPE)" \
    cpack --config "$BUILD_DIR/CPackConfig.cmake" -C "$BUILD_TYPE" -B "$PACKAGE_DIR"
  printf '\nPackages complete: %s\n' "$PACKAGE_DIR"
fi

printf '\nBuild complete: %s\n' "$BUILD_DIR"
