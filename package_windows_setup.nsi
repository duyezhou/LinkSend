Unicode True
!include "MUI2.nsh"

Name "LinkSend"
OutFile "D:\UniDesk\releases\LinkSend-Windows-x64-Setup.exe"
InstallDir "$LOCALAPPDATA\Programs\LinkSend"
InstallDirRegKey HKCU "Software\LinkSend" "Install_Dir"
RequestExecutionLevel user
SetCompressor /SOLID lzma

!define MUI_ICON "D:\UniDesk\app\windows\runner\resources\app_icon.ico"
!define MUI_UNICON "D:\UniDesk\app\windows\runner\resources\app_icon.ico"
!define MUI_FINISHPAGE_RUN "$INSTDIR\LinkSend.exe"
!define MUI_FINISHPAGE_RUN_TEXT "立即运行 LinkSend"

!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!insertmacro MUI_PAGE_FINISH

!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES

!insertmacro MUI_LANGUAGE "SimpChinese"
!insertmacro MUI_LANGUAGE "English"

Section "Install"
  nsExec::ExecToStack 'taskkill /F /IM LinkSend.exe'
  Pop $0
  Pop $1
  Sleep 400
  SetOutPath "$INSTDIR"
  File /r "D:\UniDesk\app\build\windows\x64\runner\Release\*"

  WriteRegStr HKCU "Software\LinkSend" "Install_Dir" "$INSTDIR"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "LinkSend" '"$INSTDIR\LinkSend.exe" --hidden'
  WriteUninstaller "$INSTDIR\Uninstall.exe"

  CreateDirectory "$SMPROGRAMS\LinkSend"
  CreateShortcut "$SMPROGRAMS\LinkSend\LinkSend.lnk" "$INSTDIR\LinkSend.exe" "" "$INSTDIR\LinkSend.exe" 0
  CreateShortcut "$SMPROGRAMS\LinkSend\Uninstall LinkSend.lnk" "$INSTDIR\Uninstall.exe"
  CreateShortcut "$DESKTOP\LinkSend.lnk" "$INSTDIR\LinkSend.exe" "" "$INSTDIR\LinkSend.exe" 0

  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\LinkSend" "DisplayName" "LinkSend"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\LinkSend" "DisplayIcon" "$INSTDIR\LinkSend.exe"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\LinkSend" "UninstallString" '"$INSTDIR\Uninstall.exe"'
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\LinkSend" "Publisher" "LinkSend"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\LinkSend" "DisplayVersion" "2.1.1"

  IfSilent 0 +2
    Exec '"$INSTDIR\LinkSend.exe"'
SectionEnd

Section "Uninstall"
  nsExec::ExecToStack 'taskkill /F /IM LinkSend.exe'
  Pop $0
  Pop $1
  Sleep 400
  Delete "$DESKTOP\LinkSend.lnk"
  RMDir /r "$SMPROGRAMS\LinkSend"
  RMDir /r "$INSTDIR"
  DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "LinkSend"
  DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\LinkSend"
  DeleteRegKey HKCU "Software\LinkSend"
  DeleteRegKey HKCU "Software\Classes\*\shell\LinkSend"
  DeleteRegKey HKCU "Software\Classes\Directory\shell\LinkSend"
  DeleteRegKey HKCU "Software\Classes\LinkSend.ContextMenu"
SectionEnd