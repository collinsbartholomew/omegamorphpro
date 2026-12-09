#!/usr/bin/env bash
# Validate one extracted Linux package without consulting development Qt/LiveKit paths.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${1:-$(cd "$SCRIPT_DIR/.." && pwd)}"
ROOT="$(cd "$ROOT" && pwd)"
REQUESTED_LIVEKIT="${REQUIRE_LIVEKIT:-auto}"

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}
for tool in awk chmod env find grep ldd mktemp readelf readlink; do
  command -v "$tool" >/dev/null 2>&1 || fail "runtime validation tool not found: $tool"
done
[[ "$(uname -s)" == "Linux" ]] || fail "this validator supports the Linux tarball layout only"
[[ -x "$ROOT/bin/omegamorph" ]] || fail "package launcher missing: $ROOT/bin/omegamorph"
[[ -x "$ROOT/libexec/OmegaMorph" ]] || fail "package executable missing: $ROOT/libexec/OmegaMorph"
[[ -f "$ROOT/libexec/qt.conf" ]] || fail "Qt configuration missing: $ROOT/libexec/qt.conf"
[[ -f "$ROOT/share/omegamorph/package-info.conf" ]] || fail "package manifest missing"
[[ -f "$ROOT/share/applications/omegamorph.desktop" ]] || fail "desktop entry missing"
[[ -f "$ROOT/share/icons/hicolor/scalable/apps/omegamorph.svg" ]] || fail "application icon missing"
for notice in Qt.txt OpenSSL.txt ICU.txt Qt/LGPL-3.0-only.txt Qt/GPL-3.0-only.txt; do
  [[ -f "$ROOT/share/licenses/omegamorph/$notice" ]] || fail "third-party license notice missing: $notice"
done

grep -q '^Exec=omegamorph %u$' "$ROOT/share/applications/omegamorph.desktop" || fail "desktop entry has an unexpected Exec field"
grep -q '^Icon=omegamorph$' "$ROOT/share/applications/omegamorph.desktop" || fail "desktop entry has an unexpected Icon field"

PACKAGE_LIVEKIT=""
PACKAGE_LIBSECRET=""
PACKAGE_PRODUCT_ID=""
while IFS='=' read -r key value; do
  case "$key" in
    OMEGAMORPH_LIVEKIT_REQUIRED) PACKAGE_LIVEKIT="$value" ;;
    OMEGAMORPH_LIBSECRET_REQUIRED) PACKAGE_LIBSECRET="$value" ;;
    OMEGAMORPH_PRODUCT_ID) PACKAGE_PRODUCT_ID="$value" ;;
  esac
done < "$ROOT/share/omegamorph/package-info.conf"
[[ "$PACKAGE_LIVEKIT" == "0" || "$PACKAGE_LIVEKIT" == "1" ]] || fail "package manifest does not declare LiveKit requirements"
[[ "$PACKAGE_LIBSECRET" == "0" || "$PACKAGE_LIBSECRET" == "1" ]] || fail "package manifest does not declare libsecret linkage"
# The manifest product id must satisfy the CMake product-id rules and must not
# name the primary product. When its lowercase form is a valid URI scheme it
# must be declared next to omegamorph; a URI-invalid id requires explicit
# omegamorph-only metadata (no bogus handlers).
[[ "$PACKAGE_PRODUCT_ID" =~ ^[A-Za-z][A-Za-z0-9_-]{0,63}$ ]] || \
  fail "package manifest has a missing or invalid OMEGAMORPH_PRODUCT_ID: '$PACKAGE_PRODUCT_ID'"
PACKAGE_PRODUCT_LOWER="${PACKAGE_PRODUCT_ID,,}"
case "$PACKAGE_PRODUCT_LOWER" in
  livemorph|lm|morph|live-morph) fail "package manifest names the primary product as OMEGAMORPH_PRODUCT_ID: '$PACKAGE_PRODUCT_ID'" ;;
