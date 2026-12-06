; Starting the app from the website installer (installer.nsi) as the signed-in user, never with
; the installer's own rights; apart so that a test can drive it. Needs LogicLib and FileFunc.
;
; The installer asks for no rights (RequestExecutionLevel user), but it may still run elevated:
; someone ran it as administrator, or an elevated program started it. An app it then started
; with Exec would run elevated too: no drag and drop from Explorer, its files written with an
; administrator's rights. Tauri's installer used its own plugin for this
; (nsis_tauri_utils::RunAsUser), which isn't part of NSIS and isn't here; this does the same
; with the System plugin alone.

!if ${NSIS_PTR_SIZE} != 4
  !error "run-as-user.nsh lays out STARTUPINFOEXW for a 32-bit installer"
!endif

; $0: 1 when this installer runs elevated by UAC, the signed-in user having an unelevated token
; besides (TokenElevationTypeFull); else 0: not elevated, or no other token to be had (UAC off,
; the built-in Administrator), where Exec gives what there is, as ever.
Function IsElevated
  StrCpy $0 0
  System::Call 'kernel32::GetCurrentProcess() p .r1'
  ; TOKEN_QUERY
  System::Call 'advapi32::OpenProcessToken(p r1, i 8, *p .r2) i .r3'
  ${If} $3 <> 0
    ; TokenElevationType (18): 1 default, 2 full (elevated), 3 limited.
    System::Call 'advapi32::GetTokenInformation(p r2, i 18, *i .r4, i 4, *i .r5) i .r3'
    ${If} $3 <> 0
    ${AndIf} $4 = 2
      StrCpy $0 1
    ${EndIf}
    System::Call 'kernel32::CloseHandle(p r2)'
  ${EndIf}
FunctionEnd

; Starts the program $R0 with the arguments $R1 as a child of the desktop's shell (Explorer), so
; that it gets the shell's token, the signed-in user's unelevated one, not this installer's
; (PROC_THREAD_ATTRIBUTE_PARENT_PROCESS, as nsis_tauri_utils::RunAsUser does). $0: 1 when it
; started. Uses $0-$9.
Function ExecAsShellChild
  StrCpy $0 0
  System::Call 'user32::GetShellWindow() p .r2'
  ${If} $2 P= 0
    Return
  ${EndIf}
  System::Call 'user32::GetWindowThreadProcessId(p r2, *i .r3)'
  ; PROCESS_CREATE_PROCESS: what being made a parent takes.
  System::Call 'kernel32::OpenProcess(i 0x80, i 0, i r3) p .r4'
  ${If} $4 P= 0
    Return
  ${EndIf}
  ; A one-attribute list: the shell's handle as the parent.
  System::Call 'kernel32::InitializeProcThreadAttributeList(p 0, i 1, i 0, *p .r5)'
  System::Alloc $5
  Pop $6
  System::Call 'kernel32::InitializeProcThreadAttributeList(p r6, i 1, i 0, *p r5) i .r7'
  ${If} $7 <> 0
    System::Call '*(p r4) p .r8'
    ; PROC_THREAD_ATTRIBUTE_PARENT_PROCESS, the size of a HANDLE.
    System::Call 'kernel32::UpdateProcThreadAttribute(p r6, i 0, p 0x20000, p r8, p ${NSIS_PTR_SIZE}, p 0, p 0) i .r7'
    ${If} $7 <> 0
      ; STARTUPINFOEXW, 32-bit: STARTUPINFOW's 68 bytes (all 0 but cb), then the list.
      System::Call '*(i 72, i 0, i 0, i 0, i 0, i 0, i 0, i 0, i 0, i 0, i 0, i 0, i 0, i 0, i 0, i 0, i 0, p r6) p .r9'
      ; PROCESS_INFORMATION
      System::Call '*(p 0, p 0, i 0, i 0) p .r3'
      StrCpy $2 '"$R0" $R1'
      ${GetParent} "$R0" $7
      ; EXTENDED_STARTUPINFO_PRESENT; the program's folder as its working folder. No environment
      ; of its own (NULL): it gets the installer's, as with nsis_tauri_utils::RunAsUser.
      System::Call 'kernel32::CreateProcessW(p 0, w r2, p 0, p 0, i 0, i 0x80000, p 0, w r7, p r9, p r3) i .r1'
      ${If} $1 <> 0
        System::Call '*$3(p .r7, p .r2)'
        System::Call 'kernel32::CloseHandle(p r7)'
        System::Call 'kernel32::CloseHandle(p r2)'
        StrCpy $0 1
      ${EndIf}
      System::Free $3
      System::Free $9
    ${EndIf}
    System::Call 'kernel32::DeleteProcThreadAttributeList(p r6)'
    System::Free $8
  ${EndIf}
  System::Free $6
  System::Call 'kernel32::CloseHandle(p r4)'
FunctionEnd

; Starts the program $R0 with the arguments $R1 as the signed-in user. Not elevated: Exec, as
; ever. Elevated: as the shell's child (above); should that fail, explorer.exe is asked to start
; it, which hands it to the running shell, unelevated (without its arguments that way: a start
; without them beats one with the installer's rights).
Function RunAsUser
  Call IsElevated
  ${If} $0 = 0
    Exec '"$R0" $R1'
    Return
  ${EndIf}
  Call ExecAsShellChild
  ${If} $0 <> 1
    Exec '"$WINDIR\explorer.exe" "$R0"'
  ${EndIf}
FunctionEnd
