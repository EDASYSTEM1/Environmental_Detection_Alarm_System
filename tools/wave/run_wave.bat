@echo off
setlocal
pushd "%~dp0" || exit /b 1
where iverilog >nul 2>&1 || goto missing
where vvp >nul 2>&1 || goto missing
python -c "import PIL" >nul 2>&1 || goto missing

iverilog -g2012 -s tb_wave_uart -o wave_uart.vvp "..\..\modules\m_uart\rtl\uart_tx.v" tb_wave_uart.v || goto fail
vvp wave_uart.vvp || goto fail
iverilog -g2012 -s tb_wave_oled -o wave_oled.vvp "..\..\modules\m_disp_oled\rtl\oled_spi.v" tb_wave_oled.v || goto fail
vvp wave_oled.vvp || goto fail
python vcd2html.py wave_uart.vcd uart.html "UART 8N1 (0xA5)" || goto fail
python vcd2html.py wave_oled.vcd oled.html "OLED SPI initialization" || goto fail
python vcd_wave.py || goto fail
echo Waveforms saved to tools\wave
popd
exit /b 0

:missing
echo Install Icarus Verilog and Python with Pillow, and add them to PATH.
:fail
popd
exit /b 1
