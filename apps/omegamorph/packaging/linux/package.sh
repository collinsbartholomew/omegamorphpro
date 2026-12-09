#!/usr/bin/env bash
# Build a relocatable, host-validated Linux tarball from an existing OmegaMorph build.
# This script packages only; it never configures, compiles, or runs the project test suite.
set -euo pipefail
shopt -s nullglob

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
BIN_INPUT="${1:-$APP_ROOT/build-release/bin/OmegaMorph}"
OUT_INPUT="${2:-$APP_ROOT/build-release/dist}"
VERSION="${VERSION:-1.0.0}"
REQUIRE_LIVEKIT="${REQUIRE_LIVEKIT:-auto}"
SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-0}"
# Product id of the build being packaged. Drives the URL schemes declared in the
# packaged desktop entry next to the native "omegamorph" scheme. A distinct
# canonical product id reported by the backend bootstrap still requires a
# matching product build; it is not declared statically here.
PRODUCT_ID="${PRODUCT_ID:-${OMEGAMORPH_PRODUCT_ID:-secondary}}"

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

for tool in bash cmp cp chmod env find grep awk ldd ln mkdir mktemp readelf readlink sed tar file tr; do
  command -v "$tool" >/dev/null 2>&1 || fail "required packaging tool not found: $tool"
done
[[ "$(uname -s)" == "Linux" ]] || fail "Linux packages must be created on Linux; cross-packaging is not validated"
[[ "$VERSION" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] || fail "VERSION must be a safe 1-64 character package version"
[[ "$SOURCE_DATE_EPOCH" =~ ^[0-9]+$ ]] || fail "SOURCE_DATE_EPOCH must be a non-negative integer"
case "$REQUIRE_LIVEKIT" in
  auto|0|1) ;;
  *) fail "REQUIRE_LIVEKIT must be auto, 0, or 1" ;;
esac
# The product id must satisfy the same rules the CMake configure step enforces
# for OMEGAMORPH_PRODUCT_ID. Its lowercase form is additionally checked as a
# URI scheme: valid schemes are declared next to the native omegamorph scheme,
# while a URI-invalid id (underscore, longer than 63 characters) gets explicit
# omegamorph-only metadata instead of a package failure or bogus handlers.
[[ "$PRODUCT_ID" =~ ^[A-Za-z][A-Za-z0-9_-]{0,63}$ ]] || \
  fail "PRODUCT_ID must be a 1-64 character identifier beginning with a letter and containing only letters, digits, underscores, or dashes: '$PRODUCT_ID'"
PRODUCT_ID_SCHEME="$(printf '%s' "$PRODUCT_ID" | tr '[:upper:]' '[:lower:]')"
case "$PRODUCT_ID_SCHEME" in
  livemorph|lm|morph|live-morph) fail "PRODUCT_ID must identify the secondary product slot, not the primary product: '$PRODUCT_ID'" ;;
esac
if [[ "$PRODUCT_ID_SCHEME" =~ ^[a-z][a-z0-9+.-]{0,62}$ ]]; then
  PRODUCT_ID_URI_VALID=1
else
  PRODUCT_ID_URI_VALID=0
  printf 'NOTICE: PRODUCT_ID %s is not a valid URI scheme; the packaged desktop entry declares only the native omegamorph scheme\n' "$PRODUCT_ID" >&2
fi

[[ -x "$BIN_INPUT" ]] || fail "OmegaMorph executable not found: $BIN_INPUT (build a Release binary first)"
BIN_DIR="$(cd "$(dirname "$BIN_INPUT")" && pwd)"
BIN="$BIN_DIR/$(basename "$BIN_INPUT")"
case "$BIN_DIR" in
  /bin|/sbin|/usr|/usr/bin|/usr/sbin|/usr/lib|/usr/lib64|/lib|/lib64)
    fail "refusing to package directly from a system binary directory: $BIN_DIR" ;;
esac
file -b "$BIN" | grep -q 'ELF' || fail "not a Linux ELF executable: $BIN"

mkdir -p "$OUT_INPUT"
OUT_PARENT="$(cd "$OUT_INPUT" && pwd)"
case "$OUT_PARENT" in
  /|/bin|/sbin|/etc|/lib|/lib64|/usr|/usr/bin|/usr/sbin|/usr/lib|/usr/lib64|/var|/var/lib)
    fail "refusing to use a system directory as package output: $OUT_PARENT" ;;
