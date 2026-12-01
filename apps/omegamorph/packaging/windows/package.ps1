[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Executable,
    [Parameter(Mandatory = $true)][string]$QtDir,
    [string]$Destination = (Join-Path $PSScriptRoot "dist"),
    [string]$LiveKitDir = $env:DECART_LIVEKIT_LOCAL_DIR,
    [ValidateSet("required", "off")][string]$LiveKit = "required",
    [string]$NoticeDir,
    [switch]$SkipVerify
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest
if ($env:OS -ne "Windows_NT") { throw "Windows packaging requires a native Windows host." }

function Assert-Condition([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Find-RuntimeFile([string]$Name) {
    $candidates = @(
        (Join-Path $LiveKitDir "bin\$Name"),
        (Join-Path $LiveKitDir "lib\$Name"),
        (Join-Path $LiveKitDir $Name)
    )
    $sdkRoot = (Resolve-Path -LiteralPath $LiveKitDir).Path.TrimEnd([IO.Path]::DirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            $resolved = (Resolve-Path -LiteralPath $candidate).Path
            Assert-Condition ($resolved.StartsWith($sdkRoot, [StringComparison]::OrdinalIgnoreCase)) "$Name resolves outside the declared LiveKit SDK: $resolved"
            return $resolved
        }
    }
    throw "Required LiveKit runtime is missing: $Name under $LiveKitDir"
}

$sourceExe = (Resolve-Path -LiteralPath $Executable).Path
Assert-Condition ([IO.Path]::GetExtension($sourceExe) -ieq ".exe") "Executable must be a native OmegaMorph.exe."
$qtBin = Join-Path $QtDir "bin"
$windeployqt = Join-Path $qtBin "windeployqt.exe"
Assert-Condition (Test-Path -LiteralPath $windeployqt -PathType Leaf) "windeployqt.exe was not found under $qtBin."
if ($LiveKit -eq "required") {
    Assert-Condition (-not [string]::IsNullOrWhiteSpace($LiveKitDir)) "DECART_LIVEKIT_LOCAL_DIR is required for realtime packaging."
    Assert-Condition (Test-Path -LiteralPath $LiveKitDir -PathType Container) "LiveKit SDK directory does not exist: $LiveKitDir"
}

# This script lives at <app>/packaging/windows, so the app root (which holds
# the qml/ source tree, cf. OMEGAMORPH_QML_SOURCE_DIR) is two levels up.
$projectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$qmlSourceDir = Join-Path $projectRoot "qml"
Assert-Condition (Test-Path -LiteralPath $qmlSourceDir -PathType Container) "QML source directory not found: $qmlSourceDir"
$stage = Join-Path $Destination "OmegaMorph"
if (Test-Path -LiteralPath $stage) {
    $resolvedStage = (Resolve-Path -LiteralPath $stage).Path
    Assert-Condition ($resolvedStage.StartsWith((Resolve-Path -LiteralPath $Destination).Path, [StringComparison]::OrdinalIgnoreCase)) "Refusing to clean a staging directory outside Destination."
    Remove-Item -LiteralPath $resolvedStage -Recurse -Force
}
New-Item -ItemType Directory -Path $stage -Force | Out-Null
$stageExe = Join-Path $stage "OmegaMorph.exe"
Copy-Item -LiteralPath $sourceExe -Destination $stageExe -Force
# Per-user URL scheme registration helpers ship in the package; they are run
# by the end user on the target machine, never on this packaging host.
foreach ($helperScript in @("Register-OmegaMorph.ps1", "Unregister-OmegaMorph.ps1")) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $helperScript) -Destination (Join-Path $stage $helperScript) -Force
}

if ($LiveKit -eq "required") {
    foreach ($name in @("livekit.dll", "livekit_ffi.dll")) {
        $runtime = Find-RuntimeFile $name
        Copy-Item -LiteralPath $runtime -Destination (Join-Path $stage $name) -Force
    }
}

$licenseStage = Join-Path $stage "licenses"
New-Item -ItemType Directory -Path $licenseStage -Force | Out-Null
foreach ($notice in @("Qt.txt", "OpenSSL.txt", "ICU.txt")) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot "licenses\$notice") -Destination (Join-Path $licenseStage $notice) -Force
}
Copy-Item -LiteralPath (Join-Path $PSScriptRoot "licenses\Qt") -Destination (Join-Path $licenseStage "Qt") -Recurse -Force
if ($LiveKit -eq "required") {
    foreach ($notice in @("Decart.txt", "LiveKit.txt", "nlohmann_json.txt", "IXWebSocket.txt")) {
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot "licenses\$notice") -Destination (Join-Path $licenseStage $notice) -Force
    }
}
if (-not [string]::IsNullOrWhiteSpace($NoticeDir)) {
    Assert-Condition (Test-Path -LiteralPath $NoticeDir -PathType Container) "NoticeDir does not exist: $NoticeDir"
    Copy-Item -Path (Join-Path $NoticeDir "*") -Destination $licenseStage -Recurse -Force
}

$deployArguments = @(
    "--dir", $stage,
    "--qmldir", $qmlSourceDir,
    "--compiler-runtime",
    "--release",
    $stageExe
)
& $windeployqt @deployArguments
if ($LASTEXITCODE -ne 0) { throw "windeployqt failed with exit code $LASTEXITCODE." }

$validator = Join-Path $PSScriptRoot "validate-package.ps1"
if ($SkipVerify) {
    & $validator -PackageDir $stage -LiveKit $LiveKit -SkipRun
    "Runtime verification was skipped. This archive is not production-verified." | Set-Content -LiteralPath (Join-Path $stage "UNVERIFIED.txt") -Encoding UTF8
} else {
    & $validator -PackageDir $stage -LiveKit $LiveKit
}
if ($LASTEXITCODE -ne 0) { throw "Package validation failed with exit code $LASTEXITCODE." }

New-Item -ItemType Directory -Path $Destination -Force | Out-Null
$archive = Join-Path $Destination "OmegaMorph-windows-x64.zip"
Compress-Archive -Path (Join-Path $stage "*") -DestinationPath $archive -Force
Write-Output $archive
