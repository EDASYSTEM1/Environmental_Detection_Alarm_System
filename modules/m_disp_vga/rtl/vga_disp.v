// ============================================================================
//  modules/m_disp_vga/rtl/vga_disp.v
//  1280x720@60Hz 三界面微缩生态监视箱 VGA 子系统顶层（阶段 4：全 3 界面完整渲染）
//
//  架构：
//    - 100 MHz 域：vga_ui_fsm + vga_actuator_ctrl + 227-bit vga_cdc_mailbox
//    - 74.25 MHz 域：vga_clk_720p + vga_timing_720p + vga_history_buf + vga_bcd_conv
//                    + vga_palette + 并行 3 级像素渲染器 (topbar / home / data / config)
//                    -> Stage 4 消隐全黑寄存输出
// ============================================================================
`default_nettype none

module vga_disp #(
    parameter integer HIST_SAMPLE_FRAMES = 30,
    parameter integer STRIP_MAX = 96
) (
    input  wire               clk,
    input  wire               rst,
    input  wire signed [15:0] temp_x10,
    input  wire        [15:0] humi_x10,
    input  wire        [15:0] lux,
    input  wire        [3:0]  alarm_level,
    input  wire        [3:0]  alarm_src,
    input  wire        [5:0]  alarm_detail,
    input  wire        [7:0]  sensor_status,
    input  wire        [15:0] sw,
    input  wire        [4:0]  btn,
    // 来自 env_storage（100 MHz 域）的 DDR2 16 槽静态母版与音频元数据
    input  wire               ddr_scene_ready,
    input  wire        [3:0]  ddr_scene_id,
    input  wire               ddr_loading,
    input  wire               ddr_voice_ready,
    // 阶段 9C：测试注入与声学调度实时监视输入（100 MHz 域）
    input  wire        [2:0]  eff_fault_detail,
    input  wire        [2:0]  test_conflict,
    input  wire        [1:0]  audio_phase,
    input  wire        [3:0]  buzz_pattern_id,
    // 与 ddr2_frame_hub 对接的 74.25 MHz 扫描读口
    output wire               vga_pix_clk,
    output wire               vga_pix_rst,
    output wire               vga_ddr_rd_en,
    output wire        [6:0]  vga_ddr_slot,
    output wire        [10:0] vga_x,
    output wire        [9:0]  vga_y,
    output wire        [9:0]  vga_g_bot,
    output wire signed [2:0]  vga_ddr_ripple_dx,
    input  wire        [15:0] vga_ddr_pix_s2,

    output wire signed [15:0] t_min_x10,
    output wire signed [15:0] t_max_x10,
    output wire        [15:0] h_min_x10,
    output wire        [15:0] h_max_x10,
    output wire        [15:0] l_min,
    output wire        [15:0] l_max,
    output wire               cfg_buzz_en,
    output wire               cfg_global_mute,
    output wire               cfg_lang_zh,
    output wire               cfg_test_mode,
    output wire        [1:0]  cfg_audio_mode,
    output wire               home_box_id_out,
    output wire               strip_enable,
    output wire               strip_force_on,
    input  wire        [7:0]  strip_level,
    output wire               fan_request,
    output wire               fan_reverse,
    output wire               humid_request,

    output reg         [3:0]  vga_r,
    output reg         [3:0]  vga_g,
    output reg         [3:0]  vga_b,
    output reg                vga_hs,
    output reg                vga_vs
);

    // ========================================================================
    // 1. 74.25 MHz 像素时钟与 1280x720@60Hz 时序基座
    // ========================================================================
    wire pix_clk, pix_rst;

    vga_clk_720p u_video_clock (
        .clk     (clk),
        .rst     (rst),
        .pix_clk (pix_clk),
        .pix_rst (pix_rst)
    );

    wire [10:0] x;
    wire [9:0]  y;
    wire        hs_raw, vs_raw, visible, frame_load, frame_start;

    vga_timing_720p u_timing (
        .pix_clk     (pix_clk),
        .pix_rst     (pix_rst),
        .x           (x),
        .y           (y),
        .hs          (hs_raw),
        .vs          (vs_raw),
        .visible     (visible),
        .frame_load  (frame_load),
        .frame_start (frame_start)
    );

    // ========================================================================
    // 2. 100 MHz 域：5 按键状态机 + 片内执行器联动状态机
    // ========================================================================
    wire [1:0] page_id_sys, data_view_sys, led_mode_sys, fan_mode_sys, humid_mode_sys;
    wire       home_box_id_sys, home_hud_compact_sys, edit_limit_mode_sys;
    wire [2:0] edit_slot_sys, edit_step_idx_sys;
    wire [3:0] setting_cursor_sys;
    wire       auto_react_master_sys, cfg_theme_light_sys;

    vga_ui_fsm u_ui_fsm (
        .clk               (clk),
        .rst               (rst),
        .btn               (btn),
        .sw                (sw),
        .page_id           (page_id_sys),
        .home_box_id       (home_box_id_sys),
        .home_hud_compact  (home_hud_compact_sys),
        .data_view         (data_view_sys),
        .edit_limit_mode   (edit_limit_mode_sys),
        .edit_slot         (edit_slot_sys),
        .edit_step_idx     (edit_step_idx_sys),
        .setting_cursor    (setting_cursor_sys),
        .t_min_x10         (t_min_x10),
        .t_max_x10         (t_max_x10),
        .h_min_x10         (h_min_x10),
        .h_max_x10         (h_max_x10),
        .l_min             (l_min),
        .l_max             (l_max),
        .auto_react_master (auto_react_master_sys),
        .led_mode          (led_mode_sys),
        .fan_mode          (fan_mode_sys),
        .humid_mode        (humid_mode_sys),
        .cfg_buzz_en       (cfg_buzz_en),
        .cfg_global_mute   (cfg_global_mute),
        .cfg_theme_light   (cfg_theme_light_sys),
        .cfg_audio_mode    (cfg_audio_mode),
        .cfg_lang_zh       (cfg_lang_zh),
        .cfg_test_mode     (cfg_test_mode)
    );

    wire        led_on_sys, fan_on_sys, humid_on_sys;
    wire [6:0]  led_pct_sys, humid_lvl_sys;
    wire [11:0] fan_rpm_sys;
    wire [2:0]  led_reason_sys, fan_reason_sys, humid_reason_sys;

    assign strip_force_on = (led_mode_sys == 2'd1);
    assign strip_enable   = strip_force_on || ((led_mode_sys == 2'd0) && auto_react_master_sys);
    assign fan_request   = fan_on_sys;
    assign humid_request = humid_on_sys;

    vga_actuator_ctrl #(.STRIP_MAX(STRIP_MAX)) u_actuator_ctrl (
        .clk               (clk),
        .rst               (rst),
        .temp_x10          (temp_x10),
        .humi_x10          (humi_x10),
        .strip_level       (strip_level),
        .t_max_x10         (t_max_x10),
        .h_min_x10         (h_min_x10),
        .alarm_detail      (alarm_detail),
        .fault_detail      (eff_fault_detail),
        .auto_react_master (auto_react_master_sys),
        .led_mode          (led_mode_sys),
        .fan_mode          (fan_mode_sys),
        .humid_mode        (humid_mode_sys),
        .led_on            (led_on_sys),
        .led_pct           (led_pct_sys),
        .led_reason        (led_reason_sys),
        .fan_on            (fan_on_sys),
        .fan_reverse       (fan_reverse),
        .fan_rpm           (fan_rpm_sys),
        .fan_reason        (fan_reason_sys),
        .humid_on          (humid_on_sys),
        .humid_lvl         (humid_lvl_sys),
        .humid_reason      (humid_reason_sys)
    );

    assign home_box_id_out = home_box_id_sys;

    // ========================================================================
    // 3. 100 MHz -> 74.25 MHz 270-bit 握手邮箱（场消隐原子提交）
    // ========================================================================
    localparam integer MAILBOX_W = 27 + 33 + 96 + 70 + 38 + 6;

    wire [MAILBOX_W-1:0] live_payload = {
        ddr_loading, ddr_scene_ready, ddr_scene_id,
        ddr_voice_ready, cfg_lang_zh, cfg_test_mode, cfg_audio_mode,
        sw, eff_fault_detail, test_conflict, audio_phase, buzz_pattern_id,
        page_id_sys, home_box_id_sys, home_hud_compact_sys, data_view_sys,
        edit_limit_mode_sys, edit_slot_sys, edit_step_idx_sys, setting_cursor_sys, auto_react_master_sys,
        led_mode_sys, fan_mode_sys, humid_mode_sys, cfg_theme_light_sys,
        cfg_global_mute, cfg_buzz_en,
        t_min_x10, t_max_x10, h_min_x10, h_max_x10, l_min, l_max,
        temp_x10, humi_x10, lux, sensor_status, alarm_level, alarm_src, alarm_detail,
        led_on_sys, led_pct_sys, led_reason_sys,
        fan_on_sys, fan_rpm_sys, fan_reason_sys,
        humid_on_sys, humid_lvl_sys, humid_reason_sys
    };

    wire [MAILBOX_W-1:0] frame_payload;

    vga_cdc_mailbox #(.WIDTH(MAILBOX_W)) u_video_mailbox (
        .clk        (clk),
        .rst        (rst),
        .pix_clk    (pix_clk),
        .pix_rst    (pix_rst),
        .frame_load (frame_load),
        .live_data  (live_payload),
        .frame_data (frame_payload)
    );

    wire               p_ddr_loading;
    wire               p_ddr_scene_ready;
    wire        [3:0]  p_ddr_scene_id;
    wire               p_ddr_voice_ready;
    wire               p_lang_zh, p_test_mode;
    wire        [1:0]  p_audio_mode;
    wire        [15:0] p_sw_sync;
    wire        [2:0]  p_fault_detail, p_test_conflict;
    wire        [1:0]  p_audio_phase;
    wire        [3:0]  p_buzz_pattern_id;
    wire [1:0]         p_page_id, p_data_view, p_led_mode, p_fan_mode, p_humid_mode;
    wire               p_home_box_id, p_home_hud_compact, p_edit_mode;
    wire [2:0]         p_edit_slot, p_edit_step_idx;
    wire [3:0]         p_setting_cursor;
    wire               p_auto_react_master, p_theme_light, p_global_mute, p_buzz_en;
    wire signed [15:0] p_t_min_x10, p_t_max_x10, p_temp_x10;
    wire        [15:0] p_h_min_x10, p_h_max_x10, p_l_min, p_l_max, p_humi_x10, p_lux;
    wire        [7:0]  p_sensor_status;
    wire        [3:0]  p_alarm_level, p_alarm_src;
    wire        [5:0]  p_alarm_detail;
    wire               p_led_on, p_fan_on, p_humid_on;
    wire        [6:0]  p_led_pct, p_humid_lvl;
    wire        [11:0] p_fan_rpm;
    wire        [2:0]  p_led_reason, p_fan_reason, p_humid_reason;

    assign {
        p_ddr_loading, p_ddr_scene_ready, p_ddr_scene_id,
        p_ddr_voice_ready, p_lang_zh, p_test_mode, p_audio_mode,
        p_sw_sync, p_fault_detail, p_test_conflict, p_audio_phase, p_buzz_pattern_id,
        p_page_id, p_home_box_id, p_home_hud_compact, p_data_view,
        p_edit_mode, p_edit_slot, p_edit_step_idx, p_setting_cursor, p_auto_react_master,
        p_led_mode, p_fan_mode, p_humid_mode, p_theme_light,
        p_global_mute, p_buzz_en,
        p_t_min_x10, p_t_max_x10, p_h_min_x10, p_h_max_x10, p_l_min, p_l_max,
        p_temp_x10, p_humi_x10, p_lux, p_sensor_status, p_alarm_level, p_alarm_src, p_alarm_detail,
        p_led_on, p_led_pct, p_led_reason,
        p_fan_on, p_fan_rpm, p_fan_reason,
        p_humid_on, p_humid_lvl, p_humid_reason
    } = frame_payload;

    wire p_fault       = (|p_fault_detail) || p_alarm_src[3];
    wire p_any_alarm   = p_fault || (p_alarm_level >= 4'd2) || (|p_alarm_detail);
    wire p_buzz_active = p_any_alarm && p_buzz_en && !p_global_mute;

    reg [5:0] frame_cnt;
    reg [1:0] blank_d;
    always @(posedge pix_clk) begin
        if (pix_rst) begin
            frame_cnt <= 6'd0;
            blank_d   <= 2'd0;
        end else begin
            blank_d <= {blank_d[0], frame_start};
            if (frame_start)
                frame_cnt <= frame_cnt + 6'd1;
        end
    end

    // ========================================================================
    // 4. 像素域历史波形缓冲 + 消隐期串行 BCD + 完整调色板
    // ========================================================================
    wire [7:0] data_scope_rd_idx;
    wire [7:0] home_scope_rd_idx;
    wire [7:0] scope_rd_idx = (p_page_id == 2'd0) ? home_scope_rd_idx : data_scope_rd_idx;
    wire [7:0] t_cur_q, t_prev_q, h_cur_q, h_prev_q, l_cur_q, l_prev_q;
    wire [7:0] q_t_live, q_h_live, q_l_live;
    wire [7:0] q_t_min, q_t_max, q_h_min, q_h_max, q_l_min, q_l_max;
    wire signed [15:0] stat_t_min, stat_t_max;
    wire        [15:0] stat_h_min, stat_h_max, stat_l_min, stat_l_max;

    vga_history_buf #(
        .SAMPLE_FRAMES (HIST_SAMPLE_FRAMES)
    ) u_history (
        .pix_clk     (pix_clk),
        .pix_rst     (pix_rst),
        .frame_start (frame_start),
        .temp_x10    (p_temp_x10),
        .humi_x10    (p_humi_x10),
        .lux         (p_lux),
        .t_min_x10   (p_t_min_x10),
        .t_max_x10   (p_t_max_x10),
        .h_min_x10   (p_h_min_x10),
        .h_max_x10   (p_h_max_x10),
        .l_min       (p_l_min),
        .l_max       (p_l_max),
        .temp_ok     (!p_fault_detail[0]),
        .humi_ok     (!p_fault_detail[1]),
        .lux_ok      (!p_fault_detail[2]),
        .rd_idx      (scope_rd_idx),
        .t_cur_q     (t_cur_q),   .t_prev_q   (t_prev_q),
        .h_cur_q     (h_cur_q),   .h_prev_q   (h_prev_q),
        .l_cur_q     (l_cur_q),   .l_prev_q   (l_prev_q),
        .q_t_live    (q_t_live),  .q_h_live   (q_h_live),  .q_l_live (q_l_live),
        .q_t_min     (q_t_min),   .q_t_max    (q_t_max),
        .q_h_min     (q_h_min),   .q_h_max    (q_h_max),
        .q_l_min     (q_l_min),   .q_l_max    (q_l_max),
        .stat_t_min  (stat_t_min),.stat_t_max (stat_t_max),
        .stat_h_min  (stat_h_min),.stat_h_max (stat_h_max),
        .stat_l_min  (stat_l_min),.stat_l_max (stat_l_max)
    );

    wire signed [15:0] stat_min_sel = (p_data_view == 2'd1) ? stat_t_min :
                                      (p_data_view == 2'd2) ? $signed(stat_h_min) : $signed(stat_l_min);
    wire signed [15:0] stat_max_sel = (p_data_view == 2'd1) ? stat_t_max :
                                      (p_data_view == 2'd2) ? $signed(stat_h_max) : $signed(stat_l_max);
    wire               stat_signed  = (p_data_view == 2'd1);

    wire       t_neg, tmax_neg, tmin_neg, smin_neg, smax_neg;
    wire [3:0] t_d2, t_d1, t_d0;
    wire [3:0] h_d3, h_d2, h_d1, h_d0;
    wire [3:0] l_d3, l_d2, l_d1, l_d0;
    wire [3:0] tmax_d2, tmax_d1, tmax_d0, tmin_d2, tmin_d1, tmin_d0;
    wire [3:0] hmax_d2, hmax_d1, hmax_d0, hmin_d2, hmin_d1, hmin_d0;
    wire [3:0] lmax_d2, lmax_d1, lmax_d0, lmin_d2, lmin_d1, lmin_d0;
    wire [3:0] smin_d3, smin_d2, smin_d1, smin_d0;
    wire [3:0] smax_d3, smax_d2, smax_d1, smax_d0;
    wire [3:0] led_d2, led_d1, led_d0;
    wire [3:0] fan_d3, fan_d2, fan_d1, fan_d0;
    wire [3:0] hum_d2, hum_d1, hum_d0;

    vga_bcd_conv u_bcd (
        .pix_clk      (pix_clk),
        .pix_rst      (pix_rst),
        .start_pulse  (blank_d[1]),
        .temp_x10     (p_temp_x10),
        .humi_x10     (p_humi_x10),
        .lux          (p_lux),
        .t_max_x10    (p_t_max_x10),
        .t_min_x10    (p_t_min_x10),
        .h_max_x10    (p_h_max_x10),
        .h_min_x10    (p_h_min_x10),
        .l_max        (p_l_max),
        .l_min        (p_l_min),
        .stat_min_sel (stat_min_sel),
        .stat_max_sel (stat_max_sel),
        .stat_signed  (stat_signed),
        .led_pct      (p_led_pct),
        .fan_rpm      (p_fan_rpm),
        .humid_lvl    (p_humid_lvl),
        .t_neg        (t_neg),   .t_d2 (t_d2), .t_d1 (t_d1), .t_d0 (t_d0),
        .h_d3         (h_d3),    .h_d2 (h_d2), .h_d1 (h_d1), .h_d0 (h_d0),
        .l_d3         (l_d3),    .l_d2 (l_d2), .l_d1 (l_d1), .l_d0 (l_d0),
        .tmax_neg     (tmax_neg),.tmax_d2 (tmax_d2), .tmax_d1 (tmax_d1), .tmax_d0 (tmax_d0),
        .tmin_neg     (tmin_neg),.tmin_d2 (tmin_d2), .tmin_d1 (tmin_d1), .tmin_d0 (tmin_d0),
        .hmax_d2      (hmax_d2), .hmax_d1 (hmax_d1), .hmax_d0 (hmax_d0),
        .hmin_d2      (hmin_d2), .hmin_d1 (hmin_d1), .hmin_d0 (hmin_d0),
        .lmax_d2      (lmax_d2), .lmax_d1 (lmax_d1), .lmax_d0 (lmax_d0),
        .lmin_d2      (lmin_d2), .lmin_d1 (lmin_d1), .lmin_d0 (lmin_d0),
        .smin_neg     (smin_neg),.smin_d3 (smin_d3), .smin_d2 (smin_d2), .smin_d1 (smin_d1), .smin_d0 (smin_d0),
        .smax_neg     (smax_neg),.smax_d3 (smax_d3), .smax_d2 (smax_d2), .smax_d1 (smax_d1), .smax_d0 (smax_d0),
        .led_d2       (led_d2),  .led_d1  (led_d1),  .led_d0  (led_d0),
        .fan_d3       (fan_d3),  .fan_d2  (fan_d2),  .fan_d1  (fan_d1),  .fan_d0 (fan_d0),
        .hum_d2       (hum_d2),  .hum_d1  (hum_d1),  .hum_d0  (hum_d0)
    );

    wire [11:0] c_top_bg, c_top_alarm, c_top_fault, c_top_line, c_brand_txt;
    wire [11:0] c_mode_bg, c_mode_fg, c_mode_edit_bg, c_mode_edit_fg;
    wire [11:0] c_tab_bg, c_tab_act_bg, c_tab_act_edit;
    wire [11:0] c_tab_border, c_tab_act_border, c_tab_edit_border;
    wire [11:0] c_tab_txt, c_tab_act_txt;
    wire [11:0] c_sw_bg, c_sw_border, c_sw_txt;
    wire [11:0] c_st_ok_bg, c_st_al_bg, c_st_ft_bg;
    wire [11:0] c_mute_bg, c_mute_fg, c_bzoff_bg, c_buzz_hi_bg, c_buzz_lo_bg;
    wire [11:0] c_page_bg, c_card_bg, c_card_bad, c_card_border, c_grid;
    wire [11:0] c_val_txt, c_sub_txt, c_dim_txt;
    wire [11:0] c_ok, c_hi, c_lo, c_warn, c_err;
    wire [11:0] c_ch_temp, c_ch_humi, c_ch_lux;
    wire [11:0] c_scope_bg, c_scope_safe, c_scope_hi, c_scope_lo, c_scope_dot;
    wire [11:0] c_lim_bg, c_lim_edit_bg, c_lim_hi_bg, c_lim_lo_bg;
    wire [11:0] c_lim_hi_txt, c_lim_lo_txt, c_lim_edit_txt;
    wire [11:0] c_subtab_bg, c_subtab_act_bg, c_edit_ban_bg, c_edit_ban_act;
    wire [11:0] c_hint_txt, c_hint_edit;
    wire [11:0] c_row_bg, c_row_focus, c_row_border, c_badge_bg, c_heading;
    wire [11:0] c_act_led_bg, c_act_fan_bg, c_act_hum_bg, c_act_buz_bg;
    wire [11:0] c_mat_bg, c_mat_off;
    wire [11:0] c_fan_frame, c_fan_bore, c_fan_blade, c_fan_idle;
    wire [11:0] c_hum_head, c_hum_body, c_bar_off, c_sum_track;
    wire [11:0] c_hood_0, c_hood_1, c_hood_2, c_hood_edge, c_hood_seal;
    wire [11:0] c_side_0, c_side_1, c_side_2;
    wire [11:0] c_base_0, c_base_1, c_base_2, c_base_edge;
    wire [11:0] c_recess, c_recess_bdr, c_rivet, c_led_bay, c_led_off;
    wire [11:0] c_tube_bg, c_tube_bdr, c_tick, c_vent_bg, c_vent_off, c_tank_bg;
    wire [11:0] c_panel_bg, c_panel_bad, c_panel_bdr;
    wire [11:0] c_mini_scope_bg, c_mini_scope_bdr, c_track_bg;

    vga_palette u_palette (
        .theme_light       (p_theme_light),
        .c_top_bg          (c_top_bg),          .c_top_alarm       (c_top_alarm),
        .c_top_fault       (c_top_fault),       .c_top_line        (c_top_line),
        .c_brand_txt       (c_brand_txt),
        .c_mode_bg         (c_mode_bg),         .c_mode_fg         (c_mode_fg),
        .c_mode_edit_bg    (c_mode_edit_bg),    .c_mode_edit_fg    (c_mode_edit_fg),
        .c_tab_bg          (c_tab_bg),          .c_tab_act_bg      (c_tab_act_bg),
        .c_tab_act_edit    (c_tab_act_edit),    .c_tab_border      (c_tab_border),
        .c_tab_act_border  (c_tab_act_border),  .c_tab_edit_border (c_tab_edit_border),
        .c_tab_txt         (c_tab_txt),         .c_tab_act_txt     (c_tab_act_txt),
        .c_sw_bg           (c_sw_bg),           .c_sw_border       (c_sw_border),
        .c_sw_txt          (c_sw_txt),
        .c_st_ok_bg        (c_st_ok_bg),        .c_st_al_bg        (c_st_al_bg),
        .c_st_ft_bg        (c_st_ft_bg),
        .c_mute_bg         (c_mute_bg),         .c_mute_fg         (c_mute_fg),
        .c_bzoff_bg        (c_bzoff_bg),        .c_buzz_hi_bg      (c_buzz_hi_bg),
        .c_buzz_lo_bg      (c_buzz_lo_bg),
        .c_page_bg         (c_page_bg),         .c_card_bg         (c_card_bg),
        .c_card_bad        (c_card_bad),        .c_card_border     (c_card_border),
        .c_grid            (c_grid),
        .c_val_txt         (c_val_txt),         .c_sub_txt         (c_sub_txt),
        .c_dim_txt         (c_dim_txt),
        .c_ok              (c_ok),              .c_hi              (c_hi),
        .c_lo              (c_lo),              .c_warn            (c_warn),
        .c_err             (c_err),
        .c_ch_temp         (c_ch_temp),         .c_ch_humi         (c_ch_humi),
        .c_ch_lux          (c_ch_lux),
        .c_scope_bg        (c_scope_bg),        .c_scope_safe      (c_scope_safe),
        .c_scope_hi        (c_scope_hi),        .c_scope_lo        (c_scope_lo),
        .c_scope_dot       (c_scope_dot),
        .c_lim_bg          (c_lim_bg),          .c_lim_edit_bg     (c_lim_edit_bg),
        .c_lim_hi_bg       (c_lim_hi_bg),       .c_lim_lo_bg       (c_lim_lo_bg),
        .c_lim_hi_txt      (c_lim_hi_txt),      .c_lim_lo_txt      (c_lim_lo_txt),
        .c_lim_edit_txt    (c_lim_edit_txt),
        .c_subtab_bg       (c_subtab_bg),       .c_subtab_act_bg   (c_subtab_act_bg),
        .c_edit_ban_bg     (c_edit_ban_bg),     .c_edit_ban_act    (c_edit_ban_act),
        .c_hint_txt        (c_hint_txt),        .c_hint_edit       (c_hint_edit),
        .c_row_bg          (c_row_bg),          .c_row_focus       (c_row_focus),
        .c_row_border      (c_row_border),      .c_badge_bg        (c_badge_bg),
        .c_heading         (c_heading),
        .c_act_led_bg      (c_act_led_bg),      .c_act_fan_bg      (c_act_fan_bg),
        .c_act_hum_bg      (c_act_hum_bg),      .c_act_buz_bg      (c_act_buz_bg),
        .c_mat_bg          (c_mat_bg),          .c_mat_off         (c_mat_off),
        .c_fan_frame       (c_fan_frame),       .c_fan_bore        (c_fan_bore),
        .c_fan_blade       (c_fan_blade),       .c_fan_idle        (c_fan_idle),
        .c_hum_head        (c_hum_head),        .c_hum_body        (c_hum_body),
        .c_bar_off         (c_bar_off),         .c_sum_track       (c_sum_track),
        .c_hood_0          (c_hood_0),          .c_hood_1          (c_hood_1),
        .c_hood_2          (c_hood_2),          .c_hood_edge       (c_hood_edge),
        .c_hood_seal       (c_hood_seal),
        .c_side_0          (c_side_0),          .c_side_1          (c_side_1),
        .c_side_2          (c_side_2),
        .c_base_0          (c_base_0),          .c_base_1          (c_base_1),
        .c_base_2          (c_base_2),          .c_base_edge       (c_base_edge),
        .c_recess          (c_recess),          .c_recess_bdr      (c_recess_bdr),
        .c_rivet           (c_rivet),           .c_led_bay         (c_led_bay),
        .c_led_off         (c_led_off),
        .c_tube_bg         (c_tube_bg),         .c_tube_bdr        (c_tube_bdr),
        .c_tick            (c_tick),            .c_vent_bg         (c_vent_bg),
        .c_vent_off        (c_vent_off),        .c_tank_bg         (c_tank_bg),
        .c_panel_bg        (c_panel_bg),        .c_panel_bad       (c_panel_bad),
        .c_panel_bdr       (c_panel_bdr),
        .c_mini_scope_bg   (c_mini_scope_bg),   .c_mini_scope_bdr  (c_mini_scope_bdr),
        .c_track_bg        (c_track_bg)
    );

    // ========================================================================
    // 5. 全界面共享 2-bit AA + 16x16 中文字库 + 并行 3 级像素渲染器
    // ========================================================================
    wire [11:0] topbar_rgb_s3;
    wire [11:0] data_rgb_s3;
    wire [11:0] config_rgb_s3;
    wire [11:0] test_rgb_s3;

    wire [7:0]  top_font_ch_s1, data_font_ch_s1, cfg_font_ch_s1, chas_font_ch_s1, haz_font_ch_s1, test_font_ch_s1;
    wire [4:0]  top_font_row_s1, data_font_row_s1, cfg_font_row_s1, chas_font_row_s1, haz_font_row_s1, test_font_row_s1;
    wire [8:0]  top_zh_id_s1, data_zh_id_s1, cfg_zh_id_s1, chas_zh_id_s1, haz_zh_id_s1, test_zh_id_s1;
    wire [3:0]  top_zh_row_s1, data_zh_row_s1, cfg_zh_row_s1, chas_zh_row_s1, haz_zh_row_s1, test_zh_row_s1;
    wire        haz_font_en_s1, haz_zh_en_s1;
    wire [15:0] shared_font_sm_s2;
    wire [23:0] shared_font_lg_s2;
    wire [15:0] shared_font_zh_s2;

    reg [2:0]  hs_pipe, vs_pipe, de_pipe, top_pipe;

    wire [7:0]  home_font_ch_s1  = haz_font_en_s1 ? haz_font_ch_s1  : chas_font_ch_s1;
    wire [4:0]  home_font_row_s1 = haz_font_en_s1 ? haz_font_row_s1 : chas_font_row_s1;
    wire [7:0]  body_font_ch_s1  = (p_page_id == 2'd1) ? data_font_ch_s1  :
                                   (p_page_id == 2'd2) ? cfg_font_ch_s1   :
                                   (p_page_id == 2'd3) ? test_font_ch_s1  : home_font_ch_s1;
    wire [4:0]  body_font_row_s1 = (p_page_id == 2'd1) ? data_font_row_s1 :
                                   (p_page_id == 2'd2) ? cfg_font_row_s1  :
                                   (p_page_id == 2'd3) ? test_font_row_s1 : home_font_row_s1;
    wire [7:0]  shared_font_ch_s1  = top_pipe[0] ? top_font_ch_s1  : body_font_ch_s1;
    wire [4:0]  shared_font_row_s1 = top_pipe[0] ? top_font_row_s1 : body_font_row_s1;

    wire [8:0]  home_zh_id_s1    = haz_zh_en_s1 ? haz_zh_id_s1  : chas_zh_id_s1;
    wire [3:0]  home_zh_row_s1   = haz_zh_en_s1 ? haz_zh_row_s1 : chas_zh_row_s1;
    wire [8:0]  body_zh_id_s1    = (p_page_id == 2'd1) ? data_zh_id_s1  :
                                   (p_page_id == 2'd2) ? cfg_zh_id_s1   :
                                   (p_page_id == 2'd3) ? test_zh_id_s1  : home_zh_id_s1;
    wire [3:0]  body_zh_row_s1   = (p_page_id == 2'd1) ? data_zh_row_s1 :
                                   (p_page_id == 2'd2) ? cfg_zh_row_s1  :
                                   (p_page_id == 2'd3) ? test_zh_row_s1 : home_zh_row_s1;
    wire [8:0]  shared_zh_id_s1  = top_pipe[0] ? top_zh_id_s1  : body_zh_id_s1;
    wire [3:0]  shared_zh_row_s1 = top_pipe[0] ? top_zh_row_s1 : body_zh_row_s1;

    vga_font_aa u_font_aa (
        .clk         (pix_clk),
        .ch          (shared_font_ch_s1),
        .row         (shared_font_row_s1),
        .row_bits_sm (shared_font_sm_s2),
        .row_bits_lg (shared_font_lg_s2)
    );

    vga_font_zh u_font_zh (
        .clk         (pix_clk),
        .zh_id       (shared_zh_id_s1),
        .zh_row      (shared_zh_row_s1),
        .row_bits_zh (shared_font_zh_s2)
    );

    vga_render_topbar u_topbar (
        .pix_clk           (pix_clk),           .pix_rst           (pix_rst),
        .x                 (x),                 .y                 (y),
        .page_id           (p_page_id),         .edit_mode         (p_edit_mode),
        .lang_zh           (p_lang_zh),         .test_mode         (p_test_mode),
        .theme_light       (p_theme_light),     .global_mute       (p_global_mute),
        .buzz_en           (p_buzz_en),         .buzz_active       (p_buzz_active),
        .any_alarm         (p_any_alarm),       .sensor_fault      (p_fault),
        .frame_cnt         (frame_cnt),
        .c_top_bg          (c_top_bg),          .c_top_alarm       (c_top_alarm),
        .c_top_fault       (c_top_fault),       .c_top_line        (c_top_line),
        .c_brand_txt       (c_brand_txt),
        .c_mode_bg         (c_mode_bg),         .c_mode_fg         (c_mode_fg),
        .c_mode_edit_bg    (c_mode_edit_bg),    .c_mode_edit_fg    (c_mode_edit_fg),
        .c_tab_bg          (c_tab_bg),          .c_tab_act_bg      (c_tab_act_bg),
        .c_tab_act_edit    (c_tab_act_edit),    .c_tab_border      (c_tab_border),
        .c_tab_act_border  (c_tab_act_border),  .c_tab_edit_border (c_tab_edit_border),
        .c_tab_txt         (c_tab_txt),         .c_tab_act_txt     (c_tab_act_txt),
        .c_sw_bg           (c_sw_bg),           .c_sw_border       (c_sw_border),
        .c_sw_txt          (c_sw_txt),
        .c_st_ok_bg        (c_st_ok_bg),        .c_st_al_bg        (c_st_al_bg),
        .c_st_ft_bg        (c_st_ft_bg),
        .c_mute_bg         (c_mute_bg),         .c_mute_fg         (c_mute_fg),
        .c_bzoff_bg        (c_bzoff_bg),        .c_buzz_hi_bg      (c_buzz_hi_bg),
        .c_buzz_lo_bg      (c_buzz_lo_bg),      .c_dim_txt         (c_dim_txt),
        .c_ok              (c_ok),              .c_hi              (c_hi),
        .c_warn            (c_warn),            .c_err             (c_err),
        .font_ch_s1        (top_font_ch_s1),    .font_row_s1       (top_font_row_s1),
        .zh_id_s1          (top_zh_id_s1),      .zh_row_s1         (top_zh_row_s1),
        .font_sm_s2        (shared_font_sm_s2), .font_lg_s2        (shared_font_lg_s2),
        .font_zh_s2        (shared_font_zh_s2),
        .topbar_rgb        (topbar_rgb_s3)
    );

    vga_render_data u_render_data (
        .pix_clk           (pix_clk),           .pix_rst           (pix_rst),
        .x                 (x),                 .y                 (y),
        .data_view         (p_data_view),       .edit_mode         (p_edit_mode),
        .edit_slot         (p_edit_slot),       .edit_step_idx     (p_edit_step_idx),
        .fault_detail      (p_fault_detail),
        .alarm_detail      (p_alarm_detail),    .frame_cnt         (frame_cnt),
        .theme_light       (p_theme_light),     .lang_zh           (p_lang_zh),
        .scope_rd_idx      (data_scope_rd_idx),
        .t_cur_q           (t_cur_q),           .t_prev_q          (t_prev_q),
        .h_cur_q           (h_cur_q),           .h_prev_q          (h_prev_q),
        .l_cur_q           (l_cur_q),           .l_prev_q          (l_prev_q),
        .q_t_min           (q_t_min),           .q_t_max           (q_t_max),
        .q_h_min           (q_h_min),           .q_h_max           (q_h_max),
        .q_l_min           (q_l_min),           .q_l_max           (q_l_max),
        .t_neg             (t_neg),   .t_d2 (t_d2), .t_d1 (t_d1), .t_d0 (t_d0),
        .h_d3              (h_d3),    .h_d2 (h_d2), .h_d1 (h_d1), .h_d0 (h_d0),
        .l_d3              (l_d3),    .l_d2 (l_d2), .l_d1 (l_d1), .l_d0 (l_d0),
        .tmax_neg          (tmax_neg),.tmax_d2 (tmax_d2), .tmax_d1 (tmax_d1), .tmax_d0 (tmax_d0),
        .tmin_neg          (tmin_neg),.tmin_d2 (tmin_d2), .tmin_d1 (tmin_d1), .tmin_d0 (tmin_d0),
        .hmax_d2           (hmax_d2), .hmax_d1 (hmax_d1), .hmax_d0 (hmax_d0),
        .hmin_d2           (hmin_d2), .hmin_d1 (hmin_d1), .hmin_d0 (hmin_d0),
        .lmax_d2           (lmax_d2), .lmax_d1 (lmax_d1), .lmax_d0 (lmax_d0),
        .lmin_d2           (lmin_d2), .lmin_d1 (lmin_d1), .lmin_d0 (lmin_d0),
        .smin_neg          (smin_neg),.smin_d3 (smin_d3), .smin_d2 (smin_d2), .smin_d1 (smin_d1), .smin_d0 (smin_d0),
        .smax_neg          (smax_neg),.smax_d3 (smax_d3), .smax_d2 (smax_d2), .smax_d1 (smax_d1), .smax_d0 (smax_d0),
        .c_page_bg         (c_page_bg),         .c_card_bg         (c_card_bg),
        .c_card_bad        (c_card_bad),        .c_card_border     (c_card_border),
        .c_grid            (c_grid),            .c_val_txt         (c_val_txt),
        .c_sub_txt         (c_sub_txt),         .c_dim_txt         (c_dim_txt),
        .c_ok              (c_ok),              .c_hi              (c_hi),
        .c_lo              (c_lo),              .c_warn            (c_warn),
        .c_err             (c_err),
        .c_ch_temp         (c_ch_temp),         .c_ch_humi         (c_ch_humi),
        .c_ch_lux          (c_ch_lux),
        .c_tab_act_border  (c_tab_act_border),  .c_tab_edit_border (c_tab_edit_border),
        .c_tab_txt         (c_tab_txt),         .c_tab_act_txt     (c_tab_act_txt),
        .c_scope_bg        (c_scope_bg),        .c_scope_safe      (c_scope_safe),
        .c_scope_hi        (c_scope_hi),        .c_scope_lo        (c_scope_lo),
        .c_scope_dot       (c_scope_dot),
        .c_lim_bg          (c_lim_bg),          .c_lim_edit_bg     (c_lim_edit_bg),
        .c_lim_hi_bg       (c_lim_hi_bg),       .c_lim_lo_bg       (c_lim_lo_bg),
        .c_lim_hi_txt      (c_lim_hi_txt),      .c_lim_lo_txt      (c_lim_lo_txt),
        .c_lim_edit_txt    (c_lim_edit_txt),
        .c_subtab_bg       (c_subtab_bg),       .c_subtab_act_bg   (c_subtab_act_bg),
        .c_edit_ban_bg     (c_edit_ban_bg),     .c_edit_ban_act    (c_edit_ban_act),
        .c_hint_txt        (c_hint_txt),        .c_hint_edit       (c_hint_edit),
        .font_ch_s1        (data_font_ch_s1),   .font_row_s1       (data_font_row_s1),
        .zh_id_s1          (data_zh_id_s1),     .zh_row_s1         (data_zh_row_s1),
        .font_sm_s2        (shared_font_sm_s2), .font_lg_s2        (shared_font_lg_s2),
        .font_zh_s2        (shared_font_zh_s2),
        .data_rgb          (data_rgb_s3)
    );

    vga_render_config u_render_config (
        .pix_clk           (pix_clk),           .pix_rst           (pix_rst),
        .x                 (x),                 .y                 (y),
        .setting_cursor    (p_setting_cursor),  .auto_react_master (p_auto_react_master),
        .led_mode          (p_led_mode),        .fan_mode          (p_fan_mode),
        .humid_mode        (p_humid_mode),      .buzz_en           (p_buzz_en),
        .global_mute       (p_global_mute),     .home_box_id       (p_home_box_id),
        .theme_light       (p_theme_light),     .audio_mode        (p_audio_mode),
        .lang_zh           (p_lang_zh),         .test_mode         (p_test_mode),
        .fault_detail      (p_fault_detail),
        .any_alarm         (p_any_alarm),       .alarm_detail      (p_alarm_detail),
        .buzz_active       (p_buzz_active),     .frame_cnt         (frame_cnt),
        .led_on            (p_led_on),          .led_reason        (p_led_reason),
        .fan_on            (p_fan_on),          .fan_reason        (p_fan_reason),
        .humid_on          (p_humid_on),        .humid_reason      (p_humid_reason),
        .q_t_live          (q_t_live),          .q_h_live          (q_h_live),
        .q_l_live          (q_l_live),
        .q_t_min           (q_t_min),           .q_t_max           (q_t_max),
        .q_h_min           (q_h_min),           .q_h_max           (q_h_max),
        .q_l_min           (q_l_min),           .q_l_max           (q_l_max),
        .t_neg             (t_neg),   .t_d2 (t_d2), .t_d1 (t_d1), .t_d0 (t_d0),
        .h_d3              (h_d3),    .h_d2 (h_d2), .h_d1 (h_d1), .h_d0 (h_d0),
        .l_d3              (l_d3),    .l_d2 (l_d2), .l_d1 (l_d1), .l_d0 (l_d0),
        .tmax_neg          (tmax_neg),.tmax_d2 (tmax_d2), .tmax_d1 (tmax_d1), .tmax_d0 (tmax_d0),
        .tmin_neg          (tmin_neg),.tmin_d2 (tmin_d2), .tmin_d1 (tmin_d1), .tmin_d0 (tmin_d0),
        .hmax_d2           (hmax_d2), .hmax_d1 (hmax_d1), .hmax_d0 (hmax_d0),
        .hmin_d2           (hmin_d2), .hmin_d1 (hmin_d1), .hmin_d0 (hmin_d0),
        .lmax_d2           (lmax_d2), .lmax_d1 (lmax_d1), .lmax_d0 (lmax_d0),
        .lmin_d2           (lmin_d2), .lmin_d1 (lmin_d1), .lmin_d0 (lmin_d0),
        .led_d2            (led_d2),  .led_d1  (led_d1),  .led_d0  (led_d0),
        .fan_d3            (fan_d3),  .fan_d2  (fan_d2),  .fan_d1  (fan_d1),  .fan_d0 (fan_d0),
        .hum_d2            (hum_d2),  .hum_d1  (hum_d1),  .hum_d0  (hum_d0),
        .c_page_bg         (c_page_bg),         .c_row_bg          (c_row_bg),
        .c_row_focus       (c_row_focus),       .c_row_border      (c_row_border),
        .c_badge_bg        (c_badge_bg),        .c_heading         (c_heading),
        .c_val_txt         (c_val_txt),         .c_sub_txt         (c_sub_txt),
        .c_dim_txt         (c_dim_txt),
        .c_tab_act_border  (c_tab_act_border),  .c_ok              (c_ok),
        .c_hi              (c_hi),              .c_lo              (c_lo),
        .c_warn            (c_warn),            .c_err             (c_err),
        .c_ch_temp         (c_ch_temp),         .c_ch_humi         (c_ch_humi),
        .c_ch_lux          (c_ch_lux),
        .c_act_led_bg      (c_act_led_bg),      .c_act_fan_bg      (c_act_fan_bg),
        .c_act_hum_bg      (c_act_hum_bg),      .c_act_buz_bg      (c_act_buz_bg),
        .c_mat_bg          (c_mat_bg),          .c_mat_off         (c_mat_off),
        .c_fan_frame       (c_fan_frame),       .c_fan_bore        (c_fan_bore),
        .c_fan_blade       (c_fan_blade),       .c_fan_idle        (c_fan_idle),
        .c_hum_head        (c_hum_head),        .c_hum_body        (c_hum_body),
        .c_bar_off         (c_bar_off),         .c_sum_track       (c_sum_track),
        .font_ch_s1        (cfg_font_ch_s1),    .font_row_s1       (cfg_font_row_s1),
        .zh_id_s1          (cfg_zh_id_s1),      .zh_row_s1         (cfg_zh_row_s1),
        .font_sm_s2        (shared_font_sm_s2), .font_lg_s2        (shared_font_lg_s2),
        .font_zh_s2        (shared_font_zh_s2),
        .config_rgb        (config_rgb_s3)
    );

    vga_render_test u_render_test (
        .pix_clk           (pix_clk),           .pix_rst           (pix_rst),
        .x                 (x),                 .y                 (y),
        .lang_zh           (p_lang_zh),         .sw_sync           (p_sw_sync),
        .fault_detail      (p_fault_detail),    .test_conflict     (p_test_conflict),
        .alarm_level       (p_alarm_level),     .alarm_detail      (p_alarm_detail),
        .audio_phase       (p_audio_phase),     .buzz_pattern_id   (p_buzz_pattern_id),
        .audio_mode        (p_audio_mode),      .ddr_voice_ready   (p_ddr_voice_ready),
        .global_mute       (p_global_mute),     .buzz_en           (p_buzz_en),
        .frame_cnt         (frame_cnt),
        .t_neg             (t_neg),   .t_d2 (t_d2), .t_d1 (t_d1), .t_d0 (t_d0),
        .h_d3              (h_d3),    .h_d2 (h_d2), .h_d1 (h_d1), .h_d0 (h_d0),
        .l_d3              (l_d3),    .l_d2 (l_d2), .l_d1 (l_d1), .l_d0 (l_d0),
        .c_page_bg         (c_page_bg),         .c_card_bg         (c_card_bg),
        .c_card_border     (c_card_border),
        .c_val_txt         (c_val_txt),         .c_sub_txt         (c_sub_txt),
        .c_dim_txt         (c_dim_txt),
        .c_ok              (c_ok),              .c_hi              (c_hi),
        .c_lo              (c_lo),              .c_warn            (c_warn),
        .c_err             (c_err),
        .c_ch_temp         (c_ch_temp),         .c_ch_humi         (c_ch_humi),
        .c_ch_lux          (c_ch_lux),          .c_tab_act_border  (c_tab_act_border),
        .font_ch_s1        (test_font_ch_s1),   .font_row_s1       (test_font_row_s1),
        .zh_id_s1          (test_zh_id_s1),     .zh_row_s1         (test_zh_row_s1),
        .font_sm_s2        (shared_font_sm_s2), .font_lg_s2        (shared_font_lg_s2),
        .font_zh_s2        (shared_font_zh_s2),
        .test_rgb          (test_rgb_s3)
    );

    // ========================================================================
    // 6. 界面 1 (HOME)：一体式生态监视箱壳体 + BOX-01/02 场景 + Doom 火焰
    // ========================================================================
    wire [11:0] scene_rgb_s3;
    wire        tf_art_active_pix;
    wire        chassis_opaque_s3;
    wire [11:0] chassis_rgb_s3;

    assign vga_pix_clk = pix_clk;
    assign vga_pix_rst = pix_rst;
    assign vga_x       = x;
    assign vga_y       = y;

    vga_render_home_scene u_home_scene (
        .pix_clk           (pix_clk),           .pix_rst           (pix_rst),
        .x                 (x),                 .y                 (y),
        .frame_load        (frame_load),        .frame_start       (frame_start),
        .frame_cnt         (frame_cnt),
        .page_is_home      (p_page_id == 2'd0),
        .home_box_id       (p_home_box_id),     .home_hud_compact  (p_home_hud_compact),
        .lang_zh           (p_lang_zh),         .fault_detail      (p_fault_detail),
        .alarm_detail      (p_alarm_detail),
        .q_h_live          (q_h_live),          .q_l_live          (q_l_live),
        .temp_x10          (p_temp_x10),
        .lux               (p_lux),
        .led_on            (p_led_on),          .fan_on            (p_fan_on),
        .humid_on          (p_humid_on),        .humid_lvl         (p_humid_lvl),
        .ddr_scene_ready   (p_ddr_scene_ready),
        .ddr_scene_id      (p_ddr_scene_id),
        .ddr_pix_s2        (vga_ddr_pix_s2),
        .ddr_rd_en         (vga_ddr_rd_en),
        .ddr_frame_slot    (vga_ddr_slot),
        .ddr_g_bot         (vga_g_bot),
        .ddr_ripple_dx     (vga_ddr_ripple_dx),
        .tf_art_active_out (tf_art_active_pix),
        .haz_font_en_s1    (haz_font_en_s1),
        .haz_font_ch_s1    (haz_font_ch_s1),
        .haz_font_row_s1   (haz_font_row_s1),
        .haz_zh_en_s1      (haz_zh_en_s1),
        .haz_zh_id_s1      (haz_zh_id_s1),
        .haz_zh_row_s1     (haz_zh_row_s1),
        .font_sm_s2        (shared_font_sm_s2),
        .font_zh_s2        (shared_font_zh_s2),
        .scene_rgb         (scene_rgb_s3)
    );

    vga_render_home_chassis u_home_chassis (
        .pix_clk           (pix_clk),           .pix_rst           (pix_rst),
        .x                 (x),                 .y                 (y),
        .frame_start       (frame_start),       .frame_cnt         (frame_cnt),
        .home_box_id       (p_home_box_id),     .home_hud_compact  (p_home_hud_compact),
        .tf_active         (tf_art_active_pix), .tf_loading        (p_ddr_loading),
        .theme_light       (p_theme_light),     .lang_zh           (p_lang_zh),
        .fault_detail      (p_fault_detail),
        .any_alarm         (p_any_alarm),       .alarm_detail      (p_alarm_detail),
        .led_on            (p_led_on),          .led_pct           (p_led_pct),
        .fan_on            (p_fan_on),          .fan_rpm           (p_fan_rpm),
        .humid_on          (p_humid_on),        .humid_lvl         (p_humid_lvl),
        .home_scope_rd_idx (home_scope_rd_idx),
        .t_cur_q           (t_cur_q),           .h_cur_q           (h_cur_q),
        .l_cur_q           (l_cur_q),
        .q_t_live          (q_t_live),          .q_h_live          (q_h_live),
        .q_l_live          (q_l_live),
        .q_t_min           (q_t_min),           .q_t_max           (q_t_max),
        .q_h_min           (q_h_min),           .q_h_max           (q_h_max),
        .q_l_min           (q_l_min),           .q_l_max           (q_l_max),
        .t_neg             (t_neg),   .t_d2 (t_d2), .t_d1 (t_d1), .t_d0 (t_d0),
        .h_d3              (h_d3),    .h_d2 (h_d2), .h_d1 (h_d1), .h_d0 (h_d0),
        .l_d3              (l_d3),    .l_d2 (l_d2), .l_d1 (l_d1), .l_d0 (l_d0),
        .tmax_neg          (tmax_neg),.tmax_d2 (tmax_d2), .tmax_d1 (tmax_d1), .tmax_d0 (tmax_d0),
        .tmin_neg          (tmin_neg),.tmin_d2 (tmin_d2), .tmin_d1 (tmin_d1), .tmin_d0 (tmin_d0),
        .hmax_d2           (hmax_d2), .hmax_d1 (hmax_d1), .hmax_d0 (hmax_d0),
        .hmin_d2           (hmin_d2), .hmin_d1 (hmin_d1), .hmin_d0 (hmin_d0),
        .lmax_d2           (lmax_d2), .lmax_d1 (lmax_d1), .lmax_d0 (lmax_d0),
        .lmin_d2           (lmin_d2), .lmin_d1 (lmin_d1), .lmin_d0 (lmin_d0),
        .led_d2            (led_d2),  .led_d1  (led_d1),  .led_d0  (led_d0),
        .fan_d3            (fan_d3),  .fan_d2  (fan_d2),
        .hum_d2            (hum_d2),  .hum_d1  (hum_d1),  .hum_d0  (hum_d0),
        .c_hood_0          (c_hood_0),          .c_hood_1          (c_hood_1),
        .c_hood_2          (c_hood_2),          .c_hood_edge       (c_hood_edge),
        .c_hood_seal       (c_hood_seal),
        .c_side_0          (c_side_0),          .c_side_1          (c_side_1),
        .c_side_2          (c_side_2),
        .c_base_0          (c_base_0),          .c_base_1          (c_base_1),
        .c_base_2          (c_base_2),          .c_base_edge       (c_base_edge),
        .c_recess          (c_recess),          .c_recess_bdr      (c_recess_bdr),
        .c_rivet           (c_rivet),           .c_led_bay         (c_led_bay),
        .c_led_off         (c_led_off),
        .c_tube_bg         (c_tube_bg),         .c_tube_bdr        (c_tube_bdr),
        .c_tick            (c_tick),            .c_vent_bg         (c_vent_bg),
        .c_vent_off        (c_vent_off),        .c_tank_bg         (c_tank_bg),
        .c_panel_bg        (c_panel_bg),        .c_panel_bad       (c_panel_bad),
        .c_panel_bdr       (c_panel_bdr),
        .c_mini_scope_bg   (c_mini_scope_bg),   .c_mini_scope_bdr  (c_mini_scope_bdr),
        .c_track_bg        (c_track_bg),
        .c_val_txt         (c_val_txt),         .c_sub_txt         (c_sub_txt),
        .c_dim_txt         (c_dim_txt),
        .c_ok              (c_ok),              .c_hi              (c_hi),
        .c_lo              (c_lo),              .c_warn            (c_warn),
        .c_err             (c_err),
        .c_ch_temp         (c_ch_temp),         .c_ch_humi         (c_ch_humi),
        .c_ch_lux          (c_ch_lux),
        .c_fan_frame       (c_fan_frame),       .c_fan_bore        (c_fan_bore),
        .c_fan_blade       (c_fan_blade),       .c_fan_idle        (c_fan_idle),
        .font_ch_s1        (chas_font_ch_s1),   .font_row_s1       (chas_font_row_s1),
        .zh_id_s1          (chas_zh_id_s1),     .zh_row_s1         (chas_zh_row_s1),
        .font_sm_s2        (shared_font_sm_s2), .font_lg_s2        (shared_font_lg_s2),
        .font_zh_s2        (shared_font_zh_s2),
        .chassis_opaque_s3 (chassis_opaque_s3),
        .chassis_rgb_s3    (chassis_rgb_s3)
    );

    wire [11:0] home_rgb_s3 = chassis_opaque_s3 ? chassis_rgb_s3 : scene_rgb_s3;

    // ========================================================================
    // 7. 3 拍控制信号对齐 + Stage 4 消隐归零寄存输出
    // ========================================================================

    wire [11:0] body_rgb_s3 = (p_page_id == 2'd1) ? data_rgb_s3 :
                              (p_page_id == 2'd2) ? config_rgb_s3 :
                              (p_page_id == 2'd3) ? test_rgb_s3 : home_rgb_s3;
    wire [11:0] mux_rgb_s3  = top_pipe[2] ? topbar_rgb_s3 : body_rgb_s3;

    always @(posedge pix_clk) begin
        if (pix_rst) begin
            hs_pipe  <= 3'd0; vs_pipe <= 3'd0; de_pipe <= 3'd0; top_pipe <= 3'd0;
            vga_r    <= 4'h0; vga_g <= 4'h0; vga_b <= 4'h0;
            vga_hs   <= 1'b0; vga_vs <= 1'b0;
        end else begin
            hs_pipe  <= {hs_pipe[1:0],  hs_raw};
            vs_pipe  <= {vs_pipe[1:0],  vs_raw};
            de_pipe  <= {de_pipe[1:0],  visible};
            top_pipe <= {top_pipe[1:0], (y < 10'd52)};

            vga_hs   <= hs_pipe[2];
            vga_vs   <= vs_pipe[2];
            if (!de_pipe[2]) begin
                vga_r <= 4'h0;
                vga_g <= 4'h0;
                vga_b <= 4'h0;
            end else begin
                vga_r <= mux_rgb_s3[11:8];
                vga_g <= mux_rgb_s3[7:4];
                vga_b <= mux_rgb_s3[3:0];
            end
        end
    end

endmodule

`default_nettype wire
