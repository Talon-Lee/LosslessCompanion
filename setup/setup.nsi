; Lossless Companion for Windows, for one user and without administrator rights. Made by build.sh:
;   makensis -DVERSION=0.1.0 -DSOURCE=../out/LosslessCompanion -DOUTPUT=../out/LosslessCompanion-Setup.exe setup.nsi
Unicode true
Target amd64-unicode
!include MUI2.nsh
!include FileFunc.nsh
!include LogicLib.nsh

Name "Lossless Companion"
OutFile "${OUTPUT}"
RequestExecutionLevel user
SetCompressor /SOLID lzma
SetCompressorDictSize 64
BrandingText "Lossless Companion ${VERSION}"
VIProductVersion "${VERSION}.0"
VIAddVersionKey ProductName "Lossless Companion"
VIAddVersionKey FileDescription "Lossless Companion Setup"
VIAddVersionKey FileVersion "${VERSION}"
VIAddVersionKey LegalCopyright "GPL-3.0"

; The app updates itself with /S /UPDATE=show, tray or no: which way it is started again afterwards.
; While such a setup runs it holds this name, so that there is only one and the app is not started into its way.
!define UPDATING "Local\LosslessCompanion.Updating"
Var Update
Var Lock
!define UNINSTALL "Software\Microsoft\Windows\CurrentVersion\Uninstall\LosslessCompanion"
!define MUI_ICON "../src/App/Assets/app.ico"
!define MUI_UNICON "../src/App/Assets/app.ico"
!define MUI_FINISHPAGE_RUN "$INSTDIR\LosslessCompanion.exe"
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH
!define MUI_UNCONFIRMPAGE_TEXT_TOP "$(KeepsData)"
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "TradChinese"
!insertmacro MUI_LANGUAGE "English"
LangString StillRuns ${LANG_TRADCHINESE} "Lossless Companion 還在執行。請先從系統匣圖示結束它，再重新執行安裝程式。"
LangString StillRuns ${LANG_ENGLISH} "Lossless Companion is still running. Quit it from its icon in the notification area, then start the setup again."
LangString KeepsData ${LANG_TRADCHINESE} "這會移除 Lossless Companion。你的音樂檔、配對和設定都會保留。"
LangString KeepsData ${LANG_ENGLISH} "This removes Lossless Companion. Your music files, matches and settings stay."

; The running app holds its name (SYNCHRONIZE is enough to see it). The program is only started to ask it to quit:
; a half-installed one cannot run, and would keep the setup waiting at an error message for ever.
!macro IfRunning
  System::Call 'kernel32::OpenMutexW(i 0x100000, i 0, w "Local\LosslessCompanion") p .r2'
  ${If} $2 P<> 0
    System::Call 'kernel32::CloseHandle(p r2)'
!macroend

!macro QuitRunning
  !insertmacro IfRunning
    ExecWait '"$INSTDIR\LosslessCompanion.exe" --quit' $0
    ${If} $0 <> 0
      MessageBox MB_OK|MB_ICONEXCLAMATION "$(StillRuns)" /SD IDOK
      SetErrorLevel 2
      Quit
    ${EndIf}
  ${EndIf}
!macroend

Function .onInit
  ; Always the same folder, because an update clears it first.
  StrCpy $INSTDIR "$LOCALAPPDATA\Programs\Lossless Companion"
  StrCpy $Update ""
  ${If} ${Silent}
    ${GetParameters} $0
    ClearErrors
    ${GetOptions} $0 "/UPDATE=" $Update
    ${If} ${Errors}
      StrCpy $Update ""
    ${EndIf}
  ${EndIf}
  ${If} $Update != ""
    System::Call 'kernel32::CreateMutexW(p 0, i 0, w "${UPDATING}") p .r2 ?e'
    Pop $1
    StrCpy $Lock $2
    ; 183: it is there already.
    ${If} $1 = 183
      SetErrorLevel 3
      Quit
    ${EndIf}
  ${EndIf}
FunctionEnd

Function StartAgain
  System::Call 'kernel32::CloseHandle(p $Lock)'
  ${If} $Update == "show"
    Exec '"$INSTDIR\LosslessCompanion.exe"'
  ${ElseIf} $Update == "tray"
    Exec '"$INSTDIR\LosslessCompanion.exe" --hidden'
  ${EndIf}
FunctionEnd

; For an update, an app that is slow to close gets several waits. Giving up without starting it again could leave none running.
Function QuitForUpdate
  StrCpy $3 0
  ${Do}
    !insertmacro IfRunning
      ExecWait '"$INSTDIR\LosslessCompanion.exe" --quit' $0
    ${Else}
      Return
    ${EndIf}
    ${If} $0 = 0
      Return
    ${EndIf}
    IntOp $3 $3 + 1
  ${LoopUntil} $3 >= 4
  Call StartAgain
  SetErrorLevel 2
  Quit
