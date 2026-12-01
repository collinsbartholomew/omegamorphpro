#!/bin/sh
# Best-effort host-local OpenBSD package creation from a native existing build.
# No SDK, compiler, portability fallback, dependency resolver, or build step is
# provided, and nothing here is executed on any non-OpenBSD host: the script
# refuses to run unless uname reports OpenBSD.
set -eu
umask 022

SCRIPT_DIR=$(CDPATH= cd -P "$(dirname "$0")" && pwd)
APP_ROOT=$(CDPATH= cd -P "$SCRIPT_DIR/../.." && pwd)
BIN_INPUT=${1:-$APP_ROOT/build-openbsd/bin/OmegaMorph}
OUT_INPUT=${2:-$APP_ROOT/build-openbsd/dist}
VERSION=${VERSION:-1.0.0}
FULLPKGPATH=${FULLPKGPATH:-local/omegamorph}
PORTSDIR=${PORTSDIR:-/usr/ports}

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

[ "$(uname -s)" = "OpenBSD" ] || fail "OpenBSD packages must be created on OpenBSD; Linux artifacts and SDKs are not accepted"
# realpath(1) deliberately is NOT required: it first appeared in OpenBSD 7.1.
# canonical_path() below resolves symlinks with readlink -f (OpenBSD 2.1+) so
# this helper still works on OpenBSD 6.x and 7.0.
for tool in arch awk basename chmod comm cp dirname env file find grep ldd mkdir mktemp mv readlink rm sed sort tr uname uniq pkg_create; do
  command -v "$tool" >/dev/null 2>&1 || fail "required OpenBSD packaging tool not found: $tool"
done
case "$VERSION" in
  [0-9]*) ;;
  *) fail "VERSION must start with a digit" ;;
esac
case "$VERSION" in
  *[!0-9A-Za-z._]*) fail "VERSION contains characters outside [0-9A-Za-z._]" ;;
esac
case "$FULLPKGPATH" in
  ""|*[!0-9A-Za-z_./-]*) fail "FULLPKGPATH must be a safe ports-style path" ;;
esac
PKGNAME="omegamorph-$VERSION"
case "$PKGNAME" in
  omegamorph-*[!0-9A-Za-z._-]*|*--*) fail "package name is not a packages-specs(7) stem-version name: $PKGNAME" ;;
esac
case "${PKGNAME#*-}" in
  [0-9]*) ;;
  *) fail "package version must start with a digit: $PKGNAME" ;;
esac

# Configured product id, resolved the same way CMake does (.env, then the
# example file, then the documented default). It becomes the second URL
# handler in the installed desktop entry, so the desktop entry cannot drift
# away from the product the binary was built for.
configured_product_id() {
  if [ -n "${OMEGAMORPH_PRODUCT_ID:-}" ]; then
    printf '%s\n' "$OMEGAMORPH_PRODUCT_ID"
    return 0
  fi
  for env_file in "$APP_ROOT/.env" "$APP_ROOT/.env.example"; do
    [ -f "$env_file" ] || continue
    # Single quotes inside the awk program are produced with sprintf so the
    # shell's own quoting stays unambiguous.
    env_product=$(awk '
      /^[[:space:]]*(export[[:space:]]+)?OMEGAMORPH_PRODUCT_ID[[:space:]]*=/ {
        line = $0
        sub(/^[^=]*=[[:space:]]*/, "", line)
        sub(/[[:space:]]+#.*$/, "", line)
        gsub(/"/, "", line)
        quote = sprintf("%c", 39)
        gsub(quote, "", line)
        print line
        exit
      }' "$env_file")
    if [ -n "$env_product" ]; then
      printf '%s\n' "$env_product"
      return 0
    fi
  done
  printf '%s\n' secondary
}
PRODUCT_ID=$(configured_product_id)
PRODUCT_ID=$(printf '%s' "$PRODUCT_ID" | tr -d '[:space:]' | tr 'ABCDEFGHIJKLMNOPQRSTUVWXYZ' 'abcdefghijklmnopqrstuvwxyz')
PRODUCT_ID_LENGTH=$(printf '%s' "$PRODUCT_ID" | awk '{ print length($0) }')
case "$PRODUCT_ID" in
  [a-z]*) ;;
  *) fail "OMEGAMORPH_PRODUCT_ID='$PRODUCT_ID' cannot be a URI scheme: it must start with a letter" ;;
esac
case "$PRODUCT_ID" in
  *[!a-z0-9+.-]*) fail "OMEGAMORPH_PRODUCT_ID='$PRODUCT_ID' cannot be a URI scheme (only [a-z][a-z0-9+.-]{0,62}); it still reaches the server in identity headers, but its deep links cannot be handled" ;;
