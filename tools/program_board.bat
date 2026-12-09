@echo off
call "%~dp0..\scripts\run_vivado.bat" tools\hw_program.tcl program_board PROGRAM_OK
exit /b %errorlevel%
