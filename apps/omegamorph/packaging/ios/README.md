# OmegaMorph iOS packaging and behavior

This directory contains the iOS packaging flow for OmegaMorph. It owns iOS
property-list preparation, the asset catalog, static and native validation
helpers, and the signed-IPA wrapper. It does not build the application, run a
simulator, install a device, or claim runtime behavior on Linux.

## Commands

From `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph`:

```bash
# Render/validate the iOS property list from the shared product configuration.
python3 packaging/ios/prepare.py --root .
python3 packaging/ios/validate.py source --root .

# Regenerate the icon catalog from the Linux SVG and verify every icon.
python3 packaging/ios/icons.py --generate
python3 packaging/ios/icons.py --check

# Run positive and negative packaging validation classes under a controlled work dir.
rm -rf /home/omega/tmp-build/stage5-ios-selftest
mkdir -p /home/omega/tmp-build/stage5-ios-selftest
OMEGAMORPH_IOS_SELFTEST_WORK=/home/omega/tmp-build/stage5-ios-selftest \
  python3 packaging/ios/validate.py selftest

# Linux source-only packaging check. This is metadata/structure evidence only.
METADATA_ONLY=1 bash packaging/ios/package.sh
```

The validator self-test passes `15/15` classes, including valid, uppercase,
63-character, URI-invalid, canonical, malformed, primary, and foreign-handler
policy cases.

A real IPA requires macOS plus Xcode/Apple signing inputs:

```bash
SIGNING_IDENTITY='Apple Distribution: Company (TEAMID)' \
PROVISIONING_PROFILE=/absolute/path/embedded.mobileprovision \
CMAKE_CACHE=/absolute/path/to/ios/build/CMakeCache.txt \
CANONICAL_PRODUCT='<optional-backend-canonical-slot>' \
bash packaging/ios/package.sh /absolute/path/to/OmegaMorph.app
```

`package.sh` compiles the bundled asset catalog, renders the product-scope
property list, validates it, signs the staged app and archive, and verifies the
resulting IPA. It refuses an unsigned or simulator artifact and does not run a
simulator, install a device, notarize, or submit to App Store Connect.

## Product and payment deep links

The app answers to the fixed application scheme and any valid configured product
scheme. The backend return forms are `{productId}://payments/return?reference=<reference>&order_id=<orderId>` and the legacy native return `omegamorph://payment/<orderId>`.

The current `.env` configures `secondary`, so the property list declares exactly
`omegamorph` and `secondary` and records them in `OMEGAMORPHURLHandlers`.

iOS follows the same URI policy as the shared packaging checker:

- `OMEGAMORPH_PRODUCT_ID` must be a 1-64 CMake identifier `[A-Za-z][A-Za-z0-9_-]*`.
- Primary/foreign product identifiers (`livemorph`, `lm`, `morph`, `live-morph`)
  and malformed identifiers are rejected.
- A valid URI-safe product scheme (after lowercasing, matching `[a-z][a-z0-9+.-]{0,62}`)
  is declared beside `omegamorph`.
- A URI-invalid identifier, including underscores, a 64-character id, or other
  non-URI characters, is still valid product configuration. iOS renders explicit
  `omegamorph`-only handlers, sets `OMEGAMORPHProductURIScheme` to an empty
  string, and adds no bogus product handler.

A canonical slot follows the same policy through
`OMEGAMORPHCanonicalProductID`, `OMEGAMORPHCanonicalProductURIScheme`, and
`OMEGAMORPHURLHandlers`. A distinct valid canonical scheme must be declared in a
matching product build:

```bash
python3 packaging/ios/prepare.py --canonical-product-id <canonical-slot>
CANONICAL_PRODUCT=<canonical-slot> bash packaging/ios/package.sh ...
```

Regenerating the property list changes bundle metadata. It does not register a
scheme in an already installed app, and the app cannot install a scheme after
the operating system has launched it. Rebuild and reinstallation are required.

## App Transport Security, permissions, and capabilities

- `NSAllowsArbitraryLoads` is explicitly `false`.
- `NSAllowsLocalNetworking` is `true` only when `OMEGAMORPH_API_URL` is a
  loopback HTTP development origin. It is `false` for HTTPS production configs.
  `NSExceptionDomains` and broader insecure-loading flags are rejected.
- Camera and microphone usage descriptions are user-facing and describe the
  provider transformation session. They do not claim on-device-only morphing.
- The app declares no background mode, no Push, no Associated Domains, no Apple
  Pay, no VoIP, and no other optional iOS capability. No custom capability is
  advertised.
- `packaging/ios/entitlements.plist` is intentionally empty. Signing/provisioning
  supplies application identifier, team, and Keychain entitlements; the validator
  rejects undeclared privileged entitlements, `get-task-allow=true`, unexpected
  background modes, app extensions, and unsupported device capabilities.
- Provisioning profiles are classified honestly: enterprise (in-house) profiles
  set `ProvisionsAllDevices`; App Store distribution profiles carry neither
  `ProvisionsAllDevices` nor `ProvisionedDevices`; ad-hoc/development profiles
  enumerate `ProvisionedDevices` and are recorded as device-limited with the
  exact number of registered devices. Expired or team-less profiles always fail.

## Icons

`Assets.xcassets` contains an opaque, no-alpha iPhone/iPad/iPad Pro/App Store
application icon set. `icons.py --check` verifies manifest identity, referenced
files, unassigned files, PNG CRCs, pixel dimensions, 8-bit RGB color, and the
absence of alpha.

## Native evidence status

`validate.py` reports three distinct levels:

- `source`: property-list/icon metadata and product/API consistency.
- `bundle ... --metadata-only` or `ipa ... --metadata-only`: host-independent
  bundle/IPA structure, property-list contents, payment-return scheme forms,
  Mach-O magic, required signature/profile/asset-catalog inputs, and safe ZIP
  extraction.
- Native mode without `--metadata-only`: macOS-only `plutil`, `codesign`,
  `lipo`, `security`, profile decoding, arm64-only distribution architecture,
  and compiled `Assets.car` checks.

This repository is developed on Linux. No iOS configure, binary build, compile,
signature, archive installation, device launch, URL delivery run, permission
prompt, or camera/microphone access has been verified. A metadata-only pass is
not a native packaging pass.

## Known packaging blockers

1. The CMake target is not edited by this directory. Qt/CMake does not yet wire
   the asset catalog or `packaging/ios` into the iOS build. `package.sh`
   consumes an already built `.app` and compiles the catalog before signing.
2. A distinct canonical payment scheme is a build-time input. It cannot be added
   by bootstrap after install.
3. Native signing/provisioning/Xcode/device results require a macOS host and
   are not evidenced in this repository.
4. OS-level URL delivery still depends on the installed bundle metadata plus
   Qt `QFileOpenEvent` support; cold/warm launch delivery on iOS remains
   unverified by this static lane.
