#!/usr/bin/env bash
# Package an already-built OmegaMorph.app. This script never builds the app.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_SOURCE_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"

usage() {
  cat <<'EOF'
Usage: package.sh [/absolute/path/to/OmegaMorph.app]

Required for realtime packages:
  DECART_LIVEKIT_LOCAL_DIR=/path/to/macos/livekit-sdk

Common overrides:
  QTDIR=/path/to/Qt/6.12.x/macos  MACDEPLOYQT=/path/to/macdeployqt
  QMAKE=/path/to/qmake6           DIST_DIR=/path/to/output
  LIVEKIT=required|off
  SIGN_MODE=adhoc|developer-id    CODESIGN_IDENTITY='Developer ID Application: ...'
  CODESIGN_KEYCHAIN=/path/to/keychain-db
  ENTITLEMENTS=/path/to/entitlements.plist
  RUN_QML_CHECK=0|1               MACDEPLOYQT_VERBOSE=0|1|2|3

Notarization (also requires SIGN_MODE=developer-id):
  NOTARIZE=1 NOTARYTOOL_PROFILE='stored-keychain-profile'
or:
  NOTARIZE=1 NOTARYTOOL_KEY=/path/to/AuthKey.p8 \
    NOTARYTOOL_KEY_ID=... NOTARYTOOL_ISSUER=...

The default app is ../../build/bin/OmegaMorph.app. The input is copied, not
modified. See README.md in this directory before packaging.
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi
if [[ "$#" -gt 1 ]]; then
  usage >&2
  exit 2
fi
if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "error: OmegaMorph macOS packaging must run on macOS with Apple development tools" >&2
  exit 1
fi

for tool in python3 otool install_name_tool lipo codesign plutil security ditto hdiutil xcrun spctl; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "error: required macOS tool not found: $tool" >&2
    exit 1
  fi
done

LIVEKIT="${LIVEKIT:-required}"
SIGN_MODE="${SIGN_MODE:-adhoc}"
NOTARIZE="${NOTARIZE:-0}"
RUN_QML_CHECK="${RUN_QML_CHECK:-1}"
MACDEPLOYQT_VERBOSE="${MACDEPLOYQT_VERBOSE:-1}"
ENTITLEMENTS="${ENTITLEMENTS:-$SCRIPT_DIR/entitlements.plist}"
case "$LIVEKIT" in required|off) ;; *) echo "error: LIVEKIT must be required or off" >&2; exit 2 ;; esac
case "$SIGN_MODE" in adhoc|developer-id) ;; *) echo "error: SIGN_MODE must be adhoc or developer-id" >&2; exit 2 ;; esac
case "$NOTARIZE" in 0|1) ;; *) echo "error: NOTARIZE must be 0 or 1" >&2; exit 2 ;; esac
case "$RUN_QML_CHECK" in 0|1) ;; *) echo "error: RUN_QML_CHECK must be 0 or 1" >&2; exit 2 ;; esac
case "$MACDEPLOYQT_VERBOSE" in 0|1|2|3) ;; *) echo "error: MACDEPLOYQT_VERBOSE must be 0, 1, 2, or 3" >&2; exit 2 ;; esac
[[ -f "$ENTITLEMENTS" ]] || { echo "error: entitlements file not found: $ENTITLEMENTS" >&2; exit 1; }
[[ -d "$APP_SOURCE_DIR/qml" ]] || { echo "error: QML source directory not found: $APP_SOURCE_DIR/qml" >&2; exit 1; }

CODESIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
CODESIGN_KEYCHAIN="${CODESIGN_KEYCHAIN:-}"
if [[ "$SIGN_MODE" == "developer-id" ]]; then
  [[ -n "$CODESIGN_IDENTITY" ]] || {
    echo "error: SIGN_MODE=developer-id requires CODESIGN_IDENTITY; refusing an unsigned distribution package" >&2
    exit 1
  }
  if [[ -n "$CODESIGN_KEYCHAIN" ]]; then
    [[ -f "$CODESIGN_KEYCHAIN" ]] || { echo "error: keychain not found: $CODESIGN_KEYCHAIN" >&2; exit 1; }
    IDENTITY_SEARCH=(security find-identity -v -p codesigning "$CODESIGN_KEYCHAIN")
  else
    IDENTITY_SEARCH=(security find-identity -v -p codesigning)
  fi
  if ! "${IDENTITY_SEARCH[@]}" | grep -F -- "$CODESIGN_IDENTITY" >/dev/null; then
    echo "error: CODESIGN_IDENTITY is not present in an accessible codesigning keychain" >&2
    exit 1
  fi
