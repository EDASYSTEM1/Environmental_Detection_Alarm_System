## ============================================================================
##  xdc/vga_cdc.xdc —— 系统域 (100 MHz) / VGA 像素域 (74.25 MHz) / DDR2 UI 域 (81.25 MHz)
##                     CDC 时序例外约束
##
##  仅对显式同步器首级、像素复位预置、格雷码指针与握手/行预取锁存总线施加局部例外，
##  保持全部域内路径完整静态时序分析。
## ============================================================================

# 1) VGA 邮箱 Req/Ack 单比特两级同步器首级输入
set vga_cdc_sync_inputs [get_pins -hier -regexp {.*u_video_mailbox/(ack_sync|req_sync)_reg\[0\]/D}]
set_false_path -to $vga_cdc_sync_inputs

# 2) MMCM LOCKED 失锁异步预置至像素域复位同步器
set vga_pix_rst_presets [get_pins -hier -regexp {.*u_video_clock/u_pixel_reset/sync_q_reg\[[01]\]/PRE}]
set_false_path -to $vga_pix_rst_presets

# 3) VGA 握手邮箱捆绑载荷总线：发送端在收到 ack 前保持不变，限制单源周期内稳定
set vga_payload_src [get_cells -hier -filter {IS_SEQUENTIAL && NAME =~ *u_video_mailbox/hold_data_reg*}]
set vga_payload_dst [get_cells -hier -filter {IS_SEQUENTIAL && NAME =~ *u_video_mailbox/arrived_data_reg*}]
set_max_delay -datapath_only 10.000 -from $vga_payload_src -to $vga_payload_dst

# 4) DDR2 Frame Hub 单比特同步器首级输入（init_calib_complete / underrun / line prefetch / audio req&ack）
set ddr_sync_inputs [get_pins -hier -regexp {.*u_ddr2_hub/(calib_sync|underrun_sync|ui_req_sync|aud_req_sync|aud_ack_sync)_reg\[0\]/D}]
set_false_path -to $ddr_sync_inputs

# 5) DDR2 异步写 FIFO 格雷码指针跨时钟域（约束单拍延迟 < 8 ns，含综合合并的 MSB bin_reg[6]）
set ddr_wptr_src [get_cells -hier -filter {IS_SEQUENTIAL && (NAME =~ *u_ddr2_hub/wptr_gray_reg* || NAME =~ *u_ddr2_hub/wptr_bin_reg*)}]
set ddr_wptr_dst [get_cells -hier -filter {IS_SEQUENTIAL && NAME =~ *u_ddr2_hub/wptr_gray_sync1_reg*}]
set_max_delay -datapath_only 8.000 -from $ddr_wptr_src -to $ddr_wptr_dst

set ddr_rptr_src [get_cells -hier -filter {IS_SEQUENTIAL && (NAME =~ *u_ddr2_hub/rptr_gray_reg* || NAME =~ *u_ddr2_hub/rptr_bin_reg*)}]
set ddr_rptr_dst [get_cells -hier -filter {IS_SEQUENTIAL && NAME =~ *u_ddr2_hub/rptr_gray_sync1_reg*}]
set_max_delay -datapath_only 8.000 -from $ddr_rptr_src -to $ddr_rptr_dst

# 6) DDR2 行预取锁存地址与乒乓 bank（pix_clk 在整行 22.2 us 内保持不变，纯 FF->FF 跨至 ui_clk）
set ddr_req_src [get_cells -hier -filter {IS_SEQUENTIAL && (NAME =~ *u_ddr2_hub/req_line_addr_pix_reg* || NAME =~ *u_ddr2_hub/req_bank_pix_reg*)}]
set ddr_req_dst [get_cells -hier -filter {IS_SEQUENTIAL && (NAME =~ *u_ddr2_hub/rd_pend_addr_reg* || NAME =~ *u_ddr2_hub/rd_pend_bank_reg*)}]
set_max_delay -datapath_only 10.000 -from $ddr_req_src -to $ddr_req_dst

# 7) DDR2 音频单 Burst 读地址（sys_clk -> ui_clk）与返回数据（ui_clk -> sys_clk），req/ack 握手保持稳定
set ddr_aud_addr_src [get_cells -hier -filter {IS_SEQUENTIAL && NAME =~ *u_ddr2_hub/aud_req_addr_sys_reg*}]
set ddr_aud_addr_dst [get_cells -hier -filter {IS_SEQUENTIAL && NAME =~ *u_ddr2_hub/aud_pend_addr_reg*}]
set_max_delay -datapath_only 10.000 -from $ddr_aud_addr_src -to $ddr_aud_addr_dst

set ddr_aud_data_src [get_cells -hier -filter {IS_SEQUENTIAL && NAME =~ *u_ddr2_hub/aud_rd_data_ui_reg*}]
set ddr_aud_data_dst [get_cells -hier -filter {IS_SEQUENTIAL && NAME =~ *u_ddr2_hub/aud_rd_data_reg*}]
set_max_delay -datapath_only 10.000 -from $ddr_aud_data_src -to $ddr_aud_data_dst
