# OpenBSD packaging (best effort, native SDK only)

This directory provides a **host-local, unsigned evaluation-package helper**, not an official OpenBSD port and not a claim that Decart or LiveKit supports OpenBSD. It packages an existing native executable; it does not configure, compile, download an SDK, or substitute a non-realtime transport.

From `apps/omegamorph`, after a separate successful native OpenBSD Release build:

```sh
DECART_LIVEKIT_LOCAL_DIR=/usr/local/opt/livekit-cpp \
QMAKE=/usr/local/bin/qmake6 \
  ./packaging/openbsd/package.sh build-openbsd/bin/OmegaMorph build-openbsd/dist
```

The result is `build-openbsd/dist/omegamorph-1.0.0.tgz` (override `VERSION` when needed). The package uses `/usr/local` as its prefix, is constrained to the packaging architecture, and contains the executable, launcher, private LiveKit runtime libraries, desktop/SVG metadata, notices, and local build-scope documentation.

## Failure policy

The script exits instead of producing a package when any required native input is unavailable:

- the host is not OpenBSD or the executable is not identified as native OpenBSD ELF;
- `DECART_LIVEKIT_LOCAL_DIR` is absent, or its LiveKit header, `liblivekit`, or `liblivekit_ffi` is absent;
- the executable is RTC-disabled/not LiveKit-linked, or any staged runtime object has unresolved linkage;
- native Qt is older than 6.12, or required Qt libraries, QML modules, TLS/image/platform/multimedia plugins are absent;
- isolated offscreen `--verify-qml` initialization fails;
- `pkg_create` rejects the local description or packing list.

A Linux SDK cannot be reused. There is no RTC-disabled packaging mode and no automatic source build or SDK compatibility workaround. `QMAKE`, `QT_LIBDIR`, `QT_PLUGIN_DIR`, and `QT_QML_DIR` can select the native Qt installation. `FULLPKGPATH=local/omegamorph` and `PORTSDIR=/usr/ports` are overridable for a subsequent real ports integration.

## Package scope

`pkg/DESCR`, `pkg/MESSAGE`, and `pkg/PLIST` describe the local artifact. The helper appends the dereferenced private SDK library names and bundled Qt/OpenSSL/ICU/Decart/LiveKit/nlohmann_json/IXWebSocket notices to the packing list, validates linkage against the staged directory rather than the SDK path, and runs QML startup with fresh HOME/XDG state and no inherited library path. SDK symlinks are dereferenced only after their resolved targets are confirmed to remain inside the declared SDK library directory.

The private LiveKit libraries are annotated `@so`, not `@lib`. `@lib` would mark `/usr/local/lib/omegamorph` for `ldconfig(8)` hints and for `WANTLIB`/`LIB_DEPENDS` matching, which is wrong for libraries outside the default loader path (`/usr/lib` plus the `ldconfig` hints) that are resolved by the launcher. Directories are emitted before the files they contain, matching the ports-tree packing-list convention, and every declaration is de-duplicated because `pkg_create` fails on a repeated name. A coverage check refuses to package a staged file that the packing list does not declare.

The installed desktop entry is always generated from the configured product id (`.env`, then `.env.example`, then the documented default) so it declares `x-scheme-handler/omegamorph` plus the product scheme the binary was built for. A product id that cannot be spelled as a URI scheme, for example one containing an underscore, is rejected with an explicit failure instead of being dropped from URL handling while still reaching the server in `X-Frontend-Id`/`X-Client-Product` headers. Registering those handlers with the desktop environment is deliberately not performed.

Runtime validation is OpenBSD-accurate rather than a Linux idiom: `ld.so` reports an unresolvable `DT_NEEDED` as `can't load library 'x'` with a non-zero exit instead of printing `not found`, so both the exit status and that message are checked, and `ldd` output is parsed for the resolved path so `liblivekit`/`liblivekit_ffi` must resolve from the staged private directory rather than a system copy. No `$ORIGIN` RUNPATH is relied on anywhere, because OpenBSD `ld.so` documents no `$ORIGIN` expansion; the launcher supplies `LD_LIBRARY_PATH`. Symlink resolution uses `readlink -f`, which exists since OpenBSD 2.1, so that the helper also runs on OpenBSD 6.x and 7.0; `realpath(1)` is not required because it only appeared in OpenBSD 7.1.

The resulting `.tgz` is intentionally labelled unsigned and dependency-incomplete. Qt and other system dependencies are **not** bundled and are **not** converted into a complete `WANTLIB`/ports dependency contract. `pkg/MESSAGE` repeats these limits at installation. The helper does not sign the package, install it, register a system-wide deep-link handler, or test installation with `pkg_add`.

## Required production integration

Before publishing or claiming OpenBSD support, create and maintain actual native ports for the compatibility-tested Decart/LiveKit SDK stack and OmegaMorph, with reviewed `WANTLIB`, `LIB_DEPENDS`/build/run dependencies, shared-library versions, update signatures, packing lists, and licenses. Add package signing and desktop handler integration as appropriate. Validate on a clean OpenBSD VM for every supported release/architecture, including actual installation, X11/Wayland startup, camera and multimedia devices, payment returns, and a live Decart/LiveKit session.

A successful helper run proves only native-input inspection, staged linkage, and offscreen QML initialization on the packaging host. It does not prove clean-host dependency closure, live media, hardware access, cross-release portability, or upstream SDK support.
