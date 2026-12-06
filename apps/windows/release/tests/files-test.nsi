; A small program that drives the installer's helpers (files.nsh, running.nsh) on a folder given
; with /D=, never the installer itself. files-test.ps1 builds and runs it; see there.
;   (no option)     RecoverBackup, then SwapInFiles, as the install does; writes [$SwapFailed]
;   /OLD=<name>     what the uninstall key's MainBinaryName would say
;   /SAFE           SafeListLine over ..\lines.txt into ..\kept.txt
;   /RUNNING=<path> IsRunningFrom; writes [$0]
; The outcome goes to $INSTDIR\..\result.txt.
Unicode true
RequestExecutionLevel user
SilentInstall silent
OutFile "${OUTFILE}"
Name "files-test"

!include LogicLib.nsh
!include FileFunc.nsh
!include TextFunc.nsh

!define FILELIST "bitspring-files.txt"
!define TAURIBINARY "hifi-desktop.exe"
!define MAINBINARYNAME "BitSpring"
!define STAGING ".bitspring-new"
!define BACKUP ".bitspring-old"
!define EARLIER ".bitspring-earlier-"
Var OldMainBinaryName

; (This program has no uninstaller.)
!define FILES_NSH_NO_UNINSTALLER
!define RUNNING_NSH_NO_UNINSTALLER
!include "..\files.nsh"
!include "..\running.nsh"

Section
  ${GetParent} "$INSTDIR" $9
  FileOpen $8 "$9\result.txt" w

  ${GetOptions} $CMDLINE "/SAFE" $0
  ${IfNot} ${Errors}
    FileOpen $5 "$9\lines.txt" r
    FileOpen $6 "$9\kept.txt" w
    ${Do}
      ClearErrors
      FileRead $5 $7
      ${IfThen} ${Errors} ${|} ${ExitDo} ${|}
      ${TrimNewLines} "$7" $7
      !insertmacro SafeListLine $7
      FileWrite $6 "[$7]$\r$\n"
    ${Loop}
    FileClose $5
    FileClose $6
    FileClose $8
    Return
  ${EndIf}

  ${GetOptions} $CMDLINE "/RUNNING=" $R9
  ${IfNot} ${Errors}
    Push $8
    Call IsRunningFrom
    Pop $8
    FileWrite $8 "[$0]"
    FileClose $8
    Return
  ${EndIf}

  ${GetOptions} $CMDLINE "/OLD=" $OldMainBinaryName
  ${IfThen} ${Errors} ${|} StrCpy $OldMainBinaryName "" ${|}
  InitPluginsDir
  Push $8
  Call RecoverBackup
  Call SwapInFiles
  Pop $8
  FileWrite $8 "[$SwapFailed]"
  FileClose $8
SectionEnd