FunctionEnd

; Moves what is in $R0 into $R1, one entry at a time: renaming a whole folder fails while anything works in it.
; Stops at the first entry that will not move and says so in $R2: the error flag is gone once it has been looked at.
Function MoveEntries
  StrCpy $R2 ""
  next:
    FindFirst $0 $1 "$R0\*.*"
  skip:
    StrCmp $1 "." +2
    StrCmp $1 ".." 0 move
    FindNext $0 $1
    Goto skip
  move:
    FindClose $0
    ClearErrors
    StrCmp $1 "" done
    Rename "$R0\$1" "$R1\$1"
    IfErrors 0 next
    StrCpy $R2 "failed"
  done:
FunctionEnd

; A full disk, or a file someone holds: the old version is still whole, so it is started again.
Function .onInstFailed
  SetOutPath "$TEMP"
  RMDir /r "$INSTDIR.new"
  ${If} $Update != ""
    Call StartAgain
  ${EndIf}
FunctionEnd

; The app that asked for the update may still be closing, and its files stay locked a moment longer.
; Nothing is removed before the program can be written; otherwise the old version stays and is started again.
Function WaitUntilFree
  StrCpy $1 0
  ${Do}
    ${IfNot} ${FileExists} "$INSTDIR\LosslessCompanion.exe"
      Return
    ${EndIf}
    ClearErrors
    FileOpen $0 "$INSTDIR\LosslessCompanion.exe" a
    ${IfNot} ${Errors}
      FileClose $0
      Return
    ${EndIf}
    Sleep 200
    IntOp $1 $1 + 1
  ${LoopUntil} $1 >= 50
  Call StartAgain
  SetErrorLevel 2
  Quit
FunctionEnd

Section
  ${If} $Update != ""
    Call QuitForUpdate
  ${EndIf}
  !insertmacro QuitRunning
  ${If} $Update != ""
    Call WaitUntilFree
  ${EndIf}
  ; The new version is unpacked beside the old one and only then changes places with it.
  ; Whatever stops the setup before that leaves the old one as it was.
  RMDir /r "$INSTDIR.new"
  RMDir /r "$INSTDIR.old"
  SetOverwrite try
  ClearErrors
  SetOutPath "$INSTDIR.new"
  File /r "${SOURCE}/*.*"
  WriteUninstaller "$INSTDIR.new\Uninstall.exe"
  ${If} ${Errors}
    Abort
  ${EndIf}
  SetOutPath "$INSTDIR"
  CreateDirectory "$INSTDIR.old"
  StrCpy $R0 "$INSTDIR"
  StrCpy $R1 "$INSTDIR.old"
  Call MoveEntries
  ${If} $R2 == ""
    StrCpy $R0 "$INSTDIR.new"
    StrCpy $R1 "$INSTDIR"
    Call MoveEntries
    ${If} $R2 != ""
      StrCpy $R0 "$INSTDIR"
      StrCpy $R1 "$INSTDIR.new"
      Call MoveEntries
      StrCpy $R2 "failed"
    ${EndIf}
  ${EndIf}
  ${If} $R2 != ""
    StrCpy $R0 "$INSTDIR.old"
    StrCpy $R1 "$INSTDIR"
    Call MoveEntries
    RMDir "$INSTDIR.old"
    Abort
  ${EndIf}
  RMDir "$INSTDIR.new"
  RMDir /r "$INSTDIR.old"
  ExecWait '"$INSTDIR\LosslessCompanion.exe" --shortcut'
  WriteRegStr HKCU "${UNINSTALL}" "DisplayName" "Lossless Companion"
  WriteRegStr HKCU "${UNINSTALL}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${UNINSTALL}" "DisplayIcon" "$INSTDIR\LosslessCompanion.exe"
  WriteRegStr HKCU "${UNINSTALL}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UNINSTALL}" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegStr HKCU "${UNINSTALL}" "QuietUninstallString" '"$INSTDIR\Uninstall.exe" /S'
  WriteRegDWORD HKCU "${UNINSTALL}" "NoModify" 1
  WriteRegDWORD HKCU "${UNINSTALL}" "NoRepair" 1
  ${GetSize} "$INSTDIR" "/S=0K" $0 $1 $2
  WriteRegDWORD HKCU "${UNINSTALL}" "EstimatedSize" $0
  ${If} $Update != ""
    Call StartAgain
  ${EndIf}
SectionEnd

Section Uninstall
  StrCpy $INSTDIR "$LOCALAPPDATA\Programs\Lossless Companion"
  !insertmacro QuitRunning
  ExecWait '"$INSTDIR\LosslessCompanion.exe" --remove-shortcut'
  RMDir /r "$INSTDIR"
  RMDir /r "$INSTDIR.new"
  RMDir /r "$INSTDIR.old"
  DeleteRegKey HKCU "${UNINSTALL}"
SectionEnd
