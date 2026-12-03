@echo off
setlocal EnableExtensions

rem SCPF test launcher without Python (Windows).
rem
rem   Launch-SCPF-Test-NoPython.bat [GarrysMod folder] [--source FOLDER] [--dry-run]
rem
rem The game folder may be the game folder, steamapps/common, steamapps, or a
rem Steam library root such as E:\steamlibrary. Every library listed in
rem libraryfolders.vdf is checked automatically. The source defaults to the
rem scp_foundation folder beside this batch; --source points at another one.
rem The plan is printed before any change: --dry-run stops there, otherwise
rem the batch asks before mounting and launching.

set "ROOT=%~dp0"
set "GMOD="
set "STEAM="
set "DRY="
set "FOUNDBY="
set "SOURCE=%ROOT%scp_foundation"
set "SOURCE_ARG="

:parse_args
if "%~1"=="" goto :args_done
if /I "%~1"=="--dry-run" (
  set "DRY=1"
  shift
  goto :parse_args
)
if /I "%~1"=="--source" (
  shift
  goto :read_source
)
if defined GMOD (
  echo Unknown argument: "%~1"
  pause
  exit /b 2
)
set "GMOD=%~1"
shift
goto :parse_args

:read_source
if "%~1"=="" (
  echo --source needs a folder containing scp_foundation or addon.json.
  pause
  exit /b 2
)
set "SOURCE_ARG=%~1"
shift
goto :parse_args

:args_done

if not defined GMOD if defined GMOD_PATH set "GMOD=%GMOD_PATH%"

rem Locate Garry's Mod first: the destination decides whether a source folder
rem is needed at all. An addon that is already installed needs no source, so a
rem missing or half-downloaded repository must not block a launch.
if defined GMOD (
  call :normalize_gmod "%GMOD%"
  if errorlevel 1 (
    echo Garry's Mod was not found at "%GMOD%".
    call :not_found_help
    exit /b 3
  )
  set "FOUNDBY=the path you supplied"
) else (
  call :find_steam
  if not defined GMOD (
    echo Garry's Mod was not found in any Steam library.
    call :not_found_help
    exit /b 3
  )
)

call :detect_install

rem An incomplete folder in addons is this batch's problem to report, not a
rem missing source: never send the user to fix the wrong folder.
if defined DEST_PROBLEM goto :source_skipped
if defined INSTALLED goto :source_skipped

if defined SOURCE_ARG (
  set "SOURCE=%SOURCE_ARG%"
  call :normalize_source "%SOURCE_ARG%"
  if errorlevel 1 goto :source_missing
) else (
  if defined SCPF_SOURCE (
    set "SOURCE=%SCPF_SOURCE%"
    call :normalize_source "%SCPF_SOURCE%"
    if errorlevel 1 goto :source_missing
  ) else (
    call :find_source
  )
)
if not exist "%SOURCE%\addon.json" goto :source_missing
if not exist "%SOURCE%\lua\scpf\manifest.lua" goto :source_missing

:source_skipped

echo.
echo ============================================================
if defined DRY (
  echo SCPF no-Python launcher - DRY RUN
) else (
  echo SCPF no-Python launcher - PLAN
)
echo ============================================================
echo   Garry's Mod: "%GMOD%"
if defined FOUNDBY echo   Found by:    %FOUNDBY%
if defined DEST_PROBLEM echo   Addon source: not checked - the addon folder in addons is incomplete
if defined INSTALLED echo   Addon source: not needed - the addon is already in garrysmod\addons
if not defined DEST_PROBLEM if not defined INSTALLED echo   Addon source: "%SOURCE%"
echo   Addon target: "%DEST%"
if defined DEST_PROBLEM echo   Addon action: existing folder is incomplete; it will not be replaced or deleted
if not defined DEST_PROBLEM if defined INSTALLED echo   Addon action: already installed; nothing copied, nothing changed
if not defined DEST_PROBLEM if not defined INSTALLED echo   Addon action: create a junction, or copy if Windows refuses
if defined INSTALLED if defined SOURCE_ARG echo   Note:         --source was not needed; the installed copy is used
if exist "%GMOD%\gmod.exe" echo   Launch:      "%GMOD%\gmod.exe" -console -novid +map gm_construct +maxplayers 4 +sv_lan 1
if not exist "%GMOD%\gmod.exe" echo   Launch:      gmod.exe is missing; start GMod yourself and run: map gm_construct
echo   Checklist:   "%ROOT%launcher\CHECKLIST.md"
echo.

