[CmdletBinding()]
param(
    # Per-user deep-link registration for a packaged OmegaMorph.
    # Run by the end user on the target machine only: package.ps1 never invokes
    # this script, and the Windows_NT guard below refuses any other host.
    [string]$Executable = (Join-Path $PSScriptRoot "OmegaMorph.exe"),
    # Must be the build's configured OMEGAMORPH_PRODUCT_ID. The bind-time
    # pattern is a path-safe superset (it also blocks '\', ':', quotes and
    # whitespace from reaching a registry key path); URI-scheme validity is
    # enforced below, so an invalid id never creates a handler.
    # The backend builds payment-return links as <ProductId>://payments/return?...
    [ValidatePattern("^[A-Za-z][A-Za-z0-9_.+-]{0,63}$")]
    [string]$ProductId = $(if (-not [string]::IsNullOrWhiteSpace($env:OMEGAMORPH_PRODUCT_ID)) { $env:OMEGAMORPH_PRODUCT_ID } else { "secondary" })
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

if ($env:OS -ne "Windows_NT") { throw "URL scheme registration requires a native Windows host; it must never run on the packaging host." }

function Assert-Condition([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Get-RegistryDefaultValue([string]$KeyPath) {
    if (-not (Test-Path -LiteralPath $KeyPath)) { return $null }
    $item = Get-Item -LiteralPath $KeyPath
    $property = $item.PSObject.Properties["(Default)"]
    if ($null -eq $property) { return $null }
    return [string]$property.Value
}

$exe = (Resolve-Path -LiteralPath $Executable).Path
Assert-Condition ([IO.Path]::GetExtension($exe) -ieq ".exe") "Executable must be OmegaMorph.exe: $exe"
Assert-Condition (-not $exe.Contains('"')) "Executable path must not contain quote characters: $exe"

# The app accepts a deep-link scheme only when its lowercased form matches
# ^[a-z][a-z0-9+.-]{0,62}$ (PlatformServices::isValidDeepLinkScheme); anything
# else is dropped by the app, so it must not get a registry handler here.
$uriSchemePattern = "^[a-z][a-z0-9+.-]{0,62}$"
$reserved = @("livemorph", "lm", "morph", "live-morph")
$productScheme = $ProductId.Trim().ToLowerInvariant()
$productSchemeValid = ($productScheme -match $uriSchemePattern) -and ($reserved -notcontains $productScheme)

# The native application scheme is always registered; scheme names are
# lowercased exactly like the app's normalizedDeepLinkSchemes().
$schemes = @("omegamorph")
if ($productSchemeValid -and $schemes -notcontains $productScheme) {
    $schemes += $productScheme
} elseif (-not $productSchemeValid) {
    Write-Warning "ProductId '$ProductId' is not a valid URI scheme for this app (rule: $uriSchemePattern) or is a reserved primary-slot identifier; no handler is created for it. omegamorph:// remains registered."
}

# Quoted handler command; the URL argument arrives as %1.
$command = '"{0}" "%1"' -f $exe

foreach ($scheme in $schemes) {
    $schemeKey = "HKCU:\Software\Classes\$scheme"
    $commandKey = "$schemeKey\shell\open\command"
    $existing = Get-RegistryDefaultValue $commandKey
    if ($null -ne $existing -and $existing.IndexOf($exe, [StringComparison]::OrdinalIgnoreCase) -lt 0) {
        throw "Refusing to overwrite URL scheme '${scheme}://': its open command is owned by another application: $existing"
    }
    New-Item -Path $schemeKey -Force | Out-Null
    Set-ItemProperty -Path $schemeKey -Name "URL Protocol" -Value "" -Type String
    New-Item -Path $commandKey -Force | Out-Null
    Set-ItemProperty -Path $commandKey -Name "(Default)" -Value $command -Type String
    Write-Output "Registered per-user URL scheme ${scheme}:// -> $command"
}
Write-Output "Registered schemes: $($schemes -join ', ')"
