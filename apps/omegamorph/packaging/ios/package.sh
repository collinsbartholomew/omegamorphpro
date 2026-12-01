#!/usr/bin/env bash
# Package an already-built OmegaMorph iOS .app into a signed .ipa.
#
# This script does not build the application, run a simulator, install a device,
# register a URL scheme in an installed app, or claim an offline product match.
# It compiles the bundled asset catalog, renders the product-scope URL metadata,
# validates the result, and fails closed when Apple signing inputs are missing.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_SOURCE_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
VALIDATOR="$SCRIPT_DIR/validate.py"

usage() {
  cat <<'EOF'
Usage: package.sh [/absolute/path/to/OmegaMorph.app]

Required for a signed IPA:
  SIGNING_IDENTITY='Apple Distribution: Company (TEAMID)'
  PROVISIONING_PROFILE=/path/to/embedded.mobileprovision
  CMAKE_CACHE=/path/to/build/CMakeCache.txt

Common overrides:
  DIST_DIR=/path/to/output        ENV_FILE=/path/to/.env
  CANONICAL_PRODUCT=canonical-slot
  MINIMUM_OS=16.0                 METADATA_ONLY=0|1

The default app is ../../build/bin/OmegaMorph.app. METADATA_ONLY=1 performs
source/static validation on this host and produces no IPA; it is never a native
iOS packaging, signing, installation, or runtime result.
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

METADATA_ONLY="${METADATA_ONLY:-0}"
SIGNING_IDENTITY="${SIGNING_IDENTITY:-}"
PROVISIONING_PROFILE="${PROVISIONING_PROFILE:-}"
CMAKE_CACHE="${CMAKE_CACHE:-}"
CANONICAL_PRODUCT="${CANONICAL_PRODUCT:-}"
ENV_FILE="${ENV_FILE:-$APP_SOURCE_DIR/.env}"
MINIMUM_OS="${MINIMUM_OS:-16.0}"
case "$METADATA_ONLY" in
  0|1) ;;
  *) echo "error: METADATA_ONLY must be 0 or 1" >&2; exit 2 ;;
esac
if ! [[ "$MINIMUM_OS" =~ ^[0-9]+\.[0-9]+$ ]]; then
  echo "error: MINIMUM_OS must be a dotted iOS version such as 16.0" >&2
  exit 2
fi

if [[ "$METADATA_ONLY" == "0" && "$(uname -s)" != "Darwin" ]]; then
  echo "error: OmegaMorph iOS packaging is host-gated to macOS with Xcode; this host is $(uname -s)" >&2
  exit 1
fi

for required_file in "$ENV_FILE" "$SCRIPT_DIR/Info.plist.in" "$SCRIPT_DIR/entitlements.plist" "$SCRIPT_DIR/Assets.xcassets"; do
  [[ -e "$required_file" ]] || {
    echo "error: required file not found: $required_file" >&2
    exit 1
  }
done

python3 "$SCRIPT_DIR/prepare.py" --root "$APP_SOURCE_DIR" --env-file "$ENV_FILE" --canonical-product-id "$CANONICAL_PRODUCT"
python3 "$VALIDATOR" source --root "$APP_SOURCE_DIR" --env-file "$ENV_FILE" --canonical-product-id "$CANONICAL_PRODUCT"
python3 "$SCRIPT_DIR/icons.py" --assets "$SCRIPT_DIR/Assets.xcassets" --check

INPUT_APP="$(cd "$(dirname "${1:-$APP_SOURCE_DIR/build/bin/OmegaMorph.app}")" && pwd)/$(basename "${1:-$APP_SOURCE_DIR/build/bin/OmegaMorph.app}")"
if [[ "$METADATA_ONLY" == "1" ]]; then
  echo "PASS (metadata/structure only): no iOS .app, IPA, signing, installation, or runtime evidence is produced on this host"
  exit 0
fi

[[ "$INPUT_APP" == *.app && -d "$INPUT_APP" ]] || {
  echo "error: build OmegaMorph.app first; input bundle not found: $INPUT_APP" >&2
  exit 1
}
[[ -n "$SIGNING_IDENTITY" ]] || {
  echo "error: SIGNING_IDENTITY is required; refusing an unsigned iOS package" >&2
  exit 1
}
[[ -n "$PROVISIONING_PROFILE" && -f "$PROVISIONING_PROFILE" ]] || {
  echo "error: PROVISIONING_PROFILE is required and must be a .mobileprovision file" >&2
  exit 1
}
[[ -n "$CMAKE_CACHE" && -f "$CMAKE_CACHE" ]] || {
  echo "error: CMAKE_CACHE is required so the IPA is tied to an iOS CMake build configuration" >&2
  exit 1
}
for tool in python3 xcrun codesign security plutil ditto find sort; do
  command -v "$tool" >/dev/null || {
    echo "error: required macOS tool not found: $tool" >&2
    exit 1
  }
done

