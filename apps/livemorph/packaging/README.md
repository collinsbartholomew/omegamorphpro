# Package LiveMorph for desktop

LiveMorph is a native Qt Quick/C++20 client. Morph control and media use the Decart C++ SDK and LiveKit through `DecartLiveKitSession` and `DecartCppDriver`; GStreamer does not carry the morph stream. Qt WebEngine and Chromium are not application dependencies.

The build still links the shared `GstRtcPeer` static target, and the current Linux/Windows packaging paths require its GStreamer WebRTC runtime even though that target is not the wired morph transport. `MorphRecorder` uses GStreamer directly for MP4 or WebM recording.

## Build prerequisites

- CMake 3.25+ and a C++20 compiler.
- Qt 6.5+ with Core, Gui, Widgets, Qml, Quick, QuickControls2, QuickDialogs2, QuickLayouts, QuickShapes, QuickTemplates2, OpenGL, Multimedia, Network, WebSockets, Concurrent, Svg, and Test. LinguistTools is optional at configure time but is needed to update or check the English translation catalog.
- `pkg-config` and the GStreamer development modules `gstreamer-1.0`, `gstreamer-webrtc-1.0`, `gstreamer-sdp-1.0`, `gstreamer-app-1.0`, and `gstreamer-video-1.0`.
- GStreamer runtime elements for recording: `appsrc`, `videoconvert`, and `filesink`, plus either `x264enc`, `h264parse`, and `mp4mux` for MP4 or `vp8enc` and `webmmux` for the WebM fallback. The deployment scripts also require the WebRTC plugin and its runtime dependencies.
- A LiveKit C++ SDK prefix compatible with Decart C++ SDK v0.3.3. `LIVEMORPH_ENABLE_DECART_SDK` defaults to `ON`, and CMake requires `DECART_LIVEKIT_LOCAL_DIR` to name that prefix. CMake fetches the pinned Decart source with `FetchContent`.
- OpenSSL development files on Linux; CMake requires OpenSSL for the Linux credential store.
- `windeployqt` on Windows or `macdeployqt` on macOS. The Linux staging script uses Bash, `qmake6`/`qmake`, `gcc`, `ldd`, and `pkg-config`.

Configure and build from `apps/livemorph` (the LiveKit path is the **LiveKit SDK prefix**, not a Decart build directory):

```bash
cp .env.example .env
# Set LIVEMORPH_API_URL in .env to the backend HTTP(S) origin.
cmake -S . -B build \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_PREFIX_PATH=/path/to/Qt \
  -DDECART_LIVEKIT_LOCAL_DIR=/path/to/livekit-sdk
cmake --build build --parallel
```

The default SDK-enabled build cannot start morph media without these Decart/LiveKit build dependencies. A build with `LIVEMORPH_ENABLE_DECART_SDK=OFF` reports `decart_sdk_unavailable`; it is not an alternative morph transport.

## Runtime libraries and resources