if defined DEST_PROBLEM (
  echo Cannot apply: "%DEST%" exists but is not a complete addon folder.
  echo It needs addon.json and lua\scpf\manifest.lua to count as installed.
  echo It was not created by this batch, so it will not be replaced or deleted.
  echo Move or remove it yourself, then run this again.
  echo No changes were made.
  exit /b 4
)

if defined DRY (
  echo No changes were made.
  exit /b 0
)

set "ANSWER="
set /p "ANSWER=Apply this plan and launch Garry's Mod? [y/N] "
if /I "%ANSWER%"=="y" goto :apply
if /I "%ANSWER%"=="yes" goto :apply
echo No changes were made.
exit /b 0

:apply
if exist "%DEST%" (
  echo Addon already present: "%DEST%"
  echo It was left untouched. Delete it yourself only if you want a refresh.
) else (
  if not exist "%GMOD%\garrysmod\addons" mkdir "%GMOD%\garrysmod\addons"
  mklink /J "%DEST%" "%SOURCE%" >nul 2>nul
  if errorlevel 1 (
    echo Junction not permitted; copying instead...
    xcopy "%SOURCE%" "%DEST%" /E /I /Q /H >nul
    if errorlevel 1 (
      rmdir /s /q "%DEST%" >nul 2>nul
      echo Copy failed. Removed the partial folder.
      echo Check write access to "%GMOD%\garrysmod\addons".
      pause
      exit /b 4
    )
  )
)

if not exist "%DEST%\addon.json" (
  echo Install failed: "%DEST%\addon.json" is missing.
  pause
  exit /b 4
)

if not exist "%GMOD%\gmod.exe" (
  echo Garry's Mod was found, but gmod.exe is not in "%GMOD%".
  echo Start Garry's Mod yourself, open the console and run: map gm_construct
  start "" notepad "%ROOT%launcher\CHECKLIST.md"
  pause
  exit /b 5
)

start "" /D "%GMOD%" "%GMOD%\gmod.exe" -console -novid +map gm_construct +maxplayers 4 +sv_lan 1
start "" notepad "%ROOT%launcher\CHECKLIST.md"

echo.
echo Garry's Mod is starting on gm_construct (4 players).
echo The checklist is open in Notepad: "%ROOT%launcher\CHECKLIST.md"
echo Use a second machine and Steam account for the two-client SCP tests.
pause
exit /b 0

:detect_install
rem One rule for "is the addon installed", in one place, so the name checks and
rem the scan cannot drift apart: addon.json AND lua\scpf\manifest.lua, never
rem one without the other. Garry's Mod accepts any folder name, so a manual
rem copy under the repository's own name (or any other) counts too.
set "INSTALLED="
set "DEST_PROBLEM="
set "DEST=%GMOD%\garrysmod\addons\scpf_foundation"
if exist "%DEST%\addon.json" if exist "%DEST%\lua\scpf\manifest.lua" set "INSTALLED=1"
if defined INSTALLED exit /b 0
set "ALT=%GMOD%\garrysmod\addons\scp_foundation"
set "ALT_OK="
if exist "%ALT%\addon.json" if exist "%ALT%\lua\scpf\manifest.lua" set "ALT_OK=1"
if defined ALT_OK set "DEST=%ALT%"
if defined ALT_OK set "INSTALLED=1"
if defined INSTALLED exit /b 0
if exist "%GMOD%\garrysmod\addons" for /d %%D in ("%GMOD%\garrysmod\addons\*") do (
  if exist "%%D\addon.json" if exist "%%D\lua\scpf\manifest.lua" (
    set "DEST=%%D"
    set "INSTALLED=1"
  )
)
if defined INSTALLED exit /b 0
rem A half-copied folder under either known name is reported, never ignored
rem while a second copy is installed beside it.
if exist "%ALT%" set "DEST=%ALT%"
if exist "%DEST%" set "DEST_PROBLEM=1"
exit /b 0

