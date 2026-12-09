# Android package metadata (static/configure-time support)

This directory is the Qt `QT_ANDROID_PACKAGE_SOURCE_DIR` overlay. It contains a
manifest template and the concrete manifest generated for the current
`.env`. No APK/AAB build, signing, installation, emulator, or physical-device
verification has been performed.

## Configure-time integration and standalone use

The top-level Android branch includes `ConfigureManifest.cmake` and generates
the manifest into the build tree's `android-package` overlay before assigning
`QT_ANDROID_PACKAGE_SOURCE_DIR`. Product changes therefore require a fresh
CMake configure, not runtime scheme registration. The registered
`omegamorph_android_packaging_static` CTest covers the generator and fixtures.

For standalone regeneration of the concrete source metadata used by static
packaging checks, run from `apps/omegamorph`:

```sh
cmake -P packaging/android/ConfigureManifest.cmake
```

The script reads `OMEGAMORPH_PRODUCT_ID` from `.env` (default `secondary`),
validates the 1-64 character product ID independently of URI eligibility, and
writes `packaging/android/AndroidManifest.xml` from `AndroidManifest.xml.in`.
When eligible, the normalized lowercase product URI scheme is also declared. A
caller that already resolved the application configuration may instead pass
`-DOMEGAMORPH_PRODUCT_ID=<id>`. Use
`-DOMEGAMORPH_ANDROID_MANIFEST=/absolute/output/AndroidManifest.xml` for an
isolated output and `-DOMEGAMORPH_ENV_FILE=/absolute/file.env` for another
configuration. The output and template paths must be absolute.

The generated manifest declares the application payment forms:

- `omegamorph://payment/{orderId}` (legacy);
- `omegamorph://payments/return?reference=...&order_id=...`.

A valid normalized product scheme adds
`{configured-product}://payments/return?reference=...&order_id=...`. Product
schemes are at most 63 characters and match `[a-z][a-z0-9+.-]*`; underscores are
not URI-scheme characters even though they are valid product-ID characters.

If the configured product is `omegamorph`, the duplicate product filter is
omitted. If an otherwise valid product ID has no valid URI scheme (for example
`not_valid` or a 64-character identifier), generation succeeds with only the
`omegamorph` handlers. It never writes an empty or syntactically invalid
handler. Three application metadata entries make this intentional:

- `org.omegamorph.app.configured_product_id` preserves the raw product ID;
- `org.omegamorph.app.product_uri_scheme` is the normalized scheme or empty;
- `org.omegamorph.app.product_uri_policy` records
  `omegamorph-and-product`, `omegamorph-only-product-is-omegamorph`, or
  `omegamorph-only-product-uri-invalid`.

Malformed product IDs (including a leading digit, illegal punctuation, an empty
value, or more than 64 characters) still fail generation. Reserved primary IDs
(`livemorph`, `lm`, `morph`, and `live-morph`, case-insensitively) also fail.
The product scheme is deliberately not accepted for the legacy
`payment/{orderId}` form, matching the native parser. Query validation remains
in C++; Android intent filters do not validate query parameters.

**Android schemes are fixed in the installed manifest.** Bootstrap discovery,
`QDesktopServices::setUrlHandler`, and `setDeepLinkSchemes` cannot add an OS URL
handler to an installed APK/AAB. If the backend's canonical product ID differs
from the configured ID and has a valid URI scheme, configure and package a
matching product build with that canonical ID. A URI-incompatible product stays
omegamorph-only by design and cannot acquire a product handler at runtime.
Arbitrary runtime scheme registration is neither implemented nor claimed.

The manifest declaration is static OS-registration metadata, not proof of
cold/warm intent delivery. Native Android VIEW/`onNewIntent` forwarding and
physical-device behavior remain unverified.

## SDK, ABI, permissions, and local resources

- Package `org.omegamorph.app`, version code `1`, version name `1.0.0`.
- `minSdkVersion=28`, `targetSdkVersion=37`: Qt 6.12 supports Android API 28–37.
- Qt 6.12 supports `arm64-v8a`, `armeabi-v7a`, `x86`, and `x86_64`. Select the
  ABI through the Qt for Android kit and `QT_ANDROID_ABIS` (or
  `QT_ANDROID_BUILD_ALL_ABIS`), not in this manifest. Qt requires
  `ANDROID_STL=c++_shared`. The configure script validates optional
  `ANDROID_ABI`, `QT_ANDROID_ABIS`, `ANDROID_PLATFORM`,
  `ANDROID_NATIVE_API_LEVEL`, and `ANDROID_STL` values supplied to it.
- CAMERA, RECORD_AUDIO, and INTERNET are declared. Legacy camera, camera-any,
  autofocus, and microphone hardware all remain optional so installation is not
  restricted to devices with that hardware. The explicit legacy camera entry is
  necessary because CAMERA otherwise implies a required feature in `aapt2`
  badging. Qt permission requests are still required at runtime.
- `usesCleartextTraffic=false`. The shared C++ loopback exception does not
  override Android's cleartext policy. Do not assume the current loopback
  development origin works on Android; use the production HTTPS origin or a
  separately configured and target-tested debug network policy.
- The Qt permission/feature merge markers and Qt application metadata are kept so
  `androiddeployqt` can add module requirements.
- The activity is the packaged subclass `org.omegamorph.app.OmegaMorphActivity`
  (`packaging/android/src/org/omegamorph/app/OmegaMorphActivity.java`). It
  extends `org.qtproject.qt.android.bindings.QtActivity`, so the Qt
  application/activity binding is unchanged, and it forwards warm singleTop
  VIEW intents to the JNI receiver
  `Java_org_omegamorph_app_OmegaMorphActivity_nativeUrlReceived` in
  `src/core/PlatformServices.cpp`. Cold VIEW intents are read directly from the
  launching intent by the native code. Forwarding code is not evidence of
  delivery: cold/warm deep-link behavior on a device remains unverified, and
  the native capability profile still advertises `deep_links` on desktop only.
- `android:icon="@mipmap/ic_launcher"` is declared with opaque 8-bit RGB
  launcher icons in `res/mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher.png`
  (48/72/96/144/192 px), generated from `packaging/linux/omegamorph.svg` with
  the same treatment as the iOS icon catalog.
- Application media, fonts, presets, icons, and QML are compiled through
  `resources/resources.qrc` and `qt_add_qml_module`; they are local Qt resources,
  not remote downloads and not a second Android `assets/` copy.
  `extractNativeLibs=true` is retained for Qt shared-library/resource loading.

For a real package, use a Qt 6.12 for Android kit, its supported NDK/JDK/Gradle
stack, and an installed Android 37 platform, then run the manifest generator
before CMake and build Qt's `apk` or `aab` target. A host Qt installation and
Android SDK/NDK without the matching Qt for Android kit are insufficient.

## Package-source overlay contents

`QT_ANDROID_PACKAGE_SOURCE_DIR` points at the build tree's `android-package`
overlay. The overlay ends up containing:

- `AndroidManifest.xml`, generated from `AndroidManifest.xml.in` by
  `ConfigureManifest.cmake`;
- `src/org/omegamorph/app/OmegaMorphActivity.java`, copied by the top-level
  Android branch in `CMakeLists.txt`, which also tracks `packaging/android/src`
  via `CMAKE_CONFIGURE_DEPENDS`;
- `res/mipmap-*/ic_launcher.png`, mirrored from this directory by
  `ConfigureManifest.cmake` at configure time.

androiddeployqt compiles the overlay Java sources under `src/` and bundles
`res/` alongside the manifest. Editing the Java subclass or icon resources
requires a CMake reconfigure before repackaging.
