; The website's installer of the native Windows app (BitSpring.App, channel Website).
;
; It takes the Tauri app's place: built from Tauri's own NSIS template (tauri-bundler 2.10,
; bundle/windows/nsis/installer.nsi and utils.nsh, Apache-2.0 OR MIT) and kept to what that
; installer did for BitSpring, so that it installs over an installed Tauri copy in place, by
; hand or from the Tauri app's updater:
;   - per user, in %LOCALAPPDATA%\BitSpring (or wherever HKCU\Software\local\BitSpring says the
;     last install went), under the same uninstall key (HKCU\...\Uninstall\BitSpring) with the
;     same values, and the same shortcuts ($SMPROGRAMS\BitSpring.lnk, $DESKTOP\BitSpring.lnk)
;     carrying the same AppUserModelID (dev.local.hifi, which the website build also gives its
;     window: App.xaml.cs);
;   - the Tauri updater's arguments: /P (passive), /S (silent), /UPDATE (no shortcuts, no
;     questions), /NS (no shortcuts), /R (start the app when done) and /ARGS (its arguments);
;   - the Tauri app's program is hifi-desktop.exe, not BitSpring.exe: tauri.conf.json has no
;     mainBinaryName, so tauri-cli kept the cargo package's name (interface/rust.rs get_binaries,
;     rust/desktop.rs rename_app) and the uninstall key's MainBinaryName says so. This installer
;     deletes it (whether or not a file list is there) and points every shortcut that targets it
;     (Start, the desktop, taskbar pins) at BitSpring.exe, in update mode too, keeping their
;     AppUserModelID;
;   - closes a running BitSpring from this folder (Restart Manager, as Tauri did: either
;     program), after waiting a few seconds in update mode for the app that started the update
;     to end; unlike Tauri's, it does so right before the swap, after the extraction, and then
;     stops if a process still runs either program (running.nsh), whatever Restart Manager said;
;   - starts the app as the signed-in user, never elevated, even when the installer is
;     (run-as-user.nsh: Tauri's did so with a plugin of its own);
;   - runs the Tauri app's hooks (apps/desktop/src-tauri/nsis/hooks.nsh: the old "Hifi" install).
; What it leaves out: no reinstall page (an install always goes over the one there is), no
; WebView2 (the native app doesn't need it: only the one-time settings import uses it when it is
; there), and the uninstaller never deletes the app's data (no "Delete the application data").
;
; Every file it installs is listed in bitspring-files.txt beside them (build-installer.ps1 writes
; it): the next install and the uninstaller remove exactly those, so nothing a release drops is
; left behind, and nothing else in the folder is touched. A line of it that could reach outside
; the folder or name more than one file is skipped (files.nsh, SafeListLine).
;
; Nothing old goes before everything new is there: the app is extracted into a folder of its own
; (.bitspring-new) first, then swapped in by renames, the old files kept aside (.bitspring-old)
; until every new one is in place, and moved back should one not move (files.nsh, SwapInFiles).
; A failed install leaves the app that was there as it was.
;
; makensis /DVERSION=0.28.0 /DSOURCE=<the published app> /DOUTFILE=<installer.exe> installer.nsi
; (build-installer.ps1 does all of it.)

Unicode true
ManifestDPIAware true
ManifestDPIAwareness PerMonitorV2
SetCompressor /SOLID lzma

!macro BITSPRING_REQUIRE name
  !ifndef ${name}
    !error "Give /D${name}= (build-installer.ps1 does)"
  !endif
!macroend
!insertmacro BITSPRING_REQUIRE VERSION
!insertmacro BITSPRING_REQUIRE SOURCE
!insertmacro BITSPRING_REQUIRE OUTFILE

!include MUI2.nsh
!include LogicLib.nsh
!include FileFunc.nsh
!include TextFunc.nsh
!include WordFunc.nsh
!include x64.nsh
!include "Win\COM.nsh"
!include "Win\Propkey.nsh"
!include "Win\RestartManager.nsh"
; The Tauri app's hooks: NSIS_HOOK_PREINSTALL removes an install from the time BitSpring was Hifi.
!include "..\..\desktop\src-tauri\nsis\hooks.nsh"

!define PRODUCTNAME "BitSpring"
!define MAINBINARYNAME "BitSpring"
; The Tauri app's identifier: its shortcuts' AppUserModelID, and its data folders' name.
!define BUNDLEID "dev.local.hifi"
; Tauri's manufacturer for that identifier (its second part): where the install location is kept.
!define MANUFACTURER "local"
!define PUBLISHER "BitSpring"
!define UNINSTKEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\${PRODUCTNAME}"
!define MANUKEY "Software\${MANUFACTURER}"
!define MANUPRODUCTKEY "${MANUKEY}\${PRODUCTNAME}"
!define FILELIST "bitspring-files.txt"
; In the install folder while installing: the new files, extracted, and the old ones, kept aside.
!define STAGING ".bitspring-new"
!define BACKUP ".bitspring-old"
; (What an install that stopped half way left in BACKUP, kept until one gets to its end.)
!define EARLIER ".bitspring-earlier-"
!define ICON "..\..\desktop\src-tauri\icons\icon.ico"
; The Tauri app's program (the cargo package's name: see above).
!define TAURIBINARY "hifi-desktop.exe"
; Where Windows keeps the taskbar's pins (shortcuts, whatever their names).
!define TASKBARPINS "$APPDATA\Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar"