:normalize_gmod
set "CAND=%~1"
if "%CAND%"=="" exit /b 1
if not "%CAND:~3%"=="" if "%CAND:~-1%"=="\" set "CAND=%CAND:~0,-1%"
for %%I in ("%CAND%") do set "CAND=%%~fI"
if exist "%CAND%\garrysmod" (
  set "GMOD=%CAND%"
  exit /b 0
)
if exist "%CAND%\steamapps\common\GarrysMod\garrysmod" (
  set "GMOD=%CAND%\steamapps\common\GarrysMod"
  exit /b 0
)
if exist "%CAND%\common\GarrysMod\garrysmod" (
  set "GMOD=%CAND%\common\GarrysMod"
  exit /b 0
)
if exist "%CAND%\GarrysMod\garrysmod" (
  set "GMOD=%CAND%\GarrysMod"
  exit /b 0
)
if exist "%CAND%\addons" if exist "%CAND%\..\garrysmod" (
  for %%I in ("%CAND%\..") do set "GMOD=%%~fI"
  exit /b 0
)
if exist "%CAND%\..\..\gmod.exe" (
  for %%I in ("%CAND%\..\..") do set "GMOD=%%~fI"
  exit /b 0
)
exit /b 1

:find_steam
for /f "tokens=2,*" %%A in ('reg query "HKCU\Software\Valve\Steam" /v SteamPath 2^>nul') do set "STEAM=%%B"
if not defined STEAM for /f "tokens=2,*" %%A in ('reg query "HKLM\SOFTWARE\WOW6432Node\Valve\Steam" /v InstallPath 2^>nul') do set "STEAM=%%B"
if not defined STEAM if exist "%ProgramFiles(x86)%\Steam\steamapps" set "STEAM=%ProgramFiles(x86)%\Steam"
if not defined STEAM if exist "%ProgramFiles%\Steam\steamapps" set "STEAM=%ProgramFiles%\Steam"
if not defined STEAM exit /b 1

set "STEAM=%STEAM:/=\%"
if not "%STEAM:~3%"=="" if "%STEAM:~-1%"=="\" set "STEAM=%STEAM:~0,-1%"

call :try_game "%STEAM%\steamapps\common\GarrysMod"
if defined GMOD (
  set "FOUNDBY=the default Steam library"
  exit /b 0
)

if not exist "%STEAM%\steamapps\libraryfolders.vdf" exit /b 1
rem Read every quoted path field. This covers the modern "path" form and the
rem older numeric-key form; :try_library ignores anything that is not GMod.
for /f "usebackq tokens=1,2 delims=	" %%A in ("%STEAM%\steamapps\libraryfolders.vdf") do call :try_library "%%~fB"
if defined GMOD set "FOUNDBY=libraryfolders.vdf"
exit /b 0

:try_library
if defined GMOD exit /b 0
set "LIB=%~1"
if "%LIB%"=="" exit /b 0
rem VDF paths are commonly escaped as E:\\steamlibrary. Do not collapse a
rem leading UNC \\\\server; only drive-letter paths need the unescape.
if "%LIB:~1,1%"==":" set "LIB=%LIB:\\=\%"
if not "%LIB:~3%"=="" if "%LIB:~-1%"=="\" set "LIB=%LIB:~0,-1%"
call :try_game "%LIB%\steamapps\common\GarrysMod"
exit /b 0

:try_game
if defined GMOD exit /b 0
set "CAND=%~1"
if "%CAND%"=="" exit /b 0
for %%I in ("%CAND%") do set "CAND=%%~fI"
if exist "%CAND%\garrysmod" set "GMOD=%CAND%"
exit /b 0

:normalize_source
set "CAND=%~1"
if "%CAND%"=="" exit /b 1
if not "%CAND:~3%"=="" if "%CAND:~-1%"=="\" set "CAND=%CAND:~0,-1%"
for %%I in ("%CAND%") do set "CAND=%%~fI"
if exist "%CAND%\addon.json" if exist "%CAND%\lua\scpf\manifest.lua" (
  set "SOURCE=%CAND%"
  exit /b 0
)
if exist "%CAND%\scp_foundation\addon.json" if exist "%CAND%\scp_foundation\lua\scpf\manifest.lua" (
  set "SOURCE=%CAND%\scp_foundation"
  exit /b 0
)
exit /b 1

