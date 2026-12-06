<#
.SYNOPSIS
    Tries the website installer's file helpers (files.nsh, running.nsh) on folders of their own.

.DESCRIPTION
    Builds files-test.nsi (a small program around the helpers, never the installer) and runs it
    on folders made here under %TEMP%: the swap over a Tauri layout and over a native one with a
    tampered list, undone when an old file or a stray under a new name can't move, nothing moved
    when the extraction left a file out, a backup left by an install that stopped half way put
    back and kept until an install gets to its end, SafeListLine, and IsRunningFrom on a running
    program (a copy of PING.EXE) and on ones that don't run. Exits 1 if anything failed.

.PARAMETER Makensis
    makensis.exe (NSIS 3): by default the one on the PATH, else E:\dev\nsis.
#>
[CmdletBinding()]
param([string] $Makensis)

$ErrorActionPreference = 'Stop'
if (-not $Makensis) {
    $Makensis = (Get-Command makensis -ErrorAction SilentlyContinue).Source
    if (-not $Makensis) { $Makensis = 'E:\dev\nsis\makensis.exe' }
}
$t = Join-Path ([IO.Path]::GetTempPath()) "bitspring-files-test-$PID"
Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $t
New-Item -ItemType Directory $t | Out-Null
$exe = Join-Path $t 'files-test.exe'
& $Makensis /V2 /WX "/DOUTFILE=$exe" (Join-Path $PSScriptRoot 'files-test.nsi')
if ($LASTEXITCODE -ne 0) { throw "makensis failed ($LASTEXITCODE)" }

