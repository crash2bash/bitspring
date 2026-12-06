<#
.SYNOPSIS
    Makes the Microsoft Store package of the native Windows app: an unsigned .msix.

.DESCRIPTION
    Publishes the app (publish-app.ps1, channel Store: no updater, no Qobuz/TIDAL), lays it out
    with the Tauri app's tile and taskbar logos (apps/desktop/src-tauri/msstore/Assets) and
    AppxManifest.xml filled in, indexes the resources (makepri) and packs it (makeappx), both
    from the Windows SDK. Out: target\windows-release\BitSpring_<version>.0_x64.msix, for Partner
    Center, which signs it. The identity is the Tauri Store app's (msstore/identity.json), so the
    package replaces it and keeps its data.
    It never installs the package. To try it on a machine of your own, sign a copy with a
    certificate whose subject is the manifest's Publisher (the msstore workflow does, in CI).

    resources.pri: the store logos (listed for makepri's RESFILES indexer, so that Windows picks
    the right size of Assets\Square44x44Logo.png) and every PRI the app carries, merged: a
    packaged app reads its compiled XAML from resources.pri. The app's own PRIs stay too.

.PARAMETER SkipCore
    Takes the core already built in target\store\release.

.PARAMETER SkipPublish
    Takes the folder already published in target\windows-release\store.
#>
[CmdletBinding()]
param(
    [switch] $SkipCore,
    [switch] $SkipPublish
)

$ErrorActionPreference = 'Stop'

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$out = Join-Path $repo 'target\windows-release'
$app = Join-Path $out 'store'
$layout = Join-Path $out 'msix-layout'
$store = Join-Path $repo 'apps\desktop\src-tauri\msstore'

$props = [xml](Get-Content -Raw (Join-Path $repo 'apps\windows\Directory.Build.props'))
$version = @($props.Project.PropertyGroup | ForEach-Object { $_.BitSpringVersion } | Where-Object { $_ })[0]
if ($version -notmatch '^\d+\.\d+\.\d+$') { throw "BitSpringVersion is '$version': want MAJOR.MINOR.PATCH" }
# (The Store keeps the fourth part for itself: 0.)
$msixVersion = "$version.0"

if (-not $SkipPublish) {
    & (Join-Path $PSScriptRoot 'publish-app.ps1') -Channel Store -Out $app -SkipCore:$SkipCore
}
if (-not (Test-Path (Join-Path $app 'BitSpring.exe'))) { throw "Nothing published in $app" }

# The newest Windows SDK's tools.
function Find-SdkTool([string] $name) {
    $bin = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\bin'
    $tool = Get-ChildItem $bin -Directory -Filter '10.*' -ErrorAction SilentlyContinue |
        Sort-Object { [version] $_.Name } -Descending |
        ForEach-Object { Join-Path $_.FullName "x64\$name" } |
        Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $tool) { throw "No $name under ${bin}: install the Windows SDK" }
    $tool
}
function Invoke-Tool([string] $tool, [string[]] $arguments) {
    $ErrorActionPreference = 'Continue'
    $said = & $tool @arguments 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) {
        # (makepri speaks UTF-16 to a pipe.)
        throw "$(Split-Path -Leaf $tool) failed (exit code $LASTEXITCODE):`n$($said -replace "`0", '')"
    }
}

# The layout: the app, the logos beside its own assets, the manifest.
if (Test-Path $layout) { Remove-Item -Recurse -Force $layout }
Copy-Item -Recurse $app $layout
Copy-Item (Join-Path $store 'Assets\*') (Join-Path $layout 'Assets') -Force

$identity = Get-Content -Raw (Join-Path $store 'identity.json') | ConvertFrom-Json
foreach ($key in 'name', 'publisher', 'publisherDisplayName') {
    if (-not $identity.$key) { throw "identity.json has no $key" }
}

# The Windows App SDK's classes (it is inside the package, not installed): from the manifest the
# build made for the exe, each DLL that the package carries.
$sdkManifest = Join-Path $repo 'apps\windows\BitSpring.App\obj\x64\Release\net10.0-windows10.0.26100.0\Manifests\WindowsAppSDK.manifest'
if (-not (Test-Path $sdkManifest)) { throw "No $sdkManifest (the Release build makes it)" }
$sdk = [xml](Get-Content -Raw $sdkManifest)
$servers = foreach ($file in $sdk.assembly.ChildNodes | Where-Object { $_.LocalName -eq 'file' }) {
    if (-not (Test-Path (Join-Path $layout $file.name))) { continue }
    $classes = @($file.ChildNodes | Where-Object { $_.LocalName -eq 'activatableClass' } | ForEach-Object {
        "          <ActivatableClass ActivatableClassId=`"$($_.name)`" ThreadingModel=`"$($_.threadingModel)`" />"
    })
    if ($classes.Count -eq 0) { continue }
    @(
        '    <Extension Category="windows.activatableClass.inProcessServer">'
        '      <InProcessServer>'
        "        <Path>$($file.name)</Path>"
        $classes
        '      </InProcessServer>'
        '    </Extension>'
    ) -join "`r`n"
}
$extensions = "<Extensions>`r`n$($servers -join "`r`n")`r`n  </Extensions>"