esac
PRODUCT_URI_VALID=0
[[ "$PACKAGE_PRODUCT_LOWER" =~ ^[a-z][a-z0-9+.-]{0,62}$ ]] && PRODUCT_URI_VALID=1

# Every scheme declared in MimeType must be a valid URI scheme handler.
MIME_LINE=""
while IFS= read -r line; do
  [[ "$line" == MimeType=* ]] && MIME_LINE="${line#MimeType=}"
done < "$ROOT/share/applications/omegamorph.desktop"
[[ -n "$MIME_LINE" ]] || fail "desktop entry does not declare any MimeType"
DECLARED_SCHEMES=()
while IFS=';' read -ra MIME_ENTRIES; do
  for entry in "${MIME_ENTRIES[@]}"; do
    case "$entry" in
      "") continue ;;
      x-scheme-handler/*)
        scheme="${entry#x-scheme-handler/}"
        [[ "$scheme" =~ ^[a-z][a-z0-9+.-]{0,62}$ ]] || \
          fail "desktop entry declares an invalid URI scheme: '$scheme'"
        DECLARED_SCHEMES+=("$scheme")
        ;;
      *) fail "desktop entry declares an unsupported MimeType entry: '$entry'" ;;
    esac
  done
done <<< "$MIME_LINE"
scheme_declared() {
  local wanted="$1" declared
  for declared in "${DECLARED_SCHEMES[@]}"; do
    [[ "$declared" == "$wanted" ]] && return 0
  done
  return 1
}
scheme_declared omegamorph || \
  fail "OmegaMorph application deep-link handler is not declared"
if [[ "$PRODUCT_URI_VALID" -eq 1 ]]; then
  scheme_declared "$PACKAGE_PRODUCT_LOWER" || \
    fail "desktop entry does not declare the configured product scheme x-scheme-handler/$PACKAGE_PRODUCT_LOWER"
else
  [[ "${#DECLARED_SCHEMES[@]}" -eq 1 ]] || \
    fail "URI-invalid product id '$PACKAGE_PRODUCT_ID' requires omegamorph-only metadata, but the desktop entry declares more schemes"
fi
case "$REQUESTED_LIVEKIT" in
  auto) LIVEKIT_REQUIRED="$PACKAGE_LIVEKIT" ;;
  0|1)
    [[ "$REQUESTED_LIVEKIT" == "$PACKAGE_LIVEKIT" ]] || fail "REQUIRE_LIVEKIT conflicts with the package manifest"
    LIVEKIT_REQUIRED="$REQUESTED_LIVEKIT"
    ;;
  *) fail "REQUIRE_LIVEKIT must be auto, 0, or 1" ;;
esac

QT_LIBRARIES=(
  Core Gui Widgets Qml Quick QuickControls2 QuickDialogs2 QuickLayouts
  QuickShapes QuickTemplates2 Multimedia Network WebSockets Concurrent Svg
)
for library in "${QT_LIBRARIES[@]}"; do
  [[ -f "$ROOT/lib/libQt6${library}.so.6" ]] || fail "required Qt runtime library missing: libQt6${library}.so.6"
done
for plugin in platforms/libqoffscreen.so imageformats/libqjpeg.so imageformats/libqwebp.so tls/libqopensslbackend.so; do
  [[ -f "$ROOT/plugins/$plugin" ]] || fail "required Qt plugin missing: $plugin"
done
if ! compgen -G "$ROOT/plugins/platforms/libqxcb.so" >/dev/null && \
   ! compgen -G "$ROOT/plugins/platforms/libqwayland*.so" >/dev/null; then
  fail "no xcb or Wayland interactive platform plugin is packaged"
fi
if ! compgen -G "$ROOT/plugins/multimedia/libffmpegmediaplugin.so" >/dev/null && \
   ! compgen -G "$ROOT/plugins/multimedia/libgstreamermediaplugin.so" >/dev/null; then
  fail "no supported Qt Multimedia backend plugin is packaged"
fi

QML_MODULES=(
  QtCore QtQml QtQml/Models QtQml/WorkerScript QtQuick QtQuick/Controls
  QtQuick/Templates QtQuick/Layouts QtQuick/Window QtQuick/Dialogs
  QtQuick/Shapes QtMultimedia
)
for module in "${QML_MODULES[@]}"; do
  [[ -f "$ROOT/qml/$module/qmldir" ]] || fail "required QML module or qmldir missing: $module"
done
if [[ "$LIVEKIT_REQUIRED" -eq 1 ]]; then
  compgen -G "$ROOT/lib/liblivekit.so*" >/dev/null || fail "manifest requires LiveKit, but liblivekit is missing"
  compgen -G "$ROOT/lib/liblivekit_ffi.so*" >/dev/null || fail "manifest requires LiveKit, but liblivekit_ffi is missing"
  for notice in Decart.txt LiveKit.txt nlohmann_json.txt IXWebSocket.txt; do
    [[ -f "$ROOT/share/licenses/omegamorph/$notice" ]] || fail "realtime license notice missing: $notice"
  done
else
  if compgen -G "$ROOT/lib/liblivekit*.so*" >/dev/null; then
    fail "non-LiveKit package unexpectedly contains LiveKit libraries"
  fi
  for notice in Decart.txt LiveKit.txt nlohmann_json.txt IXWebSocket.txt; do
    [[ ! -e "$ROOT/share/licenses/omegamorph/$notice" ]] || fail "non-LiveKit package contains an inapplicable notice: $notice"
  done
fi
if [[ "$PACKAGE_LIBSECRET" -eq 1 ]]; then
  compgen -G "$ROOT/lib/libsecret-1.so*" >/dev/null || fail "manifest requires the linked libsecret runtime"
  for notice in Libsecret.txt Libgcrypt.txt Libgpg-error.txt; do
    [[ -f "$ROOT/share/licenses/omegamorph/$notice" ]] || fail "libsecret license notice missing: $notice"
  done
else
  if compgen -G "$ROOT/lib/libsecret-1.so*" >/dev/null; then
    fail "package without libsecret linkage unexpectedly contains libsecret"
  fi
  for notice in Libsecret.txt Libgcrypt.txt Libgpg-error.txt; do
    [[ ! -e "$ROOT/share/licenses/omegamorph/$notice" ]] || fail "package without libsecret contains an inapplicable notice: $notice"
  done
fi
if compgen -G "$ROOT/lib/libQt6WebEngine*.so*" >/dev/null || [[ -d "$ROOT/qml/QtWebEngine" ]]; then
  fail "Qt WebEngine is not an OmegaMorph runtime dependency and must not be packaged"
fi
ABSOLUTE_LINK="$(find "$ROOT" -type l -lname '/*' -print -quit)"
[[ -z "$ABSOLUTE_LINK" ]] || fail "absolute symlink breaks relocation: $ABSOLUTE_LINK"

# Collect the runtime objects once; ldd is one process per object, while the
# RPATH/RUNPATH inspection below is batched into a few readelf invocations.
mapfile -d '' OBJECTS < <(find "$ROOT/libexec" "$ROOT/lib" "$ROOT/plugins" "$ROOT/qml" \
  -type f \( -name 'OmegaMorph' -o -name '*.so' -o -name '*.so.*' \) -print0)
OBJECT_COUNT=${#OBJECTS[@]}
[[ "$OBJECT_COUNT" -gt 0 ]] || fail "no packaged runtime objects were inspected"
for object in "${OBJECTS[@]}"; do
  if ! LDD_OUTPUT="$(LD_LIBRARY_PATH="$ROOT/lib" ldd "$object" 2>&1)"; then
    printf '%s\n' "$LDD_OUTPUT" >&2
    fail "unable to resolve packaged runtime object: $object"
  fi
  if grep -q 'not found' <<< "$LDD_OUTPUT"; then
    grep 'not found' <<< "$LDD_OUTPUT" >&2
    fail "unresolved shared library in $object"
  fi
done

# Relocatability must not depend on LD_LIBRARY_PATH alone: every RPATH/RUNPATH
# component of a packaged object must be non-empty and $ORIGIN-relative.
RPATH_AWK='
  /^File: / { file = substr($0, 7); next }
  /\(RPATH\)|\(RUNPATH\)/ {
    if (match($0, /\[[^\]]*\]/)) print file "\t" substr($0, RSTART+1, RLENGTH-2)
  }'
check_rpath_chunk() {
  ((${#RPATH_CHUNK[@]} > 0)) || return 0
  while IFS=$'\t' read -r rpath_object rpath_line; do
    [[ -n "$rpath_line" ]] || continue
    # Split on ':' by hand: "read -ra" drops a trailing empty component, and an
    # empty component is exactly the current-directory search that must fail.
    RPATH_COMPONENTS=()
    while [[ "$rpath_line" == *:* ]]; do
      RPATH_COMPONENTS+=("${rpath_line%%:*}")
      rpath_line="${rpath_line#*:}"
    done
    RPATH_COMPONENTS+=("$rpath_line")
    for component in "${RPATH_COMPONENTS[@]}"; do
      if [[ -z "$component" ]]; then
        fail "empty RUNPATH component (current-directory search) in $rpath_object"
      elif [[ "$component" == /* ]]; then
        fail "absolute RUNPATH component '$component' in $rpath_object breaks relocation"
      elif [[ "$component" != '$ORIGIN'* ]]; then
        fail "non-relocatable RUNPATH component '$component' in $rpath_object (only \$ORIGIN-relative entries are allowed)"
      fi
    done
  done < <(readelf -d "${RPATH_CHUNK[@]}" 2>/dev/null | awk "$RPATH_AWK")
  RPATH_CHUNK=()
}
RPATH_CHUNK=()
for object in "${OBJECTS[@]}"; do
  RPATH_CHUNK+=("$object")
  ((${#RPATH_CHUNK[@]} >= 400)) && check_rpath_chunk
done
check_rpath_chunk

CHECK_HOME="$(mktemp -d "${TMPDIR:-/tmp}/omegamorph-runtime.XXXXXX")"
cleanup() {
  rm -rf "$CHECK_HOME"
}
trap cleanup EXIT
mkdir -p "$CHECK_HOME/home" "$CHECK_HOME/config" "$CHECK_HOME/data" \
  "$CHECK_HOME/cache" "$CHECK_HOME/runtime" "$CHECK_HOME/tmp"
chmod 0700 "$CHECK_HOME/runtime"

RUN_COMMAND=(
  env -i
  "PATH=/usr/bin:/bin"
  "HOME=$CHECK_HOME/home"
  "XDG_CONFIG_HOME=$CHECK_HOME/config"
  "XDG_DATA_HOME=$CHECK_HOME/data"
  "XDG_CACHE_HOME=$CHECK_HOME/cache"
  "XDG_RUNTIME_DIR=$CHECK_HOME/runtime"
  "TMPDIR=$CHECK_HOME/tmp"
  "LANG=C"
  "QT_QPA_PLATFORM=offscreen"
  "QT_QPA_PLATFORMTHEME=generic"
  "QT_QUICK_BACKEND=software"
  "QT_QUICK_CONTROLS_STYLE=Basic"
  "LIBGL_ALWAYS_SOFTWARE=1"
  "LD_BIND_NOW=1"
  "NO_AT_BRIDGE=1"
  "$ROOT/bin/omegamorph" --verify-qml
)
if command -v timeout >/dev/null 2>&1; then
  timeout --signal=TERM 120 "${RUN_COMMAND[@]}"
else
  "${RUN_COMMAND[@]}"
fi

printf 'PASS: %s\n' "$ROOT"
printf 'Checked %s ELF objects, Qt/QML plugins, LiveKit policy, metadata, and isolated offscreen QML startup.\n' "$OBJECT_COUNT"
printf 'Not checked: clean-machine dependency closure, interactive display, camera, payments, or a live Decart/LiveKit session.\n'