fi

NOTARYTOOL_PROFILE="${NOTARYTOOL_PROFILE:-}"
NOTARYTOOL_KEY="${NOTARYTOOL_KEY:-}"
NOTARYTOOL_KEY_ID="${NOTARYTOOL_KEY_ID:-}"
NOTARYTOOL_ISSUER="${NOTARYTOOL_ISSUER:-}"
NOTARY_AUTH_ARGS=()
if [[ "$NOTARIZE" == "1" ]]; then
  [[ "$SIGN_MODE" == "developer-id" ]] || {
    echo "error: NOTARIZE=1 requires SIGN_MODE=developer-id; refusing to submit an ad-hoc package" >&2
    exit 1
  }
  if ! xcrun --find notarytool >/dev/null 2>&1; then
    echo "error: notarytool not found; install a current full Xcode and accept its license" >&2
    exit 1
  fi
  if ! xcrun --find stapler >/dev/null 2>&1; then
    echo "error: stapler not found; install a current full Xcode and accept its license" >&2
    exit 1
  fi
  API_CREDENTIAL_COUNT=0
  for value in "$NOTARYTOOL_KEY" "$NOTARYTOOL_KEY_ID" "$NOTARYTOOL_ISSUER"; do
    [[ -z "$value" ]] || API_CREDENTIAL_COUNT=$((API_CREDENTIAL_COUNT + 1))
  done
  if [[ -n "$NOTARYTOOL_PROFILE" && "$API_CREDENTIAL_COUNT" -ne 0 ]]; then
    echo "error: choose NOTARYTOOL_PROFILE or API-key credentials, not both" >&2
    exit 1
  elif [[ -n "$NOTARYTOOL_PROFILE" ]]; then
    NOTARY_AUTH_ARGS=(--keychain-profile "$NOTARYTOOL_PROFILE")
  elif [[ "$API_CREDENTIAL_COUNT" -eq 3 ]]; then
    [[ -f "$NOTARYTOOL_KEY" ]] || { echo "error: NOTARYTOOL_KEY file not found: $NOTARYTOOL_KEY" >&2; exit 1; }
    NOTARY_AUTH_ARGS=(--key "$NOTARYTOOL_KEY" --key-id "$NOTARYTOOL_KEY_ID" --issuer "$NOTARYTOOL_ISSUER")
  else
    echo "error: notarization credentials are missing or incomplete; set NOTARYTOOL_PROFILE or all three NOTARYTOOL_KEY, NOTARYTOOL_KEY_ID, NOTARYTOOL_ISSUER values" >&2
    exit 1
  fi
elif [[ -n "$NOTARYTOOL_PROFILE$NOTARYTOOL_KEY$NOTARYTOOL_KEY_ID$NOTARYTOOL_ISSUER" ]]; then
  echo "error: notarization credentials were supplied while NOTARIZE=0; set NOTARIZE=1 explicitly" >&2
  exit 1
fi

abspath() {
  python3 -c 'import os, sys; print(os.path.abspath(sys.argv[1]))' "$1"
}
realpath() {
  python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$1"
}