esac
ARCH="$(uname -m)"
PACKAGE_NAME="OmegaMorph-${VERSION}-linux-${ARCH}"
PACKAGE_ROOT="$OUT_PARENT/$PACKAGE_NAME"
ARCHIVE="$OUT_PARENT/$PACKAGE_NAME.tar.gz"

QMAKE_BIN="${QMAKE:-}"
if [[ -z "$QMAKE_BIN" && -n "${QT_PREFIX:-}" && -x "${QT_PREFIX}/bin/qmake" ]]; then
  QMAKE_BIN="$QT_PREFIX/bin/qmake"
fi
if [[ -z "$QMAKE_BIN" && -n "${CMAKE_PREFIX_PATH:-}" ]]; then
  FIRST_CMAKE_PREFIX="${CMAKE_PREFIX_PATH%%;*}"
  if [[ -x "$FIRST_CMAKE_PREFIX/bin/qmake" ]]; then
    QMAKE_BIN="$FIRST_CMAKE_PREFIX/bin/qmake"
  fi
fi
if [[ -z "$QMAKE_BIN" ]]; then
  QMAKE_BIN="$(command -v qmake6 || command -v qmake || true)"
fi
[[ -n "$QMAKE_BIN" && -x "$QMAKE_BIN" ]] || fail "set QMAKE to the qmake from the Qt 6.12+ prefix used for the build"

QT_VERSION="$("$QMAKE_BIN" -query QT_VERSION)"
[[ "$QT_VERSION" =~ ^6\.([0-9]+)(\.[0-9]+)? ]] || fail "Qt 6.12 or newer is required; qmake reports $QT_VERSION"
(( BASH_REMATCH[1] >= 12 )) || fail "Qt 6.12 or newer is required; qmake reports $QT_VERSION"
QT_PREFIX="${QT_PREFIX:-$("$QMAKE_BIN" -query QT_INSTALL_PREFIX)}"
QT_LIBDIR="${QT_LIBDIR:-$("$QMAKE_BIN" -query QT_INSTALL_LIBS)}"
QT_PLUGIN_DIR="${QT_PLUGIN_DIR:-$("$QMAKE_BIN" -query QT_INSTALL_PLUGINS)}"
QT_QML_DIR="${QT_QML_DIR:-$("$QMAKE_BIN" -query QT_INSTALL_QML)}"
for directory in "$QT_PREFIX" "$QT_LIBDIR" "$QT_PLUGIN_DIR" "$QT_QML_DIR"; do
  [[ -d "$directory" ]] || fail "Qt runtime directory not found: $directory"
done

if [[ -z "${LIVEKIT_LIBDIR:-}" && -n "${DECART_LIVEKIT_LOCAL_DIR:-}" ]]; then
  if [[ -d "$DECART_LIVEKIT_LOCAL_DIR/lib" ]]; then
    LIVEKIT_LIBDIR="$DECART_LIVEKIT_LOCAL_DIR/lib"
  elif [[ -d "$DECART_LIVEKIT_LOCAL_DIR/lib64" ]]; then
    LIVEKIT_LIBDIR="$DECART_LIVEKIT_LOCAL_DIR/lib64"
  fi
fi
DISCOVERY_PATH="$BIN_DIR:$QT_LIBDIR"
[[ -n "${LIVEKIT_LIBDIR:-}" ]] && DISCOVERY_PATH="$DISCOVERY_PATH:$LIVEKIT_LIBDIR"
[[ -n "${LD_LIBRARY_PATH:-}" ]] && DISCOVERY_PATH="$DISCOVERY_PATH:$LD_LIBRARY_PATH"
if ! INITIAL_LDD="$(env LD_LIBRARY_PATH="$DISCOVERY_PATH" ldd "$BIN" 2>&1)"; then
  printf '%s\n' "$INITIAL_LDD" >&2
  fail "unable to inspect OmegaMorph shared-library dependencies"
fi
if grep -q 'not found' <<< "$INITIAL_LDD"; then
  grep 'not found' <<< "$INITIAL_LDD" >&2
  if grep -q 'liblivekit' <<< "$INITIAL_LDD"; then
    fail "native LiveKit libraries are unresolved; set LIVEKIT_LIBDIR or DECART_LIVEKIT_LOCAL_DIR to the SDK used for the build"
  fi
  fail "OmegaMorph has unresolved build-time dependencies"
fi

