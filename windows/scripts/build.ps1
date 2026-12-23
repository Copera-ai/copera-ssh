<#
.SYNOPSIS
    Builds the release folder of the Windows app. Signing and packing happen later, on a Mac.

.DESCRIPTION
    Publishes the app self-contained for x64 and leaves in <Out>:

      app/           the program folder, not signed
      version.txt    the version it was built with

    Needs the .NET 10 SDK of global.json. Uses no credentials. Runs in PowerShell 7 and Windows PowerShell 5.1.

.EXAMPLE
    ./windows/scripts/build.ps1 -Version 0.1.0
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$')][string]$Version,
    # A new or empty folder. Default: windows/artifacts/build/<Version>.
    [string]$Out,
    # Rehearsals only: the app trusts update feeds signed with this public key instead of the real one. pack.sh and
    # publish.sh refuse such a build for a release.
    [ValidatePattern('^[A-Za-z0-9+/]{43}=$')][string]$UpdateTestKey
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$windows = Split-Path -Parent $PSScriptRoot
if (-not $Out) { $Out = Join-Path $windows "artifacts/build/$Version" }
$Out = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Out)
if ((Test-Path $Out) -and (Get-ChildItem $Out -Force | Select-Object -First 1)) { throw "$Out is not empty" }
$app = Join-Path $Out 'app'
New-Item -ItemType Directory -Force $app | Out-Null

$testKey = @()
if ($UpdateTestKey) {
    Write-Warning 'This build trusts a TEST key for updates. It cannot be released.'
    $testKey = @("-p:UpdateTestKey=$UpdateTestKey")
}

# global.json is looked up from the current folder.
Push-Location $windows
try {
    & dotnet publish (Join-Path $windows 'src/CoperaSSH.App/CoperaSSH.App.csproj') -c Release -r win-x64 --self-contained `
        '-p:Platform=x64' "-p:Version=$Version" @testKey -o $app --nologo
    if ($LASTEXITCODE) { throw "dotnet publish failed ($LASTEXITCODE)" }
}
finally { Pop-Location }

foreach ($needed in 'CoperaSSH.exe', 'CoperaSSH.pri', 'Assets/AppIcon.ico') {
    if (-not (Test-Path (Join-Path $app $needed))) { throw "the published app has no $needed" }
}
$built = (Get-Item (Join-Path $app 'CoperaSSH.exe')).VersionInfo.ProductVersion
if (($built -split '\+')[0] -ne $Version) { throw "the app says version $built, not $Version" }

# Last: without this file the packing script refuses the folder.
[IO.File]::WriteAllText((Join-Path $Out 'version.txt'), $Version)
Write-Host "Built $Version`: $Out"
