# OmegaMorph macOS packaging

**Status: implemented but not verified on macOS.** These files were authored in a Linux workspace. No macOS configure, build, `macdeployqt`, app launch, DMG, signature, notarization, camera, microphone, payment-return, or LiveKit provider run has been performed. Linux static fixture tests do not change this status. A successful future run of these scripts is same-host packaging evidence, not proof of clean-machine or hardware compatibility.

## What this path provides

`package.sh` packages an **already-built** `OmegaMorph.app`; it does not configure or compile OmegaMorph. It:

1. Copies the input bundle to a staging output, leaving the build-tree app untouched.
2. Runs the Qt 6 `macdeployqt` against the application QML source directory.
3. Stages Qt, OpenSSL, and ICU notices. For realtime builds, stages the macOS `liblivekit.dylib` and `liblivekit_ffi.dylib`, rewrites their load commands to relocatable `@rpath` form, and adds Decart, LiveKit, nlohmann_json, and IXWebSocket notices.
4. Signs nested Mach-O code inside-out. Ad-hoc signing is the default because `install_name_tool` invalidates prior signatures; ad-hoc output is local-only and is not Apple distribution signing.
5. Rejects missing or build-host-dependent runtime libraries and Qt paths, invalid bundle metadata or URL schemes, missing Qt/QML runtime pieces, architecture mismatches, unsafe/external symlinks, and invalid signatures.
6. Creates a compressed DMG with an `/Applications` shortcut. By default it runs the app's `--verify-qml` check in the staged app and again from the read-only mounted DMG.
7. Optionally signs with Developer ID and submits the **DMG** to Apple notarization. Missing or incomplete credentials, a non-`Accepted` result, or a failed stapler/Gatekeeper check aborts the package.

Outputs are `OmegaMorph.app`, `OmegaMorph.dmg`, and validation logs beneath `DIST_DIR`. No installer or automatic updater is created. A failed run removes its final DMG (retaining logs and any partial staging app for diagnosis) rather than leaving it labeled as a completed package.

## CMake integration

The top-level CMake configuration already applies `packaging/macos/Info.plist` and bundle identifier `com.omegarevelation.omegamorph` to the macOS desktop target. The generic `packaging/Info.plist` is restricted to iOS and cannot overwrite the macOS setting. Reconfigure and rebuild after changing these properties. The macOS template expands `OMEGAMORPH_PRODUCT_ID` into `OmegaMorphProductIdentifier`; CMake adds its lowercase payment-return URL scheme only when URI-valid. The validator rejects unexpanded or mismatched product metadata, invalid schemes, and missing/empty camera or microphone usage strings, so a default CMake-generated plist is not silently accepted.

macOS Launch Services scheme declarations are static. The bundle declares `omegamorph` plus the lowercase configure-time product scheme when it is URI-valid and not a duplicate. URI-invalid but otherwise valid product identifiers, including identifiers containing `_` or 64-character identifiers, remain recorded in `OmegaMorphProductIdentifier` but intentionally produce exactly `omegamorph` in `CFBundleURLSchemes` and an empty `productUriScheme` in validation reports. The validator requires that exact scheme set and rejects missing, extra, duplicate, or syntactically bogus handlers. This native-only fallback does not make `{product}://` usable for a URI-invalid product; configure a URI-safe product when product-scheme browser returns are required.

A different canonical product id learned only from bootstrap is not dynamically registered with Launch Services in an already-built bundle. The deployment must configure the appropriate URI-safe product identity before building; runtime acceptance alone cannot add the OS handler. Declaring a scheme does not relax the app's strict payment validation for `omegamorph://payment/{orderId}` and `{product}://payments/return?reference=...&order_id=...`; `CFBundleURLTypes` cannot restrict URL hosts, paths, or queries.

An optional convenience target can invoke the script after `OmegaMorph` builds:

```cmake
if(APPLE AND NOT IOS)
    if(OMEGAMORPH_ENABLE_DECART_SDK)
        set(OMEGAMORPH_MACOS_LIVEKIT required)
    else()
        set(OMEGAMORPH_MACOS_LIVEKIT off)
    endif()
    add_custom_target(omegamorph-package-macos
        COMMAND "${CMAKE_COMMAND}" -E env
            "QTDIR=${QT_INSTALL_PREFIX}"
            "LIVEKIT=${OMEGAMORPH_MACOS_LIVEKIT}"
            "DECART_LIVEKIT_LOCAL_DIR=${DECART_LIVEKIT_LOCAL_DIR}"
            "${CMAKE_CURRENT_SOURCE_DIR}/packaging/macos/package.sh"
            "$<TARGET_BUNDLE_DIR:OmegaMorph>"
        DEPENDS OmegaMorph
        USES_TERMINAL
    )
endif()
```

This target is illustrative integration, not a verified target in the current tree. Signing/notarization variables remain in the caller's environment. No `INSTALL_RPATH` CMake change is required by the script: it removes absolute rpaths from the main executable and two LiveKit libraries and adds bundle-relative rpaths before validation. Other absolute rpaths found anywhere in the final bundle are rejected.

## Host and SDK prerequisites

- A macOS host. The scripts deliberately refuse to run on another host because they use Apple binary, image, and signature tools.
- Xcode Command Line Tools with `otool`, `install_name_tool`, `lipo`, `codesign`, `plutil`, `security`, `ditto`, and `hdiutil`. Full current Xcode and an accepted Xcode license are also required for `notarytool`/`stapler`.
- Python 3.9 or newer.
- A dynamically linked macOS Qt 6.12+ kit containing `macdeployqt`, `qmake`/`qmake6`, the Qt modules used by OmegaMorph, the Cocoa platform plugin, and the QML modules. Use the same kit as the app build. Set `QTDIR` to its prefix (for example `$HOME/Qt/6.12.1/macos`), or set `MACDEPLOYQT` explicitly. `QMAKE` can override qmake discovery. A discoverable qmake is mandatory even with an explicit `MACDEPLOYQT`, and both tools must resolve to the same Qt `bin` directory, so packaging cannot silently bypass the same-kit Qt 6.12+ version check.
- For realtime, a **macOS** LiveKit C++ SDK prefix compatible with Decart C++ SDK v0.3.3 (the currently documented compatibility-tested LiveKit version is v1.13.1). Its `lib/` directory must contain both exact dylib names above, and resolved symlinks must stay inside that directory. Linux `.so` files are never accepted. The SDK and every bundled dependency must provide every architecture in the main executable.
- For Developer ID distribution, an unlocked, accessible `Developer ID Application` identity. Notarization additionally requires either a stored notarytool keychain profile or all three App Store Connect API-key values.

A manual macOS Release build, after the plist integration above, can be configured with the normal OmegaMorph source settings (the Linux `build.sh` helper is not a macOS build path):

```bash
cd /path/to/apps/omegamorph
# .env must contain the intended OMEGAMORPH_API_URL before configuring.
cmake -S . -B build-release \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_PREFIX_PATH="$QTDIR" \
  -DDECART_LIVEKIT_LOCAL_DIR=/path/to/macos/livekit-sdk \
  -DCMAKE_OSX_ARCHITECTURES=arm64
cmake --build build-release --parallel
```

Use `x86_64` instead of `arm64` where appropriate. A universal app requires universal Qt, LiveKit, and all other bundled binaries. These commands are instructions for a future macOS integrator, not commands run or verified for this change.

## Standard realtime package

```bash
export QTDIR="$HOME/Qt/6.12.1/macos"
export DECART_LIVEKIT_LOCAL_DIR=/path/to/macos/livekit-sdk
./packaging/macos/package.sh "$PWD/build-release/bin/OmegaMorph.app"
```

The default output is `build-release/bin/macos-dist/`. Override it with `DIST_DIR=/absolute/output/path`. `MACDEPLOYQT_VERBOSE=0|1|2|3` controls Qt deployment logging. The input app must be named `OmegaMorph.app` and contain `Contents/MacOS/OmegaMorph`.