LIVEKIT_LINKED=0
grep -Eq 'liblivekit(_ffi)?\.so' <<< "$INITIAL_LDD" && LIVEKIT_LINKED=1
LIBSECRET_LINKED=0
grep -Eq 'libsecret-1\.so' <<< "$INITIAL_LDD" && LIBSECRET_LINKED=1
case "$REQUIRE_LIVEKIT:$LIVEKIT_LINKED" in
  1:0) fail "REQUIRE_LIVEKIT=1 was requested, but this executable is not linked to LiveKit; refusing to label a non-SDK build as realtime-capable" ;;
  0:1) fail "REQUIRE_LIVEKIT=0 conflicts with the LiveKit-linked executable" ;;
esac
LIVEKIT_REQUIRED="$LIVEKIT_LINKED"

rm -rf "$PACKAGE_ROOT"
rm -f "$ARCHIVE"
RELOCATION_PARENT=""
SUCCESS=0
cleanup() {
  [[ -z "$RELOCATION_PARENT" ]] || rm -rf "$RELOCATION_PARENT"
  if [[ "$SUCCESS" -eq 0 ]]; then
    rm -rf "$PACKAGE_ROOT"
    rm -f "$ARCHIVE"
  fi
}
trap cleanup EXIT

mkdir -p \
  "$PACKAGE_ROOT/bin" \
  "$PACKAGE_ROOT/lib" \
  "$PACKAGE_ROOT/libexec" \
  "$PACKAGE_ROOT/plugins" \
  "$PACKAGE_ROOT/qml" \
  "$PACKAGE_ROOT/share/applications" \
  "$PACKAGE_ROOT/share/icons/hicolor/scalable/apps" \
  "$PACKAGE_ROOT/share/licenses/omegamorph" \
  "$PACKAGE_ROOT/share/omegamorph"
cp -a "$BIN" "$PACKAGE_ROOT/libexec/OmegaMorph"
cp -a "$SCRIPT_DIR/omegamorph.sh" "$PACKAGE_ROOT/bin/omegamorph"
cp -a "$SCRIPT_DIR/install-desktop.sh" "$PACKAGE_ROOT/bin/install-desktop.sh"
cp -a "$SCRIPT_DIR/validate-runtime.sh" "$PACKAGE_ROOT/libexec/validate-runtime.sh"
cp -a "$SCRIPT_DIR/qt.conf" "$PACKAGE_ROOT/libexec/qt.conf"
# Render the desktop entry from the template so the declared URL schemes are the
# native application scheme plus the configured product id, and nothing else.
# Every declared scheme is validated above, so only valid URI schemes are emitted.
DESKTOP_MIMETYPE="x-scheme-handler/omegamorph"
if [[ "$PRODUCT_ID_URI_VALID" -eq 1 && "$PRODUCT_ID_SCHEME" != "omegamorph" ]]; then
  DESKTOP_MIMETYPE="$DESKTOP_MIMETYPE;x-scheme-handler/$PRODUCT_ID_SCHEME"
fi
awk -v mime="$DESKTOP_MIMETYPE" '{ gsub(/@OMEGAMORPH_MIMETYPE@/, mime); print }' \
  "$SCRIPT_DIR/omegamorph.desktop.in" > "$PACKAGE_ROOT/share/applications/omegamorph.desktop"
if [[ "$PRODUCT_ID_URI_VALID" -eq 1 && "$PRODUCT_ID_SCHEME" == "secondary" ]] && \
   ! cmp -s "$PACKAGE_ROOT/share/applications/omegamorph.desktop" "$SCRIPT_DIR/omegamorph.desktop"; then
  fail "packaging/linux/omegamorph.desktop is out of sync with omegamorph.desktop.in for the default product id 'secondary'"
fi
# Point the packaged installer's default product-scheme registration at the
# configured product id when it is a valid URI scheme other than the checked-in
# default. For a URI-invalid id the packaged desktop entry declares only the
# native scheme, so the guarded default registration is skipped at run time.
if [[ "$PRODUCT_ID_URI_VALID" -eq 1 && "$PRODUCT_ID_SCHEME" != "secondary" ]]; then
  sed -i "s/x-scheme-handler\/secondary/x-scheme-handler\/$PRODUCT_ID_SCHEME/g" \
    "$PACKAGE_ROOT/bin/install-desktop.sh"
  grep -qF "x-scheme-handler/$PRODUCT_ID_SCHEME" "$PACKAGE_ROOT/bin/install-desktop.sh" || \
    fail "failed to rewrite the product scheme registration in the packaged install-desktop.sh"