esac
[ "$PRODUCT_ID_LENGTH" -le 63 ] || fail "OMEGAMORPH_PRODUCT_ID='$PRODUCT_ID' is longer than a URI scheme may be (63 characters)"
case "$PRODUCT_ID" in
  livemorph|lm|morph|live-morph) fail "OMEGAMORPH_PRODUCT_ID must identify the secondary product slot" ;;
esac
DEEP_LINK_SCHEME='x-scheme-handler/omegamorph;x-scheme-handler/'"$PRODUCT_ID"';'

canonical_path() {
  # OpenBSD >= 2.1: readlink -f canonicalises any path, whether or not it is a
  # symlink. realpath(1) is not used because it only exists on OpenBSD >= 7.1.
  if canonic=$(readlink -f "$1" 2>/dev/null); then
    printf '%s\n' "$canonic"
    return 0
  fi
  canonical_dir=$(CDPATH= cd -P "$(dirname "$1")" 2>/dev/null && pwd) || canonical_dir=
  [ -n "$canonical_dir" ] || return 1
  printf '%s/%s\n' "$canonical_dir" "$(basename "$1")"
}

[ -x "$BIN_INPUT" ] || fail "native OmegaMorph executable not found: $BIN_INPUT (this helper does not build it)"
BIN_DIR=$(CDPATH= cd -P "$(dirname "$BIN_INPUT")" && pwd)
BIN="$BIN_DIR/$(basename "$BIN_INPUT")"
case "$BIN_DIR" in
  /bin|/sbin|/usr/bin|/usr/sbin|/usr/local/bin|/usr/local/sbin)
    fail "provide a build-tree executable, not an installed system binary: $BIN" ;;
esac
APP_FILE=$(file -b "$BIN")
case "$APP_FILE" in
  *ELF*OpenBSD*|*OpenBSD*ELF*) ;;
  *) fail "input is not identified as a native OpenBSD ELF executable: $APP_FILE" ;;
esac

