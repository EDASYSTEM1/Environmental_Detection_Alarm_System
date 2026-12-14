// ============================================================================
//  modules/m_disp_vga/rtl/data/vga_palette.v
//  DARK / LIGHT 双主题 RGB444 (12-bit) 完整调色板
//  色彩与定稿参考 HTML (vga_ui_3page_720p.html) 的 getUiPalette() 对齐量化。
// ============================================================================
`default_nettype none

module vga_palette (
    input  wire        theme_light,       // 0 = DARK (曜石深色), 1 = LIGHT (高对比浅色)
    // 公共顶栏
    output wire [11:0] c_top_bg,
    output wire [11:0] c_top_alarm,
    output wire [11:0] c_top_fault,
    output wire [11:0] c_top_line,
    output wire [11:0] c_brand_txt,
    output wire [11:0] c_mode_bg,
    output wire [11:0] c_mode_fg,
    output wire [11:0] c_mode_edit_bg,
    output wire [11:0] c_mode_edit_fg,
    output wire [11:0] c_tab_bg,
    output wire [11:0] c_tab_act_bg,
    output wire [11:0] c_tab_act_edit,
    output wire [11:0] c_tab_border,
    output wire [11:0] c_tab_act_border,
    output wire [11:0] c_tab_edit_border,
    output wire [11:0] c_tab_txt,
    output wire [11:0] c_tab_act_txt,
    output wire [11:0] c_sw_bg,
    output wire [11:0] c_sw_border,
    output wire [11:0] c_sw_txt,
    output wire [11:0] c_st_ok_bg,
    output wire [11:0] c_st_al_bg,
    output wire [11:0] c_st_ft_bg,
    output wire [11:0] c_mute_bg,
    output wire [11:0] c_mute_fg,
    output wire [11:0] c_bzoff_bg,
    output wire [11:0] c_buzz_hi_bg,
    output wire [11:0] c_buzz_lo_bg,
    // 通用页面与文字
    output wire [11:0] c_page_bg,
    output wire [11:0] c_card_bg,
    output wire [11:0] c_card_bad,
    output wire [11:0] c_card_border,
    output wire [11:0] c_grid,
    output wire [11:0] c_val_txt,
    output wire [11:0] c_sub_txt,
    output wire [11:0] c_dim_txt,
    output wire [11:0] c_ok,
    output wire [11:0] c_hi,
    output wire [11:0] c_lo,
    output wire [11:0] c_warn,
    output wire [11:0] c_err,
    output wire [11:0] c_ch_temp,
    output wire [11:0] c_ch_humi,
    output wire [11:0] c_ch_lux,
    // 界面 2 (DATA) 示波器与警戒线
    output wire [11:0] c_scope_bg,
    output wire [11:0] c_scope_safe,
    output wire [11:0] c_scope_hi,
    output wire [11:0] c_scope_lo,
    output wire [11:0] c_scope_dot,
    output wire [11:0] c_lim_bg,
    output wire [11:0] c_lim_edit_bg,
    output wire [11:0] c_lim_hi_bg,
    output wire [11:0] c_lim_lo_bg,
    output wire [11:0] c_lim_hi_txt,
    output wire [11:0] c_lim_lo_txt,
    output wire [11:0] c_lim_edit_txt,
    output wire [11:0] c_subtab_bg,
    output wire [11:0] c_subtab_act_bg,
    output wire [11:0] c_edit_ban_bg,
    output wire [11:0] c_edit_ban_act,
    output wire [11:0] c_hint_txt,
    output wire [11:0] c_hint_edit,
    // 界面 3 (CONFIG) 设置列表与执行器看板
    output wire [11:0] c_row_bg,
    output wire [11:0] c_row_focus,
    output wire [11:0] c_row_border,
    output wire [11:0] c_badge_bg,
    output wire [11:0] c_heading,
    output wire [11:0] c_act_led_bg,
    output wire [11:0] c_act_fan_bg,
    output wire [11:0] c_act_hum_bg,
    output wire [11:0] c_act_buz_bg,
    output wire [11:0] c_mat_bg,
    output wire [11:0] c_mat_off,
    output wire [11:0] c_fan_frame,
    output wire [11:0] c_fan_bore,
    output wire [11:0] c_fan_blade,
    output wire [11:0] c_fan_idle,
    output wire [11:0] c_hum_head,
    output wire [11:0] c_hum_body,
    output wire [11:0] c_bar_off,
    output wire [11:0] c_sum_track,
    // 界面 1 (HOME) 一体式生态监视箱壳体与底座
    output wire [11:0] c_hood_0,
    output wire [11:0] c_hood_1,
    output wire [11:0] c_hood_2,
    output wire [11:0] c_hood_edge,
    output wire [11:0] c_hood_seal,
    output wire [11:0] c_side_0,
    output wire [11:0] c_side_1,
    output wire [11:0] c_side_2,
    output wire [11:0] c_base_0,
    output wire [11:0] c_base_1,
    output wire [11:0] c_base_2,
    output wire [11:0] c_base_edge,
    output wire [11:0] c_recess,
    output wire [11:0] c_recess_bdr,
    output wire [11:0] c_rivet,
    output wire [11:0] c_led_bay,
    output wire [11:0] c_led_off,
    output wire [11:0] c_tube_bg,
    output wire [11:0] c_tube_bdr,
    output wire [11:0] c_tick,
    output wire [11:0] c_vent_bg,
    output wire [11:0] c_vent_off,
    output wire [11:0] c_tank_bg,
    output wire [11:0] c_panel_bg,
    output wire [11:0] c_panel_bad,
    output wire [11:0] c_panel_bdr,
    output wire [11:0] c_mini_scope_bg,
    output wire [11:0] c_mini_scope_bdr,
    output wire [11:0] c_track_bg
);

    assign c_top_bg          = theme_light ? 12'hDEF : 12'h123;
    assign c_top_alarm       = theme_light ? 12'hFDD : 12'h411;
    assign c_top_fault       = theme_light ? 12'hFCC : 12'h611;
    assign c_top_line        = theme_light ? 12'h9AC : 12'h247;
    assign c_brand_txt       = theme_light ? 12'h112 : 12'hFFF;

    assign c_mode_bg         = theme_light ? 12'hEEF : 12'h124;
    assign c_mode_fg         = theme_light ? 12'h06A : 12'h6DF;
    assign c_mode_edit_bg    = theme_light ? 12'hFEC : 12'h740;
    assign c_mode_edit_fg    = theme_light ? 12'hB50 : 12'hFD4;

    assign c_tab_bg          = theme_light ? 12'hEEF : 12'h012;
    assign c_tab_act_bg      = theme_light ? 12'h06A : 12'h146;
    assign c_tab_act_edit    = theme_light ? 12'hB50 : 12'h641;
    assign c_tab_border      = theme_light ? 12'h9BC : 12'h235;
    assign c_tab_act_border  = theme_light ? 12'h08C : 12'h3BF;
    assign c_tab_edit_border = theme_light ? 12'hD70 : 12'hFB2;
    assign c_tab_txt         = theme_light ? 12'h346 : 12'h79B;
    assign c_tab_act_txt     = 12'hFFF;

    assign c_sw_bg           = theme_light ? 12'hDFF : 12'h124;
    assign c_sw_border       = theme_light ? 12'h08C : 12'hA8F;
    assign c_sw_txt          = theme_light ? 12'h06A : 12'hDBF;

    assign c_st_ok_bg        = theme_light ? 12'hDFE : 12'h022;
    assign c_st_al_bg        = theme_light ? 12'hFEE : 12'h411;
    assign c_st_ft_bg        = theme_light ? 12'hFCC : 12'h401;

    assign c_mute_bg         = theme_light ? 12'hFEC : 12'h320;
    assign c_mute_fg         = theme_light ? 12'h940 : 12'hFC4;
    assign c_bzoff_bg        = theme_light ? 12'hDEF : 12'h123;
    assign c_buzz_hi_bg      = 12'hD22;
    assign c_buzz_lo_bg      = theme_light ? 12'hFEE : 12'h400;

    assign c_page_bg         = theme_light ? 12'hEEF : 12'h012;
    assign c_card_bg         = theme_light ? 12'hFFF : 12'h123;
    assign c_card_bad        = theme_light ? 12'hFEF : 12'h311;
    assign c_card_border     = theme_light ? 12'hABC : 12'h246;
    assign c_grid            = theme_light ? 12'hCDE : 12'h124;

    assign c_val_txt         = theme_light ? 12'h112 : 12'hFFF;
    assign c_sub_txt         = theme_light ? 12'h346 : 12'h8BD;
    assign c_dim_txt         = theme_light ? 12'h678 : 12'h579;

    assign c_ok              = theme_light ? 12'h096 : 12'h3D9;
    assign c_hi              = theme_light ? 12'hD22 : 12'hF54;
    assign c_lo              = theme_light ? 12'h06A : 12'h3BF;
    assign c_warn            = theme_light ? 12'hD70 : 12'hFB2;
    assign c_err             = theme_light ? 12'hD22 : 12'hF33;

    assign c_ch_temp         = theme_light ? 12'hC40 : 12'hF82;
    assign c_ch_humi         = theme_light ? 12'h08C : 12'h3DF;
    assign c_ch_lux          = theme_light ? 12'hB70 : 12'hFD3;

    assign c_scope_bg        = theme_light ? 12'hEFF : 12'h012;
    assign c_scope_safe      = theme_light ? 12'hDFE : 12'h022;
    assign c_scope_hi        = theme_light ? 12'hFEE : 12'h211;
    assign c_scope_lo        = theme_light ? 12'hDFF : 12'h013;
    assign c_scope_dot       = theme_light ? 12'h112 : 12'hFFF;

    assign c_lim_bg          = theme_light ? 12'hEEF : 12'h012;
    assign c_lim_edit_bg     = theme_light ? 12'hFEC : 12'h640;
    assign c_lim_hi_bg       = theme_light ? 12'hFDD : 12'h411;
    assign c_lim_lo_bg       = theme_light ? 12'hDFF : 12'h024;
    assign c_lim_hi_txt      = theme_light ? 12'hB11 : 12'hF88;
    assign c_lim_lo_txt      = theme_light ? 12'h06A : 12'h7DF;
    assign c_lim_edit_txt    = theme_light ? 12'h940 : 12'hFE5;

    assign c_subtab_bg       = theme_light ? 12'hEEF : 12'h123;
    assign c_subtab_act_bg   = theme_light ? 12'h06A : 12'h136;
    assign c_edit_ban_bg     = theme_light ? 12'hEEF : 12'h123;
    assign c_edit_ban_act    = theme_light ? 12'hFEC : 12'h530;
    assign c_hint_txt        = theme_light ? 12'h047 : 12'h7CE;
    assign c_hint_edit       = theme_light ? 12'h940 : 12'hFD5;

    assign c_row_bg          = theme_light ? 12'hFFF : 12'h123;
    assign c_row_focus       = theme_light ? 12'hDEF : 12'h135;
    assign c_row_border      = theme_light ? 12'hBCD : 12'h235;
    assign c_badge_bg        = theme_light ? 12'hEEF : 12'h012;
    assign c_heading         = theme_light ? 12'h06A : 12'h6DF;

    assign c_act_led_bg      = theme_light ? 12'hFFE : 12'h220;
    assign c_act_fan_bg      = theme_light ? 12'hDFF : 12'h023;
    assign c_act_hum_bg      = theme_light ? 12'hEFE : 12'h022;
    assign c_act_buz_bg      = theme_light ? 12'hFEF : 12'h301;
    assign c_mat_bg          = theme_light ? 12'hCDE : 12'h124;
    assign c_mat_off         = theme_light ? 12'h9AB : 12'h235;
    assign c_fan_frame       = theme_light ? 12'hCDE : 12'h123;
    assign c_fan_bore        = theme_light ? 12'hDEF : 12'h012;
    assign c_fan_blade       = theme_light ? 12'h08C : 12'h6DF;
    assign c_fan_idle        = theme_light ? 12'h9AB : 12'h467;
    assign c_hum_head        = theme_light ? 12'h9AB : 12'h235;
    assign c_hum_body        = theme_light ? 12'hCDE : 12'h246;
    assign c_bar_off         = theme_light ? 12'hCDE : 12'h235;
    assign c_sum_track       = theme_light ? 12'hDEF : 12'h012;

    assign c_hood_0          = theme_light ? 12'hEEF : 12'h234;
    assign c_hood_1          = theme_light ? 12'hCDE : 12'h123;
    assign c_hood_2          = theme_light ? 12'hBCD : 12'h112;
    assign c_hood_edge       = theme_light ? 12'hFFF : 12'h346;
    assign c_hood_seal       = theme_light ? 12'h89B : 12'h011;
    assign c_side_0          = theme_light ? 12'hCDE : 12'h122;
    assign c_side_1          = theme_light ? 12'hDEF : 12'h224;
    assign c_side_2          = theme_light ? 12'hBCD : 12'h112;
    assign c_base_0          = theme_light ? 12'hDEF : 12'h234;
    assign c_base_1          = theme_light ? 12'hCDE : 12'h123;
    assign c_base_2          = theme_light ? 12'hBCD : 12'h112;
    assign c_base_edge       = theme_light ? 12'hFFF : 12'h357;
    assign c_recess          = theme_light ? 12'hFFF : 12'h112;
    assign c_recess_bdr      = theme_light ? 12'h9AC : 12'h346;
    assign c_rivet           = theme_light ? 12'h678 : 12'h568;
    assign c_led_bay         = theme_light ? 12'hEEF : 12'h112;
    assign c_led_off         = theme_light ? 12'hBCD : 12'h235;
    assign c_tube_bg         = theme_light ? 12'hFFF : 12'h012;
    assign c_tube_bdr        = theme_light ? 12'h9AB : 12'h357;
    assign c_tick            = theme_light ? 12'h678 : 12'h579;
    assign c_vent_bg         = theme_light ? 12'hBCD : 12'h235;
    assign c_vent_off        = theme_light ? 12'h9AB : 12'h112;
    assign c_tank_bg         = theme_light ? 12'hEFF : 12'h012;
    assign c_panel_bg        = theme_light ? 12'hFFF : 12'h011;
    assign c_panel_bad       = theme_light ? 12'hFEF : 12'h311;
    assign c_panel_bdr       = theme_light ? 12'h9AC : 12'h346;
    assign c_mini_scope_bg   = theme_light ? 12'hEFF : 12'h011;
    assign c_mini_scope_bdr  = theme_light ? 12'hBCD : 12'h235;
    assign c_track_bg        = theme_light ? 12'hCDE : 12'h123;

endmodule

`default_nettype wire