fi
cp -a "$SCRIPT_DIR/omegamorph.svg" "$PACKAGE_ROOT/share/icons/hicolor/scalable/apps/omegamorph.svg"
cp -a "$SCRIPT_DIR/package-README.md" "$PACKAGE_ROOT/README.md"
cp -a "$SCRIPT_DIR/licenses/." "$PACKAGE_ROOT/share/licenses/omegamorph/"
if [[ "$LIVEKIT_REQUIRED" -eq 0 ]]; then
  rm -f "$PACKAGE_ROOT/share/licenses/omegamorph/Decart.txt" \
    "$PACKAGE_ROOT/share/licenses/omegamorph/LiveKit.txt" \
    "$PACKAGE_ROOT/share/licenses/omegamorph/nlohmann_json.txt" \
    "$PACKAGE_ROOT/share/licenses/omegamorph/IXWebSocket.txt"
fi
if [[ "$LIBSECRET_LINKED" -eq 0 ]]; then
  rm -f "$PACKAGE_ROOT/share/licenses/omegamorph/Libsecret.txt" \
    "$PACKAGE_ROOT/share/licenses/omegamorph/Libgcrypt.txt" \
    "$PACKAGE_ROOT/share/licenses/omegamorph/Libgpg-error.txt"
fi
chmod 0755 "$PACKAGE_ROOT/bin/omegamorph" "$PACKAGE_ROOT/bin/install-desktop.sh" \
  "$PACKAGE_ROOT/libexec/OmegaMorph" "$PACKAGE_ROOT/libexec/validate-runtime.sh"
ln -s bin/omegamorph "$PACKAGE_ROOT/OmegaMorph"