# RTC is the product's morph transport. There is deliberately no non-SDK package
# fallback and no attempt to reuse a Linux LiveKit SDK on OpenBSD.
SDK_PREFIX=${DECART_LIVEKIT_LOCAL_DIR:-}
[ -n "$SDK_PREFIX" ] || fail "unsupported SDK availability: set DECART_LIVEKIT_LOCAL_DIR to a natively built, compatibility-tested OpenBSD LiveKit C++ SDK; no OpenBSD SDK is bundled or downloaded"
case "$SDK_PREFIX" in
  /*) ;;
  *) fail "DECART_LIVEKIT_LOCAL_DIR must be an absolute native SDK prefix" ;;
esac
[ -f "$SDK_PREFIX/include/livekit/livekit.h" ] || fail "native SDK header missing: $SDK_PREFIX/include/livekit/livekit.h"
if [ -d "$SDK_PREFIX/lib" ]; then
  SDK_LIBDIR="$SDK_PREFIX/lib"
elif [ -d "$SDK_PREFIX/lib64" ]; then
  SDK_LIBDIR="$SDK_PREFIX/lib64"
else
  fail "native SDK library directory missing under $SDK_PREFIX/lib or $SDK_PREFIX/lib64"
fi

sdk_library_exists() {
  sdk_stem=$1
  for sdk_candidate in "$SDK_LIBDIR/$sdk_stem.so" "$SDK_LIBDIR/$sdk_stem.so."*; do
    [ -f "$sdk_candidate" ] && return 0
  done
  return 1
}
sdk_library_exists liblivekit || fail "unsupported SDK availability: native liblivekit.so* was not found in $SDK_LIBDIR"
sdk_library_exists liblivekit_ffi || fail "unsupported SDK availability: native liblivekit_ffi.so* was not found in $SDK_LIBDIR"

QMAKE_BIN=${QMAKE:-}
if [ -z "$QMAKE_BIN" ]; then
  QMAKE_BIN=$(command -v qmake6 || command -v qmake-qt6 || command -v qmake || true)
fi
[ -n "$QMAKE_BIN" ] && [ -x "$QMAKE_BIN" ] || fail "set QMAKE to qmake from the native Qt 6.12+ installation used for the build"
QT_VERSION=$("$QMAKE_BIN" -query QT_VERSION)
QT_MAJOR=${QT_VERSION%%.*}
QT_REST=${QT_VERSION#*.}
QT_MINOR=${QT_REST%%.*}
case "$QT_MAJOR" in ""|*[!0-9]*) fail "unrecognized Qt version: $QT_VERSION" ;; esac
case "$QT_MINOR" in ""|*[!0-9]*) fail "unrecognized Qt version: $QT_VERSION" ;; esac
[ "$QT_MAJOR" -eq 6 ] && [ "$QT_MINOR" -ge 12 ] || fail "Qt 6.12+ is required; qmake reports $QT_VERSION"
QT_LIBDIR=${QT_LIBDIR:-$("$QMAKE_BIN" -query QT_INSTALL_LIBS)}
QT_PLUGIN_DIR=${QT_PLUGIN_DIR:-$("$QMAKE_BIN" -query QT_INSTALL_PLUGINS)}
QT_QML_DIR=${QT_QML_DIR:-$("$QMAKE_BIN" -query QT_INSTALL_QML)}
for qt_dir in "$QT_LIBDIR" "$QT_PLUGIN_DIR" "$QT_QML_DIR"; do
  [ -d "$qt_dir" ] || fail "native Qt runtime directory missing: $qt_dir"
done
QT_CORE_FOUND=0
for qt_candidate in "$QT_LIBDIR/"libQt6Core.so*; do
  [ -f "$qt_candidate" ] && QT_CORE_FOUND=1
done
[ "$QT_CORE_FOUND" -eq 1 ] || fail "native Qt 6 Core library missing from $QT_LIBDIR"
for qt_module in QtCore QtQml/Models QtQml/WorkerScript QtQuick/Controls \
  QtQuick/Templates QtQuick/Layouts QtQuick/Window QtQuick/Dialogs QtQuick/Shapes QtMultimedia; do
  [ -f "$QT_QML_DIR/$qt_module/qmldir" ] || fail "required native Qt QML module missing: $qt_module"
done
for qt_plugin in platforms/libqoffscreen.so imageformats/libqjpeg.so \
  imageformats/libqwebp.so tls/libqopensslbackend.so; do
  [ -f "$QT_PLUGIN_DIR/$qt_plugin" ] || fail "required native Qt plugin missing: $qt_plugin"
done
QT_MULTIMEDIA_FOUND=0
for qt_candidate in "$QT_PLUGIN_DIR/multimedia/libffmpegmediaplugin.so" "$QT_PLUGIN_DIR/multimedia/libgstreamermediaplugin.so"; do
  [ -f "$qt_candidate" ] && QT_MULTIMEDIA_FOUND=1
done
[ "$QT_MULTIMEDIA_FOUND" -eq 1 ] || fail "no supported native Qt Multimedia backend was found"
QT_DESKTOP_FOUND=0
for qt_candidate in "$QT_PLUGIN_DIR/platforms/libqxcb.so" "$QT_PLUGIN_DIR/platforms/"libqwayland*.so; do
  [ -f "$qt_candidate" ] && QT_DESKTOP_FOUND=1
done
[ "$QT_DESKTOP_FOUND" -eq 1 ] || fail "no native xcb or Wayland interactive Qt platform plugin was found"

DISCOVERY_PATH="$SDK_LIBDIR"
[ -z "${LD_LIBRARY_PATH:-}" ] || DISCOVERY_PATH="$DISCOVERY_PATH:$LD_LIBRARY_PATH"
if ! INITIAL_LDD=$(env LD_LIBRARY_PATH="$DISCOVERY_PATH" ldd "$BIN" 2>&1); then
  printf '%s\n' "$INITIAL_LDD" >&2
  fail "unable to inspect native executable dependencies; a non-OpenBSD SDK cannot be used"
fi
# An OpenBSD ld.so reports an unresolvable DT_NEEDED as "can't load library 'x'"
# with a non-zero exit instead of printing glibc-style "not found" lines, so both
# patterns are checked and the exit status above remains authoritative.
if grep -qE 'not found|can.t load library' <<EOF
$INITIAL_LDD
EOF
then
  printf '%s\n' "$INITIAL_LDD" >&2
  fail "native executable or SDK has unresolved libraries; refusing to create an incomplete package"
fi
if ! grep -q 'liblivekit\.so' <<EOF
$INITIAL_LDD
EOF
then
  fail "the executable is not linked to LiveKit; an RTC-disabled build is not accepted as an OmegaMorph realtime package"
fi
if ! grep -q 'libQt6Core\.so' <<EOF
$INITIAL_LDD
EOF
then
  fail "the executable is not dynamically linked to the expected native Qt 6 runtime"
fi

mkdir -p "$OUT_INPUT"
OUT_PARENT=$(CDPATH= cd -P "$OUT_INPUT" && pwd)
case "$OUT_PARENT" in
  /|/etc|/usr|/usr/local|/var|/var/db)
    fail "refusing to write a local package directly into a system directory: $OUT_PARENT" ;;
esac
ARCH=$(arch -s)
[ -n "$ARCH" ] || fail "arch -s reported no machine architecture"
ARCHIVE="$OUT_PARENT/$PKGNAME.tgz"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/omegamorph-openbsd.XXXXXX")
cleanup() {
  rm -rf "$WORK"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

STAGE="$WORK/stage"
LOCALBASE="$STAGE/usr/local"
PRIVATE_LIBDIR="$LOCALBASE/lib/omegamorph"
mkdir -p "$LOCALBASE/bin" "$LOCALBASE/libexec/omegamorph" "$PRIVATE_LIBDIR" \
  "$LOCALBASE/share/applications" "$LOCALBASE/share/icons/hicolor/scalable/apps" \
  "$LOCALBASE/share/doc/omegamorph" "$LOCALBASE/share/licenses/omegamorph"
cp -pL "$BIN" "$LOCALBASE/libexec/omegamorph/OmegaMorph"
cp -p "$SCRIPT_DIR/omegamorph.sh" "$LOCALBASE/bin/omegamorph"
# The installed desktop entry always declares the native scheme plus the
# configured product id, so URL handling cannot drift from the build product.
if grep -q '^MimeType=' "$SCRIPT_DIR/omegamorph.desktop"; then
  sed -e 's|^MimeType=.*$|MimeType='"$DEEP_LINK_SCHEME"'|' \
    "$SCRIPT_DIR/omegamorph.desktop" > "$LOCALBASE/share/applications/omegamorph.desktop"
else
  cp -p "$SCRIPT_DIR/omegamorph.desktop" "$LOCALBASE/share/applications/omegamorph.desktop"
  printf 'MimeType=%s\n' "$DEEP_LINK_SCHEME" >> "$LOCALBASE/share/applications/omegamorph.desktop"
fi
chmod 0644 "$LOCALBASE/share/applications/omegamorph.desktop"
cp -p "$SCRIPT_DIR/omegamorph.svg" "$LOCALBASE/share/icons/hicolor/scalable/apps/omegamorph.svg"
cp -p "$SCRIPT_DIR/package-README.md" "$LOCALBASE/share/doc/omegamorph/README.OpenBSD"
cp -pR "$SCRIPT_DIR/licenses/." "$LOCALBASE/share/licenses/omegamorph/"
chmod 0755 "$LOCALBASE/bin/omegamorph" "$LOCALBASE/libexec/omegamorph/OmegaMorph"

# Dereference SDK symlinks so no installed entry can point back to the SDK build host.
# readlink -f (OpenBSD 2.1+) is used instead of realpath(1), which is only
# available on OpenBSD 7.1 and newer.
SDK_LIBDIR_REAL=$(canonical_path "$SDK_LIBDIR")
[ -n "$SDK_LIBDIR_REAL" ] || fail "unable to canonicalise the SDK library directory: $SDK_LIBDIR"
for sdk_stem in liblivekit liblivekit_ffi; do
  for sdk_candidate in "$SDK_LIBDIR/$sdk_stem.so" "$SDK_LIBDIR/$sdk_stem.so."*; do
    [ -f "$sdk_candidate" ] || continue
    SDK_RUNTIME_REAL=$(canonical_path "$sdk_candidate")
    case "$SDK_RUNTIME_REAL" in
      "$SDK_LIBDIR_REAL"/*) ;;
      *) fail "SDK library resolves outside the declared SDK prefix: $sdk_candidate -> $SDK_RUNTIME_REAL" ;;
    esac
    sdk_file=$(file -b "$sdk_candidate")
    case "$sdk_file" in
      *ELF*) ;;
      *) fail "SDK library is not an ELF shared object: $sdk_candidate" ;;
    esac
    cp -pL "$sdk_candidate" "$PRIVATE_LIBDIR/$(basename "$sdk_candidate")"
  done
done

# build-info.conf is written after the linkage and QML checks below, so the
# packaged metadata can never claim a verification that did not happen.

# Packing list: static declarations first, then every package-owned directory,
# then the generated file entries. @so (not @lib) annotates the private shared
# objects: @lib would mark /usr/local/lib/omegamorph for ldconfig(8) hints and
# for WANTLIB/LIB_DEPENDS matching, which is wrong for libraries that live
# outside the default loader path and are resolved through the launcher.
# Duplicate names are fatal in pkg_create, so declarations are de-duplicated.
PLIST="$WORK/PLIST"
awk '!/^@dir / { print }' "$SCRIPT_DIR/pkg/PLIST" > "$PLIST"
(
  cd "$LOCALBASE" || exit 1
  # Declared directories: package-owned ones from the staged tree plus the
  # static @dir entries. Trailing slashes are normalised before de-duplication
  # so a directory declared twice (find output has none, the static packing
  # list has one) is emitted exactly once; pkg_create treats a repeated name
  # in the packing list as fatal.
  {
    find lib/omegamorph libexec/omegamorph share/doc/omegamorph share/licenses/omegamorph \
      -type d -print | sed 's:/*$::'
    awk '/^@dir / { print $2 }' "$SCRIPT_DIR/pkg/PLIST" | sed 's:/*$::'
  } | sort -u | while IFS= read -r packaged_dir; do
    [ -n "$packaged_dir" ] || continue
    printf '@dir %s/\n' "$packaged_dir"
  done
  # Generated files: license notices and the staged private runtime libraries.
  find lib/omegamorph share/licenses/omegamorph -type f -print | sort | while IFS= read -r packaged_file; do
    case "$packaged_file" in
      # Already declared in the static packing list.
      share/licenses/omegamorph/Decart.txt|share/licenses/omegamorph/LiveKit.txt) ;;
      *.so|*.so.*) printf '@so %s\n' "$packaged_file" ;;
      *) printf '@file %s\n' "$packaged_file" ;;
    esac
  done
) >> "$PLIST"

# Fail closed on packing-list mistakes pkg_create would reject: a file declared
# twice is fatal there, and any staged file left unlisted would silently be
# missing from the package.
PLIST_NAMES="$WORK/plist-names"
awk '$1 == "@file" || $1 == "@bin" || $1 == "@so" { print $2 }' "$PLIST" | sort > "$PLIST_NAMES"
DUPLICATE_DECLARED=$(uniq -d "$PLIST_NAMES")
[ -z "$DUPLICATE_DECLARED" ] || fail "packing list declares the same file twice: $DUPLICATE_DECLARED"
UNDECLARED=$(cd "$LOCALBASE" && find lib bin libexec share -type f -print | sort | comm -23 - "$PLIST_NAMES")
[ -z "$UNDECLARED" ] || fail "staged files are missing from the packing list: $UNDECLARED"

# Re-resolve against the staged private libraries, not the SDK path, and perform
# only the application's built-in offscreen QML initialization check.
# OpenBSD ldd does not print glibc-style "=> not found" lines: an unresolvable
# DT_NEEDED makes ld.so report "can't load library 'x'" and exit non-zero, so
# both signals are checked and the non-zero exit remains authoritative.
# grep -E is used because BRE alternation is not specified by POSIX.
find "$LOCALBASE/libexec/omegamorph" "$PRIVATE_LIBDIR" -type f \
  \( -name OmegaMorph -o -name '*.so' -o -name '*.so.*' \) -print |
while IFS= read -r runtime_object; do
  if ! OBJECT_LDD=$(env LD_LIBRARY_PATH="$PRIVATE_LIBDIR" ldd "$runtime_object" 2>&1); then
    printf '%s\n' "$OBJECT_LDD" >&2
    fail "staged OpenBSD runtime object could not be inspected: $runtime_object"
  fi
  if grep -qE 'not found|can.t load library' <<EOF
$OBJECT_LDD
EOF
  then
    printf '%s\n' "$OBJECT_LDD" >&2
    fail "staged OpenBSD runtime object has unresolved dependencies: $runtime_object"
  fi
done

# Fail closed unless the staged executable resolves LiveKit from the staged
# private directory. Without this, a system copy of the same library could
# satisfy the load and the staged private library would never be proven usable.
# OpenBSD ldd prints one line per loaded object ending in the resolved path.
APP_LDD=$(env LD_LIBRARY_PATH="$PRIVATE_LIBDIR" ldd "$LOCALBASE/libexec/omegamorph/OmegaMorph" 2>&1) || \
  fail "staged OpenBSD executable could not be inspected"
for sdk_stem in liblivekit liblivekit_ffi; do
  staged_found=$(printf '%s\n' "$APP_LDD" | awk -v lib="$sdk_stem" -v dir="$PRIVATE_LIBDIR" '
    index($NF, dir "/" lib) == 1 { found = 1 }
    END { print (found ? "yes" : "no") }')
  if [ "$staged_found" != "yes" ]; then
    printf '%s\n' "$APP_LDD" >&2
    fail "$sdk_stem did not resolve from the staged private directory $PRIVATE_LIBDIR; the package would not be self-contained"
  fi
done
if ! printf '%s\n' "$APP_LDD" | grep -q 'libQt6Core\.so'; then
  printf '%s\n' "$APP_LDD" >&2
  fail "the staged executable is not linked to the expected native Qt 6 runtime"
fi
# OpenBSD ld.so has no documented $ORIGIN expansion, so no packaged RUNPATH
# rewrite is attempted: the launcher supplies LD_LIBRARY_PATH instead.
printf 'Staged linkage verified: LiveKit libraries resolved from %s\n' "$PRIVATE_LIBDIR"

CHECK_HOME="$WORK/runtime-check"
mkdir -p "$CHECK_HOME/home" "$CHECK_HOME/config" "$CHECK_HOME/data" \
  "$CHECK_HOME/cache" "$CHECK_HOME/runtime" "$CHECK_HOME/tmp"
chmod 0700 "$CHECK_HOME/runtime"
env -i \
  "PATH=/bin:/usr/bin:/usr/local/bin" \
  "HOME=$CHECK_HOME/home" \
  "XDG_CONFIG_HOME=$CHECK_HOME/config" \
  "XDG_DATA_HOME=$CHECK_HOME/data" \
  "XDG_CACHE_HOME=$CHECK_HOME/cache" \
  "XDG_RUNTIME_DIR=$CHECK_HOME/runtime" \
  "TMPDIR=$CHECK_HOME/tmp" \
  "OMEGAMORPH_PREFIX=$LOCALBASE" \
  "LC_ALL=C" \
  "QT_QPA_PLATFORM=offscreen" \
  "QT_QPA_PLATFORMTHEME=generic" \
  "QT_QUICK_BACKEND=software" \
  "QT_QUICK_CONTROLS_STYLE=Basic" \
  "NO_AT_BRIDGE=1" \
  "$LOCALBASE/bin/omegamorph" --verify-qml

# Only now, after staged linkage resolved from the private directory and the
# offscreen QML check passed, is the build-scope metadata written.
cat > "$LOCALBASE/share/doc/omegamorph/build-info.conf" <<EOF
OMEGAMORPH_PACKAGE_KIND=openbsd-host-local-unsigned
OMEGAMORPH_VERSION=$VERSION
OMEGAMORPH_OPENBSD_VERSION=$(uname -r)
OMEGAMORPH_ARCH=$ARCH
OMEGAMORPH_QT_VERSION=$QT_VERSION
OMEGAMORPH_PRODUCT_ID=$PRODUCT_ID
OMEGAMORPH_LIVEKIT_REQUIRED=1
OMEGAMORPH_DEPENDENCY_METADATA_COMPLETE=0
OMEGAMORPH_PRIVATE_RPATH_MECHANISM=LD_LIBRARY_PATH
OMEGAMORPH_ORIGIN_RPATH_RELIED_ON=0
OMEGAMORPH_STAGED_LIVEKIT_RESOLUTION_VERIFIED=1
EOF

TEMP_PACKAGE="$WORK/$PKGNAME.tgz"
if ! pkg_create \
  -A "$ARCH" \
  -B "$STAGE" \
  -D "COMMENT=OmegaMorph realtime AI video workspace" \
  -D "FULLPKGPATH=$FULLPKGPATH" \
  -D "PORTSDIR=$PORTSDIR" \
  -d "$SCRIPT_DIR/pkg/DESCR" \
  -M "$SCRIPT_DIR/pkg/MESSAGE" \
  -f "$PLIST" \
  -p /usr/local \
  "$TEMP_PACKAGE"; then
  fail "pkg_create rejected the host-local staging data; complete a real ports dependency/packing-list integration before release"
fi
[ -f "$TEMP_PACKAGE" ] || fail "pkg_create did not produce $TEMP_PACKAGE"
mv -f "$TEMP_PACKAGE" "$ARCHIVE"
printf 'Unsigned host-local evaluation package: %s\n' "$ARCHIVE"
printf 'Native host: OpenBSD %s/%s; Qt %s; LiveKit private libraries staged.\n' "$(uname -r)" "$ARCH" "$QT_VERSION"
printf 'Product id: %s (declared with the native omegamorph scheme).\n' "$PRODUCT_ID"
printf 'Validated staged linkage and offscreen QML startup on this host only.\n'
printf 'Private libraries resolve through the launcher LD_LIBRARY_PATH; no $ORIGIN RUNPATH is relied on.\n'
printf 'Not an official port, not signed, not dependency-complete, and not an OpenBSD SDK support claim.\n'
