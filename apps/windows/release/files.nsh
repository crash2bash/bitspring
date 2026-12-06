; File-list helpers of the website installer (installer.nsi), apart so that a test can drive them
; on a folder of its own (tests\files-test.ps1): the check on a line of bitspring-files.txt, and
; the install's swap of the old files for the new ones. Needs LogicLib, FileFunc (GetParent,
; Locate), TextFunc (TrimNewLines), FILELIST, TAURIBINARY, MAINBINARYNAME, STAGING, BACKUP,
; EARLIER and the Var OldMainBinaryName.

Var LineChar
Var LinePos
; The path the swap couldn't move or find, "" while all is well.
Var SwapFailed

; ${var}: a line of a file list, a path relative to $INSTDIR (a folder's ends in a backslash).
; Made "" unless it is plainly that: a line that is empty, starts with a slash or a backslash
; (the drive's root, a network path), or has "..", a wildcard (* ?) or a colon (a drive, a
; stream) in it is skipped, never deleted or moved. The list read is the last install's, in a
; folder the user can write: nothing in it may reach outside $INSTDIR or name more than one file.
!macro SafeListLine var
  StrCpy $LineChar ${var} 1
  ${If} $LineChar == "\"
  ${OrIf} $LineChar == "/"
    StrCpy ${var} ""
  ${EndIf}
  StrCpy $LinePos 0
  ${Do}
    StrCpy $LineChar ${var} 1 $LinePos
    ${IfThen} $LineChar == "" ${|} ${ExitDo} ${|}
    ${If} $LineChar == "*"
    ${OrIf} $LineChar == "?"
    ${OrIf} $LineChar == ":"
      StrCpy ${var} ""
      ${ExitDo}
    ${EndIf}
    StrCpy $LineChar ${var} 2 $LinePos
    ${If} $LineChar == ".."
      StrCpy ${var} ""
      ${ExitDo}
    ${EndIf}
    IntOp $LinePos $LinePos + 1
  ${Loop}
!macroend

; Calls the function at the address in $R1 with $R9 set to each line of the list $R0 that
; SafeListLine keeps: its files when $R2 is 0, its folders (without the trailing backslash) when
; it is 1. Stops once $SwapFailed says something failed. Keeps $R0-$R2; the function may use $R8.
Function ForEachListed
  ClearErrors
  FileOpen $R3 $R0 r
  ${If} ${Errors}
    Return
  ${EndIf}
  ${Do}
    ClearErrors
    FileRead $R3 $R9
    ${IfThen} ${Errors} ${|} ${ExitDo} ${|}
    ${TrimNewLines} "$R9" $R9
    !insertmacro SafeListLine $R9
    ${If} $R9 != ""
      StrCpy $R4 $R9 1 -1
      ${If} $R4 == "\"
        ${If} $R2 = 1
          StrCpy $R9 $R9 -1
          Call $R1
        ${EndIf}
      ${ElseIf} $R2 = 0
        Call $R1
      ${EndIf}
      ${IfThen} $SwapFailed != "" ${|} ${ExitDo} ${|}
    ${EndIf}
  ${Loop}
  FileClose $R3
FunctionEnd

; $R9 out of $INSTDIR into the backup folder, if it is there.
Function MoveAside
  ${If} ${FileExists} "$INSTDIR\$R9"
    ${GetParent} "$INSTDIR\${BACKUP}\$R9" $R8
    CreateDirectory $R8
    ClearErrors
    Rename "$INSTDIR\$R9" "$INSTDIR\${BACKUP}\$R9"
    ${IfThen} ${Errors} ${|} StrCpy $SwapFailed "$INSTDIR\$R9" ${|}
  ${EndIf}
FunctionEnd

; $R9 from the staging folder into $INSTDIR; whatever had that name there first goes aside (the
; Tauri app's LICENSE, say: no list of ours named it).
Function PlaceNew
  Call MoveAside
  ${IfThen} $SwapFailed != "" ${|} Return ${|}
  ${GetParent} "$INSTDIR\$R9" $R8
  CreateDirectory $R8
  ClearErrors
  Rename "$INSTDIR\${STAGING}\$R9" "$INSTDIR\$R9"
  ${IfThen} ${Errors} ${|} StrCpy $SwapFailed "$INSTDIR\$R9" ${|}
FunctionEnd

; Did the extraction leave $R9 out? (NSIS may skip a file it couldn't write.)
Function CheckStaged
  ${IfNot} ${FileExists} "$INSTDIR\${STAGING}\$R9"
    StrCpy $SwapFailed "$INSTDIR\${STAGING}\$R9"
  ${EndIf}
FunctionEnd

; Undoing: a new file already in place (gone from the staging folder) goes. One still in the
; staging folder never got there: what $INSTDIR has under its name is the old one.
Function RemovePlaced
  ${If} ${FileExists} "$INSTDIR\$R9"
  ${AndIfNot} ${FileExists} "$INSTDIR\${STAGING}\$R9"
    Delete "$INSTDIR\$R9"
  ${EndIf}
FunctionEnd

; Undoing: what went aside comes back.
Function PutBack
  ${If} ${FileExists} "$INSTDIR\${BACKUP}\$R9"
    Rename "$INSTDIR\${BACKUP}\$R9" "$INSTDIR\$R9"
  ${EndIf}
FunctionEnd

; A folder of a list, if nothing is left in it.
Function RemoveIfEmpty
  RMDir "$INSTDIR\$R9"
FunctionEnd

; The same in the backup folder.
Function RemoveBackupIfEmpty
  RMDir "$INSTDIR\${BACKUP}\$R9"
FunctionEnd

; Whatever MoveAside may have moved besides a list's files: the Tauri app's program (whatever
; the uninstall key named it) and the list itself. Calls the function at $R1 on each.
Function ForEachUnlisted
  StrCpy $R9 "${TAURIBINARY}"
  Call $R1
  ${If} $SwapFailed == ""
  ${AndIf} $OldMainBinaryName != ""
    StrCpy $R9 $OldMainBinaryName
    Call $R1
  ${EndIf}
  ${If} $SwapFailed == ""
    StrCpy $R9 "${FILELIST}"
    Call $R1
  ${EndIf}
FunctionEnd

; The new files, extracted already into $INSTDIR\${STAGING} with their bitspring-files.txt, take
; the place of the old ones: those the last install's list names, the Tauri app's program
; (whether or not a list names it: a Tauri installer run over this app leaves both), and
; anything else under a new file's name. Only renames, within the folder, and the old files
; are kept aside until every new one is in place: should one not move, every move is undone and
; the install there is as it was. Then the old files go, and the folders only they used.
; Answers in $SwapFailed what couldn't be moved or found, "" when done. Needs $PLUGINSDIR.
Function SwapInFiles
  StrCpy $SwapFailed ""
  ; The lists are read from copies: the files themselves move.
  Delete "$PLUGINSDIR\old-files.txt"
  Delete "$PLUGINSDIR\new-files.txt"
  ${If} ${FileExists} "$INSTDIR\${FILELIST}"
    CopyFiles /SILENT "$INSTDIR\${FILELIST}" "$PLUGINSDIR\old-files.txt"
  ${EndIf}
  CopyFiles /SILENT "$INSTDIR\${STAGING}\${FILELIST}" "$PLUGINSDIR\new-files.txt"
  ${IfNot} ${FileExists} "$PLUGINSDIR\new-files.txt"
    StrCpy $SwapFailed "$INSTDIR\${STAGING}\${FILELIST}"
    Return
  ${EndIf}

  ; All there: every file the new list names, the program among them.
  StrCpy $R0 "$PLUGINSDIR\new-files.txt"
  StrCpy $R2 0
  GetFunctionAddress $R1 CheckStaged
  Call ForEachListed
  StrCpy $R9 "${MAINBINARYNAME}.exe"
  ${IfThen} $SwapFailed == "" ${|} Call CheckStaged ${|}
  ${IfThen} $SwapFailed != "" ${|} Return ${|}

  ; The old files aside, then the new ones in, the list last.
  StrCpy $R0 "$PLUGINSDIR\old-files.txt"
  GetFunctionAddress $R1 MoveAside
  Call ForEachListed
  ${IfThen} $SwapFailed == "" ${|} Call ForEachUnlisted ${|}
  ${If} $SwapFailed == ""
    StrCpy $R0 "$PLUGINSDIR\new-files.txt"
    GetFunctionAddress $R1 PlaceNew
    Call ForEachListed
  ${EndIf}
  ${If} $SwapFailed == ""
    StrCpy $R9 "${FILELIST}"
    Call PlaceNew
  ${EndIf}

  ${If} $SwapFailed != ""
    Call UndoSwap
    Return
  ${EndIf}

  RMDir /r "$INSTDIR\${BACKUP}"
  RMDir /r "$INSTDIR\${STAGING}"
  Call RemoveEarlierBackups
  StrCpy $R0 "$PLUGINSDIR\old-files.txt"
  StrCpy $R2 1
  GetFunctionAddress $R1 RemoveIfEmpty
  Call ForEachListed
FunctionEnd

; An install that stopped half way (the power went, or UndoSwap couldn't put something back)
; leaves old files in the backup folder, maybe the only copy of some. Before anything else,
; those missing from $INSTDIR go back. Whatever is left there (old copies of files $INSTDIR has
; again) isn't deleted: the folder moves to a name of its own, ${EARLIER}<n>, and goes only once
; an install gets to its end (RemoveEarlierBackups). Uses $0-$3 and $R0.
Function RecoverBackup
  ${IfNot} ${FileExists} "$INSTDIR\${BACKUP}\*.*"
    Return
  ${EndIf}
  ${Locate} "$INSTDIR\${BACKUP}" "/L=F" PutBackFound
  ; Anything left? (Empty folders only: gone.)
  StrCpy $R0 0
  ${Locate} "$INSTDIR\${BACKUP}" "/L=F" CountFound
  ${If} $R0 = 0
    RMDir /r "$INSTDIR\${BACKUP}"
    Return
  ${EndIf}
  StrCpy $2 1
  ${DoWhile} ${FileExists} "$INSTDIR\${EARLIER}$2\*.*"
    IntOp $2 $2 + 1
  ${Loop}
  Rename "$INSTDIR\${BACKUP}" "$INSTDIR\${EARLIER}$2"
FunctionEnd

; Locate's: the file $R9 of the backup folder back into $INSTDIR, if $INSTDIR has none of that
; name.
Function PutBackFound
  StrLen $0 "$INSTDIR\${BACKUP}\"
  StrCpy $0 $R9 "" $0
  ${IfNot} ${FileExists} "$INSTDIR\$0"
    ${GetParent} "$INSTDIR\$0" $3
    CreateDirectory $3
    Rename $R9 "$INSTDIR\$0"
  ${EndIf}
  ; (Locate stops at an error flag: one file that can't go back mustn't stop the others.)
  ClearErrors
  Push $0
FunctionEnd

; Locate's: counts in $R0 (Locate restores $0-$9 after each call, not $R0).
Function CountFound
  IntOp $R0 $R0 + 1
  Push $R0
FunctionEnd

; The ${EARLIER}<n> folders RecoverBackup kept: once a swap has succeeded (or the app is being
; uninstalled), nothing in them is the app's last copy of anything. Uses $0-$1. (One for the
; installer, one for the uninstaller.)
!macro REMOVE_EARLIER_BACKUPS prefix
Function ${prefix}RemoveEarlierBackups
  FindFirst $0 $1 "$INSTDIR\${EARLIER}*"
  ${DoWhile} $1 != ""
    ${If} ${FileExists} "$INSTDIR\$1\*.*"
      RMDir /r "$INSTDIR\$1"
    ${EndIf}
    ClearErrors
    FindNext $0 $1
    ${IfThen} ${Errors} ${|} ${ExitDo} ${|}
  ${Loop}
  FindClose $0
FunctionEnd
!macroend
!insertmacro REMOVE_EARLIER_BACKUPS ""
!ifndef FILES_NSH_NO_UNINSTALLER
  !insertmacro REMOVE_EARLIER_BACKUPS "un."
!endif

; Puts back what SwapInFiles moved (it calls this; $SwapFailed is kept).
Function UndoSwap
  Push $SwapFailed
  StrCpy $SwapFailed ""
  StrCpy $R2 0
  ; The new files out, the list too...
  StrCpy $R0 "$PLUGINSDIR\new-files.txt"
  GetFunctionAddress $R1 RemovePlaced
  Call ForEachListed
  StrCpy $R9 "${FILELIST}"
  Call RemovePlaced
  ; ...and the old ones back: the old list's, the unlisted ones, those a new file displaced.
  GetFunctionAddress $R1 PutBack
  StrCpy $R0 "$PLUGINSDIR\old-files.txt"
  Call ForEachListed
  Call ForEachUnlisted
  StrCpy $R0 "$PLUGINSDIR\new-files.txt"
  Call ForEachListed
  ; Folders the swap made and left empty. The backup folder goes only when empty: should
  ; something fail to come back, it stays there rather than being lost.
  StrCpy $R2 1
  GetFunctionAddress $R1 RemoveIfEmpty
  Call ForEachListed
  GetFunctionAddress $R1 RemoveBackupIfEmpty
  Call ForEachListed
  StrCpy $R0 "$PLUGINSDIR\old-files.txt"
  Call ForEachListed
  RMDir "$INSTDIR\${BACKUP}"
  RMDir /r "$INSTDIR\${STAGING}"
  Pop $SwapFailed
FunctionEnd
