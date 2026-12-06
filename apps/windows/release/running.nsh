; Whether a program runs, for the website installer (installer.nsi: WaitForExit, AbortIfRunning),
; apart so that a test can drive it. Needs LogicLib.

; $0: 1 when a process runs the program $R9 (a full path), else 0. Asked of the processes
; themselves (their image's path), not of the file: Windows lets a running program be renamed,
; and a write-open fails as well for a read-only file or one some other program holds. Uses
; $1-$8. (One for the installer, one for the uninstaller.)
!macro IS_RUNNING_FROM prefix
Function ${prefix}IsRunningFrom
  StrCpy $0 0
  ; The path as Windows gives a process's (long names).
  System::Call 'kernel32::GetLongPathNameW(w R9, w .r8, i ${NSIS_MAX_STRLEN}) i .r1'
  ${IfThen} $1 = 0 ${|} StrCpy $8 $R9 ${|}
  ; Up to 4096 process ids.
  System::Alloc 16384
  Pop $2
  System::Call 'kernel32::K32EnumProcesses(p r2, i 16384, *i .r3) i .r1'
  ${If} $1 <> 0
    IntOp $3 $3 / 4
    StrCpy $4 0
    ${DoWhile} $4 < $3
      IntOp $5 $4 * 4
      IntPtrOp $5 $2 + $5
      System::Call '*$5(i .r6)'
      ; PROCESS_QUERY_LIMITED_INFORMATION
      System::Call 'kernel32::OpenProcess(i 0x1000, i 0, i r6) p .r7'
      ${If} $7 P<> 0
        StrCpy $1 ${NSIS_MAX_STRLEN}
        System::Call 'kernel32::QueryFullProcessImageNameW(p r7, i 0, w .r6, *i r1) i .r5'
        System::Call 'kernel32::CloseHandle(p r7)'
        ${If} $5 <> 0
        ${AndIf} $6 == $8
          StrCpy $0 1
          ${ExitDo}
        ${EndIf}
      ${EndIf}
      IntOp $4 $4 + 1
    ${Loop}
  ${EndIf}
  System::Free $2
FunctionEnd
!macroend
!insertmacro IS_RUNNING_FROM ""
!ifndef RUNNING_NSH_NO_UNINSTALLER
  !insertmacro IS_RUNNING_FROM "un."
!endif
