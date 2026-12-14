@echo off
setlocal
pushd "%~dp0.." || exit /b 1
if not defined VIVADO set "VIVADO=vivado"
if not exist "logs\" mkdir "logs"
if not exist "logs\" exit /b 1
set "RUN_SOURCE=%~1"
call "%VIVADO%" -mode batch -source "%RUN_SOURCE:\=/%" -log "logs/%~2.log" -nojournal
set "RUN_RESULT=%errorlevel%"
if not "%RUN_RESULT%"=="0" goto :failed
set "NEXYS_RUN_LOG=logs\%~2.log"
set "NEXYS_RUN_MARKER=%~3"
powershell.exe -NoProfile -NonInteractive -Command "if ([IO.File]::ReadLines($env:NEXYS_RUN_LOG) -ccontains $env:NEXYS_RUN_MARKER) { exit 0 }; exit 1"
set "RUN_RESULT=%errorlevel%"
if not "%RUN_RESULT%"=="0" goto :failed
popd
exit /b 0

:failed
echo Failed to run %~1. Check logs\%~2.log and the Vivado executable on PATH or in VIVADO. 1>&2
popd
exit /b %RUN_RESULT%
