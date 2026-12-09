# Linux packaging

`package.sh` turns an existing native Linux Release build into a versioned directory and `.tar.gz`; it does not configure or compile OmegaMorph and does not run the project test suite.

From `apps/omegamorph`:

```sh
QMAKE=/path/to/Qt/6.12/bin/qmake \
DECART_LIVEKIT_LOCAL_DIR=/path/to/native/livekit-sdk \
  ./packaging/linux/package.sh build-release/bin/OmegaMorph build-release/dist
```

Output resembles:

```text
build-release/dist/OmegaMorph-1.0.0-linux-x86_64/
build-release/dist/OmegaMorph-1.0.0-linux-x86_64.tar.gz
```

## Inputs and overrides

- Positional arguments are the existing `OmegaMorph` executable and output directory.
- `VERSION` defaults to `1.0.0`; keep it synchronized with the CMake project version.
- `QMAKE` should name the exact Qt 6.12+ installation used for the build. `QT_PREFIX`, `QT_LIBDIR`, `QT_PLUGIN_DIR`, and `QT_QML_DIR` override discovery when necessary. A `qmake` in `QT_PREFIX` or the first semicolon-separated `CMAKE_PREFIX_PATH` entry is also recognized.
- `LIVEKIT_LIBDIR` locates `liblivekit` and `liblivekit_ffi`; otherwise `DECART_LIVEKIT_LOCAL_DIR` selects their SDK `lib`/`lib64` directory. Every resolved SDK library must remain inside that declared directory.
- `REQUIRE_LIVEKIT=auto` derives realtime policy from the linked executable. `1` rejects a non-SDK executable; `0` rejects a LiveKit-linked one. Realtime packages contain both LiveKit runtimes and the Decart, LiveKit, nlohmann_json, and IXWebSocket notices; non-realtime packages omit those notices.
- Desktop-Unix CMake builds discover `libsecret-1` through pkg-config when available. The packager derives linkage from the input ELF, stages the exact libsecret runtime selected by `ldd`, and records `OMEGAMORPH_LIBSECRET_REQUIRED` in the manifest. Libsecret, libgcrypt, and libgpg-error notices are conditional on that linkage. This is compile/link provenance only: packaging does not probe or claim a running Secret Service.
- Qt, OpenSSL, and ICU notices are bundled by default. `NOTICE_DIR` adds reviewed distribution-specific notices, and `QT_LICENSE_DIR` can add further material supplied by the selected Qt distribution.
- `SOURCE_DATE_EPOCH` controls native archive timestamps and defaults to `0` for repeatable tar metadata. CPack TGZ uses `cmake/CPackProjectConfig.cmake` to default an unset epoch to `0` as well; an explicit non-negative integer override is preserved.
- `PRODUCT_ID` (default `secondary`; `OMEGAMORPH_PRODUCT_ID` is also honored) selects the product URL scheme declared in the packaged desktop entry next to the native `omegamorph` scheme. It must satisfy the same 1-64 character identifier rules as the CMake product id and must not name the primary product. When its lowercase form is a valid URI scheme it is declared alongside `omegamorph`; a URI-invalid id (for example one containing an underscore, or longer than 63 characters) gets explicit omegamorph-only metadata and a packaging NOTICE instead of a failure or bogus handlers. `package.sh` renders `share/applications/omegamorph.desktop` from `omegamorph.desktop.in`, records `OMEGAMORPH_PRODUCT_ID` in `share/omegamorph/package-info.conf`, and rewrites the packaged `bin/install-desktop.sh` product-scheme registration when the id differs from the default. The checked-in `omegamorph.desktop` is the static default rendering for `secondary` and must stay byte-identical to the template output for that id, so the file remains directly inspectable. A distinct canonical product id reported by the backend bootstrap still requires a matching product build; it is not declared statically.

Required host tools include Bash, `file`, `ldd`, `find`, `awk`, GNU `tar`, and standard core utilities. Packaging and validation are native-host operations; cross-compiled artifacts and AppImage generation are not claimed.

## Layout and metadata

The extracted directory contains a top-level `OmegaMorph` symlink, `bin/omegamorph`, the real executable in `libexec/` (with its host-specific absolute RUNPATH scrubbed to `$ORIGIN/../lib` via `patchelf` at package time), private `lib/`, `plugins/`, and `qml/` runtime trees, and freedesktop metadata under `share/`. `omegamorph.desktop` declares the native `omegamorph://` payment-return scheme plus the configured product scheme (default `secondary://`); only valid URI schemes are ever emitted. `omegamorph.svg` is an original scalable packaging icon, not an application resource replacement.

`bin/install-desktop.sh` installs a per-user desktop entry with an absolute path to the extracted launcher, installs the icon, and registers every declared `x-scheme-handler/*` scheme with `xdg-mime` when available. It does not install system-wide files.

## Validation and limits

No tarball is emitted unless `validate-runtime.sh` succeeds in place and after relocation to a path containing spaces. It checks:

- required Qt 6 libraries, offscreen and interactive platform plugins, JPEG/WebP image plugins, OpenSSL TLS, multimedia backend, and standard QML modules;
- both LiveKit libraries for SDK-linked builds, and rejects accidental LiveKit content in non-SDK builds;
- the linked libsecret runtime and its conditional notices, without testing Secret Service connectivity;
- unresolved dependencies for every staged executable/shared object using only the packaged private library path plus normal system loader paths;
- absence of Qt WebEngine and absolute symlinks;
- that every packaged ELF object's RPATH/RUNPATH contains only non-empty `$ORIGIN`-relative components (no absolute paths, no empty current-directory components);
- that the desktop entry declares only valid URI schemes and includes both `x-scheme-handler/omegamorph` and the manifest's `OMEGAMORPH_PRODUCT_ID` scheme;
- isolated `--verify-qml` startup with fresh HOME/XDG directories and no inherited Qt, QML, display, or `LD_LIBRARY_PATH` settings.

The selected dependency-copy set is deliberately not presented as a fully self-contained distribution. glibc and desktop/base libraries remain host dependencies; when Qt Multimedia uses GStreamer, its elements/plugins and codecs remain host dependencies too. Same-host relocation is not clean-machine evidence. Validate the oldest supported distribution, actual X11/Wayland sessions, multimedia devices and codecs, payment deep links, and live Decart/LiveKit behavior separately. Review any additional transitive dependency redistribution obligations before publishing an archive.