:find_source
rem The batch is often downloaded on its own. Look beside it and one level
rem around it before giving up, so a repository extracted into Downloads or
rem a batch saved next to scp_foundation still works.
if exist "%SOURCE%\addon.json" if exist "%SOURCE%\lua\scpf\manifest.lua" exit /b 0
if exist "%ROOT%..\scp_foundation\addon.json" if exist "%ROOT%..\scp_foundation\lua\scpf\manifest.lua" (
  set "SOURCE=%ROOT%..\scp_foundation"
  exit /b 0
)
if exist "%ROOT%..\..\scp_foundation\addon.json" if exist "%ROOT%..\..\scp_foundation\lua\scpf\manifest.lua" (
  set "SOURCE=%ROOT%..\..\scp_foundation"
  exit /b 0
)
if exist "%CD%\scp_foundation\addon.json" if exist "%CD%\scp_foundation\lua\scpf\manifest.lua" (
  set "SOURCE=%CD%\scp_foundation"
  exit /b 0
)
if exist "%USERPROFILE%\Downloads\scp_foundation\addon.json" if exist "%USERPROFILE%\Downloads\scp_foundation\lua\scpf\manifest.lua" (
  set "SOURCE=%USERPROFILE%\Downloads\scp_foundation"
  exit /b 0
)
if exist "%USERPROFILE%\Desktop\scp_foundation\addon.json" if exist "%USERPROFILE%\Desktop\scp_foundation\lua\scpf\manifest.lua" (
  set "SOURCE=%USERPROFILE%\Desktop\scp_foundation"
  exit /b 0
)
if exist "%USERPROFILE%\Documents\scp_foundation\addon.json" if exist "%USERPROFILE%\Documents\scp_foundation\lua\scpf\manifest.lua" (
  set "SOURCE=%USERPROFILE%\Documents\scp_foundation"
  exit /b 0
)
for /d %%D in ("%ROOT%*") do (
  if exist "%%D\addon.json" if exist "%%D\lua\scpf\manifest.lua" (
    set "SOURCE=%%D"
    exit /b 0
  )
  if exist "%%D\scp_foundation\addon.json" if exist "%%D\scp_foundation\lua\scpf\manifest.lua" (
    set "SOURCE=%%D\scp_foundation"
    exit /b 0
  )
)
exit /b 1

:source_missing
if not exist "%SOURCE%" (
  echo Addon source folder not found: "%SOURCE%"
) else (
  echo Addon source is incomplete: "%SOURCE%"
  if not exist "%SOURCE%\addon.json" echo   missing addon.json
  if not exist "%SOURCE%\lua\scpf\manifest.lua" echo   missing lua\scpf\manifest.lua
)
echo.
echo The source is the folder this batch installs FROM. It is not your
echo garrysmod\addons folder - that is the target, and it is
echo "%GMOD%\garrysmod\addons\scpf_foundation".
echo.
echo This batch needs the complete scp_foundation folder, not just the .bat file.
echo Put Launch-SCPF-Test-NoPython.bat beside the scp_foundation folder
echo (the folder containing addon.json and lua\scpf\manifest.lua), then run it again.
echo In Explorer, search Downloads for addon.json if you are not sure where it is.
if defined SOURCE_ARG goto :source_hint_done
if defined SCPF_SOURCE goto :source_hint_done
echo It searched beside the batch, one and two folders above it, the current
echo folder, %USERPROFILE%\Downloads, Desktop and Documents, and the child
echo folders beside the batch.
:source_hint_done
echo.
echo If the addon is somewhere else, pass its folder explicitly:
echo   Launch-SCPF-Test-NoPython.bat --source "C:\path\to\scp_foundation" --dry-run
echo.
echo If a complete scp_foundation is already inside garrysmod\addons, the batch
echo detects it and launches without a source. Start Garry's Mod and run:
echo map gm_construct
echo.
echo Manual route: copy scp_foundation into garrysmod\addons, start Garry's Mod
echo and run: map gm_construct
echo.
pause
exit /b 4

:not_found_help
echo.
echo Pass the game folder, the steamapps folder or a Steam library root:
echo   Launch-SCPF-Test-NoPython.bat "E:\steamlibrary"
echo   Launch-SCPF-Test-NoPython.bat "E:\steamlibrary\steamapps\common\GarrysMod"
echo.
echo To preview without changing anything:
echo   Launch-SCPF-Test-NoPython.bat "E:\steamlibrary" --dry-run
echo.
echo The folder must contain garrysmod, or contain steamapps\common\GarrysMod.
pause
exit /b 0
