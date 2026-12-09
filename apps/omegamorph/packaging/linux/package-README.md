# OmegaMorph Linux tarball

Run OmegaMorph from this extracted directory:

```sh
./OmegaMorph
# equivalent:
./bin/omegamorph
```

The package is relocatable. Do not move `libexec/OmegaMorph` out of the layout or copy only the top-level symlink. The launcher selects the packaged Qt libraries, plugins, and QML imports before starting the application.

Optional per-user desktop integration (application menu, SVG icon, and the `omegamorph://` plus configured-product `://` payment-return handlers, `secondary://` by default):

```sh
./bin/install-desktop.sh
```

The installer writes beneath `${XDG_DATA_HOME:-$HOME/.local/share}` and points the desktop entry at the package's current absolute path. Keep the package there, or rerun the installer after moving it.

Re-run local runtime checks with:

```sh
./libexec/validate-runtime.sh
```

## Runtime scope

The tarball vendors the application's Qt 6 libraries, standard QML modules, Qt plugins, selected multimedia/transport dependencies, LiveKit libraries when the source executable is LiveKit-linked, and the libsecret runtime when the source executable is libsecret-linked. Qt, OpenSSL, and ICU notices are in `share/licenses/omegamorph/`; realtime packages also include Decart, LiveKit, nlohmann_json, and IXWebSocket notices; libsecret-linked packages also include the libsecret, libgcrypt, and libgpg-error notices.

The host must still provide a compatible Linux/glibc userspace and desktop base libraries, including the graphics/display stack, fontconfig, X11 or Wayland, and other dependencies outside the packager's explicit vendoring set. If Qt Multimedia selects its GStreamer backend, the GStreamer element/plugin registry and codecs also remain host dependencies; this tarball does not claim codec or element closure. Package on the oldest supported Linux baseline; a newer build host's glibc is not made portable by this archive. `NOTICE_DIR` and `QT_LICENSE_DIR` can add further distribution-specific notices at package time. Review any remaining license and source-offer obligations before redistribution.

Validation checks shared-library resolution on the packaging host, required Qt/QML/LiveKit files, conditional libsecret packaging, and `--verify-qml` in an isolated offscreen environment, both in place and after relocation. It does **not** prove clean-machine dependency closure, X11/Wayland interaction, camera capture, payment returns, a live Decart/LiveKit media session, or Secret Service availability. Test those on each target baseline before release.
