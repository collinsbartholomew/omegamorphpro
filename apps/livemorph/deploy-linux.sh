#!/usr/bin/env bash
# deploy-linux.sh — Package LiveMorph for Linux distribution
# Usage: ./deploy-linux.sh [--appimage]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="${SCRIPT_DIR}/build-release"
APPIMAGE="${1:-}"

echo "=== LiveMorph Linux Deploy ==="

# 1. Build and verify the current source
JOBS="${JOBS:-1}"
cmake --preset release -S "${SCRIPT_DIR}"
cmake --build --preset release --parallel "$JOBS"
ctest --test-dir "${BUILD_DIR}" -C Release --output-on-failure
"${BUILD_DIR}/bin/LiveMorph" --verify-qml

# 2. Install to staging
STAGING="${BUILD_DIR}/_staging"
rm -rf "${STAGING}"
cmake --install "${BUILD_DIR}" --prefix "${STAGING}/usr"

# 3. Copy desktop file and icon
mkdir -p "${STAGING}/usr/share/applications"
cp "${SCRIPT_DIR}/packaging/livemorph.desktop" "${STAGING}/usr/share/applications/"

# Icon is installed by CMake (install rule in CMakeLists.txt); this copy is a
# fallback for older build dirs.
ICON_SRC="${SCRIPT_DIR}/resources/assets/livemorph-icon.png"
if [ -f "${ICON_SRC}" ] && [ ! -f "${STAGING}/usr/share/icons/hicolor/256x256/apps/livemorph.png" ]; then
    mkdir -p "${STAGING}/usr/share/icons/hicolor/256x256/apps"
    cp "${ICON_SRC}" "${STAGING}/usr/share/icons/hicolor/256x256/apps/livemorph.png"
fi

echo "→ Staged to ${STAGING}"

# 4. Optional AppImage via linuxdeploy
if [ "${APPIMAGE}" = "--appimage" ]; then
    if ! command -v linuxdeploy &>/dev/null; then
        echo "ERROR: linuxdeploy is required for --appimage" >&2
        exit 1
    fi
    echo "→ Creating AppImage..."
    ( cd "${BUILD_DIR}" && linuxdeploy \
        --appdir "${STAGING}" \
        --desktop-file "${STAGING}/usr/share/applications/livemorph.desktop" \
        --icon-file "${STAGING}/usr/share/icons/hicolor/256x256/apps/livemorph.png" \
        --output appimage )
    if ! find "${BUILD_DIR}" -maxdepth 1 -type f -name '*.AppImage' -print -quit | grep -q .; then
        echo "ERROR: linuxdeploy completed without producing an AppImage" >&2
        exit 1
    fi
    echo "→ AppImage created"
fi

# 5. Create tarball
echo "→ Creating release tarball..."
cd "${BUILD_DIR}"
VERSION="$(grep -m1 'project(LiveMorph VERSION' "${SCRIPT_DIR}/CMakeLists.txt" | sed -E 's/.*VERSION ([0-9.]+).*/\1/')"
tar czf "LiveMorph-${VERSION:-1.8.0}-linux.tar.gz" -C _staging .
echo "→ Tarball: ${BUILD_DIR}/LiveMorph-*-linux.tar.gz"

echo "=== Deploy complete ==="