INPUT_APP="$(abspath "${1:-$APP_SOURCE_DIR/build/bin/OmegaMorph.app}")"
[[ "$INPUT_APP" == *.app && -d "$INPUT_APP" ]] || {
  echo "error: build OmegaMorph.app first; input bundle not found: $INPUT_APP" >&2
  exit 1
}
INPUT_BIN="$INPUT_APP/Contents/MacOS/OmegaMorph"
[[ -x "$INPUT_BIN" ]] || { echo "error: missing app executable: $INPUT_BIN" >&2; exit 1; }
DIST_DIR="$(abspath "${DIST_DIR:-$(dirname "$INPUT_APP")/macos-dist}")"
[[ "$DIST_DIR" != "/" ]] || { echo "error: DIST_DIR must not be /" >&2; exit 1; }
STAGED_APP="$DIST_DIR/OmegaMorph.app"
DMG="$DIST_DIR/OmegaMorph.dmg"
INPUT_REAL="$(realpath "$INPUT_APP")"
STAGED_REAL="$(realpath "$STAGED_APP")"
case "$STAGED_REAL" in
  "$INPUT_REAL"|"$INPUT_REAL"/*)
    echo "error: output app must not be the input app or be contained inside it" >&2
    exit 1
    ;;
esac
case "$INPUT_REAL" in
  "$STAGED_REAL"/*)
    echo "error: output app must not contain the input app" >&2
    exit 1
    ;;
esac

LIVEKIT_PREFIX="${DECART_LIVEKIT_LOCAL_DIR:-}"
if [[ "$LIVEKIT" == "required" ]]; then
  [[ -n "$LIVEKIT_PREFIX" && -d "$LIVEKIT_PREFIX/lib" ]] || {
    echo "error: set DECART_LIVEKIT_LOCAL_DIR to the macOS LiveKit SDK prefix, or explicitly use LIVEKIT=off for a no-RTC build" >&2
    exit 1
  }
  LIVEKIT_LIB_REAL="$(realpath "$LIVEKIT_PREFIX/lib")"
  for library in liblivekit.dylib liblivekit_ffi.dylib; do
    [[ -f "$LIVEKIT_PREFIX/lib/$library" ]] || {
      echo "error: required macOS LiveKit runtime missing: $LIVEKIT_PREFIX/lib/$library (Linux .so files are not substitutable)" >&2
      exit 1
    }
    LIVEKIT_RUNTIME_REAL="$(realpath "$LIVEKIT_PREFIX/lib/$library")"
    case "$LIVEKIT_RUNTIME_REAL" in
      "$LIVEKIT_LIB_REAL"/*) ;;
      *) echo "error: $library resolves outside the declared LiveKit SDK: $LIVEKIT_RUNTIME_REAL" >&2; exit 1 ;;
    esac
  done
  for notice in Decart.txt LiveKit.txt nlohmann_json.txt IXWebSocket.txt; do
    [[ -f "$SCRIPT_DIR/licenses/$notice" ]] || { echo "error: license notice missing: $SCRIPT_DIR/licenses/$notice" >&2; exit 1; }
  done
fi

QTDIR="${QTDIR:-${CMAKE_PREFIX_PATH:-}}"
QTDIR="${QTDIR%%;*}"
QMAKE_BIN="${QMAKE:-}"
if [[ -z "$QMAKE_BIN" && -n "$QTDIR" ]]; then
  if [[ -x "$QTDIR/bin/qmake" ]]; then QMAKE_BIN="$QTDIR/bin/qmake"; fi
  if [[ -z "$QMAKE_BIN" && -x "$QTDIR/bin/qmake6" ]]; then QMAKE_BIN="$QTDIR/bin/qmake6"; fi
fi
if [[ -z "$QMAKE_BIN" ]]; then
  QMAKE_BIN="$(command -v qmake6 || command -v qmake || true)"
fi
if [[ -z "$QTDIR" && -n "$QMAKE_BIN" ]]; then
  QTDIR="$("$QMAKE_BIN" -query QT_INSTALL_PREFIX)"
fi
MACDEPLOYQT="${MACDEPLOYQT:-}"
if [[ -z "$MACDEPLOYQT" && -n "$QTDIR" && -x "$QTDIR/bin/macdeployqt" ]]; then
  MACDEPLOYQT="$QTDIR/bin/macdeployqt"
fi
if [[ -z "$MACDEPLOYQT" ]]; then
  MACDEPLOYQT="$(command -v macdeployqt || true)"
fi
[[ -n "$MACDEPLOYQT" && -x "$MACDEPLOYQT" ]] || {
  echo "error: Qt 6.12+ macdeployqt not found; set QTDIR or MACDEPLOYQT" >&2
  exit 1
}
MACDEPLOYQT="$(realpath "$MACDEPLOYQT")"
MACDEPLOYQT_BIN_DIR="$(dirname "$MACDEPLOYQT")"
if [[ -z "$QMAKE_BIN" ]]; then
  if [[ -x "$MACDEPLOYQT_BIN_DIR/qmake6" ]]; then
    QMAKE_BIN="$MACDEPLOYQT_BIN_DIR/qmake6"
  elif [[ -x "$MACDEPLOYQT_BIN_DIR/qmake" ]]; then
    QMAKE_BIN="$MACDEPLOYQT_BIN_DIR/qmake"
  fi
fi
if [[ -n "$QMAKE_BIN" && ! -x "$QMAKE_BIN" ]]; then
  QMAKE_BIN="$(command -v "$QMAKE_BIN" || true)"
fi
[[ -n "$QMAKE_BIN" && -x "$QMAKE_BIN" ]] || {
  echo "error: Qt qmake/qmake6 not found; set QMAKE to the qmake from the macdeployqt kit" >&2
  exit 1
}
QMAKE_BIN="$(realpath "$QMAKE_BIN")"
if [[ "$(dirname "$QMAKE_BIN")" != "$MACDEPLOYQT_BIN_DIR" ]]; then
  echo "error: qmake and macdeployqt must resolve to the same Qt bin directory (got $QMAKE_BIN and $MACDEPLOYQT)" >&2
  exit 1
fi
if [[ -z "$QTDIR" ]]; then
  QTDIR="$("$QMAKE_BIN" -query QT_INSTALL_PREFIX)"
fi
QT_VERSION="$("$QMAKE_BIN" -query QT_VERSION)"
if [[ ! "$QT_VERSION" =~ ^6\.([0-9]+)(\.[0-9]+)?([.-].*)?$ ]]; then
  echo "error: macdeployqt must come from Qt 6, discovered qmake reports $QT_VERSION" >&2
  exit 1
elif (( BASH_REMATCH[1] < 12 )); then
  echo "error: Qt $QT_VERSION is too old; OmegaMorph requires Qt 6.12+" >&2
  exit 1
fi
echo "Qt deployment prefix: $QTDIR (Qt $QT_VERSION)"

MOUNT_POINT=""
DMG_ROOT=""
PACKAGE_SUCCEEDED=0
cleanup() {
  if [[ -n "$MOUNT_POINT" ]]; then
    hdiutil detach "$MOUNT_POINT" -force >/dev/null 2>&1 || true
    rm -rf -- "$MOUNT_POINT"
  fi
  if [[ -n "$DMG_ROOT" ]]; then
    rm -rf -- "$DMG_ROOT"
  fi
  if [[ "$PACKAGE_SUCCEEDED" != "1" ]]; then
    rm -f -- "$DMG"
  fi
}
trap cleanup EXIT INT TERM

mkdir -p "$DIST_DIR"
rm -rf -- "$STAGED_APP"
rm -f -- "$DMG" \
  "$DIST_DIR/OmegaMorph.macos-validation.json" \
  "$DIST_DIR/OmegaMorph.mounted-validation.json" \
  "$DIST_DIR/OmegaMorph.qml-check.log" \
  "$DIST_DIR/OmegaMorph.mounted-qml-check.log" \
  "$DIST_DIR/OmegaMorph.notarytool.json"

ditto "$INPUT_APP" "$STAGED_APP"
APP_BIN="$STAGED_APP/Contents/MacOS/OmegaMorph"
STAGED_APP_REAL="$(realpath "$STAGED_APP")"
FRAMEWORKS="$STAGED_APP/Contents/Frameworks"
mkdir -p "$FRAMEWORKS"

require_bundle_file() {
  local candidate
  [[ -f "$1" ]] || { echo "error: required bundle file is missing: $1" >&2; exit 1; }
  candidate="$(realpath "$1")"
  case "$candidate" in
    "$STAGED_APP_REAL"/*) ;;
    *) echo "error: refusing to modify a file outside the staged app: $1 -> $candidate" >&2; exit 1 ;;
  esac
}

rpath_values() {
  otool -l "$1" | awk '
    $1 == "cmd" { in_rpath = ($2 == "LC_RPATH") }
    in_rpath && $1 == "path" {
      sub(/^[[:space:]]*path[[:space:]]+/, "")
      sub(/[[:space:]]+\(offset[[:space:]]+[0-9]+\)$/, "")
      print
    }'
}
dependency_values() {
  otool -L "$1" | sed -n 's/^[[:space:]]*\(.*[^[:space:]]\)[[:space:]]*(compatibility version .*$/\1/p'
}
ensure_rpath() {
  local binary="$1"
  local wanted="$2"
  local existing values
  values="$(rpath_values "$binary")"
  while IFS= read -r existing; do
    [[ "$existing" != "$wanted" ]] || return 0
  done <<< "$values"
  install_name_tool -add_rpath "$wanted" "$binary"
}
strip_absolute_rpaths() {
  local binary="$1"
  local existing values
  values="$(rpath_values "$binary" | awk '!seen[$0]++')"
  while IFS= read -r existing; do
    if [[ "$existing" == /* ]]; then
      install_name_tool -delete_rpath "$existing" "$binary"
    fi
  done <<< "$values"
}
rewrite_livekit_references() {
  local binary="$1"
  local dependency library replacement values
  values="$(dependency_values "$binary" | awk '!seen[$0]++')"
  while IFS= read -r dependency; do
    for library in liblivekit.dylib liblivekit_ffi.dylib; do
      case "$dependency" in
        "$library"|*/"$library")
          replacement="@rpath/$library"
          if [[ "$dependency" != "$replacement" ]]; then
            install_name_tool -change "$dependency" "$replacement" "$binary"
          fi
          ;;
      esac
    done
  done <<< "$values"
}
prepare_livekit_load_commands() {
  local binary
  require_bundle_file "$APP_BIN"
  rewrite_livekit_references "$APP_BIN"
  for library in liblivekit.dylib liblivekit_ffi.dylib; do
    binary="$FRAMEWORKS/$library"
    require_bundle_file "$binary"
    install_name_tool -id "@rpath/$library" "$binary"
    rewrite_livekit_references "$binary"
  done
  for binary in "$APP_BIN" "$FRAMEWORKS/liblivekit.dylib" "$FRAMEWORKS/liblivekit_ffi.dylib"; do
    strip_absolute_rpaths "$binary"
  done
  ensure_rpath "$APP_BIN" "@executable_path/../Frameworks"
  ensure_rpath "$FRAMEWORKS/liblivekit.dylib" "@loader_path"
  ensure_rpath "$FRAMEWORKS/liblivekit_ffi.dylib" "@loader_path"
}

