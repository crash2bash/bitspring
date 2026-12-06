<#
.SYNOPSIS
    Builds the native Windows app (its core, its C# projects and the app itself) and runs the tests.

.DESCRIPTION
    First bitspring_windows.dll (crates/windows) with cargo, then BitSpring.slnx with the DLL just
    built (the WinUI app, BitSpring.App, among it: built, not run), then its tests (which start
    that DLL once, in a temporary folder; nothing plays).
    Runs from any folder. cargo and dotnet are the ones on the PATH, with whatever environment
    the caller set up for them.
    The installer and the Store package are made by release\build-installer.ps1 and
    release\pack-msix.ps1, which publish the app themselves.

.PARAMETER Configuration
    Debug (the default) or Release: the cargo profile (target\debug or target\release) and the
    .NET configuration alike.

.PARAMETER Channel
    The build (BitSpringChannel, Directory.Build.props): Dev (the default: its own data folders,
    no updater), Website (the Tauri app's folders, updates itself) or Store (the Store app's
    folders; the core without streaming and the updater, cargo --no-default-features, built
    into target\store so that it doesn't replace the other DLL).

.PARAMETER Store
    Short for -Channel Store.

.EXAMPLE
    apps\windows\build.ps1 -Configuration Release -Channel Website
#>
[CmdletBinding()]
param(
    [ValidateSet('Debug', 'Release')]
    [string] $Configuration = 'Debug',
    [ValidateSet('Dev', 'Website', 'Store')]
    [string] $Channel = 'Dev',
    [switch] $Store
)

$ErrorActionPreference = 'Stop'
if ($Store) { $Channel = 'Store' }

$repo = Resolve-Path (Join-Path $PSScriptRoot '..\..')
$solution = Join-Path $PSScriptRoot 'BitSpring.slnx'

function Invoke-Step([string] $what, [scriptblock] $command) {
    Write-Host "==> $what"
    # cargo reports progress on stderr: under Windows PowerShell, redirected, each line would
    # stop the script. Whether a tool failed is its exit code's to say.
    $ErrorActionPreference = 'Continue'
    & $command
    if ($LASTEXITCODE -ne 0) {
        throw "$what failed (exit code $LASTEXITCODE)"
    }
}

$target = Join-Path $repo 'target'
$cargo = @('build', '-p', 'bitspring-windows', '--manifest-path', (Join-Path $repo 'Cargo.toml'))
if ($Configuration -eq 'Release') { $cargo += '--release' }
if ($Channel -eq 'Store') {
    $target = Join-Path $target 'store'
    $cargo += @('--no-default-features', '--target-dir', $target)
}
Invoke-Step "cargo $($cargo -join ' ')" { cargo @cargo }

# The DLL just built, not the newer of target\debug and target\release (the projects' own pick).
$dll = Join-Path $target "$($Configuration.ToLowerInvariant())\bitspring_windows.dll"
$dotnet = @('-c', $Configuration, "-p:BitSpringNativeDll=$dll", "-p:BitSpringChannel=$Channel", '-nologo')

Invoke-Step "dotnet build ($Configuration, $Channel)" { dotnet build $solution @dotnet }
Invoke-Step "dotnet test ($Configuration, $Channel)" { dotnet test $solution --no-build @dotnet }

$app = Join-Path $PSScriptRoot "BitSpring.App\bin\x64\$Configuration\net10.0-windows10.0.26100.0\BitSpring.exe"
Write-Host "==> The app: $app"
