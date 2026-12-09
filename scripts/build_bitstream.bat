@echo off
call "%~dp0run_vivado.bat" scripts\build_bitstream.tcl build_bitstream BUILD_DONE
exit /b %errorlevel%
