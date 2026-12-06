<#
.SYNOPSIS
    Makes the website's installer of the native Windows app: BitSpring-windows-setup.exe.

.DESCRIPTION
    Publishes the app (publish-app.ps1, channel Website), lists every file it installs in
    bitspring-files.txt (what the next install and the uninstaller remove), and compiles
    installer.nsi with makensis. Out: target\windows-release\BitSpring-windows-setup.exe, the
    release asset of that name. Unsigned: the Tauri updater's signature (tauri signer sign) is
    the owner's step, and so is any Authenticode signing (README.md).
    It never runs the installer.

.PARAMETER Makensis
    makensis.exe (NSIS 3): by default the one on the PATH, else E:\dev\nsis.

.PARAMETER SkipCore
    Takes the core already built in target\release.

.PARAMETER SkipPublish
    Takes the folder already published in target\windows-release\website.
#>
[CmdletBinding()]
param(
    [string] $Makensis,
    [switch] $SkipCore,
    [switch] $SkipPublish
)

$ErrorActionPreference = 'Stop'

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$out = Join-Path $repo 'target\windows-release'
$app = Join-Path $out 'website'
$setup = Join-Path $out 'BitSpring-windows-setup.exe'

# The one version (Directory.Build.props).
$props = [xml](Get-Content -Raw (Join-Path $repo 'apps\windows\Directory.Build.props'))
$version = @($props.Project.PropertyGroup | ForEach-Object { $_.BitSpringVersion } | Where-Object { $_ })[0]
if ($version -notmatch '^\d+\.\d+\.\d+$') { throw "BitSpringVersion is '$version': want MAJOR.MINOR.PATCH" }

if (-not $SkipPublish) {
    & (Join-Path $PSScriptRoot 'publish-app.ps1') -Channel Website -Out $app -SkipCore:$SkipCore
}
if (-not (Test-Path (Join-Path $app 'BitSpring.exe'))) { throw "Nothing published in $app" }

# The list: files, then folders (with a backslash), deepest first, all relative to the app.
$list = 'bitspring-files.txt'
Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $app $list)
$files = Get-ChildItem $app -Recurse -File | ForEach-Object { $_.FullName.Substring($app.Length + 1) } | Sort-Object
$folders = Get-ChildItem $app -Recurse -Directory | ForEach-Object { $_.FullName.Substring($app.Length + 1) + '\' } |
    Sort-Object -Descending { ($_ -split '\\').Count }, { $_ }
$lines = @($files) + @($folders)
foreach ($line in $lines) {
    # (The installer reads the list a byte a character.)
    if ($line -match '[^\x20-\x7E]') { throw "Not a plain ASCII name: $line" }
    if ($line -match '(^|\\)\.\.(\\|$)') { throw "Not a name inside the folder: $line" }
}
[IO.File]::WriteAllLines((Join-Path $app $list), [string[]] $lines, [Text.Encoding]::ASCII)

if (-not $Makensis) {
    $Makensis = (Get-Command makensis -ErrorAction SilentlyContinue).Source
    if (-not $Makensis) { $Makensis = 'E:\dev\nsis\makensis.exe' }
}
if (-not (Test-Path $Makensis)) { throw "No makensis (NSIS 3): give -Makensis" }

Remove-Item -Force -ErrorAction SilentlyContinue $setup
Write-Host "==> makensis ($version)"
$ErrorActionPreference = 'Continue'
& $Makensis /V2 /WX "/DVERSION=$version" "/DSOURCE=$app" "/DOUTFILE=$setup" (Join-Path $PSScriptRoot 'installer.nsi')
if ($LASTEXITCODE -ne 0) { throw "makensis failed (exit code $LASTEXITCODE)" }
$ErrorActionPreference = 'Stop'

$size = (Get-Item $setup).Length / 1MB
Write-Host ("==> The installer: {0} ({1:N1} MB, {2} files)" -f $setup, $size, $files.Count)
