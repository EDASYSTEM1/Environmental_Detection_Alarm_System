@echo off
setlocal EnableExtensions DisableDelayedExpansion
pushd "%~dp0.." || exit /b 1
if not defined IVERILOG set "IVERILOG=iverilog"
if not defined VVP set "VVP=vvp"
if not exist work_iverilog\ mkdir work_iverilog
if not exist work_iverilog\ goto :failed

rem A file list keeps long checkout paths below cmd.exe's command-line limit.
>work_iverilog\rtl.f echo top/sys_top.v
call :sources common
for /d %%M in (modules\*) do if exist "%%M\rtl\" call :sources "%%M\rtl"

for /d %%M in (modules\*) do (
    for %%T in ("%%M\sim\tb_*.v") do if exist "%%~T" (
        call :test "%%~T" || goto :failed
    )
)
call :test top\sys_tb.v || goto :failed
echo All Icarus regressions passed.
popd
exit /b 0

:sources
setlocal EnableDelayedExpansion
for %%F in ("%~1\*.v") do if exist "%%~F" (
    set "rtl_file=%%~F"
    >>work_iverilog\rtl.f echo !rtl_file:\=/!
)
for /d %%D in ("%~1\*") do call :sources "%%~D"
endlocal
exit /b 0

:test
set "bench=%~n1"
echo Running %bench%...
"%IVERILOG%" -g2012 -grelative-include -s "%bench%" -o "work_iverilog\%bench%.vvp" -f work_iverilog/rtl.f modules/m_sensor_th/sim/hdc1080_model.v "%~1"
if errorlevel 1 exit /b 1
"%VVP%" "work_iverilog\%bench%.vvp" >"work_iverilog\%bench%.log" 2>&1
if errorlevel 1 goto :sim_error
type "work_iverilog\%bench%.log"
findstr /L /C:"TEST PASSED" /C:"PASS: %bench%" "work_iverilog\%bench%.log" >nul
if errorlevel 1 exit /b 1
exit /b 0

:sim_error
type "work_iverilog\%bench%.log"
exit /b 1

:failed
echo Simulation failed. See the output above and the logs in work_iverilog. 1>&2
popd
exit /b 1
