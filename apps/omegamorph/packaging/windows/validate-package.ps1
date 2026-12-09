[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$PackageDir,
    [ValidateSet("required", "off")][string]$LiveKit = "required",
    [switch]$SkipRun
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

function Assert-Condition([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Invoke-QmlVerification([string]$Directory) {
    $previousPlatform = $env:QT_QPA_PLATFORM
    $previousControls = $env:QT_QUICK_CONTROLS_STYLE
    try {
        $env:QT_QPA_PLATFORM = "offscreen"
        $env:QT_QUICK_CONTROLS_STYLE = "Basic"
        Push-Location $Directory
        try {
            & (Join-Path $Directory "OmegaMorph.exe") --verify-qml
            if ($LASTEXITCODE -ne 0) { throw "OmegaMorph --verify-qml failed in $Directory with exit code $LASTEXITCODE." }
        } finally {
            Pop-Location
        }
    } finally {
        $env:QT_QPA_PLATFORM = $previousPlatform
        $env:QT_QUICK_CONTROLS_STYLE = $previousControls
    }
}

$stage = (Resolve-Path -LiteralPath $PackageDir).Path
# Every Qt module the build links (CMakeLists OMEGAMORPH_QT_COMPONENTS) must be
# deployed beside the executable; the Linux runtime validator requires the same
# set, so a partial windeployqt cannot pass here by deploying only the obvious
# subset.
$required = @(
    "OmegaMorph.exe",
    "Register-OmegaMorph.ps1",
    "Unregister-OmegaMorph.ps1",
    "Qt6Core.dll",
    "Qt6Gui.dll",
    "Qt6Widgets.dll",
    "Qt6Qml.dll",
    "Qt6Quick.dll",
    "Qt6QuickControls2.dll",
    "Qt6QuickDialogs2.dll",
    "Qt6QuickLayouts.dll",
    "Qt6QuickShapes.dll",
    "Qt6QuickTemplates2.dll",
    "Qt6Multimedia.dll",
    "Qt6Network.dll",
    "Qt6WebSockets.dll",
    "Qt6Concurrent.dll",
    "Qt6Svg.dll",
    "licenses\Qt.txt",
    "licenses\OpenSSL.txt",
    "licenses\ICU.txt",
    "licenses\Qt\LGPL-3.0-only.txt",
    "licenses\Qt\GPL-3.0-only.txt"
)
if ($LiveKit -eq "required") {
    $required += @("livekit.dll", "livekit_ffi.dll", "licenses\Decart.txt", "licenses\LiveKit.txt", "licenses\nlohmann_json.txt", "licenses\IXWebSocket.txt")
} else {
    foreach ($notice in @("Decart.txt", "LiveKit.txt", "nlohmann_json.txt", "IXWebSocket.txt")) {
        Assert-Condition (-not (Test-Path -LiteralPath (Join-Path $stage "licenses\$notice"))) "Non-realtime package contains an inapplicable notice: $notice"
    }
}
foreach ($relative in $required) {
    Assert-Condition (Test-Path -LiteralPath (Join-Path $stage $relative) -PathType Leaf) "Packaged runtime is missing $relative."
}
# QML modules: the same deployment closure the Linux package validates, plus the
# Basic style this validator forces during --verify-qml (QT_QUICK_CONTROLS_STYLE=Basic).
$requiredQmlDirectories = @(
    "qml\QtCore",
    "qml\QtQml",
    "qml\QtQml\Models",
    "qml\QtQml\WorkerScript",
    "qml\QtQuick",
    "qml\QtQuick\Controls",
    "qml\QtQuick\Controls\Basic",
    "qml\QtQuick\Templates",
    "qml\QtQuick\Layouts",
    "qml\QtQuick\Window",
    "qml\QtQuick\Dialogs",
    "qml\QtQuick\Shapes",
    "qml\QtMultimedia"
)
foreach ($relative in $requiredQmlDirectories) {
    Assert-Condition (Test-Path -LiteralPath (Join-Path $stage $relative) -PathType Container) "Deployed QML module directory is missing $relative."
}
# windeployqt deploys at most qwindows.dll under platforms, and one TLS backend
# (Schannel by default) under tls; the exact backend is kit-dependent, so the
# directories must each contain at least one Qt plugin.
foreach ($pluginType in @("platforms", "tls")) {
    $plugins = @(Get-ChildItem -LiteralPath (Join-Path $stage $pluginType) -Filter "*.dll" -File -ErrorAction SilentlyContinue)
    Assert-Condition ($plugins.Count -gt 0) "No Qt $pluginType plugin was deployed under $pluginType\."
}

# Array-wrap pipeline results so .Count is strict-mode safe; evaluate the
# detail message only in the failure branch (argument subexpressions are
# evaluated eagerly and $null.FullName throws under Set-StrictMode).
$forbidden = @(Get-ChildItem -LiteralPath $stage -Recurse -Force -File | Where-Object {
    $_.Name -match "Qt6WebEngine|QtWebEngineProcess|Qt6WebView|Qt6WebChannel|chrome-sandbox|resources\.pak"
})
if ($forbidden.Count -gt 0) {
    throw "Browser-runtime content is forbidden in the native package: $($forbidden.FullName -join ', ')"
}

$unexpectedLinks = @(Get-ChildItem -LiteralPath $stage -Recurse -Force | Where-Object {
    $_.LinkType -and $_.Target -and ([IO.Path]::IsPathRooted([string]$_.Target))
})
if ($unexpectedLinks.Count -gt 0) {
    throw "Package contains absolute symlink targets: $($unexpectedLinks.FullName -join ', ')"
}

# The per-user URL scheme registration scripts must ship with the package and
# stay statically honest: parseable, HKCU:\Software\Classes only, scheme +
# validated product id, Windows-only guard (never run on the packaging host).
# The URI-scheme rule tokens ("a-z0-9+.-", "ToLowerInvariant") pin the
# registration scripts to the app's deep-link scheme validation
# (PlatformServices: ^[a-z][a-z0-9+.-]{0,62}$ on the lowercased scheme), so a
# product id that is invalid as a URI scheme can never create a handler.
# The exact bind-time pattern string is pinned as well, so a loosened
# ValidatePattern (e.g. ".*") that could let path-hostile characters reach a
# registry key path is rejected.
$scriptTokens = @{
    "Register-OmegaMorph.ps1"   = @("omegamorph", "ProductId", "ValidatePattern", "^[A-Za-z][A-Za-z0-9_.+-]{0,63}$", "a-z0-9+.-", "ToLowerInvariant", "HKCU:\Software\Classes", "URL Protocol", "shell\open\command", "Windows_NT")
    "Unregister-OmegaMorph.ps1" = @("omegamorph", "ProductId", "ValidatePattern", "^[A-Za-z][A-Za-z0-9_.+-]{0,63}$", "a-z0-9+.-", "ToLowerInvariant", "HKCU:\Software\Classes", "shell\open\command", "Remove-Item", "owned", "Windows_NT")
}
foreach ($scriptName in @("Register-OmegaMorph.ps1", "Unregister-OmegaMorph.ps1")) {
    $scriptPath = Join-Path $stage $scriptName
    $tokens = $null; $parseErrors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors.Count -gt 0) {
        throw "$scriptName does not parse: $($parseErrors.Message -join '; ')"
    }
    $text = Get-Content -LiteralPath $scriptPath -Raw
    foreach ($token in $scriptTokens[$scriptName]) {
        Assert-Condition ($text.Contains($token)) "$scriptName is missing required content: $token"
    }
    Assert-Condition (-not ($text.Contains("HKLM") -or $text.Contains("HKEY_LOCAL_MACHINE"))) "$scriptName must be per-user only (HKCU:\Software\Classes); machine-hive writes are forbidden."
}

if (-not $SkipRun) {
    if ($env:OS -ne "Windows_NT") { throw "Runtime verification requires Windows. Use -SkipRun only for static inspection." }
    Invoke-QmlVerification $stage
    $relocation = Join-Path $env:TEMP ("OmegaMorph Relocated " + [Guid]::NewGuid().ToString("N"))
    try {
        Copy-Item -LiteralPath $stage -Destination $relocation -Recurse -Force
        Invoke-QmlVerification $relocation
    } finally {
        if (Test-Path -LiteralPath $relocation) { Remove-Item -LiteralPath $relocation -Recurse -Force }
    }
}
Write-Output "Windows package validation passed: $stage"
