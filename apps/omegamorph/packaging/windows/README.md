# Windows packaging

This directory provides a native Windows x64 ZIP packager for OmegaMorph. No Windows build, package run, signing step, or device verification has been performed in the current Linux-only environment.

## Prerequisites

- A native Release `OmegaMorph.exe` built with the same Qt 6.12+ installation supplied below.
- `windeployqt.exe` in `<QtDir>\bin`.
- For realtime builds, a native Windows Decart/LiveKit SDK containing both `livekit.dll` and `livekit_ffi.dll` under `bin`, `lib`, or the SDK root.
- PowerShell 5.1 or newer on Windows.

Run from PowerShell:

```powershell
.\packaging\windows\package.ps1 `
  -Executable C:\path\to\OmegaMorph.exe `
  -QtDir C:\Qt\6.12.1\msvc2022_64 `
  -LiveKitDir C:\path\to\livekit-sdk `
  -Destination C:\path\to\dist
```

The script stages the executable plus `Register-OmegaMorph.ps1` and `Unregister-OmegaMorph.ps1`, deploys Qt/QML runtime files beside it (`--qmldir` targets the app-root `qml/` tree), and copies general Qt/OpenSSL/ICU notices. Realtime builds also copy both LiveKit libraries and the Decart/LiveKit/nlohmann_json/IXWebSocket notices; resolved SDK files must remain within the declared SDK prefix. Browser-runtime content is rejected, and the package is validated in place and after relocation to a path containing spaces. The ZIP is created only after validation succeeds.

The validator's dependency declarations mirror the linked Qt component set from the top-level CMake configuration (`OMEGAMORPH_QT_COMPONENTS`, the same set the Linux runtime validator requires): all 15 deployed module DLLs (`Qt6Core`, `Qt6Gui`, `Qt6Widgets`, `Qt6Qml`, `Qt6Quick`, `Qt6QuickControls2`, `Qt6QuickDialogs2`, `Qt6QuickLayouts`, `Qt6QuickShapes`, `Qt6QuickTemplates2`, `Qt6Multimedia`, `Qt6Network`, `Qt6WebSockets`, `Qt6Concurrent`, `Qt6Svg`), the deployed QML module directories the app and its Control styles import (including `QtQuick\Controls\Basic`, which the validator's forced Basic style needs at verification time), and at least one deployed plugin under each of `platforms` and `tls` (the exact TLS backend is kit-dependent: Schannel by default, OpenSSL only on request). A partial `windeployqt` that deploys a subset of these cannot pass static validation.

Use `-LiveKit off` only for an intentionally RTC-disabled build; realtime-only notices are then omitted and forbidden by the validator. Use `-NoticeDir` to add further reviewed third-party redistribution material. `-SkipVerify` performs static checks but writes `UNVERIFIED.txt`; such an archive is not production-verified.

## Per-user URL scheme registration (payment returns)

The package ships `Register-OmegaMorph.ps1` and `Unregister-OmegaMorph.ps1` next to `OmegaMorph.exe`. They are run by the end user on the target machine only — `package.ps1` never invokes them, and both scripts refuse to run on a non-Windows host, so nothing is registered on the packaging host:

```powershell
.\Register-OmegaMorph.ps1 -ProductId secondary   # must match the build's OMEGAMORPH_PRODUCT_ID
```

Registration writes only under `HKCU:\Software\Classes\<scheme>`: the `URL Protocol` value and a `shell\open\command` handler of `"<package>\OmegaMorph.exe" "%1"` (executable path quoted, `%1` carries the URL). It registers the native `omegamorph://` scheme (always) plus the configured product-id scheme (default `secondary`) — but only when the product id, lowercased, is a valid URI scheme under the same rule the app enforces (`^[a-z][a-z0-9+.-]{0,62}$`) and is not a reserved primary-slot identifier (`livemorph`/`lm`/`morph`/`live-morph`); an id that fails that rule (e.g. containing `_`) is skipped with a warning and gets no handler, exactly as the app itself would drop it. These are the OS-level delivery paths for the backend payment-return links `<productid>://payments/return?reference=…&order_id=…` and the legacy `omegamorph://payment/{orderId}`. A scheme whose existing open command belongs to another application is never overwritten. `Unregister-OmegaMorph.ps1` removes exactly those scheme keys whose open command is owned by this package's executable and refuses to touch anything else. The validator requires both scripts in every package and statically checks that they parse cleanly, target only `HKCU:\Software\Classes` (machine-hive writes are rejected), set `URL Protocol` and `shell\open\command`, validate the product id, and carry the Windows-only guard. Actual browser-to-app deep-link delivery on Windows remains runtime-unverified in this Linux-only environment.

To validate an existing staged directory:

```powershell
.\packaging\windows\validate-package.ps1 -PackageDir C:\path\to\dist\OmegaMorph -LiveKit required
```

Production distribution still requires native Windows CTest execution, signing, SmartScreen/reputation validation, camera/microphone checks, payment-return testing, and a real Decart/LiveKit session on a clean machine.
