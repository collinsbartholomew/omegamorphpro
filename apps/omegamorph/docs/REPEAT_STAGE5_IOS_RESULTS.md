# Repeat Stage 5 iOS packaging/behavior results

Scope: the shared Apple property list and the dedicated iOS packaging directory.
This lane did not edit Rust/backend source, shared C++ sources, `CMakeLists.txt`,
or perform any Git operation. It did not perform, and does not claim, an iOS
configure/build, compile, package run, signature, installation, launch, device
run, permission prompt, or camera/microphone access on Linux.

## Exact iOS files

Owned/changed shared file:

- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/Info.plist`

New/changed iOS packaging files:

- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/Info.plist.in`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/prepare.py`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/validate.py`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/icons.py`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/profile_entitlements.py`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/package.sh`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/entitlements.plist`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/README.md`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/Assets.xcassets/Contents.json`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/Assets.xcassets/AppIcon.appiconset/Contents.json`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/Assets.xcassets/AppIcon.appiconset/AppIcon-iphone-20@2x.png`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/Assets.xcassets/AppIcon.appiconset/AppIcon-iphone-20@3x.png`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/Assets.xcassets/AppIcon.appiconset/AppIcon-iphone-29@2x.png`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/Assets.xcassets/AppIcon.appiconset/AppIcon-iphone-29@3x.png`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/Assets.xcassets/AppIcon.appiconset/AppIcon-iphone-40@2x.png`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/Assets.xcassets/AppIcon.appiconset/AppIcon-iphone-40@3x.png`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/Assets.xcassets/AppIcon.appiconset/AppIcon-iphone-60@2x.png`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/Assets.xcassets/AppIcon.appiconset/AppIcon-iphone-60@3x.png`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/Assets.xcassets/AppIcon.appiconset/AppIcon-ipad-20.png`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/Assets.xcassets/AppIcon.appiconset/AppIcon-ipad-20@2x.png`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/Assets.xcassets/AppIcon.appiconset/AppIcon-ipad-29.png`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/Assets.xcassets/AppIcon.appiconset/AppIcon-ipad-29@2x.png`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/Assets.xcassets/AppIcon.appiconset/AppIcon-ipad-40.png`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/Assets.xcassets/AppIcon.appiconset/AppIcon-ipad-40@2x.png`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/Assets.xcassets/AppIcon.appiconset/AppIcon-ipad-76.png`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/Assets.xcassets/AppIcon.appiconset/AppIcon-ipad-76@2x.png`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/Assets.xcassets/AppIcon.appiconset/AppIcon-ipad-83.5@2x.png`
- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/packaging/ios/Assets.xcassets/AppIcon.appiconset/AppIcon-ios-marketing-1024.png`

One shared static gate was adjusted only for this iOS asset catalog:

- `/home/omega/@OMEGA/@PROJECTS/@LIVE_MORPH/apps/omegamorph/tests/check_hygiene.py` now allows `packaging/ios/Assets.xcassets/AppIcon.appiconset/*.png` as committed packaging input; `packaging/stray.png` remains rejected.

This lane did not create `tests/ios/fixtures` as a separate directory because the validator owns positive and negative fixtures inside its self-test with temporary directories under `/home/omega/tmp-build`.

## Findings and repairs

Before the audit, `packaging/Info.plist`:

- declared only the `omegamorph` scheme, omitting the configured product id `secondary`;
- described camera capture as "local realtime video transformation", which is not established for the provider-backed session;
- had no explicit App Transport Security block or product/canonical markers;
- had no `CFBundleIconName`, no `LSRequiresIPhoneOS`, no iPad orientation key, and no launch/icon completeness requirements;
- had no dedicated iOS asset catalog, validator, or packaging flow.

Repairs now present in the tree:

- The shared plist is generated from `packaging/ios/Info.plist.in` by `prepare.py` and declares exactly `omegamorph` and the configured `secondary` scheme.
- It carries `OMEGAMORPHConfiguredProductID=secondary` and `OMEGAMORPHCanonicalProductID=""` in the default build.
- Camera and microphone descriptions are substantive and describe capture for the realtime transformation session; no local-only processing is claimed.
- ATS is explicit: `NSAllowsArbitraryLoads=false`, `NSAllowsLocalNetworking=true` only for the loopback `.env` API origin, and no exception domains or insecure web/media blanket flags.
- `LSRequiresIPhoneOS=true`, `CFBundleIconName=AppIcon`, and iPhone plus iPad orientation sets are present.
- The iPhone/iPad/App Store asset catalog is complete, opaque, and PNG-CRC checked.
- URL scheme rendering and validation support a distinct backend canonical slot as a build-time input only.

## Payment returns and product identity

The backend browser return form is `{scheme}://payments/return?reference=<reference>&order_id=<orderId>`; the legacy native return is `{scheme}://payment/<orderId>`. The configured product currently resolves to `secondary`, so the property list declares `omegamorph` and `secondary`.

The validator checks each declared scheme is a legal URL scheme, rejects primary-product aliases (`livemorph`, `lm`, `morph`, `live-morph`), and enforces exact scheme sets. It also performs syntactic checks of both payment-return forms for every declared scheme.

A distinct backend-confirmed canonical scheme (for example a renamed `secondary` slot) is intentionally a rebuild input:

```bash
python3 packaging/ios/prepare.py --canonical-product-id <canonical-slot>
CANONICAL_PRODUCT=<canonical-slot> bash packaging/ios/package.sh ...
```

`prepare.py` prints that regeneration means rebuild/reinstall and that bootstrap cannot add a scheme after installation. It does not claim any OS registration of an installed bundle.

## Focused static checks

Commands and results on this Linux host, one CPU and a 2 GB systemd scope:

- `python3 packaging/ios/prepare.py --root .` and `--check`: PASS, product `secondary`, scheme `secondary`, localNetworking `true`.
- `python3 packaging/ios/validate.py source --root .`: PASS.
- `python3 packaging/ios/icons.py --generate` and `--check`: PASS, 18 icon images match the manifest.
- `python3 packaging/ios/prepare.py --root . --output /home/omega/tmp-build/stage5-ios-canonical.plist --canonical-product-id renamed-slot`: PASS with `omegamorph`, `secondary`, `renamed-slot`; this artifact did not replace the checked-in shared plist.
- `OMEGAMORPH_IOS_SELFTEST_WORK=/home/omega/tmp-build/stage5-ios-selftest python3 packaging/ios/validate.py selftest`: PASS, 11 validation classes. Negative classes cover remote HTTP instead of HTTPS, arbitrary ATS loads, missing microphone usage, primary/foreign product scheme, wrong icon manifest, clean and broken static `.app` fixture, macOS-only native gate, IPA metadata, and IPA path traversal.
- `python3 packaging/ios/validate.py selftest` also emitted explicit metadata-only notices instead of claiming signature, provisioning, Mach-O architecture, or compiled-asset verification.
- `METADATA_ONLY=1 bash packaging/ios/package.sh`: PASS metadata/structure only.
- Native packaging mode (`bash packaging/ios/package.sh`): correctly fails closed on Linux: "host-gated to macOS with Xcode". No IPA was produced.
- `systemd-run --user --scope ... MemoryMax=2G MemorySwapMax=0 CPUQuota=100%`: PASS for `ctest -R '^omegamorph_stage5_platform_integration$'` (`/home/omega/tmp-build/om-livekit`, 0.55 sec). This existing native suite includes Android/iOS metadata, safe-area, mobile capability honesty, accepted backend payment-return forms (`secondary://payments/return?...`), and canonical-scheme `QFileOpenEvent` routing.
- `python3 tests/check_assets.py`: PASS, 150 assets, no unresolved references.
- `python3 tests/check_hygiene.py`: FAIL with 4 remaining violations, all outside iOS files: `packaging/android/AndroidManifest.xml.in`, `tests/check_android_packaging.py` (two literals), and `tests/check_packaging.py`. The 18 iOS icon and 1 iOS plist-template hygiene violations from the first run were repaired by the iOS-specific packaging-image exception and by removing the unnecessary DTD/remote URL from the generated template.
- `python3 tests/check_hygiene.py --selftest`: PASS, 21 violation classes.

## Blockers / unverified behavior

1. The earlier shared-gate failure is resolved: the macOS `${OMEGAMORPH_PRODUCT_ID}` placeholder is an intentional template input, CMake generates expanded bundle metadata, and `tests/check_packaging.py` accepts the template while rejecting unexpanded schemes in packaged output.
2. iOS native build/configure, compile, packaging, provisioning, codesign, architecture, launch, URL delivery, permission prompt, camera/microphone access, background behavior, screen-reader behavior, IPA install, and clean-machine install remain unverified. No macOS host, Xcode, Apple signing identity, provisioning profile, device, or simulator run was available or used.
3. CMake now passes `packaging/ios/Assets.xcassets` into the iOS target with resource placement and AppIcon settings validated by configure regressions. `package.sh` can additionally compile the catalog for an already-built `.app` before validation and signing.
4. `package.sh`'s Apple/Xcode signing path is written for macOS but was not executed on this Linux host; only the Linux host-gate refusal and metadata-only branch were tested.
5. Product identity compiled into the binary is not independently verified by a plist alone. A native bundle/IPA validation with `--cmake-cache` is required; without it the validator prints that the compiled product marker is unverified.

No Rust/backend file, shared C++ source, or shared CMake file was edited. No Git metadata, commit, init, reset, config, or remote operation was performed.

## URI-policy follow-up

A later audit aligned the iOS helpers with the uniform product URI policy in
`tests/check_packaging.py` and `packaging/ios/README.md`:

- Valid URI-safe configured product schemes accompany `omegamorph`
  (`Renamed-Slot` normalizes to `renamed-slot`).
- URI-invalid but CMake-valid product IDs (`bad_slot` and a 64-character
  identifier) no longer fail iOS packaging. They render explicit
  `omegamorph`-only handlers and an empty `OMEGAMORPHProductURIScheme`.
- Canonical IDs use the same policy through
  `OMEGAMORPHCanonicalProductURIScheme` and `OMEGAMORPHURLHandlers`.
- Primary/malformed/foreign IDs and foreign URL handler metadata still fail
  closed. ATS still rejects arbitrary loads.

Follow-up commands:

```bash
python3 packaging/ios/prepare.py --root . --check
python3 packaging/ios/validate.py source --root .
python3 packaging/ios/icons.py --check
OMEGAMORPH_IOS_SELFTEST_WORK=/home/omega/tmp-build/stage5-ios-uri-selftest \
  python3 packaging/ios/validate.py selftest
python3 tests/check_packaging.py --root .
python3 tests/check_packaging.py --selftest
python3 tests/check_android_packaging.py --root . --work-dir /home/omega/tmp-build/stage5-ios-uri-android --selftest
```

Follow-up results: iOS source, icon, selftest (`15/15` classes), shared packaging
gate, shared packaging self-test (`20` classes), and Android packaging checks
(`10` classes) passed. No iOS build, signing, device, URL delivery, permission,
or camera/microphone runtime evidence is claimed.