$fails = 0
function Check($what, $ok) { if ($ok) { "  ok   $what" } else { "  FAIL $what"; $script:fails++ } }
function Put($path, $text) { [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path)); [IO.File]::WriteAllText($path, $text) }
function Text($path) { if (Test-Path -LiteralPath $path) { [IO.File]::ReadAllText($path) } }
function List($path, [string[]] $lines) { [IO.File]::WriteAllLines($path, $lines, [Text.Encoding]::ASCII) }
function Run($root, [string[]] $more = @()) {
    Remove-Item -Force -ErrorAction SilentlyContinue "$root\result.txt"
    $p = Start-Process $exe -ArgumentList (@('/S') + $more + @("/D=$root\app")) -PassThru
    if (-not $p.WaitForExit(120000)) { $p.Kill(); throw 'files-test.exe hung' }
    Text "$root\result.txt"
}
function NewCase($name) { $root = Join-Path $t $name; [void][IO.Directory]::CreateDirectory("$root\app"); $root }
function NewRelease($app) {
    # The new files, as the installer would have extracted them.
    $s = "$app\.bitspring-new"
    Put "$s\BitSpring.exe" 'new exe'; Put "$s\LICENSE" 'new license'; Put "$s\NOTICE" 'new notice'
    Put "$s\core.dll" 'new core'; Put "$s\Assets\a.png" 'new a'; Put "$s\af-ZA\x.mui" 'new mui'
    List "$s\bitspring-files.txt" @('Assets\a.png', 'BitSpring.exe', 'LICENSE', 'NOTICE', 'af-ZA\x.mui', 'core.dll', 'Assets\', 'af-ZA\')
}
function Gone($app) { -not (Test-Path "$app\.bitspring-new") -and -not (Test-Path "$app\.bitspring-old") }
function NoBackupFiles($app) { -not (Test-Path "$app\.bitspring-new") -and -not (Get-ChildItem -Recurse -File -Force -ErrorAction SilentlyContinue "$app\.bitspring-old") }

"1. over the Tauri app"
$root = NewCase 'case1'; $app = "$root\app"
Put "$app\hifi-desktop.exe" 'tauri'; Put "$app\LICENSE" 'old license'; Put "$app\NOTICE" 'old notice'; Put "$app\uninstall.exe" 'tauri uninstaller'
NewRelease $app
$r = Run $root @('/OLD=hifi-desktop.exe')
Check "no failure ($r)" ($r -eq '[]')
Check 'hifi-desktop.exe gone' (-not (Test-Path "$app\hifi-desktop.exe"))
Check 'new files in place' ((Text "$app\BitSpring.exe") -eq 'new exe' -and (Text "$app\LICENSE") -eq 'new license' -and (Text "$app\Assets\a.png") -eq 'new a')
Check 'list in place' (Test-Path "$app\bitspring-files.txt")
Check 'uninstall.exe untouched' ((Text "$app\uninstall.exe") -eq 'tauri uninstaller')
Check 'staging and backup gone' (Gone $app)

"2. native over native, a tampered list"
$root = NewCase 'case2'; $app = "$root\app"
Put "$app\BitSpring.exe" 'old exe'; Put "$app\core.dll" 'old core'; Put "$app\dropped.dll" 'old dropped'; Put "$app\Gone\g.dat" 'old g'
Put "$app\LICENSE" 'old license'; Put "$app\NOTICE" 'old notice'; Put "$app\hifi-desktop.exe" 'tauri again'; Put "$app\user.txt" 'not ours'
Put "$app\keepme1.txt" 'wildcard target'; Put "$root\outside.txt" 'outside'; Put "$app\sub\inner.txt" 'inner'
List "$app\bitspring-files.txt" @('BitSpring.exe', 'core.dll', 'dropped.dll', 'Gone\g.dat', 'LICENSE', 'NOTICE', '..\outside.txt', 'sub\..\..\outside.txt', 'keepme*.txt', 'keepme?.txt', "$app\user.txt", '\user.txt', '/user.txt', 'C:user.txt', 'user.txt:stream', '', 'Gone\', '..\')
NewRelease $app
$r = Run $root @('/OLD=hifi-desktop.exe')
Check "no failure ($r)" ($r -eq '[]')
Check 'outside the folder untouched' (Test-Path "$root\outside.txt")
Check 'wildcard lines skipped' (Test-Path "$app\keepme1.txt")
Check 'absolute, rooted, drive and stream lines skipped' (Test-Path "$app\user.txt")
Check 'dropped file gone, its folder too' (-not (Test-Path "$app\dropped.dll") -and -not (Test-Path "$app\Gone"))
Check 'hifi-desktop.exe gone, list or not' (-not (Test-Path "$app\hifi-desktop.exe"))
Check 'new files in place' ((Text "$app\core.dll") -eq 'new core' -and (Text "$app\BitSpring.exe") -eq 'new exe')
Check 'unlisted folder kept' (Test-Path "$app\sub\inner.txt")
Check 'new list in place' ([IO.File]::ReadAllLines("$app\bitspring-files.txt")[0] -eq 'Assets\a.png')
Check 'staging and backup gone' (Gone $app)

"3. an old file that won't move: all undone"
$root = NewCase 'case3'; $app = "$root\app"
Put "$app\BitSpring.exe" 'old exe'; Put "$app\core.dll" 'old core'; Put "$app\dropped.dll" 'old dropped'; Put "$app\LICENSE" 'old license'; Put "$app\NOTICE" 'old notice'
List "$app\bitspring-files.txt" @('BitSpring.exe', 'core.dll', 'dropped.dll', 'LICENSE', 'NOTICE')
NewRelease $app
$h = [IO.File]::Open("$app\dropped.dll", 'Open', 'Read', 'Read')
try { $r = Run $root } finally { $h.Close() }
Check "failure named ($r)" ($r -like '*dropped.dll*')
Check 'old files back' ((Text "$app\BitSpring.exe") -eq 'old exe' -and (Text "$app\core.dll") -eq 'old core' -and (Text "$app\LICENSE") -eq 'old license')
Check 'old list back' ([IO.File]::ReadAllLines("$app\bitspring-files.txt")[0] -eq 'BitSpring.exe')
Check 'no new file left in the folder' (-not (Test-Path "$app\Assets") -and -not (Test-Path "$app\af-ZA"))
Check 'staging gone, nothing in the backup' (NoBackupFiles $app)

"4. a stray under a new name that won't move, after some new files went in: all undone"
$root = NewCase 'case4'; $app = "$root\app"
Put "$app\hifi-desktop.exe" 'tauri'; Put "$app\LICENSE" 'old license'; Put "$app\NOTICE" 'old notice'
NewRelease $app
$h = [IO.File]::Open("$app\NOTICE", 'Open', 'Read', 'Read')
try { $r = Run $root @('/OLD=hifi-desktop.exe') } finally { $h.Close() }
Check "failure named ($r)" ($r -like '*NOTICE*')
Check 'Tauri app back' ((Text "$app\hifi-desktop.exe") -eq 'tauri' -and (Text "$app\LICENSE") -eq 'old license' -and (Text "$app\NOTICE") -eq 'old notice')
Check 'new files placed before it removed' (-not (Test-Path "$app\BitSpring.exe") -and -not (Test-Path "$app\Assets") -and -not (Test-Path "$app\bitspring-files.txt"))
Check 'staging gone, nothing in the backup' (NoBackupFiles $app)

"5. a file missing from the extraction: nothing moves"
$root = NewCase 'case5'; $app = "$root\app"
Put "$app\hifi-desktop.exe" 'tauri'; Put "$app\LICENSE" 'old license'
NewRelease $app
Remove-Item "$app\.bitspring-new\core.dll"
$r = Run $root @('/OLD=hifi-desktop.exe')
Check "failure named ($r)" ($r -like '*.bitspring-new\core.dll*')
Check 'nothing moved' ((Text "$app\hifi-desktop.exe") -eq 'tauri' -and (Text "$app\LICENSE") -eq 'old license' -and -not (Test-Path "$app\BitSpring.exe") -and -not (Test-Path "$app\.bitspring-old"))

"6. a backup left half way: put back, the rest kept until an install gets to its end"
$root = NewCase 'case6'; $app = "$root\app"
# A swap that stopped after moving core.dll and dropped.dll aside and placing a new BitSpring.exe.
Put "$app\BitSpring.exe" 'half-way exe'; Put "$app\LICENSE" 'old license'; Put "$app\NOTICE" 'old notice'
Put "$app\.bitspring-old\core.dll" 'old core'; Put "$app\.bitspring-old\dropped.dll" 'old dropped'; Put "$app\.bitspring-old\BitSpring.exe" 'old exe'
List "$app\bitspring-files.txt" @('BitSpring.exe', 'core.dll', 'dropped.dll', 'LICENSE', 'NOTICE')
NewRelease $app
$h = [IO.File]::Open("$app\LICENSE", 'Open', 'Read', 'Read')
try { $r = Run $root } finally { $h.Close() }
Check "this install fails too ($r)" ($r -like '*LICENSE*')
Check 'what was missing is back' ((Text "$app\core.dll") -eq 'old core' -and (Text "$app\dropped.dll") -eq 'old dropped')
Check 'the rest kept aside, not deleted' ((Text "$app\.bitspring-earlier-1\BitSpring.exe") -eq 'old exe')
NewRelease $app
$r = Run $root
Check "the next install gets to its end ($r)" ($r -eq '[]')
Check 'and only then the kept copies go' (-not (Test-Path "$app\.bitspring-earlier-1") -and (Gone $app) -and (Text "$app\core.dll") -eq 'new core' -and -not (Test-Path "$app\dropped.dll"))

"7. SafeListLine"
$root = NewCase 'case7'
List "$root\lines.txt" @('BitSpring.exe', 'Assets\a.png', 'Assets\', 'a..b.dll', '..', 'x\..\y', '*.dll', 'a?.dll', 'C:\x', 'x:y', '\x', '/x', '\\server\share\x', '', 'Microsoft.UI.Xaml\Assets\x.png', 'name with space.dll')
[void](Run $root @('/SAFE'))
$kept = [IO.File]::ReadAllLines("$root\kept.txt")
$want = @('[BitSpring.exe]', '[Assets\a.png]', '[Assets\]', '[]', '[]', '[]', '[]', '[]', '[]', '[]', '[]', '[]', '[]', '[]', '[Microsoft.UI.Xaml\Assets\x.png]', '[name with space.dll]')
Check "kept: $($kept -join ' ')" ($null -eq (Compare-Object $kept $want -SyncWindow 0))

"8. IsRunningFrom"
$root = NewCase 'case8'
$ping = "$root\app\ping-copy.exe"; Copy-Item "$env:SystemRoot\System32\PING.EXE" $ping
$ro = "$root\app\read-only.exe"; Copy-Item "$env:SystemRoot\System32\PING.EXE" $ro; (Get-Item $ro).IsReadOnly = $true
$p = Start-Process $ping -ArgumentList '-n', '30', '127.0.0.1' -WindowStyle Hidden -PassThru
try {
    Start-Sleep 1
    $r = Run $root @("/RUNNING=$ping")
    Check "a running program ($r)" ($r -eq '[1]')
} finally { if (-not $p.HasExited) { $p.Kill() }; $p.WaitForExit() }
$r = Run $root @("/RUNNING=$ping")
Check "the same, ended ($r)" ($r -eq '[0]')
$h = [IO.File]::Open($ping, 'Open', 'Read', 'Read')
try { $r = Run $root @("/RUNNING=$ping") } finally { $h.Close() }
Check "not running, held open without write sharing ($r)" ($r -eq '[0]')
$r = Run $root @("/RUNNING=$ro")
Check "not running, read-only ($r)" ($r -eq '[0]')
(Get-Item $ro).IsReadOnly = $false

Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $t
"failures: $fails"
if ($fails) { exit 1 }