DIST_DIR="${DIST_DIR:-$(dirname "$INPUT_APP")/ios-dist}"
mkdir -p "$DIST_DIR"
DIST_DIR="$(cd "$DIST_DIR" && pwd)"
STAGED_APP="$DIST_DIR/OmegaMorph.app"
IPA="$DIST_DIR/OmegaMorph.ipa"
RENDERED_PLIST="$DIST_DIR/Info.product.plist"
SIGN_ENTITLEMENTS="$DIST_DIR/Info.signing-entitlements.plist"
PAYLOAD="$DIST_DIR/Payload"
CLEANUP_SUCCEEDED=0
cleanup() {
  if [[ "$CLEANUP_SUCCEEDED" != "1" ]]; then
    rm -rf -- "$PAYLOAD" "$STAGED_APP" "$RENDERED_PLIST" "$SIGN_ENTITLEMENTS"
  fi
}
trap cleanup EXIT INT TERM

INPUT_REAL="$(cd "$INPUT_APP" && pwd)"
STAGED_REAL="$DIST_DIR/OmegaMorph.app"
if [[ "$STAGED_REAL" == "$INPUT_REAL" || "$STAGED_REAL" == "$INPUT_REAL"/* ]]; then
  echo "error: DIST_DIR must be outside the input app" >&2
  exit 1
fi

python3 "$SCRIPT_DIR/prepare.py" \
  --root "$APP_SOURCE_DIR" \
  --env-file "$ENV_FILE" \
  --output "$RENDERED_PLIST" \
  --canonical-product-id "$CANONICAL_PRODUCT"
# The source template keeps Xcode's executable variable; a real bundle must not.
python3 - "$RENDERED_PLIST" <<'PY'
import sys
from pathlib import Path
path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
path.write_text(text.replace("$(EXECUTABLE_NAME)", "OmegaMorph"), encoding="utf-8")
PY

rm -rf -- "$STAGED_APP" "$PAYLOAD"
mkdir -p "$PAYLOAD"
ditto "$INPUT_APP" "$STAGED_APP"
cp -- "$RENDERED_PLIST" "$STAGED_APP/Info.plist"
python3 "$SCRIPT_DIR/profile_entitlements.py" --profile "$PROVISIONING_PROFILE" --output "$SIGN_ENTITLEMENTS"
cp -- "$PROVISIONING_PROFILE" "$STAGED_APP/embedded.mobileprovision"

xcrun actool "$SCRIPT_DIR/Assets.xcassets" \
  --compile "$STAGED_APP" \
  --platform iphoneos \
  --minimum-deployment-target "$MINIMUM_OS" \
  --target-device iphone \
  --target-device ipad \
  --app-icon AppIcon \
  --output-partial-info-plist "$RENDERED_PLIST.actool"
plutil -merge "$RENDERED_PLIST.actool" "$STAGED_APP/Info.plist"
plutil -lint "$STAGED_APP/Info.plist"

python3 "$VALIDATOR" bundle "$STAGED_APP" \
  --env-file "$ENV_FILE" \
  --canonical-product-id "$CANONICAL_PRODUCT" \
  --metadata-only \
  --cmake-cache "$CMAKE_CACHE"

if ! security find-identity -v -p codesigning | grep -F -- "$SIGNING_IDENTITY" >/dev/null; then
  echo "error: SIGNING_IDENTITY is not present in an accessible codesigning keychain" >&2
  exit 1
fi

while IFS= read -r -d '' signed_binary; do
  codesign --force --sign "$SIGNING_IDENTITY" "$signed_binary"
done < <(find "$STAGED_APP" \( -type d -name '*.framework' -o -type f -name '*.dylib' \) -print0 | sort -zr)

codesign --force \
  --sign "$SIGNING_IDENTITY" \
  --entitlements "$SIGN_ENTITLEMENTS" \
  "$STAGED_APP"
codesign --verify --strict --verbose=4 "$STAGED_APP"

ditto "$STAGED_APP" "$PAYLOAD/OmegaMorph.app"
xcrun ditto -c -k --sequesterRsrc --keepParent "$PAYLOAD/OmegaMorph.app" "$IPA"
[[ -f "$IPA" ]] || {
  echo "error: iPhone package was not created" >&2
  exit 1
}

VALIDATION_ARGS=(
  ipa "$IPA"
  --env-file "$ENV_FILE"
  --cmake-cache "$CMAKE_CACHE"
  --work-dir "$DIST_DIR"
)
if [[ -n "$CANONICAL_PRODUCT" ]]; then
  VALIDATION_ARGS+=(--canonical-product-id "$CANONICAL_PRODUCT")
fi
python3 "$VALIDATOR" "${VALIDATION_ARGS[@]}"

python3 - "$IPA" "$DIST_DIR" <<'PY'
import hashlib
import sys
from pathlib import Path
archive = Path(sys.argv[1])
dist = Path(sys.argv[2])
digest = hashlib.sha256()
with archive.open("rb") as stream:
    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
        digest.update(chunk)
(dist / "OmegaMorph.ipa.sha256").write_text(
    f"{digest.hexdigest()}  {archive.name}\n", encoding="utf-8"
)
PY

CLEANUP_SUCCEEDED=1
echo "PASS: signed iPhone package and Apple validation inputs: $IPA"
echo "Native iOS run/device install and post-install OS URL delivery remain unverified"
exit 0