$escape = { param($s) [Security.SecurityElement]::Escape($s) }
$manifest = (Get-Content -Raw -Encoding UTF8 (Join-Path $PSScriptRoot 'AppxManifest.xml')) -replace '<!--[\s\S]*?-->\s*', ''
$manifest = $manifest.Replace('{{IDENTITY_NAME}}', (& $escape $identity.name)).
    Replace('{{PUBLISHER}}', (& $escape $identity.publisher)).
    Replace('{{PUBLISHER_DISPLAY_NAME}}', (& $escape $identity.publisherDisplayName)).
    Replace('{{VERSION}}', $msixVersion).
    Replace('{{EXTENSIONS}}', $extensions)
if ($manifest.Contains('{{')) { throw 'AppxManifest.xml has a field this script does not fill' }
[IO.File]::WriteAllText((Join-Path $layout 'AppxManifest.xml'), $manifest, (New-Object Text.UTF8Encoding $false))

# resources.pri: the logos (RESFILES) and the app's PRIs (merged), with the qualifiers' defaults.
$work = Join-Path $out 'msix-work'
if (Test-Path $work) { Remove-Item -Recurse -Force $work }
New-Item -ItemType Directory $work | Out-Null
$logos = 'bitspring-logos.resfiles'
$names = Get-ChildItem (Join-Path $store 'Assets') -File | ForEach-Object { "Assets\$($_.Name)" }
[IO.File]::WriteAllLines((Join-Path $layout $logos), [string[]] $names)
$default = @'
    <default>
      <qualifier name="Language" value="en-US"/>
      <qualifier name="Contrast" value="standard"/>
      <qualifier name="Scale" value="100"/>
      <qualifier name="HomeRegion" value="001"/>
      <qualifier name="TargetSize" value="256"/>
      <qualifier name="LayoutDirection" value="LTR"/>
      <qualifier name="Theme" value="dark"/>
      <qualifier name="AlternateForm" value=""/>
      <qualifier name="DXFeatureLevel" value="DX9"/>
      <qualifier name="Configuration" value=""/>
      <qualifier name="DeviceFamily" value="Universal"/>
      <qualifier name="Custom" value=""/>
    </default>
'@
$indexes = @("  <index root=`"\`" startIndexAt=`"$logos`">`r`n$default`r`n    <indexer-config type=`"RESFILES`" qualifierDelimiter=`".`"/>`r`n  </index>")
foreach ($pri in Get-ChildItem $layout -Filter '*.pri' -File) {
    $indexes += "  <index root=`"\`" startIndexAt=`"$($pri.Name)`">`r`n$default`r`n    <indexer-config type=`"PRI`"/>`r`n  </index>"
}
$priConfig = Join-Path $work 'priconfig.xml'
$config = "<?xml version=`"1.0`" encoding=`"UTF-8`"?>`r`n<resources targetOsVersion=`"10.0.0`" majorVersion=`"1`">`r`n$($indexes -join "`r`n")`r`n</resources>`r`n"
[IO.File]::WriteAllText($priConfig, $config, (New-Object Text.UTF8Encoding $false))

$makepri = Find-SdkTool 'makepri.exe'
$makeappx = Find-SdkTool 'makeappx.exe'
Write-Host '==> makepri'
Invoke-Tool $makepri @('new', '/pr', $layout, '/cf', $priConfig, '/mn', (Join-Path $layout 'AppxManifest.xml'), '/of', (Join-Path $layout 'resources.pri'), '/o')
Remove-Item (Join-Path $layout $logos)

$msix = Join-Path $out "BitSpring_${msixVersion}_x64.msix"
Write-Host '==> makeappx'
Invoke-Tool $makeappx @('pack', '/d', $layout, '/p', $msix, '/o')

$size = (Get-Item $msix).Length / 1MB
Write-Host ("==> The package: {0} ({1:N1} MB; unsigned, for Partner Center)" -f $msix, $size)
