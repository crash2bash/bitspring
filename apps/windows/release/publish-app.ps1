<#
.SYNOPSIS
    Publishes the native Windows app for a release: one folder holding everything it runs on.

.DESCRIPTION
    The core (bitspring_windows.dll, cargo --release; for the Store without streaming and the
    updater, --no-default-features, in target\store), then BitSpring.App published Release,
    self-contained (.NET and the Windows App SDK inside), ReadyToRun, never trimmed, with
    BitSpringChannel set, then the licence files beside it. No symbols (.pdb) go along.
    build-installer.ps1 (Website) and pack-msix.ps1 (Store) run it; it runs nothing it built.

.PARAMETER Channel
    Website or Store.

.PARAMETER Out
    The folder to publish into (emptied first).

.PARAMETER SkipCore
    Takes the core already built (target\release or target\store\release) instead of building it.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('Website', 'Store')]
    [string] $Channel,
    [Parameter(Mandatory)]
    [string] $Out,
    [switch] $SkipCore
)

$ErrorActionPreference = 'Stop'

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$project = Join-Path $repo 'apps\windows\BitSpring.App\BitSpring.App.csproj'

function Invoke-Step([string] $what, [scriptblock] $command) {
    Write-Host "==> $what"
    # (cargo reports progress on stderr; whether a tool failed is its exit code's to say.)
    $ErrorActionPreference = 'Continue'
    & $command
    if ($LASTEXITCODE -ne 0) {
        throw "$what failed (exit code $LASTEXITCODE)"
    }
}

$target = Join-Path $repo 'target'
$cargo = @('build', '-p', 'bitspring-windows', '--release', '--manifest-path', (Join-Path $repo 'Cargo.toml'))
if ($Channel -eq 'Store') {
    $target = Join-Path $target 'store'
    $cargo += @('--no-default-features', '--target-dir', $target)
}
if (-not $SkipCore) {
    Invoke-Step "cargo $($cargo -join ' ')" { cargo @cargo }
}
$dll = Join-Path $target 'release\bitspring_windows.dll'
if (-not (Test-Path $dll)) { throw "No core at $dll" }

if (Test-Path $Out) { Remove-Item -Recurse -Force $Out }
New-Item -ItemType Directory -Force $Out | Out-Null
$Out = (Resolve-Path $Out).Path

Invoke-Step "dotnet publish ($Channel)" {
    dotnet publish $project -c Release -p:Platform=x64 "-p:BitSpringChannel=$Channel" "-p:BitSpringNativeDll=$dll" -o $Out -nologo
}

Copy-Item (Join-Path $repo 'LICENSE') $Out
Copy-Item (Join-Path $repo 'NOTICE') $Out
Get-ChildItem $Out -Recurse -Filter '*.pdb' | Remove-Item -Force

foreach ($needed in 'BitSpring.exe', 'BitSpring.pri', 'bitspring_windows.dll', 'Microsoft.WindowsAppRuntime.dll') {
    if (-not (Test-Path (Join-Path $Out $needed))) { throw "The published app has no $needed" }
}
Write-Host "==> Published ($Channel): $Out"