if [[ "$LIVEKIT" == "required" ]]; then
  for library in liblivekit.dylib liblivekit_ffi.dylib; do
    rm -f -- "$FRAMEWORKS/$library"
    python3 -c 'import shutil, sys; shutil.copy2(sys.argv[1], sys.argv[2], follow_symlinks=True)' \
      "$LIVEKIT_PREFIX/lib/$library" "$FRAMEWORKS/$library"
  done
  prepare_livekit_load_commands
fi

"$MACDEPLOYQT" "$STAGED_APP" \
  -qmldir="$APP_SOURCE_DIR/qml" \
  -always-overwrite \
  -verbose="$MACDEPLOYQT_VERBOSE"

# macdeployqt owns Qt deployment, not the two SDK runtimes. Reassert their
# install names/rpaths after deployment and retain their redistribution notices.
NOTICE_DEST="$STAGED_APP/Contents/Resources/Licenses"
mkdir -p "$NOTICE_DEST"
for notice in Qt.txt OpenSSL.txt ICU.txt; do
  cp -fp "$SCRIPT_DIR/licenses/$notice" "$NOTICE_DEST/$notice"
done
rm -rf -- "$NOTICE_DEST/Qt"
ditto "$SCRIPT_DIR/licenses/Qt" "$NOTICE_DEST/Qt"
if [[ "$LIVEKIT" == "required" ]]; then
  prepare_livekit_load_commands
  for notice in Decart.txt LiveKit.txt nlohmann_json.txt IXWebSocket.txt; do
    cp -fp "$SCRIPT_DIR/licenses/$notice" "$NOTICE_DEST/$notice"
  done