Var PassiveMode
Var UpdateMode
Var NoShortcutMode
; 1 when there is an install to go over (the uninstall key names one).
Var Installed
; The program the install there registered (the uninstall key's MainBinaryName), "" if none.
Var OldMainBinaryName

Name "${PRODUCTNAME}"
BrandingText "${PRODUCTNAME} ${VERSION}"
OutFile "${OUTFILE}"
RequestExecutionLevel user
; (No InstallDir: .onInit picks the previous install's folder, else %LOCALAPPDATA%\BitSpring.)

VIProductVersion "${VERSION}.0"
VIAddVersionKey "ProductName" "${PRODUCTNAME}"
VIAddVersionKey "FileDescription" "${PRODUCTNAME}"
VIAddVersionKey "CompanyName" "${PUBLISHER}"
VIAddVersionKey "LegalCopyright" ""
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "ProductVersion" "${VERSION}"

!define MUI_ICON "${ICON}"
!define MUI_UNICON "${ICON}"

; The language the installer last ran in (Tauri's place for it).
!define MUI_LANGDLL_REGISTRY_ROOT "HKCU"
!define MUI_LANGDLL_REGISTRY_KEY "${MANUPRODUCTKEY}"
!define MUI_LANGDLL_REGISTRY_VALUENAME "Installer Language"

; 1. Welcome
!define MUI_PAGE_CUSTOMFUNCTION_PRE SkipIfPassive
!insertmacro MUI_PAGE_WELCOME
; 2. Where to, only for a first install (an update goes where the app is)
!define MUI_PAGE_CUSTOMFUNCTION_PRE SkipIfPassiveOrInstalled
!insertmacro MUI_PAGE_DIRECTORY
; 3. Installing
!insertmacro MUI_PAGE_INSTFILES
; 4. Done: a desktop shortcut if wanted, and the app
!define MUI_FINISHPAGE_NOAUTOCLOSE
!define MUI_FINISHPAGE_SHOWREADME
!define MUI_FINISHPAGE_SHOWREADME_TEXT "$(createDesktop)"
!define MUI_FINISHPAGE_SHOWREADME_FUNCTION CreateOrUpdateDesktopShortcut
!define MUI_FINISHPAGE_RUN
!define MUI_FINISHPAGE_RUN_FUNCTION RunMainBinary
!define MUI_PAGE_CUSTOMFUNCTION_PRE SkipIfPassive
!insertmacro MUI_PAGE_FINISH

; The uninstaller: confirm (unless passive), then uninstall.
!define MUI_PAGE_CUSTOMFUNCTION_PRE un.SkipIfPassive
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES

; The Tauri installer's 24 languages: its own strings for 17 (languages\, copied from
; tauri-bundler), the Tauri app's for the 7 Tauri has none for. English first: the default.
!macro BITSPRING_LANGUAGE name file
  !insertmacro MUI_LANGUAGE "${name}"
  !include /CHARSET=UTF8 "${file}"
!macroend
!insertmacro BITSPRING_LANGUAGE "English" "languages\English.nsh"
!insertmacro BITSPRING_LANGUAGE "German" "languages\German.nsh"
!insertmacro BITSPRING_LANGUAGE "French" "languages\French.nsh"
!insertmacro BITSPRING_LANGUAGE "Spanish" "languages\Spanish.nsh"
!insertmacro BITSPRING_LANGUAGE "Italian" "languages\Italian.nsh"
!insertmacro BITSPRING_LANGUAGE "PortugueseBR" "languages\PortugueseBR.nsh"
!insertmacro BITSPRING_LANGUAGE "Dutch" "languages\Dutch.nsh"
!insertmacro BITSPRING_LANGUAGE "Swedish" "languages\Swedish.nsh"
!insertmacro BITSPRING_LANGUAGE "Danish" "..\..\desktop\src-tauri\nsis\Danish.nsh"
!insertmacro BITSPRING_LANGUAGE "Norwegian" "languages\Norwegian.nsh"
!insertmacro BITSPRING_LANGUAGE "Finnish" "..\..\desktop\src-tauri\nsis\Finnish.nsh"
!insertmacro BITSPRING_LANGUAGE "Polish" "..\..\desktop\src-tauri\nsis\Polish.nsh"
!insertmacro BITSPRING_LANGUAGE "Czech" "..\..\desktop\src-tauri\nsis\Czech.nsh"
!insertmacro BITSPRING_LANGUAGE "Hungarian" "..\..\desktop\src-tauri\nsis\Hungarian.nsh"
!insertmacro BITSPRING_LANGUAGE "Romanian" "..\..\desktop\src-tauri\nsis\Romanian.nsh"
!insertmacro BITSPRING_LANGUAGE "Greek" "..\..\desktop\src-tauri\nsis\Greek.nsh"
!insertmacro BITSPRING_LANGUAGE "Turkish" "languages\Turkish.nsh"
!insertmacro BITSPRING_LANGUAGE "Ukrainian" "languages\Ukrainian.nsh"
!insertmacro BITSPRING_LANGUAGE "Russian" "languages\Russian.nsh"
!insertmacro BITSPRING_LANGUAGE "Arabic" "languages\Arabic.nsh"
!insertmacro BITSPRING_LANGUAGE "SimpChinese" "languages\SimpChinese.nsh"
!insertmacro BITSPRING_LANGUAGE "TradChinese" "languages\TradChinese.nsh"
!insertmacro BITSPRING_LANGUAGE "Japanese" "languages\Japanese.nsh"
!insertmacro BITSPRING_LANGUAGE "Korean" "languages\Korean.nsh"
!insertmacro MUI_RESERVEFILE_LANGDLL

; Per user, the 64-bit registry view (Tauri's SetContext for currentUser and x64).
!macro SetContext
  SetShellVarContext current
  ${If} ${RunningX64}
    SetRegView 64
  ${EndIf}
!macroend


; Up to ten seconds for the program `file` to end, if it runs. $0: 1 if it still does. Uses
; $R5, $R9 and IsRunningFrom's.
!macro WaitForExit file
  StrCpy $0 0
  ${If} ${FileExists} "${file}"
    StrCpy $R9 "${file}"
    StrCpy $R5 0
    ${Do}
      !ifdef __UNINSTALL__
        Call un.IsRunningFrom
      !else
        Call IsRunningFrom
      !endif
      ${IfThen} $0 = 0 ${|} ${ExitDo} ${|}
      IntOp $R5 $R5 + 1
      ${IfThen} $R5 >= 20 ${|} ${ExitDo} ${|}
      Sleep 500
    ${Loop}
  ${EndIf}
!macroend

; Stops the install ($R1: appRunning's text) if the program `file` still runs after up to ten
; seconds. The proof that nothing runs from the folder, whatever Restart Manager could say.
!macro AbortIfRunning file
  !insertmacro WaitForExit "${file}"
  ${IfThen} $0 = 1 ${|} Abort $R1 ${|}
!macroend

; Closes BitSpring if it runs from this folder, either program: this one or the Tauri app's
; (Tauri's CheckIfAppIsRunning, with its strings). In update mode the app that started the
; update is on its way out: a few seconds for it first. When Restart Manager can't help (no
; session, say, while another installer holds it; a program it can't register; a list it can't
; get), it is passed over, as in Tauri's. Then, unlike Tauri's, each program is checked not to
; run from the folder (the processes' own paths: AbortIfRunning), whatever Restart Manager said;
; the install stops if one does.
!macro CheckIfAppIsRunning
  !define UniqueID ${__LINE__}
  ${If} $UpdateMode = 1
    !insertmacro WaitForExit "$INSTDIR\${MAINBINARYNAME}.exe"
    !insertmacro WaitForExit "$INSTDIR\${TAURIBINARY}"
    ${If} $OldMainBinaryName != ""
      !insertmacro WaitForExit "$INSTDIR\$OldMainBinaryName"
    ${EndIf}
  ${EndIf}

  ${WordReplace} "$(appRunning)" "{{product_name}}" "${PRODUCTNAME}" "+" $R1
  ${WordReplace} "$(appRunningOkKill)" "{{product_name}}" "${PRODUCTNAME}" "+" $R2
  ${WordReplace} "$(failedToKillApp)" "{{product_name}}" "${PRODUCTNAME}" "+" $R3

  !insertmacro RestartManager_StartSession $R0
  ${If} $R0 != ""
    ; Every program the folder has held: what runs any of them is what has to close. (A program
    ; that isn't there registers all the same.) $R6: 0 while every one registered.
    !insertmacro RestartManager_RegisterFile $R0 "$INSTDIR\${MAINBINARYNAME}.exe"
    StrCpy $R6 $0
    !insertmacro RestartManager_RegisterFile $R0 "$INSTDIR\${TAURIBINARY}"
    ${IfThen} $0 != 0 ${|} StrCpy $R6 $0 ${|}
    ${If} $OldMainBinaryName != ""
    ${AndIf} $OldMainBinaryName != "${MAINBINARYNAME}.exe"
    ${AndIf} $OldMainBinaryName != "${TAURIBINARY}"
      !insertmacro RestartManager_RegisterFile $R0 "$INSTDIR\$OldMainBinaryName"
      ${IfThen} $0 != 0 ${|} StrCpy $R6 $0 ${|}
    ${EndIf}
    ${If} $R6 = 0
      System::Call 'RSTRTMGR::RmGetList(i R0, *i .r1, *i .r2, p 0, *i .r3) i .r0'
      ; ERROR_MORE_DATA (234): something runs them. (0: nothing does; anything else: Restart
      ; Manager can't tell, and AbortIfRunning below has the last word.)
      ${If} $0 = 234
        IfSilent kill_${UniqueID} 0
        ${IfThen} $PassiveMode != 1 ${|} MessageBox MB_OKCANCEL $R2 IDOK kill_${UniqueID} IDCANCEL cancel_${UniqueID} ${|}
        kill_${UniqueID}:
          System::Call 'RSTRTMGR::RmShutdown(i R0, i ${RmForceShutdown}, p 0) i .r0'
          ${If} $0 = 0
            Goto done_${UniqueID}
          ${EndIf}
          !insertmacro RestartManager_EndSession $R0
          IfSilent 0 +2
            Abort
          Abort $R3
        cancel_${UniqueID}:
          !insertmacro RestartManager_EndSession $R0
          Abort $R1
        done_${UniqueID}:
      ${EndIf}
    ${EndIf}
    !insertmacro RestartManager_EndSession $R0
  ${EndIf}

  !insertmacro AbortIfRunning "$INSTDIR\${MAINBINARYNAME}.exe"
  !insertmacro AbortIfRunning "$INSTDIR\${TAURIBINARY}"
  ${If} $OldMainBinaryName != ""
    !insertmacro AbortIfRunning "$INSTDIR\$OldMainBinaryName"
  ${EndIf}
  !undef UniqueID
!macroend

; Removes what the last install put here (its bitspring-files.txt): files, then their folders
; when empty, deepest first. Folders are the lines ending in a backslash. (The uninstaller's: an
; install swaps files instead, files.nsh.)
!macro RemoveListedFiles
  ClearErrors
  FileOpen $R8 "$INSTDIR\${FILELIST}" r
  ${IfNot} ${Errors}
    ${Do}
      ClearErrors
      FileRead $R8 $R7
      ${IfThen} ${Errors} ${|} ${ExitDo} ${|}
      ${TrimNewLines} "$R7" $R7
      !insertmacro SafeListLine $R7
      ${If} $R7 != ""
        StrCpy $R6 $R7 1 -1
        ${If} $R6 == "\"
          StrCpy $R7 $R7 -1
          RMDir "$INSTDIR\$R7"
        ${Else}
          Delete "$INSTDIR\$R7"
        ${EndIf}
      ${EndIf}
    ${Loop}
    FileClose $R8
    Delete "$INSTDIR\${FILELIST}"
  ${EndIf}
!macroend

!include "shortcuts.nsh"
!include "files.nsh"
!include "run-as-user.nsh"
!include "running.nsh"

Function .onInit
  ${GetOptions} $CMDLINE "/P" $PassiveMode
  ${IfNot} ${Errors}
    StrCpy $PassiveMode 1
  ${EndIf}
  ${GetOptions} $CMDLINE "/NS" $NoShortcutMode
  ${IfNot} ${Errors}
    StrCpy $NoShortcutMode 1
  ${EndIf}
  ${GetOptions} $CMDLINE "/UPDATE" $UpdateMode
  ${IfNot} ${Errors}
    StrCpy $UpdateMode 1
  ${EndIf}

  !insertmacro SetContext

  ; Where the app is (Tauri kept it there), else where Tauri put it first. /D= wins over both.
  ${If} $INSTDIR == ""
    StrCpy $INSTDIR "$LOCALAPPDATA\${PRODUCTNAME}"
    ReadRegStr $4 HKCU "${MANUPRODUCTKEY}" ""
    ${IfThen} $4 != "" ${|} StrCpy $INSTDIR $4 ${|}
  ${EndIf}

  StrCpy $Installed 0
  ReadRegStr $R0 HKCU "${UNINSTKEY}" "UninstallString"
  ${IfThen} $R0 != "" ${|} StrCpy $Installed 1 ${|}
  ; (Read before Install writes ours over it.) A name in the folder, or none.
  ReadRegStr $OldMainBinaryName HKCU "${UNINSTKEY}" "MainBinaryName"
  !insertmacro SafeListLine $OldMainBinaryName
  StrCpy $R0 $OldMainBinaryName 1 -1
  ${IfThen} $R0 == "\" ${|} StrCpy $OldMainBinaryName "" ${|}

  ; No downgrades without someone to ask (Tauri's rule for silent, passive and update).
  ${If} ${Silent}
  ${OrIf} $PassiveMode = 1
  ${OrIf} $UpdateMode = 1
    ReadRegStr $R0 HKCU "${UNINSTKEY}" "DisplayVersion"
    ${If} $R0 != ""
      ; 2: the installed version is the newer.
      ${VersionCompare} "${VERSION}" "$R0" $R1
      ${If} $R1 = 2
        ${If} ${Silent}
          System::Call 'kernel32::AttachConsole(i -1)i.r0'
          ${If} $0 <> 0
            System::Call 'kernel32::GetStdHandle(i -11)i.r0'
            FileWrite $0 "$(silentDowngrades)"
          ${EndIf}
        ${Else}
          MessageBox MB_ICONSTOP "$(silentDowngrades)"
        ${EndIf}
        Abort
      ${EndIf}
    ${EndIf}
  ${EndIf}
FunctionEnd

Section Install SecInstall
  SetOutPath $INSTDIR

  !insertmacro NSIS_HOOK_PREINSTALL

  ; What an install that didn't get to its end may have left: its new files go, its old ones
  ; come back (files.nsh, RecoverBackup; nothing old is deleted here).
  RMDir /r "$INSTDIR\${STAGING}"
  Call RecoverBackup

  ; Room for the whole app beside the one there (which goes only once this one is all out).
  SectionGetSize ${SecInstall} $0
  StrCpy $3 $INSTDIR
  System::Call 'kernel32::GetDiskFreeSpaceExW(w r3, *l .r1, p 0, p 0) i .r2'
  ${If} $2 <> 0
    System::Int64Op $1 / 1024
    Pop $1
    System::Int64Op $1 < $0
    Pop $2
    ${If} $2 <> 0
      Abort "$(^SpaceRequired)$0 KB, $(^SpaceAvailable)$1 KB"
    ${EndIf}
  ${EndIf}

  ; The app (the published folder, bitspring-files.txt among it), into a folder of its own.
  SetOutPath "$INSTDIR\${STAGING}"
  ClearErrors
  File /r "${SOURCE}\*.*"
  ${If} ${Errors}
    SetOutPath $INSTDIR
    RMDir /r "$INSTDIR\${STAGING}"
    Abort "$(^CantWrite)$INSTDIR\${STAGING}"
  ${EndIf}
  SetOutPath $INSTDIR

  ; Only now, right before the swap, BitSpring is closed and checked not to run: one started
  ; while the app was being extracted would otherwise keep running from the backup folder
  ; (Windows lets a running program be renamed).
  !insertmacro CheckIfAppIsRunning

  ; Then in place of what the last install left: this installer's list, the Tauri app's program
  ; (hifi-desktop.exe, under the name it was registered with) and whatever has a new file's name
  ; (the Tauri app's two resources). Undone, should anything not move.
  InitPluginsDir
  Call SwapInFiles
  ${If} $SwapFailed != ""
    RMDir /r "$INSTDIR\${STAGING}"
    Abort "$(^CantWrite)$SwapFailed"
  ${EndIf}

  WriteUninstaller "$INSTDIR\uninstall.exe"

  ; The shortcuts to the Tauri app's program, now gone, go to this one: every mode, update
  ; included (the user's shortcuts and pins stay where they are, they only change program).
  Call RetargetShortcuts

  ; Tauri's registry: where it is, and Apps & features.
  WriteRegStr HKCU "${MANUPRODUCTKEY}" "" $INSTDIR
  WriteRegStr HKCU "${UNINSTKEY}" "MainBinaryName" "${MAINBINARYNAME}.exe"
  WriteRegStr HKCU "${UNINSTKEY}" "DisplayName" "${PRODUCTNAME}"
  WriteRegStr HKCU "${UNINSTKEY}" "DisplayIcon" "$\"$INSTDIR\${MAINBINARYNAME}.exe$\""
  WriteRegStr HKCU "${UNINSTKEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${UNINSTKEY}" "Publisher" "${PUBLISHER}"
  WriteRegStr HKCU "${UNINSTKEY}" "InstallLocation" "$\"$INSTDIR$\""
  WriteRegStr HKCU "${UNINSTKEY}" "UninstallString" "$\"$INSTDIR\uninstall.exe$\""
  WriteRegDWORD HKCU "${UNINSTKEY}" "NoModify" "1"
  WriteRegDWORD HKCU "${UNINSTKEY}" "NoRepair" "1"
  ${GetSize} "$INSTDIR" "/S=0K /G=0" $0 $1 $2
  IntFmt $0 "0x%08X" $0
  WriteRegDWORD HKCU "${UNINSTKEY}" "EstimatedSize" "$0"

  Call CreateOrUpdateStartMenuShortcut
  ; Passive and silent installs have no finish page to ask on.
  ${If} $PassiveMode = 1
  ${OrIf} ${Silent}
    Call CreateOrUpdateDesktopShortcut
  ${EndIf}

  ${If} $PassiveMode = 1
    SetAutoClose true
  ${EndIf}
SectionEnd

Function .onInstSuccess
  ; /R: start the app again (only passive and silent: the finish page asks otherwise).
  ${If} $PassiveMode = 1
  ${OrIf} ${Silent}
    ${GetOptions} $CMDLINE "/R" $R0
    ${IfNot} ${Errors}
      ${GetOptions} $CMDLINE "/ARGS" $R1
      StrCpy $R0 "$INSTDIR\${MAINBINARYNAME}.exe"
      Call RunAsUser
    ${EndIf}
  ${EndIf}
FunctionEnd

; An install that stopped (an Abort, or a file NSIS couldn't extract and was told to give up on)
; may leave the new files' folder; the app there was left as it was, or put back.
Function .onInstFailed
  RMDir /r "$INSTDIR\${STAGING}"
FunctionEnd

Function RunMainBinary
  StrCpy $R0 "$INSTDIR\${MAINBINARYNAME}.exe"
  StrCpy $R1 ""
  Call RunAsUser
FunctionEnd

Function SkipIfPassive
  ${IfThen} $PassiveMode = 1 ${|} Abort ${|}
FunctionEnd

Function SkipIfPassiveOrInstalled
  ${IfThen} $PassiveMode = 1 ${|} Abort ${|}
  ${IfThen} $Installed = 1 ${|} Abort ${|}
FunctionEnd

; Start's and the desktop's BitSpring.lnk, and every taskbar pin, when they start the Tauri
; app's program (hifi-desktop.exe, or whatever the uninstall key named).
Function RetargetShortcuts
  StrCpy $R9 "$SMPROGRAMS\${PRODUCTNAME}.lnk"
  Call RetargetShortcut
  StrCpy $R9 "$DESKTOP\${PRODUCTNAME}.lnk"
  Call RetargetShortcut
  ClearErrors
  FindFirst $R7 $R8 "${TASKBARPINS}\*.lnk"
  ${DoWhile} $R8 != ""
    StrCpy $R9 "${TASKBARPINS}\$R8"
    Call RetargetShortcut
    ClearErrors
    FindNext $R7 $R8
    ${IfThen} ${Errors} ${|} ${ExitDo} ${|}
  ${Loop}
  FindClose $R7
FunctionEnd

; $R9: the shortcut. Its AppUserModelID is set again when it changes (Tauri's, dev.local.hifi).
Function RetargetShortcut
  ${IfNot} ${FileExists} $R9
    Return
  ${EndIf}
  !insertmacro RetargetShortcut "$R9" "$INSTDIR\${TAURIBINARY}" "$INSTDIR\${MAINBINARYNAME}.exe"
  ${If} $OldMainBinaryName != ""
  ${AndIf} $OldMainBinaryName != "${MAINBINARYNAME}.exe"
  ${AndIf} $OldMainBinaryName != "${TAURIBINARY}"
    !insertmacro RetargetShortcut "$R9" "$INSTDIR\$OldMainBinaryName" "$INSTDIR\${MAINBINARYNAME}.exe"
  ${EndIf}
  !insertmacro IsShortcutTarget "$R9" "$INSTDIR\${MAINBINARYNAME}.exe"
  Pop $0
  ${If} $0 = 1
    !insertmacro SetLnkAppUserModelId "$R9"
  ${EndIf}
FunctionEnd

Function CreateOrUpdateStartMenuShortcut
  ; Not on an update, nor with /NS: the user's shortcuts (and pins) stay as they are.
  ${If} $UpdateMode = 1
  ${OrIf} $NoShortcutMode = 1
    Return
  ${EndIf}
  CreateShortcut "$SMPROGRAMS\${PRODUCTNAME}.lnk" "$INSTDIR\${MAINBINARYNAME}.exe"
  !insertmacro SetLnkAppUserModelId "$SMPROGRAMS\${PRODUCTNAME}.lnk"
FunctionEnd

Function CreateOrUpdateDesktopShortcut
  ${If} $UpdateMode = 1
  ${OrIf} $NoShortcutMode = 1
    Return
  ${EndIf}
  CreateShortcut "$DESKTOP\${PRODUCTNAME}.lnk" "$INSTDIR\${MAINBINARYNAME}.exe"
  !insertmacro SetLnkAppUserModelId "$DESKTOP\${PRODUCTNAME}.lnk"
FunctionEnd

Function un.onInit
  !insertmacro SetContext
  !insertmacro MUI_UNGETLANGUAGE
  ${GetOptions} $CMDLINE "/P" $PassiveMode
  ${IfNot} ${Errors}
    StrCpy $PassiveMode 1
  ${EndIf}
  ${GetOptions} $CMDLINE "/UPDATE" $UpdateMode
  ${IfNot} ${Errors}
    StrCpy $UpdateMode 1
  ${EndIf}
FunctionEnd

Function un.SkipIfPassive
  ${IfThen} $PassiveMode = 1 ${|} Abort ${|}
FunctionEnd

Section Uninstall
  !insertmacro CheckIfAppIsRunning

  ; The app's files and nothing else: its settings, library and playlists live elsewhere
  ; (%APPDATA% and %LOCALAPPDATA%\dev.local.hifi) and stay, as with the Tauri app.
  !insertmacro RemoveListedFiles
  Delete "$INSTDIR\uninstall.exe"
  ; (An install that didn't get to its end may have left these: the app is going, all of it.)
  RMDir /r "$INSTDIR\${STAGING}"
  RMDir /r "$INSTDIR\${BACKUP}"
  Call un.RemoveEarlierBackups
  RMDir "$INSTDIR"

  ${If} $UpdateMode <> 1
    !insertmacro DeleteAppUserModelId
    !insertmacro IsShortcutTarget "$SMPROGRAMS\${PRODUCTNAME}.lnk" "$INSTDIR\${MAINBINARYNAME}.exe"
    Pop $0
    ${If} $0 = 1
      !insertmacro UnpinShortcut "$SMPROGRAMS\${PRODUCTNAME}.lnk"
      Delete "$SMPROGRAMS\${PRODUCTNAME}.lnk"
    ${EndIf}
    !insertmacro IsShortcutTarget "$DESKTOP\${PRODUCTNAME}.lnk" "$INSTDIR\${MAINBINARYNAME}.exe"
    Pop $0
    ${If} $0 = 1
      !insertmacro UnpinShortcut "$DESKTOP\${PRODUCTNAME}.lnk"
      Delete "$DESKTOP\${PRODUCTNAME}.lnk"
    ${EndIf}
    ; (Tauri's: a start-at-login entry, should there be one.)
    DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "${PRODUCTNAME}"
    ; Where the app was and the installer's language (Tauri's clean-up of its key): an install
    ; after this one starts afresh, in %LOCALAPPDATA%\BitSpring. The app's data stays.
    DeleteRegValue HKCU "${MANUPRODUCTKEY}" "Installer Language"
    DeleteRegKey HKCU "${MANUPRODUCTKEY}"
    DeleteRegKey /ifempty HKCU "${MANUKEY}"
  ${EndIf}

  DeleteRegKey HKCU "${UNINSTKEY}"

  ${If} $PassiveMode = 1
  ${OrIf} $UpdateMode = 1
    SetAutoClose true
  ${EndIf}
SectionEnd
