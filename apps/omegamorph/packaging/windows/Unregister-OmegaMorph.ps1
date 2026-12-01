[CmdletBinding()]
param(
    # Per-user cleanup for the schemes Register-OmegaMorph.ps1 installed.
    # Run by the end user on the target machine only; never on the packaging host.
    [string]$Executable = (Join-Path $PSScriptRoot "OmegaMorph.exe"),
    # Path-safe superset at bind time; URI-scheme validity enforced below.
    [ValidatePattern("^[A-Za-z][A-Za-z0-9_.+-]{0,63}$")]
    [string]$ProductId = $(if (-not [string]::IsNullOrWhiteSpace($env:OMEGAMORPH_PRODUCT_ID)) { $env:OMEGAMORPH_PRODUCT_ID } else { "secondary" })
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

if ($env:OS -ne "Windows_NT") { throw "URL scheme unregistration requires a native Windows host; it must never run on the packaging host." }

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

# Same rule as Register-OmegaMorph.ps1 and the app: a product id that is not
# a valid lowercased URI scheme never gets (or gets removed) a handler;
# omegamorph:// is always considered.
$uriSchemePattern = "^[a-z][a-z0-9+.-]{0,62}$"
$reserved = @("livemorph", "lm", "morph", "live-morph")
$productScheme = $ProductId.Trim().ToLowerInvariant()
$productSchemeValid = ($productScheme -match $uriSchemePattern) -and ($reserved -notcontains $productScheme)

$schemes = @("omegamorph")
if ($productSchemeValid -and $schemes -notcontains $productScheme) {
    $schemes += $productScheme
} elseif (-not $productSchemeValid) {
    Write-Warning "ProductId '$ProductId' is not a valid URI scheme for this app (rule: $uriSchemePattern) or is a reserved primary-slot identifier; only omegamorph:// is considered."
}

$expectedCommand = '"{0}" "%1"' -f $exe

foreach ($scheme in $schemes) {
    $schemeKey = "HKCU:\Software\Classes\$scheme"
    if (-not (Test-Path -LiteralPath $schemeKey)) {
        Write-Output "Scheme '${scheme}://' is not registered; nothing to remove."
        continue
    }
    # Ownership: only remove the scheme key when its open command belongs to
    # this package's executable. Anything else is left untouched.
    $command = Get-RegistryDefaultValue "$schemeKey\shell\open\command"
    $owned = ($null -ne $command) -and (($command -eq $expectedCommand) -or ($command.IndexOf($exe, [StringComparison]::OrdinalIgnoreCase) -ge 0))
    if (-not $owned) {
        throw "Refusing to remove URL scheme '${scheme}://': not owned by this package ($exe). Existing command: $command"
    }
    Remove-Item -Path $schemeKey -Recurse -Force
    Write-Output "Removed per-user URL scheme ${scheme}:// owned by $exe"
}