else
  rm -f -- "$NOTICE_DEST/Decart.txt" "$NOTICE_DEST/LiveKit.txt" \
    "$NOTICE_DEST/nlohmann_json.txt" "$NOTICE_DEST/IXWebSocket.txt"
fi

SIGN_ARGS=(--mode "$SIGN_MODE" --entitlements "$ENTITLEMENTS")
if [[ "$SIGN_MODE" == "developer-id" ]]; then
  SIGN_ARGS+=(--identity "$CODESIGN_IDENTITY")
fi
if [[ -n "$CODESIGN_KEYCHAIN" ]]; then
  SIGN_ARGS+=(--keychain "$CODESIGN_KEYCHAIN")
fi
python3 "$SCRIPT_DIR/sign_bundle.py" "$STAGED_APP" "${SIGN_ARGS[@]}"

VALIDATE_ARGS=(--livekit "$LIVEKIT" --signature "$SIGN_MODE" --report "$DIST_DIR/OmegaMorph.macos-validation.json")
if [[ "$RUN_QML_CHECK" == "1" ]]; then
  VALIDATE_ARGS+=(--qml-check --qml-log "$DIST_DIR/OmegaMorph.qml-check.log")
fi
python3 "$SCRIPT_DIR/validate_bundle.py" "$STAGED_APP" "${VALIDATE_ARGS[@]}"

