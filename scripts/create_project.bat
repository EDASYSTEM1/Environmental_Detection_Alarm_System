@echo off
call "%~dp0run_vivado.bat" scripts\create_project.tcl create_project PROJECT_CREATED
exit /b %errorlevel%