The default `LIVEKIT=required` is intentional. It refuses a missing SDK, missing dylibs/notices, or a binary with no `liblivekit.dylib` reference. For an intentionally no-RTC/no-Decart build, configure with `OMEGAMORPH_ENABLE_RTC=0` and `OMEGAMORPH_ENABLE_DECART_SDK=OFF`, then select:

```bash
LIVEKIT=off QTDIR="$QTDIR" \
  ./packaging/macos/package.sh "$PWD/build-release/bin/OmegaMorph.app"
```

`LIVEKIT=off` also fails if LiveKit references or staged LiveKit libraries are present; it does not silently strip an SDK-enabled build.

### LiveKit dependency policy

`macdeployqt` is responsible for Qt and QML, not for proving that the Decart/LiveKit runtime is complete. The package script stages both LiveKit dylibs in `Contents/Frameworks`, gives them `@rpath/<name>` install names, changes references in the app and those two libraries, and adds:

- `@executable_path/../Frameworks` to the main executable.
- `@loader_path` to each LiveKit dylib.

Every Mach-O file, including QML and Qt plugins, is checked. Non-system dependencies must resolve inside the app through `@rpath`, `@loader_path`, or `@executable_path`. Only `/usr/lib/` and `/System/Library/` absolute dependencies are allowed. Absolute external dependencies, absolute rpaths, unresolved transitive dependencies, and absolute or bare/relative install names are hard failures. Qt 6.12 `macdeployqt` no longer writes a `qt.conf` into the bundle (bundle-aware `QLibraryInfo` resolves `PlugIns`, `Frameworks`, and `Resources/qml` directly), so the bundle layout itself is validated: the Cocoa platform plugin and every required QML module directory must be present. When a `qt.conf` is present anyway (Qt 6.11 or older kits, or a hand-deployed bundle), it must use literal bundle-contained paths rooted at `Contents`, with the `Prefix` entry resolving to `Contents` and the plugin and QML import entries (`Plugins`, `Imports`, `QmlImports`, or the deprecated `Qml2Imports` spelling, compared case-insensitively) selecting the staged `Contents/PlugIns` and `Contents/Resources/qml` directories.

The script does **not** silently copy Homebrew, OpenSSL, or other third-party transitive dependencies and does not declare them target-system prerequisites. If the selected LiveKit SDK needs such libraries, this packaging path fails until an explicit licensed bundling step is added.

## Signing and notarization

### Ad-hoc local output (default)

```bash
SIGN_MODE=adhoc ./packaging/macos/package.sh /path/to/OmegaMorph.app
```

All bundled Mach-O code and the app are ad-hoc signed after load-command edits. The default `entitlements.plist` is intentionally empty: it does not enable sandboxing, `get-task-allow`, JIT, or relaxed library validation. Set `ENTITLEMENTS` only for a reviewed replacement plist. Ad-hoc output must not be represented as Developer ID signed, notarized, or Gatekeeper-approved.

### Developer ID signed, not notarized

```bash
SIGN_MODE=developer-id \
CODESIGN_IDENTITY='Developer ID Application: Example Name (TEAMID)' \
  ./packaging/macos/package.sh /path/to/OmegaMorph.app
```

The identity must be visible through `security find-identity -v -p codesigning`; otherwise the script exits before replacing output artifacts. `CODESIGN_KEYCHAIN=/path/to/login-or-ci.keychain-db` selects a specific keychain for both identity lookup and signing. Unlock/configure that keychain beforehand. The app and nested code use hardened runtime and secure timestamps, and the DMG is signed too. `NOTARIZE` remains `0`, so this output is explicitly not notarized.

### Developer ID signed and notarized DMG

Store credentials interactively first (use an app-specific password when prompted; do not put it in this repository):

```bash
xcrun notarytool store-credentials omegamorph-notary \
  --apple-id developer@example.com --team-id TEAMID
```

Then package:

```bash
SIGN_MODE=developer-id \
CODESIGN_IDENTITY='Developer ID Application: Example Name (TEAMID)' \
NOTARIZE=1 NOTARYTOOL_PROFILE=omegamorph-notary \
  ./packaging/macos/package.sh /path/to/OmegaMorph.app
```

Alternatively, provide `NOTARYTOOL_KEY=/path/to/AuthKey.p8`, `NOTARYTOOL_KEY_ID`, and `NOTARYTOOL_ISSUER`. Mixing profile and API-key methods, supplying only part of either method, or supplying credentials while `NOTARIZE=0` is rejected. `NOTARIZE=1` with ad-hoc signing is also rejected.

Only the final signed DMG is submitted. An `Accepted` response is required before `stapler staple`, `stapler validate`, and a DMG Gatekeeper assessment. The JSON response is saved as `OmegaMorph.notarytool.json`. On rejection, inspect its submission `id` with:

```bash
xcrun notarytool log SUBMISSION_ID --keychain-profile omegamorph-notary
```

The notarized deliverable is the **stapled DMG**. The separately staged `.app` is Developer ID signed but is not claimed to be a separately stapled/notarized zip deliverable.

## Validation and its limits

`validate_bundle.py` checks:

- plist syntax, executable/name/identifier/version fields, nonempty camera and microphone usage text, and exactly `omegamorph` plus a valid configured-product scheme or explicit omegamorph-only metadata for a URI-invalid product;
- the relocatable bundle layout: a relocatable `qt.conf` when one is present, the Cocoa platform plugin, and the required Qt/QML module directories (Qt 6.12 `macdeployqt` writes no `qt.conf` at all);
- all bundled Mach-O architectures against the main executable;
- every direct and transitive non-system dylib/framework reference, including plugin roots;
- relocatable rpaths/install names and containment of symlinks/dependencies;
- LiveKit presence or explicit absence, general and realtime notice policy, and dylib hashes for the JSON report;
- the requested ad-hoc or Developer ID signature;
- when requested, `--verify-qml` with development `DYLD_*`, Qt plugin, and QML import overrides removed from the environment.

`hdiutil imageinfo` and `hdiutil verify` inspect the final DMG. The validator always repeats its static checks against the app in the mounted read-only DMG. Unless `RUN_QML_CHECK=0` is explicitly supplied, it also runs `--verify-qml` there. Skipping only that launch check is recorded as `not-requested`; static inspection is not a substitute for launching the app.

The app's `--verify-qml` mode selects Qt's **offscreen** platform internally. Therefore these checks do not establish native Cocoa rendering, camera or microphone permission/capture, audio, deep-link delivery, payment completion, real Decart/LiveKit connectivity, TURN/CGNAT behavior, or clean-machine installation. The URL schemes in the plist are packaging metadata, not evidence that an end-to-end callback was exercised. Release qualification still needs target macOS versions/architectures, quarantined-download checks, normal UI launch, cold/warm native and product-scheme payment-return tests, hardware/media tests, and real provider testing.

The Linux-compatible static fixture suite checks plist parsing, positive and negative camera/microphone policy, valid/invalid configured-product scheme fixtures and bogus-handler rejection, entitlements, Qt path containment, install-name and LiveKit dependency fixtures, inside-out signing order, symlink containment, shell/Python syntax, non-Darwin refusal guards, and mocked rejection of mismatched/old Qt deployment tools:

```bash
python3 packaging/macos/test_static.py
```

These fixtures neither invoke Apple signing/runtime tools nor establish macOS build, signature, microphone-permission, deep-link, or runtime evidence.

For a standalone static/runtime check of an already signed bundle on macOS:

```bash
python3 packaging/macos/validate_bundle.py /path/to/OmegaMorph.app \
  --livekit required --signature adhoc \
  --qml-check --qml-log /tmp/omegamorph-qml.log \
  --report /tmp/omegamorph-validation.json
```

Use `--livekit off` only for the corresponding no-RTC build, or `--signature developer-id` for the corresponding signed app. Reports contain host details and explicit limitations; they are not cross-machine verification claims.