DMG_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/omegamorph-dmg.XXXXXX")"
ditto "$STAGED_APP" "$DMG_ROOT/OmegaMorph.app"
ln -s /Applications "$DMG_ROOT/Applications"
hdiutil create -volname "OmegaMorph" -srcfolder "$DMG_ROOT" \
  -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$DMG"
rm -rf -- "$DMG_ROOT"
DMG_ROOT=""
[[ -s "$DMG" ]] || { echo "error: hdiutil did not create $DMG" >&2; exit 1; }

if [[ "$SIGN_MODE" == "developer-id" ]]; then
  if [[ -n "$CODESIGN_KEYCHAIN" ]]; then
    codesign --force --sign "$CODESIGN_IDENTITY" --timestamp --keychain "$CODESIGN_KEYCHAIN" "$DMG"
  else
    codesign --force --sign "$CODESIGN_IDENTITY" --timestamp "$DMG"
  fi
  codesign --verify --strict --verbose=2 "$DMG"
fi

if [[ "$NOTARIZE" == "1" ]]; then
  NOTARY_LOG="$DIST_DIR/OmegaMorph.notarytool.json"
  if ! xcrun notarytool submit "$DMG" "${NOTARY_AUTH_ARGS[@]}" \
      --wait --output-format json >"$NOTARY_LOG"; then
    cat "$NOTARY_LOG" >&2 || true
    echo "error: notarytool submission failed; no notarized artifact is claimed" >&2
    exit 1
  fi
  NOTARY_STATUS="$(plutil -extract status raw -o - "$NOTARY_LOG" 2>/dev/null || true)"
  if [[ "$NOTARY_STATUS" != "Accepted" ]]; then
    cat "$NOTARY_LOG" >&2
    echo "error: Apple notarization status was not Accepted; no notarized artifact is claimed" >&2
    exit 1
  fi
  xcrun stapler staple "$DMG"
  xcrun stapler validate "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose=4 "$DMG"
fi

hdiutil imageinfo "$DMG" >/dev/null
hdiutil verify "$DMG"
MOUNT_POINT="$(mktemp -d "${TMPDIR:-/tmp}/omegamorph-mount.XXXXXX")"
hdiutil attach "$DMG" -readonly -nobrowse -mountpoint "$MOUNT_POINT" >/dev/null
MOUNTED_APP="$MOUNT_POINT/OmegaMorph.app"
[[ -d "$MOUNTED_APP" ]] || { echo "error: mounted DMG lacks OmegaMorph.app" >&2; exit 1; }
MOUNTED_VALIDATE_ARGS=(
  --livekit "$LIVEKIT" --signature "$SIGN_MODE"
  --report "$DIST_DIR/OmegaMorph.mounted-validation.json"
)
if [[ "$RUN_QML_CHECK" == "1" ]]; then
  MOUNTED_VALIDATE_ARGS+=(--qml-check --qml-log "$DIST_DIR/OmegaMorph.mounted-qml-check.log")
fi
python3 "$SCRIPT_DIR/validate_bundle.py" "$MOUNTED_APP" "${MOUNTED_VALIDATE_ARGS[@]}"
hdiutil detach "$MOUNT_POINT" >/dev/null
rm -rf -- "$MOUNT_POINT"
MOUNT_POINT=""

PACKAGE_SUCCEEDED=1
printf '\nApp bundle: %s\nDMG: %s\n' "$STAGED_APP" "$DMG"
if [[ "$NOTARIZE" == "1" ]]; then
  echo "Distribution state: Developer ID signed; DMG notarization accepted and stapled."
elif [[ "$SIGN_MODE" == "developer-id" ]]; then
  echo "Distribution state: Developer ID signed, but NOT notarized or Gatekeeper-approved."
else
  echo "Distribution state: ad-hoc signed local package only; NOT Developer ID signed or notarized."
fi
if [[ "$RUN_QML_CHECK" != "1" ]]; then
  echo "Runtime check: SKIPPED by request; static bundle checks do not establish runtime readiness."
else
  echo "Runtime check: same-host offscreen QML checks only; native UI, camera/microphone, payment returns, and LiveKit sessions remain unverified."
fi
