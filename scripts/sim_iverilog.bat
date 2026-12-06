@echo off
chcp 65001 >nul
rem ===========================================================================
rem  sim_iverilog.bat - run all 16 testbenches with Icarus Verilog
rem
rem  Usage: double-click, or run  scripts\sim_iverilog.bat
rem  Pass : sixteen lines "==== XXX TEST PASSED ===="
rem ===========================================================================
setlocal
cd /d "%~dp0.."

set "IV=C:\iverilog\bin\iverilog.exe"
set "VVP=C:\iverilog\bin\vvp.exe"
if not exist "%IV%"  set "IV=iverilog"
if not exist "%VVP%" set "VVP=vvp"

rem ---- RTL sources (layered hierarchy) ----
set "RTL=top\sys_top.v common\rst_sync.v common\tick_gen.v common\debounce.v common\sensor_snapshot.v common\env_test_mux.v common\font_rom.v modules\m_ddr2\rtl\ddr2_clk_200m.v modules\m_ddr2\rtl\ddr2_frame_hub.v modules\m_sensor_th\rtl\th_sensor.v modules\m_sensor_light\rtl\light_sensor.v modules\m_alarm\rtl\alarm_ctrl.v modules\m_alarm\rtl\buzz_drv.v modules\m_alarm\rtl\alarm_audio_sched.v modules\m_alarm\rtl\aud_pwm_drv.v modules\m_alarm\rtl\audio_voice_player.v modules\m_disp_oled\rtl\disp_ctrl.v modules\m_disp_oled\rtl\oled_spi.v modules\m_disp_oled\rtl\text_engine.v modules\m_disp_oled\rtl\seg7_display.v modules\m_disp_vga\rtl\infra\vga_clk_720p.v modules\m_disp_vga\rtl\infra\vga_timing_720p.v modules\m_disp_vga\rtl\infra\vga_cdc_mailbox.v modules\m_disp_vga\rtl\ctrl\vga_ui_fsm.v modules\m_disp_vga\rtl\ctrl\vga_actuator_ctrl.v modules\m_disp_vga\rtl\data\vga_palette.v modules\m_disp_vga\rtl\data\vga_font_aa.v modules\m_disp_vga\rtl\data\vga_font_zh.v modules\m_disp_vga\rtl\data\vga_scene_rom.v modules\m_disp_vga\rtl\data\vga_sprite_atlas.v modules\m_disp_vga\rtl\data\vga_history_buf.v modules\m_disp_vga\rtl\data\vga_bcd_conv.v modules\m_disp_vga\rtl\render\vga_render_topbar.v modules\m_disp_vga\rtl\render\vga_render_doom_fire.v modules\m_disp_vga\rtl\render\vga_render_smoke.v modules\m_disp_vga\rtl\render\vga_ppu_sprites.v modules\m_disp_vga\rtl\render\vga_render_home_scene.v modules\m_disp_vga\rtl\render\vga_render_home_chassis.v modules\m_disp_vga\rtl\render\vga_render_data.v modules\m_disp_vga\rtl\render\vga_render_config.v modules\m_disp_vga\rtl\render\vga_render_test.v modules\m_disp_vga\rtl\vga_disp.v modules\m_storage\rtl\sd_spi_block.v modules\m_storage\rtl\env_log_queue.v modules\m_storage\rtl\bmp_loader.v modules\m_storage\rtl\fat32_store.v modules\m_storage\rtl\env_storage.v modules\m_uart\rtl\uart_tx.v modules\m_uart\rtl\report_tx.v"

if not exist work_iverilog mkdir work_iverilog

echo.
echo ===== [1/16] tb_th_sensor : HDC1080 I2C driver =====
"%IV%" -g2012 -s tb_th_sensor -o work_iverilog\tb_th.vvp %RTL% modules\m_sensor_th\sim\hdc1080_model.v modules\m_sensor_th\sim\tb_th_sensor.v
if errorlevel 1 goto fail
"%VVP%" work_iverilog\tb_th.vvp
if errorlevel 1 goto fail

echo.
echo ===== [2/16] tb_light_sensor : ADC081S021 SPI driver =====
"%IV%" -g2012 -s tb_light_sensor -o work_iverilog\tb_light.vvp %RTL% modules\m_sensor_light\sim\tb_light_sensor.v
if errorlevel 1 goto fail
"%VVP%" work_iverilog\tb_light.vvp
if errorlevel 1 goto fail

echo.
echo ===== [3/16] tb_alarm : interval alarm decision =====
"%IV%" -g2012 -s tb_alarm -o work_iverilog\tb_alarm.vvp %RTL% modules\m_alarm\sim\tb_alarm.v
if errorlevel 1 goto fail
"%VVP%" work_iverilog\tb_alarm.vvp
if errorlevel 1 goto fail

echo.
echo ===== [4/16] tb_uart_tx : UART 8N1 bit timing =====
"%IV%" -g2012 -s tb_uart_tx -o work_iverilog\tb_uart.vvp %RTL% modules\m_uart\sim\tb_uart_tx.v
if errorlevel 1 goto fail
"%VVP%" work_iverilog\tb_uart.vvp
if errorlevel 1 goto fail

