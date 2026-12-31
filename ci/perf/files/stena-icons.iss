; stena-icons.iss - Stena DAW shortcuts with AppUserModelID.
;
; Included via CPACK_INNOSETUP_EXTRA_SCRIPTS (set by apply-perf.ps1,
; which also removes CPACK_PACKAGE_EXECUTABLES /
; CPACK_INNOSETUP_RUN_EXECUTABLES so CPack does not generate its own
; shortcut/[Run] entries). CPack's INNOSETUP generator has no variable
; for the [Icons] AppUserModelID parameter, and without it the
; shortcut identity does not match the process identity set in
; main.cpp (SetCurrentProcessExplicitAppUserModelID "StenaDAW.App"):
; Windows then shows the running app as a separate taskbar button
; with a generic/blank icon instead of grouping it under the pinned
; shortcut icon (Andre's run #30 screenshot). The AppUserModelID
; below MUST stay identical to the one in main.cpp.
;
; {group} is the Start Menu folder CPack configures
; (CPACK_PACKAGE_NAME = StenaDAW after rebrand). IconFilename points
; at the exe, whose RT_GROUP_ICON resource is the Stena icon
; (src/CMakeLists.txt app_icon.rc + rebrand icon copy).

[Tasks]
Name: "stenadesktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Icons]
Name: "{group}\Stena DAW"; Filename: "{app}\bin\StenaDAW.exe"; WorkingDir: "{app}\bin"; IconFilename: "{app}\bin\StenaDAW.exe"; AppUserModelID: "StenaDAW.App"
Name: "{autodesktop}\Stena DAW"; Filename: "{app}\bin\StenaDAW.exe"; WorkingDir: "{app}\bin"; IconFilename: "{app}\bin\StenaDAW.exe"; AppUserModelID: "StenaDAW.App"; Tasks: stenadesktopicon

[Run]
Filename: "{app}\bin\StenaDAW.exe"; Description: "{cm:LaunchProgram,Stena DAW}"; WorkingDir: "{app}\bin"; Flags: nowait postinstall skipifsilent
