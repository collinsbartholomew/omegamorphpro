# OmegaMorph host-local OpenBSD package

Start with `/usr/local/bin/omegamorph`. The launcher selects the private LiveKit library directory under `/usr/local/lib/omegamorph` and otherwise uses the system Qt installation. OpenBSD `ld.so` documents no `$ORIGIN` expansion, so the package relies on that `LD_LIBRARY_PATH` and on no packaged RUNPATH at all; the private libraries are listed in the packing list as shared objects (`@so`) rather than libraries registered through `ldconfig`.

This package does not include Qt. Install the same Qt 6.12+ runtime family and desktop/multimedia dependencies used by the native build. The desktop entry and SVG icon are installed under `/usr/local/share`; desktop-database and per-user handler registration for the `omegamorph` scheme and the configured product id depend on the desktop environment and are not performed by this local package.

This is an unsigned evaluation artifact made on one OpenBSD host. It is not an official port, not a portable binary for other OpenBSD releases or architectures, and not evidence of upstream Decart/LiveKit OpenBSD support. The helper checked native inputs, runtime linkage, and offscreen QML startup only. Live media, camera, display-server, payment-return, and clean-host behavior remain unverified.

A production release needs a real ports integration with complete `WANTLIB`, build/run dependencies, reviewed packing lists, package signing, and clean-host testing. See `README.OpenBSD` and `build-info.conf` under `/usr/local/share/doc/omegamorph/` for the local build scope.