# Scrub host-specific RUNPATH from the packaged executable. The build-tree binary
# can carry absolute link-time paths (for example the LiveKit SDK directory) and
# empty components; the package layout is fixed (libexec/ and lib/ at the top
# level), so the relocatable runpath is always $ORIGIN/../lib.
PACKAGED_BIN="$PACKAGE_ROOT/libexec/OmegaMorph"
WANT_RPATH='$ORIGIN/../lib'
rpath_awk='/\(RPATH\)|\(RUNPATH\)/ { if (match($0, /\[[^\]]*\]/)) print substr($0, RSTART+1, RLENGTH-2) }'
NEED_SCRUB=0
RPATH_SEEN=0
while IFS= read -r rpath_line; do
  [[ -n "$rpath_line" ]] || continue
  RPATH_SEEN=1
  [[ "$rpath_line" == "$WANT_RPATH" ]] || NEED_SCRUB=1
  # Split on ':' by hand: "read -ra" drops a trailing empty component, and an
  # empty component is exactly the current-directory search that must be scrubbed.
  rpath_components=()
  while [[ "$rpath_line" == *:* ]]; do
    rpath_components+=("${rpath_line%%:*}")
    rpath_line="${rpath_line#*:}"
  done
  rpath_components+=("$rpath_line")
  for component in "${rpath_components[@]}"; do
    if [[ -z "$component" || "$component" == /* ]]; then
      NEED_SCRUB=1
    fi
  done
done < <(readelf -d "$PACKAGED_BIN" 2>/dev/null | awk "$rpath_awk")
[[ "$RPATH_SEEN" -eq 1 ]] || NEED_SCRUB=1
if [[ "$NEED_SCRUB" -eq 1 ]]; then
  command -v patchelf >/dev/null 2>&1 || \
    fail "patchelf is required to scrub the host-specific RUNPATH from $PACKAGED_BIN but was not found in PATH"
  patchelf --set-rpath "$WANT_RPATH" "$PACKAGED_BIN"
fi
RPATH_FIXED=0
while IFS= read -r rpath_line; do
  [[ -n "$rpath_line" ]] || continue
  [[ "$rpath_line" == "$WANT_RPATH" ]] || fail "RUNPATH scrub failed for $PACKAGED_BIN: '$rpath_line'"
  RPATH_FIXED=1
done < <(readelf -d "$PACKAGED_BIN" 2>/dev/null | awk "$rpath_awk")
[[ "$RPATH_FIXED" -eq 1 ]] || fail "packaged executable $PACKAGED_BIN has no RUNPATH after scrubbing"

if [[ -n "${NOTICE_DIR:-}" ]]; then
  [[ -d "$NOTICE_DIR" ]] || fail "NOTICE_DIR is not a directory: $NOTICE_DIR"
  mkdir -p "$PACKAGE_ROOT/share/licenses/omegamorph/additional"
  cp -a "$NOTICE_DIR/." "$PACKAGE_ROOT/share/licenses/omegamorph/additional/"
fi
if [[ -n "${QT_LICENSE_DIR:-}" ]]; then
  [[ -d "$QT_LICENSE_DIR" ]] || fail "QT_LICENSE_DIR is not a directory: $QT_LICENSE_DIR"
  mkdir -p "$PACKAGE_ROOT/share/licenses/qt"
  cp -a "$QT_LICENSE_DIR/." "$PACKAGE_ROOT/share/licenses/qt/"
fi

# Copy the complete standard QML families used directly or by Qt Quick dialogs.
# The application's own QML, fonts, images, and translations are already in its binary resources.
for module in QtCore QtQml QtQuick QtMultimedia; do
  [[ -d "$QT_QML_DIR/$module" ]] || fail "required QML module family is missing: $QT_QML_DIR/$module"
  cp -a "$QT_QML_DIR/$module" "$PACKAGE_ROOT/qml/"
done
if [[ -d "$QT_QML_DIR/Qt/labs/folderlistmodel" ]]; then
  mkdir -p "$PACKAGE_ROOT/qml/Qt/labs"
  cp -a "$QT_QML_DIR/Qt/labs/folderlistmodel" "$PACKAGE_ROOT/qml/Qt/labs/"
fi

for group in platforms imageformats tls multimedia; do
  [[ -d "$QT_PLUGIN_DIR/$group" ]] || fail "required Qt plugin group is missing: $QT_PLUGIN_DIR/$group"
  cp -a "$QT_PLUGIN_DIR/$group" "$PACKAGE_ROOT/plugins/"
done
for group in platforminputcontexts platformthemes iconengines networkinformation scenegraph styles \
  xcbglintegrations egldeviceintegrations wayland-decoration-client \
  wayland-graphics-integration-client wayland-shell-integration; do
  if [[ -d "$QT_PLUGIN_DIR/$group" ]]; then
    cp -a "$QT_PLUGIN_DIR/$group" "$PACKAGE_ROOT/plugins/"
  fi
done
[[ -f "$PACKAGE_ROOT/plugins/platforms/libqoffscreen.so" ]] || fail "Qt offscreen platform plugin is required for package validation"
if ! compgen -G "$PACKAGE_ROOT/plugins/platforms/libqxcb.so" >/dev/null && \
   ! compgen -G "$PACKAGE_ROOT/plugins/platforms/libqwayland*.so" >/dev/null; then
  fail "no interactive Qt platform plugin (xcb or Wayland) was staged"
fi

stage_library() {
  local source="$1"
  local real real_name
  [[ -f "$source" || -L "$source" ]] || return 1
  cp -a "$source" "$PACKAGE_ROOT/lib/"
  real="$(readlink -f "$source")"
  [[ -n "$real" && -f "$real" ]] || fail "broken shared-library symlink: $source"
  real_name="$(basename "$real")"
  if [[ "$real" != "$PACKAGE_ROOT/"* && ! -e "$PACKAGE_ROOT/lib/$real_name" ]]; then
    cp -a "$real" "$PACKAGE_ROOT/lib/"
  fi
}

QT_LIBRARIES=(
  Core Gui Widgets Qml Quick QuickControls2 QuickDialogs2 QuickLayouts
  QuickShapes QuickTemplates2 Multimedia Network WebSockets Concurrent Svg
)
for library in "${QT_LIBRARIES[@]}"; do
  source="$QT_LIBDIR/libQt6${library}.so.6"
  [[ -f "$source" || -L "$source" ]] || fail "required Qt library missing from the selected prefix: $source"
  stage_library "$source"
done

if [[ "$LIBSECRET_LINKED" -eq 1 ]]; then
  # Copy the exact runtime selected by ldd for the input executable. This is
  # dependency provenance, not a probe of the host Secret Service.
  LIBSECRET_SOURCE="$(awk '/libsecret-1[.]so/ && $2 == "=>" { print $3; exit }' <<< "$INITIAL_LDD")"
  [[ "$LIBSECRET_SOURCE" == /* && -f "$LIBSECRET_SOURCE" ]] || \
    fail "libsecret is linked but its runtime source could not be resolved"
  stage_library "$LIBSECRET_SOURCE"
fi

stage_livekit_library() {
  local stem="$1"
  local candidate found=0 sdk_root resolved
  [[ -n "${LIVEKIT_LIBDIR:-}" && -d "$LIVEKIT_LIBDIR" ]] || \
    fail "$stem requires LIVEKIT_LIBDIR or DECART_LIVEKIT_LOCAL_DIR to identify the SDK used for the build"
  sdk_root="$(readlink -f "$LIVEKIT_LIBDIR")"
  for candidate in "$LIVEKIT_LIBDIR/$stem.so" "$LIVEKIT_LIBDIR/$stem.so."*; do
    if [[ -f "$candidate" || -L "$candidate" ]]; then
      resolved="$(readlink -f "$candidate")"
      case "$resolved" in
        "$sdk_root"/*) ;;
        *) fail "$candidate resolves outside the declared LiveKit SDK library directory: $resolved" ;;
      esac
      stage_library "$candidate"
      found=1
    fi
  done
  [[ "$found" -eq 1 ]] || fail "$stem is required for this realtime build; set LIVEKIT_LIBDIR to the directory containing both native LiveKit runtime libraries"
}

if [[ "$LIVEKIT_REQUIRED" -eq 1 ]]; then
  stage_livekit_library liblivekit
  stage_livekit_library liblivekit_ffi
fi

private_library_name() {
  local name="$1"
  case "$name" in
    libQt6*.so*|liblivekit*.so*|libdecart*.so*|libixwebsocket*.so*|\
    libssl.so*|libcrypto.so*|libicu*.so*|libav*.so*|libsw*.so*|\
    libgst*.so*|libgstreamer*.so*|libglib*.so*|libgobject*.so*|\
    libgmodule*.so*|libgio*.so*|libnice*.so*|libsrtp*.so*|liborc*.so*|\
    libsecret-1.so*|libgcrypt.so*|libgpg-error.so*|\
    libstdc++.so*|libgcc_s.so*) return 0 ;;
    *) return 1 ;;
  esac
}

# Follow dependencies of the executable, Qt libraries, QML modules, and plugins.
# A selected set of non-system runtime families is vendored; libc, libm, libdl,
# OpenGL, X11/Wayland, fontconfig, and other desktop base libraries remain host dependencies.
# Each staged object is inspected exactly once (STAGED_SEEN): ldd resolution
# uses the fixed discovery path plus the growing private lib dir, so re-running
# ldd on unchanged objects in later passes cannot produce new results.
declare -A STAGED_SEEN=()
for pass in {1..16}; do
  ADDED=0
  while IFS= read -r -d '' input; do
    [[ -n "${STAGED_SEEN[$input]:-}" ]] && continue
    STAGED_SEEN[$input]=1
    if ! DEPENDENCIES="$(LD_LIBRARY_PATH="$PACKAGE_ROOT/lib:$DISCOVERY_PATH" ldd "$input" 2>&1)"; then
      printf '%s\n' "$DEPENDENCIES" >&2
      fail "ldd failed for staged runtime object: $input"
    fi
    if grep -q 'not found' <<< "$DEPENDENCIES"; then
      grep 'not found' <<< "$DEPENDENCIES" >&2
      fail "unresolved dependency while staging $input"
    fi
    while IFS= read -r dependency; do
      [[ "$dependency" == /* && -e "$dependency" ]] || continue
      [[ "$dependency" == "$PACKAGE_ROOT/"* ]] && continue
      name="$(basename "$dependency")"
      private_library_name "$name" || continue
      real="$(readlink -f "$dependency")"
      real_name="$(basename "$real")"
      if [[ ! -e "$PACKAGE_ROOT/lib/$name" && ! -L "$PACKAGE_ROOT/lib/$name" ]] || \
         [[ "$real" != "$PACKAGE_ROOT/"* && ! -e "$PACKAGE_ROOT/lib/$real_name" ]]; then
        stage_library "$dependency"
        ADDED=$((ADDED + 1))
      fi
    done < <(awk '{ if ($2 == "=>" && $3 ~ /^\//) print $3; else if ($1 ~ /^\//) print $1 }' <<< "$DEPENDENCIES")
  done < <(find "$PACKAGE_ROOT/libexec" "$PACKAGE_ROOT/lib" "$PACKAGE_ROOT/plugins" "$PACKAGE_ROOT/qml" \
    -type f \( -name 'OmegaMorph' -o -name '*.so' -o -name '*.so.*' \) -print0)
  [[ "$ADDED" -ne 0 ]] || break
  [[ "$pass" -lt 16 ]] || fail "dependency staging did not converge after 16 passes"
done

while IFS= read -r -d '' object; do
  relative="${object#"$PACKAGE_ROOT/"}"
  directory="${relative%/*}"
  up=""
  components="$directory"
  while [[ "$components" == */* ]]; do
    up+="/.."
    components="${components%/*}"
  done
  object_rpath="\$ORIGIN$up/../lib"
  patchelf --set-rpath "$object_rpath" "$object"
