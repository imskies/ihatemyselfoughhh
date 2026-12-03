@echo off
setlocal
cd /d "%~dp0"

rem Prefer the Python launcher, then python on PATH. No other dependency.
set "PY="
where py >nul 2>nul
if not errorlevel 1 (
  py -3 -c "import sys" >nul 2>nul
  if not errorlevel 1 set "PY=py -3"
)
if not defined PY (
  where python >nul 2>nul
  if not errorlevel 1 (
    python -c "import sys" >nul 2>nul
    if not errorlevel 1 set "PY=python"
  )
)
if not defined PY (
  if "%~1"=="" (
    echo Python 3 was not found; using the no-Python launcher instead.
    call "%~dp0Launch-SCPF-Test-NoPython.bat"
    exit /b
  )
  if /I "%~1"=="--dry-run" (
    echo Python 3 was not found; showing the no-Python dry run instead.
    call "%~dp0Launch-SCPF-Test-NoPython.bat" %*
    exit /b
  )
  if /I "%~1"=="--source" (
    echo Python 3 was not found; using the no-Python launcher instead.
    call "%~dp0Launch-SCPF-Test-NoPython.bat" %*
    exit /b
  )
  for %%P in ("%~1") do if not "%%~dP"=="" (
    echo Python 3 was not found; using the no-Python launcher instead.
    call "%~dp0Launch-SCPF-Test-NoPython.bat" %*
    exit /b
  )
  echo Python 3 is required for the "%~1" command.
  echo For a no-Python launch, run Launch-SCPF-Test-NoPython.bat
  echo or follow launcher\CHECKLIST.md manually.
  pause
  exit /b 1
)

%PY% "launcher\scpf_launcher.py" %*
set "CODE=%ERRORLEVEL%"

rem Double-clicked runs keep the window open; command-line runs do not.
if "%~1"=="" pause
exit /b %CODE%