A packaged SDK-enabled build needs the Qt/QML runtime, both LiveKit runtime libraries (`liblivekit` and `liblivekit_ffi` with the platform's library naming), the linked GStreamer libraries and required plugins, and the application's embedded QML, fonts, images, and English `.ts` catalog. Decart and LiveKit license notices are staged from `packaging/licenses/`. Online translation also needs network access when a selected language has no usable cache; no per-language `.qm` files are staged.

The packaging scripts check loading and QML initialization, not a live Decart session, camera capture, recording, or a clean-machine installation. Those cases require separate target-machine checks.

## Linux

```bash
./packaging/deploy-linux.sh build/bin/LiveMorph
./build/bin/dist/LiveMorph.sh --verify-qml
```

The output is the `build/bin/dist/` directory, launched with `LiveMorph.sh`. The script discovers Qt through `qmake6`/`qmake` and GStreamer through `pkg-config`. `QMAKE`, `QT_LIBDIR`, `QT_PLUGIN_DIR`, `QT_QML_DIR`, `GST_LIBDIR`, and `GST_PLUGIN_DIR` can override discovery.

It stages Qt plugins and QML imports, GStreamer plugins, selected Qt/GStreamer/LiveKit shared-library dependencies, and license notices. It requires both LiveKit shared libraries and the GStreamer WebRTC library/plugin, checks unresolved libraries, runs QML verification, and repeats that check from a relocated copy.

Current limitations:

- This is a directory package, not an AppImage or a distribution-native package.
- Dependency copying uses an allowlist; other transitive libraries remain target-system dependencies. The same-host relocation check does not establish that the directory is self-contained on a different Linux installation.
- `install-desktop.sh` is optional and must be run to install the desktop entry and protocol handlers.
- The separate top-level `deploy-linux.sh` runs CMake install/archive steps and optional `linuxdeploy`; it does not call `packaging/deploy-linux.sh`, so its staging/archive output is not equivalent to the runtime-staged `dist/` directory.

Opt-in CPack packaging is deliberately limited to Linux DEB packages. It declares the Qt version used at build time and derives OpenSSL requirements from the application and bundled LiveKit SONAMEs. The audited build requires Qt 6.12.1 and OpenSSL 4, with OpenSSL 3 also required by the bundled LiveKit SDK. Older distributions need a rebuild against their oldest supported ABI. Other CPack generators fail at configure time rather than emitting incomplete packages; use the platform scripts below for macOS and Windows.

## macOS

```bash
QTDIR=/path/to/Qt/6.x \
DECART_LIVEKIT_LOCAL_DIR=/path/to/livekit-sdk \
  ./packaging/deploy-macos.sh build/bin/LiveMorph.app
```

`macdeployqt` stages Qt and creates a DMG beside the app bundle. The script also copies `liblivekit.dylib`, `liblivekit_ffi.dylib`, and the license notices into the bundle and adds the framework rpath. `MACDEPLOYQT` and `QMAKE` can override tool discovery.

The script does **not** bundle GStreamer. Target Macs must install a compatible GStreamer runtime with the WebRTC, nice, and srtp components required by the current scripts and the recording elements listed above. It does not sign or notarize the app, and its QML/DMG checks do not exercise LiveKit media or recording.

## Windows

Run from `apps/livemorph` in a Qt/GStreamer developer shell:

```powershell
$env:DECART_LIVEKIT_LOCAL_DIR = "C:\path\to\livekit-sdk"
.\packaging\deploy-windows.ps1 -BuildDir build\bin -QtDir C:\Qt\6.x\msvc2022_64 -GstDir C:\gstreamer\1.0\msvc_x86_64
```

`windeployqt` stages Qt and the compiler runtime. The script copies `livekit.dll`, `livekit_ffi.dll`, the GStreamer DLLs/plugins, and license notices. Ship the entire directory containing `LiveMorph.exe`; with `-GstDir`, use the generated `LiveMorph.bat` so the bundled GStreamer plugin paths are set.

Omitting `-GstDir` fails unless `-AllowSystemGStreamer` is explicitly supplied. That option does not create the bundled-GStreamer launcher and requires a compatible full MSVC GStreamer runtime on each target machine. The script runs QML verification but does not create an installer, register protocol handlers, or exercise a live morph session.

## OAuth and payment deep links

The optional Google OAuth backend callback is:

```text
https://your-api.example/api/v1/auth/oauth/google/callback
```

It redirects to `omegarevelation://oauth/callback?ticket=...`. The packaging metadata also supports legacy `livemorph://` callbacks:

- Windows: `deploy-windows.ps1` does not register protocol handlers; register both schemes in the installer or user setup. CPack/NSIS is disabled.
- macOS: `Info.plist` declares both URL schemes.
- Linux: the generated desktop entry declares both `x-scheme-handler` MIME types.

For a manual Linux desktop-entry installation:

```bash
xdg-mime default livemorph.desktop x-scheme-handler/omegarevelation
xdg-mime default livemorph.desktop x-scheme-handler/livemorph
```