done < <(find "$PACKAGE_ROOT/libexec" "$PACKAGE_ROOT/lib" "$PACKAGE_ROOT/plugins" "$PACKAGE_ROOT/qml" \
  -type f \( -name 'OmegaMorph' -o -name '*.so' -o -name '*.so.*' \) -print0)

if compgen -G "$PACKAGE_ROOT/lib/libQt6WebEngine*.so*" >/dev/null || [[ -d "$PACKAGE_ROOT/qml/QtWebEngine" ]]; then
  fail "Qt WebEngine must not be included in OmegaMorph packages"
fi
if [[ "$LIVEKIT_REQUIRED" -eq 1 ]]; then
  compgen -G "$PACKAGE_ROOT/lib/liblivekit.so*" >/dev/null || fail "liblivekit was not staged"
  compgen -G "$PACKAGE_ROOT/lib/liblivekit_ffi.so*" >/dev/null || fail "liblivekit_ffi was not staged"
fi

cat > "$PACKAGE_ROOT/share/omegamorph/package-info.conf" <<EOF
OMEGAMORPH_PACKAGE_KIND=linux-tarball
OMEGAMORPH_VERSION=$VERSION
OMEGAMORPH_ARCH=$ARCH
OMEGAMORPH_QT_VERSION=$QT_VERSION
OMEGAMORPH_LIVEKIT_REQUIRED=$LIVEKIT_REQUIRED
OMEGAMORPH_LIBSECRET_REQUIRED=$LIBSECRET_LINKED
OMEGAMORPH_PRODUCT_ID=$PRODUCT_ID_SCHEME
EOF