echo.
echo ===== [5/16] tb_report : UART report frame format =====
"%IV%" -g2012 -s tb_report -o work_iverilog\tb_report.vvp %RTL% modules\m_uart\sim\tb_report.v
if errorlevel 1 goto fail
"%VVP%" work_iverilog\tb_report.vvp
if errorlevel 1 goto fail

echo.
echo ===== [6/16] tb_text_engine : OLED 4-line text buffer =====
"%IV%" -g2012 -s tb_text_engine -o work_iverilog\tb_text.vvp %RTL% modules\m_disp_oled\sim\tb_text_engine.v
if errorlevel 1 goto fail
"%VVP%" work_iverilog\tb_text.vvp
if errorlevel 1 goto fail

echo.
echo ===== [7/16] tb_seg7_display : 8-digit 7-seg driver =====
"%IV%" -g2012 -s tb_seg7_display -o work_iverilog\tb_seg7.vvp %RTL% modules\m_disp_oled\sim\tb_seg7_display.v
if errorlevel 1 goto fail
"%VVP%" work_iverilog\tb_seg7.vvp
if errorlevel 1 goto fail

echo.
echo ===== [8/16] tb_vga_ui_fsm : 5-button FSM and Last-Change-Wins =====
"%IV%" -g2012 -s tb_vga_ui_fsm -o work_iverilog\tb_ui_fsm.vvp %RTL% modules\m_disp_vga\sim\tb_vga_ui_fsm.v
if errorlevel 1 goto fail
"%VVP%" work_iverilog\tb_ui_fsm.vvp
if errorlevel 1 goto fail

echo.
echo ===== [9/16] tb_vga_actuator_ctrl : on-chip actuator logic =====
"%IV%" -g2012 -s tb_vga_actuator_ctrl -o work_iverilog\tb_act.vvp %RTL% modules\m_disp_vga\sim\tb_vga_actuator_ctrl.v
if errorlevel 1 goto fail
"%VVP%" work_iverilog\tb_act.vvp
if errorlevel 1 goto fail

echo.
echo ===== [10/16] tb_vga_doom_fire : 128x32 Doom fire automaton =====
"%IV%" -g2012 -s tb_vga_doom_fire -o work_iverilog\tb_fire.vvp %RTL% modules\m_disp_vga\sim\tb_vga_doom_fire.v
if errorlevel 1 goto fail
"%VVP%" work_iverilog\tb_fire.vvp
if errorlevel 1 goto fail

echo.
echo ===== [11/16] tb_vga_disp : 720p60 timing, CDC, HOME/DATA/CONFIG UI =====
"%IV%" -g2012 -s tb_vga_disp -o work_iverilog\tb_vga.vvp %RTL% modules\m_disp_vga\sim\tb_vga_disp.v
if errorlevel 1 goto fail
"%VVP%" work_iverilog\tb_vga.vvp
if errorlevel 1 goto fail

echo.
echo ===== [12/16] tb_sd_spi_block : SDHC/SDXC SPI block driver =====
"%IV%" -g2012 -s tb_sd_spi_block -o work_iverilog\tb_sd.vvp %RTL% modules\m_storage\sim\tb_sd_spi_block.v
if errorlevel 1 goto fail
"%VVP%" work_iverilog\tb_sd.vvp
if errorlevel 1 goto fail

echo.
echo ===== [13/16] tb_bmp_loader : 1128x568 24-bit BMP -> 128-bit RGB565 =====
"%IV%" -g2012 -s tb_bmp_loader -o work_iverilog\tb_bmp.vvp %RTL% modules\m_storage\sim\tb_bmp_loader.v
if errorlevel 1 goto fail
"%VVP%" work_iverilog\tb_bmp.vvp
if errorlevel 1 goto fail

echo.
echo ===== [14/16] tb_fat32_store : FAT32 16-slot flat IMAGES + optional log =====
"%IV%" -g2012 -s tb_fat32_store -o work_iverilog\tb_fat32.vvp %RTL% modules\m_storage\sim\tb_fat32_store.v
if errorlevel 1 goto fail
"%VVP%" work_iverilog\tb_fat32.vvp
if errorlevel 1 goto fail

echo.
echo ===== [15/16] tb_ddr2_frame_hub : DDR2 16-slot frame hub + scanline ripple =====
"%IV%" -g2012 -s tb_ddr2_frame_hub -o work_iverilog\tb_ddr2.vvp %RTL% modules\m_ddr2\sim\tb_ddr2_frame_hub.v
if errorlevel 1 goto fail
"%VVP%" work_iverilog\tb_ddr2.vvp
if errorlevel 1 goto fail

echo.
echo ===== [16/16] sys_tb : full system end-to-end test =====
"%IV%" -g2012 -s sys_tb -o work_iverilog\tb_sys.vvp %RTL% modules\m_sensor_th\sim\hdc1080_model.v top\sys_tb.v
if errorlevel 1 goto fail
"%VVP%" work_iverilog\tb_sys.vvp
if errorlevel 1 goto fail

echo.
echo ===== DONE: you should see 16 x "TEST PASSED" above =====
endlocal
exit /b 0

:fail
echo.
echo *** compile or simulation FAILED, see errors above ***
endlocal
exit /b 1
