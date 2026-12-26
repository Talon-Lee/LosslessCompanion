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

!macro QuitRunning
  ${If} ${FileExists} "$INSTDIR\LosslessCompanion.exe"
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
FunctionEnd

Section
  !insertmacro QuitRunning
  RMDir /r "$INSTDIR"
  SetOutPath "$INSTDIR"
  File /r "${SOURCE}/*.*"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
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
SectionEnd

Section Uninstall
  StrCpy $INSTDIR "$LOCALAPPDATA\Programs\Lossless Companion"
  !insertmacro QuitRunning
  ExecWait '"$INSTDIR\LosslessCompanion.exe" --remove-shortcut'
  RMDir /r "$INSTDIR"
  DeleteRegKey HKCU "${UNINSTALL}"
SectionEnd