# Validate both in place and from a differently named path. No archive is emitted
# unless dependency, plugin/QML, and offscreen application initialization checks pass.
"$PACKAGE_ROOT/libexec/validate-runtime.sh" "$PACKAGE_ROOT"
RELOCATION_PARENT="$(mktemp -d "$OUT_PARENT/.omegamorph-relocation.XXXXXX")"
mkdir -p "$RELOCATION_PARENT/relocated copy"
cp -a "$PACKAGE_ROOT" "$RELOCATION_PARENT/relocated copy/$PACKAGE_NAME"
"$RELOCATION_PARENT/relocated copy/$PACKAGE_NAME/libexec/validate-runtime.sh" \
  "$RELOCATION_PARENT/relocated copy/$PACKAGE_NAME"
rm -rf "$RELOCATION_PARENT"
RELOCATION_PARENT=""

tar --sort=name --mtime="@$SOURCE_DATE_EPOCH" --owner=0 --group=0 --numeric-owner \
  -C "$OUT_PARENT" -czf "$ARCHIVE" "$PACKAGE_NAME"
SUCCESS=1
printf 'Package directory: %s\n' "$PACKAGE_ROOT"
printf 'Tarball: %s\n' "$ARCHIVE"
printf 'Runtime: Qt %s; LiveKit required=%s; libsecret linked=%s (service not probed)\n' \
  "$QT_VERSION" "$LIVEKIT_REQUIRED" "$LIBSECRET_LINKED"
if [[ "$PRODUCT_ID_URI_VALID" -eq 1 ]]; then
  printf 'Desktop URL schemes: omegamorph, %s\n' "$PRODUCT_ID_SCHEME"
else
  printf 'Desktop URL schemes: omegamorph (product id %s is not a valid URI scheme)\n' "$PRODUCT_ID"
fi
printf 'Validated dependency resolution and QML startup in place and after relocation.\n'
printf 'This is not a clean-machine, display-server, camera, or live Decart session certification.\n'
