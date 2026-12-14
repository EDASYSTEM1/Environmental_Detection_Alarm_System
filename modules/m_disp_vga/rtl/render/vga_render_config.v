// ============================================================================
//  modules/m_disp_vga/rtl/render/vga_render_config.v
//  界面 3 (03 CONFIG · 8 项系统设置 + 右侧执行器实时动态看板 + 区间速览)
//
//  3 级像素流水线（S0 几何与文字译码 -> S1 寄存 -> S2 同步字库查表 -> S3 合成输出）。
//  零组合除法、零三角函数查找：风扇 4 相像素旋转、加湿器上升雾滴、12 柱蜂鸣音频条。
// ============================================================================
`default_nettype none

module vga_render_config (
    input  wire        pix_clk,
    input  wire        pix_rst,
    input  wire [10:0] x,
    input  wire [9:0]  y,
    input  wire [3:0]  setting_cursor,
    input  wire        auto_react_master,
    input  wire [1:0]  led_mode,
    input  wire [1:0]  fan_mode,
    input  wire [1:0]  humid_mode,
    input  wire        buzz_en,
    input  wire        global_mute,
    input  wire        home_box_id,
    input  wire        theme_light,
    input  wire [1:0]  audio_mode,
    input  wire        lang_zh,
    input  wire        test_mode,
    input  wire [2:0]  fault_detail,     // {lux_fault, humi_fault, temp_fault}
    input  wire        any_alarm,
    input  wire [5:0]  alarm_detail,
    input  wire        buzz_active,
    input  wire [5:0]  frame_cnt,

    // 执行器实时状态
    input  wire        led_on,
    input  wire [2:0]  led_reason,
    input  wire        fan_on,
    input  wire [2:0]  fan_reason,
    input  wire        humid_on,
    input  wire [2:0]  humid_reason,

    // 量化值与 BCD
    input  wire [7:0]  q_t_live, q_h_live, q_l_live,
    input  wire [7:0]  q_t_min,  q_t_max,
    input  wire [7:0]  q_h_min,  q_h_max,
    input  wire [7:0]  q_l_min,  q_l_max,
    input  wire        t_neg,
    input  wire [3:0]  t_d2, t_d1, t_d0,
    input  wire [3:0]  h_d3, h_d2, h_d1, h_d0,
    input  wire [3:0]  l_d3, l_d2, l_d1, l_d0,
    input  wire        tmax_neg,
    input  wire [3:0]  tmax_d2, tmax_d1, tmax_d0,
    input  wire        tmin_neg,
    input  wire [3:0]  tmin_d2, tmin_d1, tmin_d0,
    input  wire [3:0]  hmax_d2, hmax_d1, hmax_d0,
    input  wire [3:0]  hmin_d2, hmin_d1, hmin_d0,
    input  wire [3:0]  lmax_d2, lmax_d1, lmax_d0,
    input  wire [3:0]  lmin_d2, lmin_d1, lmin_d0,
    input  wire [3:0]  led_d2, led_d1, led_d0,
    input  wire [3:0]  fan_d3, fan_d2, fan_d1, fan_d0,
    input  wire [3:0]  hum_d2, hum_d1, hum_d0,

    // 调色板
    input  wire [11:0] c_page_bg, c_row_bg, c_row_focus, c_row_border, c_badge_bg,
    input  wire [11:0] c_heading, c_val_txt, c_sub_txt, c_dim_txt,
    input  wire [11:0] c_tab_act_border, c_ok, c_hi, c_lo, c_warn, c_err,
    input  wire [11:0] c_ch_temp, c_ch_humi, c_ch_lux,
    input  wire [11:0] c_act_led_bg, c_act_fan_bg, c_act_hum_bg, c_act_buz_bg,
    input  wire [11:0] c_mat_bg, c_mat_off,
    input  wire [11:0] c_fan_frame, c_fan_bore, c_fan_blade, c_fan_idle,
    input  wire [11:0] c_hum_head, c_hum_body, c_bar_off, c_sum_track,
    // 共享 2-bit 抗锯齿字库 + 16x16 中文字库接口
    output wire [7:0]  font_ch_s1,
    output wire [4:0]  font_row_s1,
    output wire [8:0]  zh_id_s1,
    output wire [3:0]  zh_row_s1,
    input  wire [15:0] font_sm_s2,
    input  wire [23:0] font_lg_s2,
    input  wire [15:0] font_zh_s2,

    output reg  [11:0] config_rgb
);

    `include "../data/vga_zh_ids.vh"

    function [7:0] dig;
        input [3:0] d;
        begin
            dig = 8'h30 + {4'd0, d};
        end
    endfunction

    // 无除法 12px 步进译码 (v in 0..191 -> {cpos[3:0], col[3:0]})
    function [7:0] divmod12;
        input [7:0] v;
        reg [3:0] q, r;
        begin
            if      (v < 8'd12)  begin q = 4'd0;  r = v[3:0]; end
            else if (v < 8'd24)  begin q = 4'd1;  r = v - 8'd12; end
            else if (v < 8'd36)  begin q = 4'd2;  r = v - 8'd24; end
            else if (v < 8'd48)  begin q = 4'd3;  r = v - 8'd36; end
            else if (v < 8'd60)  begin q = 4'd4;  r = v - 8'd48; end
            else if (v < 8'd72)  begin q = 4'd5;  r = v - 8'd60; end
            else if (v < 8'd84)  begin q = 4'd6;  r = v - 8'd72; end
            else if (v < 8'd96)  begin q = 4'd7;  r = v - 8'd84; end
            else if (v < 8'd108) begin q = 4'd8;  r = v - 8'd96; end
            else if (v < 8'd120) begin q = 4'd9;  r = v - 8'd108; end
            else if (v < 8'd132) begin q = 4'd10; r = v - 8'd120; end
            else if (v < 8'd144) begin q = 4'd11; r = v - 8'd132; end
            else if (v < 8'd156) begin q = 4'd12; r = v - 8'd144; end
            else if (v < 8'd168) begin q = 4'd13; r = v - 8'd156; end
            else if (v < 8'd180) begin q = 4'd14; r = v - 8'd168; end
            else                 begin q = 4'd15; r = v - 8'd180; end
            divmod12 = {q, r};
        end
    endfunction

    // 2-bit 抗锯齿纯移位加权混合 (a=0:bg, 1:25%, 2:75%, 3:fg)
    function [11:0] blend_aa;
        input [11:0] bg;
        input [11:0] fg;
        input [1:0]  a;
        reg [5:0] r, g, b;
        begin
            case (a)
                2'd0: blend_aa = bg;
                2'd3: blend_aa = fg;
                2'd1: begin
                    r = {2'd0, bg[11:8]} + {1'd0, bg[11:8], 1'b0} + {2'd0, fg[11:8]} + 6'd2;
                    g = {2'd0, bg[7:4]}  + {1'd0, bg[7:4],  1'b0} + {2'd0, fg[7:4]}  + 6'd2;
                    b = {2'd0, bg[3:0]}  + {1'd0, bg[3:0],  1'b0} + {2'd0, fg[3:0]}  + 6'd2;
                    blend_aa = {r[5:2], g[5:2], b[5:2]};
                end
                default: begin
                    r = {2'd0, bg[11:8]} + {1'd0, fg[11:8], 1'b0} + {2'd0, fg[11:8]} + 6'd2;
                    g = {2'd0, bg[7:4]}  + {1'd0, fg[7:4],  1'b0} + {2'd0, fg[7:4]}  + 6'd2;
                    b = {2'd0, bg[3:0]}  + {1'd0, fg[3:0],  1'b0} + {2'd0, fg[3:0]}  + 6'd2;
                    blend_aa = {r[5:2], g[5:2], b[5:2]};
                end
            endcase
        end
    endfunction

    // q [0..255] -> 246px 范围条像素偏移 ((q * 246) >> 8 = (q*256 - q*8 - q*2) >> 8)
    function [7:0] scale_246;
        input [7:0] q;
        reg [15:0] p;
        begin
            p = {q, 8'b0} - {5'b0, q, 3'b0} - {7'b0, q, 1'b0};
            scale_246 = p[15:8];
        end
    endfunction

    // 12 柱蜂鸣音频条动态高度（三角波，无 sin）
    function [5:0] eq_height;
        input [3:0] bar_idx;
        input [5:0] f;
        reg [4:0] ph;
        reg [4:0] tri_v;
        begin
            ph    = f[4:0] + {bar_idx, 1'b0} + {1'b0, bar_idx};
            tri_v = ph[4] ? (5'd31 - ph) : ph;
            eq_height = 6'd14 + {tri_v[3:0], 1'b0} + {2'b0, tri_v[3:1]};
        end
    endfunction

    wire [1:0] fan_phase = fan_on ? frame_cnt[2:1] : 2'd0;
    wire       t_fault   = fault_detail[0];
    wire       h_fault   = fault_detail[1];
    wire       l_fault   = fault_detail[2];
    wire       any_fault = |fault_detail;
    wire       t_bad     = t_fault || alarm_detail[0] || alarm_detail[1];
    wire       h_bad     = h_fault || alarm_detail[2] || alarm_detail[3];
    wire       l_bad     = l_fault || alarm_detail[4] || alarm_detail[5];

    // 预计算 3 路区间条位置
    wire [7:0] bt_lo = scale_246(q_t_min);
    wire [7:0] bt_hi = scale_246(q_t_max);
    wire [7:0] bt_cu = scale_246(q_t_live);
    wire [7:0] bh_lo = scale_246(q_h_min);
    wire [7:0] bh_hi = scale_246(q_h_max);
    wire [7:0] bh_cu = scale_246(q_h_live);
    wire [7:0] bl_lo = scale_246(q_l_min);
    wire [7:0] bl_hi = scale_246(q_l_max);
    wire [7:0] bl_cu = scale_246(q_l_live);

    // ========================================================================
    // Stage 0：完整页面几何与文字译码
    // ========================================================================
    reg [11:0] bg_w;
    reg        txt_en_w;
    reg        txt_lg_w;
    reg        txt_zh_w;
    reg [7:0]  ch_w;
    reg [8:0]  zh_w;
    reg [4:0]  frow_w;
    reg [3:0]  zh_row_w;
    reg [3:0]  fcol_w;
    reg [11:0] txt_rgb_w;
    reg [7:0]  dm12;

    reg        in_row;
    reg [3:0]  row_idx;
    reg [9:0]  ry, dy;
    reg [10:0] dx;
    reg [5:0]  cpos;
    reg        r_focus;
    reg [11:0] v_col;
    reg [1:0]  mode_sel;
    reg        fan_direction_badge;
    reg signed [8:0] fdx, fdy;
    reg [7:0]  fax, fay, fmax, fmin, r_oct;
    reg        hit_blade;
    reg [3:0]  bar_i;
    reg [5:0]  bar_h;
    reg [1:0]  sum_i;
    reg [7:0]  s_lo, s_hi, s_cu, gx_off;
    reg        s_bad, s_fault;
    reg [5:0]  mp_y;

    always @(*) begin
        bg_w      = c_page_bg;
        txt_en_w  = 1'b0;
        txt_lg_w  = 1'b0;
        txt_zh_w  = 1'b0;
        ch_w      = 8'h20;
        zh_w      = ZH_NONE;
        frow_w    = 5'd0;
        zh_row_w  = 4'd0;
        fcol_w    = 4'd0;
        txt_rgb_w = c_val_txt;
        dm12      = 8'd0;

        in_row = 1'b0; row_idx = 4'd0; ry = 10'd92; dy = 10'd0; dx = 11'd0; cpos = 6'd0;
        fan_direction_badge = 1'b0;
        r_focus = 1'b0; v_col = c_ok; mode_sel = 2'd0;
        fdx = 9'sd0; fdy = 9'sd0; fax = 8'd0; fay = 8'd0; fmax = 8'd0; fmin = 8'd0; r_oct = 8'd0; hit_blade = 1'b0;
        bar_i = 4'd0; bar_h = 6'd6; sum_i = 2'd0;
        s_lo = 8'd0; s_hi = 8'd0; s_cu = 8'd0; gx_off = 8'd0; s_bad = 1'b0; s_fault = 1'b0; mp_y = 6'd0;

        // --------------------------------------------------------------------
        // 1) 顶部两栏标题 (y = 64..79)
        // --------------------------------------------------------------------
        if ((y >= 10'd64) && (y < 10'd80)) begin
            txt_rgb_w = c_heading;
            if (lang_zh) begin
                zh_row_w = y - 10'd64;
                if ((x >= 11'd26) && (x < 11'd154)) begin
                    dx = x - 11'd26; fcol_w = dx[3:0]; txt_en_w = 1'b1; txt_zh_w = 1'b1;
                    case (dx[6:4]) // "系统配置与执行器"
                        3'd0: zh_w=ZH_XI;   3'd1: zh_w=ZH_TONG; 3'd2: zh_w=ZH_PEI; 3'd3: zh_w=ZH_ZHI;
                        3'd4: zh_w=ZH_YU2;  3'd5: zh_w=ZH_ZHI4; 3'd6: zh_w=ZH_XING; 3'd7: zh_w=ZH_QI2;
                    endcase
                end else if ((x >= 11'd666) && (x < 11'd794)) begin
                    dx = x - 11'd666; fcol_w = dx[3:0]; txt_en_w = 1'b1; txt_zh_w = 1'b1;
                    case (dx[6:4]) // "执行器实时状态览"
                        3'd0: zh_w=ZH_ZHI4; 3'd1: zh_w=ZH_XING; 3'd2: zh_w=ZH_QI2; 3'd3: zh_w=ZH_SHI4;
                        3'd4: zh_w=ZH_SHI5; 3'd5: zh_w=ZH_ZHUANG; 3'd6: zh_w=ZH_TAI; 3'd7: zh_w=ZH_NONE;
                    endcase
                end
            end else if ((y >= 10'd66) && (y < 10'd78)) begin
                frow_w = y - 10'd66;
                if ((x >= 11'd26) && (x < 11'd298)) begin
                    dx = x - 11'd26; cpos = dx[8:3]; fcol_w = {1'b0, dx[2:0]}; txt_en_w = 1'b1;
                    case (cpos) // "SYSTEM SETTINGS + ACTUATOR CONTROL"
                        6'd0: ch_w="S"; 6'd1: ch_w="Y"; 6'd2: ch_w="S"; 6'd3: ch_w="T"; 6'd4: ch_w="E";
                        6'd5: ch_w="M"; 6'd6: ch_w=" "; 6'd7: ch_w="S"; 6'd8: ch_w="E"; 6'd9: ch_w="T";
                        6'd10: ch_w="T"; 6'd11: ch_w="I"; 6'd12: ch_w="N"; 6'd13: ch_w="G"; 6'd14: ch_w="S";
                        6'd15: ch_w=" "; 6'd16: ch_w="+"; 6'd17: ch_w=" "; 6'd18: ch_w="A"; 6'd19: ch_w="C";
                        6'd20: ch_w="T"; 6'd21: ch_w="U"; 6'd22: ch_w="A"; 6'd23: ch_w="T"; 6'd24: ch_w="O";
                        6'd25: ch_w="R"; 6'd26: ch_w=" "; 6'd27: ch_w="C"; 6'd28: ch_w="O"; 6'd29: ch_w="N";
                        6'd30: ch_w="T"; 6'd31: ch_w="R"; 6'd32: ch_w="O"; 6'd33: ch_w="L"; default: ch_w=" ";
                    endcase
                end else if ((x >= 11'd666) && (x < 11'd906)) begin
                    dx = x - 11'd666; cpos = dx[8:3]; fcol_w = {1'b0, dx[2:0]}; txt_en_w = 1'b1;
                    case (cpos) // "LIVE ACTUATOR RESPONSE PREVIEW"
                        6'd0: ch_w="L"; 6'd1: ch_w="I"; 6'd2: ch_w="V"; 6'd3: ch_w="E"; 6'd4: ch_w=" ";
                        6'd5: ch_w="A"; 6'd6: ch_w="C"; 6'd7: ch_w="T"; 6'd8: ch_w="U"; 6'd9: ch_w="A";
                        6'd10: ch_w="T"; 6'd11: ch_w="O"; 6'd12: ch_w="R"; 6'd13: ch_w=" "; 6'd14: ch_w="R";
                        6'd15: ch_w="E"; 6'd16: ch_w="S"; 6'd17: ch_w="P"; 6'd18: ch_w="O"; 6'd19: ch_w="N";
                        6'd20: ch_w="S"; 6'd21: ch_w="E"; 6'd22: ch_w=" "; 6'd23: ch_w="P"; 6'd24: ch_w="R";
                        6'd25: ch_w="E"; 6'd26: ch_w="V"; 6'd27: ch_w="I"; 6'd28: ch_w="E"; 6'd29: ch_w="W";
                        default: ch_w=" ";
                    endcase
                end
            end
        end

        // --------------------------------------------------------------------
        // 2) 左侧 11 项设置列表 (x=24..643, sy = 92 + idx*55, bh = 50)
        // --------------------------------------------------------------------
        else if ((x >= 11'd24) && (x < 11'd644) && (y >= 10'd92) && (y < 10'd697)) begin
            if      (y >= 10'd92  && y < 10'd142) begin in_row = 1'b1; row_idx = 4'd0;  ry = 10'd92;  end
            else if (y >= 10'd147 && y < 10'd197) begin in_row = 1'b1; row_idx = 4'd1;  ry = 10'd147; end
            else if (y >= 10'd202 && y < 10'd252) begin in_row = 1'b1; row_idx = 4'd2;  ry = 10'd202; end
            else if (y >= 10'd257 && y < 10'd307) begin in_row = 1'b1; row_idx = 4'd3;  ry = 10'd257; end
            else if (y >= 10'd312 && y < 10'd362) begin in_row = 1'b1; row_idx = 4'd4;  ry = 10'd312; end
            else if (y >= 10'd367 && y < 10'd417) begin in_row = 1'b1; row_idx = 4'd5;  ry = 10'd367; end
            else if (y >= 10'd422 && y < 10'd472) begin in_row = 1'b1; row_idx = 4'd6;  ry = 10'd422; end
            else if (y >= 10'd477 && y < 10'd527) begin in_row = 1'b1; row_idx = 4'd7;  ry = 10'd477; end
            else if (y >= 10'd532 && y < 10'd582) begin in_row = 1'b1; row_idx = 4'd8;  ry = 10'd532; end
            else if (y >= 10'd587 && y < 10'd637) begin in_row = 1'b1; row_idx = 4'd9;  ry = 10'd587; end
            else if (y >= 10'd642 && y < 10'd692) begin in_row = 1'b1; row_idx = 4'd10; ry = 10'd642; end

            if (in_row) begin
                dy      = y - ry;
                r_focus = (setting_cursor == row_idx);
                fan_direction_badge = (row_idx == 4'd2) && fan_mode[0]; // FWD / REV in both languages

                // 右侧值徽标颜色
                case (row_idx)
                    4'd0:  v_col = auto_react_master ? c_ok : c_warn;
                    4'd1:  v_col = (led_mode == 2'd0) ? c_lo : (led_mode == 2'd1) ? c_ch_lux : c_dim_txt;
                    4'd2:  v_col = (fan_mode == 2'd0) ? c_lo : fan_mode[0] ? c_ok : c_dim_txt;
                    4'd3:  v_col = (humid_mode == 2'd0) ? c_lo : (humid_mode == 2'd1) ? c_ok : c_dim_txt;
                    4'd4:  v_col = buzz_en ? c_ok : c_dim_txt;
                    4'd5:  v_col = global_mute ? c_warn : c_ok;
                    4'd6:  v_col = c_ok;
                    4'd7:  v_col = theme_light ? c_lo : 12'hA8F;
                    4'd8:  v_col = (audio_mode == 2'd0) ? c_ok : (audio_mode == 2'd1) ? c_warn : c_lo;
                    4'd9:  v_col = lang_zh ? c_ch_lux : c_lo;
                    default: v_col = test_mode ? c_warn : c_dim_txt;
                endcase

                if (r_focus && (x < 11'd31)) begin
                    bg_w = c_tab_act_border;
                end else if ((x == 11'd24) || (x == 11'd643) || (dy == 10'd0) || (dy == 10'd49) ||
                             (r_focus && ((x == 11'd642) || (dy == 10'd1) || (dy == 10'd48)))) begin
                    bg_w = r_focus ? c_tab_act_border : c_row_border;
                end else begin
                    bg_w = r_focus ? c_row_focus : c_row_bg;
                    // 焦点右三角图标 (x=38..45, dy=19..30)
                    if (r_focus && (x >= 11'd38) && (x < 11'd46) && (dy >= 10'd19) && (dy < 10'd31)) begin
                        fcol_w    = x - 11'd38;
                        frow_w    = dy - 10'd19;
                        txt_en_w  = 1'b1;
                        txt_rgb_w = c_tab_act_border;
                        ch_w      = 8'h12;
                    end
                    // 标题行：中文 16x16 (x=56..151, dy=17..32) + 双控行右侧 (SWxx) 提示 (8x12 AA, dy=19..30)
                    else if (lang_zh && (x >= 11'd56) && (x < ((row_idx == 4'd5 || row_idx == 4'd9) ? 11'd120 : 11'd152)) && (dy >= 10'd17) && (dy < 10'd33)) begin
                        dx        = x - 11'd56;
                        fcol_w    = dx[3:0];
                        zh_row_w  = dy - 10'd17;
                        txt_en_w  = 1'b1;
                        txt_zh_w  = 1'b1;
                        txt_rgb_w = c_val_txt;
                        case (row_idx)
                            4'd0: case (dx[6:4]) 3'd0: zh_w=ZH_ZI; 3'd1: zh_w=ZH_DONG; 3'd2: zh_w=ZH_LIAN; 3'd3: zh_w=ZH_KONG; 3'd4: zh_w=ZH_ZONG; 3'd5: zh_w=ZH_KONG; default: zh_w=ZH_NONE; endcase
                            4'd1: case (dx[6:4]) 3'd0: zh_w=ZH_BU; 3'd1: zh_w=ZH_GUANG; 3'd2: zh_w=ZH_DENG; 3'd3: zh_w=ZH_MO; 3'd4: zh_w=ZH_SHI2; default: zh_w=ZH_NONE; endcase
                            4'd2: case (dx[6:4]) 3'd0: zh_w=ZH_SAN; 3'd1: zh_w=ZH_RE; 3'd2: zh_w=ZH_FENG; 3'd3: zh_w=ZH_SHAN; 3'd4: zh_w=ZH_MO; 3'd5: zh_w=ZH_SHI2; default: zh_w=ZH_NONE; endcase
                            4'd3: case (dx[6:4]) 3'd0: zh_w=ZH_JIA; 3'd1: zh_w=ZH_SHI3; 3'd2: zh_w=ZH_QI2; 3'd3: zh_w=ZH_MO; 3'd4: zh_w=ZH_SHI2; default: zh_w=ZH_NONE; endcase
                            4'd4: case (dx[6:4]) 3'd0: zh_w=ZH_JING3; 3'd1: zh_w=ZH_BAO; 3'd2: zh_w=ZH_FA; 3'd3: zh_w=ZH_SHENG2; 3'd4: zh_w=ZH_SHI6; 3'd5: zh_w=ZH_NENG; default: zh_w=ZH_NONE; endcase
                            4'd5: case (dx[6:4]) 3'd0: zh_w=ZH_SHUN; 3'd1: zh_w=ZH_SHI5; 3'd2: zh_w=ZH_JING; 3'd3: zh_w=ZH_YIN; default: zh_w=ZH_NONE; endcase
                            4'd6: case (dx[6:4]) 3'd0: zh_w=ZH_SHOU; 3'd1: zh_w=ZH_YE; 3'd2: zh_w=ZH_SHENG; 3'd3: zh_w=ZH_TAI; 3'd4: zh_w=ZH_XIANG; default: zh_w=ZH_NONE; endcase
                            4'd7: case (dx[6:4]) 3'd0: zh_w=ZH_JIE2; 3'd1: zh_w=ZH_MIAN; 3'd2: zh_w=ZH_ZHU; 3'd3: zh_w=ZH_TI; 3'd4: zh_w=ZH_PEI; 3'd5: zh_w=ZH_SE; default: zh_w=ZH_NONE; endcase
                            4'd8: case (dx[6:4]) 3'd0: zh_w=ZH_SHENG2; 3'd1: zh_w=ZH_XUE; 3'd2: zh_w=ZH_BO; 3'd3: zh_w=ZH_BAO; 3'd4: zh_w=ZH_MO; 3'd5: zh_w=ZH_SHI2; default: zh_w=ZH_NONE; endcase
                            4'd9: case (dx[6:4]) 3'd0: zh_w=ZH_XI; 3'd1: zh_w=ZH_TONG; 3'd2: zh_w=ZH_YU; 3'd3: zh_w=ZH_YAN; default: zh_w=ZH_NONE; endcase
                            default: case (dx[6:4]) 3'd0: zh_w=ZH_YING; 3'd1: zh_w=ZH_JIAN; 3'd2: zh_w=ZH_CE; 3'd3: zh_w=ZH_SHI; 3'd4: zh_w=ZH_MO; 3'd5: zh_w=ZH_SHI2; default: zh_w=ZH_NONE; endcase
                        endcase
                    end else if (lang_zh && (dy >= 10'd19) && (dy < 10'd31) &&
                                 ((((row_idx == 4'd4) || (row_idx == 4'd7) || (row_idx == 4'd10)) && (x >= 11'd160) && (x < 11'd208)) ||
                                  (((row_idx == 4'd5) || (row_idx == 4'd9)) && (x >= 11'd128) && (x < 11'd176)))) begin
                        dx        = (row_idx == 4'd5 || row_idx == 4'd9) ? (x - 11'd128) : (x - 11'd160);
                        fcol_w    = {1'b0, dx[2:0]};
                        frow_w    = dy - 10'd19;
                        txt_en_w  = 1'b1;
                        txt_rgb_w = c_sub_txt;
                        case (dx[5:3])
                            3'd0: ch_w = "(";
                            3'd1: ch_w = "S";
                            3'd2: ch_w = "W";
                            3'd3: ch_w = "1";
                            3'd4: ch_w = (row_idx == 4'd4) ? "0" :
                                         (row_idx == 4'd5) ? "1" :
                                         (row_idx == 4'd7) ? "5" :
                                         (row_idx == 4'd9) ? "4" : "3";
                            3'd5: ch_w = ")";
                            default: ch_w = " ";
                        endcase
                    end else if (!lang_zh && (x >= 11'd56) && (x < 11'd312) && (dy >= 10'd19) && (dy < 10'd31)) begin
                        dx        = x - 11'd56;
                        cpos      = dx[7:3];
                        fcol_w    = {1'b0, dx[2:0]};
                        frow_w    = dy - 10'd19;
                        txt_en_w  = 1'b1;
                        txt_rgb_w = c_val_txt;
                        case (row_idx)
                            4'd0: case (cpos[4:0])
                                5'd0: ch_w="A"; 5'd1: ch_w="U"; 5'd2: ch_w="T"; 5'd3: ch_w="O"; 5'd4: ch_w=" ";
                                5'd5: ch_w="R"; 5'd6: ch_w="E"; 5'd7: ch_w="A"; 5'd8: ch_w="C"; 5'd9: ch_w="T";
                                5'd10: ch_w=" "; 5'd11: ch_w="M"; 5'd12: ch_w="A"; 5'd13: ch_w="S"; 5'd14: ch_w="T";
                                5'd15: ch_w="E"; 5'd16: ch_w="R"; default: ch_w=" ";
                            endcase
                            4'd1: case (cpos[4:0])
                                5'd0: ch_w="L"; 5'd1: ch_w="E"; 5'd2: ch_w="D"; 5'd3: ch_w=" "; 5'd4: ch_w="L";
                                5'd5: ch_w="I"; 5'd6: ch_w="G"; 5'd7: ch_w="H"; 5'd8: ch_w="T"; 5'd9: ch_w=" ";
                                5'd10: ch_w="M"; 5'd11: ch_w="O"; 5'd12: ch_w="D"; 5'd13: ch_w="U"; 5'd14: ch_w="L";
                                5'd15: ch_w="E"; default: ch_w=" ";
                            endcase
                            4'd2: case (cpos[4:0])
                                5'd0: ch_w="C"; 5'd1: ch_w="O"; 5'd2: ch_w="O"; 5'd3: ch_w="L"; 5'd4: ch_w="I";
                                5'd5: ch_w="N"; 5'd6: ch_w="G"; 5'd7: ch_w=" "; 5'd8: ch_w="F"; 5'd9: ch_w="A";
                                5'd10: ch_w="N"; 5'd11: ch_w=" "; 5'd12: ch_w="M"; 5'd13: ch_w="O"; 5'd14: ch_w="D";
                                5'd15: ch_w="U"; 5'd16: ch_w="L"; 5'd17: ch_w="E"; default: ch_w=" ";
                            endcase
                            4'd3: case (cpos[4:0])
                                5'd0: ch_w="H"; 5'd1: ch_w="U"; 5'd2: ch_w="M"; 5'd3: ch_w="I"; 5'd4: ch_w="D";
                                5'd5: ch_w="I"; 5'd6: ch_w="F"; 5'd7: ch_w="I"; 5'd8: ch_w="E"; 5'd9: ch_w="R";
                                5'd10: ch_w=" "; 5'd11: ch_w="M"; 5'd12: ch_w="O"; 5'd13: ch_w="D"; 5'd14: ch_w="U";
                                5'd15: ch_w="L"; 5'd16: ch_w="E"; default: ch_w=" ";
                            endcase
                            4'd4: case (cpos[4:0])
                                5'd0: ch_w="B"; 5'd1: ch_w="U"; 5'd2: ch_w="Z"; 5'd3: ch_w="Z"; 5'd4: ch_w="E";
                                5'd5: ch_w="R"; 5'd6: ch_w=" "; 5'd7: ch_w="E"; 5'd8: ch_w="N"; 5'd9: ch_w="A";
                                5'd10: ch_w="B"; 5'd11: ch_w="L"; 5'd12: ch_w="E"; 5'd13: ch_w=" "; 5'd14: ch_w="(";
                                5'd15: ch_w="S"; 5'd16: ch_w="W"; 5'd17: ch_w="1"; 5'd18: ch_w="0"; 5'd19: ch_w=")";
                                default: ch_w=" ";
                            endcase
                            4'd5: case (cpos[4:0])
                                5'd0: ch_w="G"; 5'd1: ch_w="L"; 5'd2: ch_w="O"; 5'd3: ch_w="B"; 5'd4: ch_w="A";
                                5'd5: ch_w="L"; 5'd6: ch_w=" "; 5'd7: ch_w="M"; 5'd8: ch_w="U"; 5'd9: ch_w="T";
                                5'd10: ch_w="E"; 5'd11: ch_w=" "; 5'd12: ch_w="("; 5'd13: ch_w="S"; 5'd14: ch_w="W";
                                5'd15: ch_w="1"; 5'd16: ch_w="1"; 5'd17: ch_w=")"; default: ch_w=" ";
                            endcase
                            4'd6: case (cpos[4:0])
                                5'd0: ch_w="E"; 5'd1: ch_w="C"; 5'd2: ch_w="O"; 5'd3: ch_w="-"; 5'd4: ch_w="B";
                                5'd5: ch_w="O"; 5'd6: ch_w="X"; 5'd7: ch_w=" "; 5'd8: ch_w="S"; 5'd9: ch_w="P";
                                5'd10: ch_w="E"; 5'd11: ch_w="C"; 5'd12: ch_w="I"; 5'd13: ch_w="M"; 5'd14: ch_w="E";
                                5'd15: ch_w="N"; default: ch_w=" ";
                            endcase
                            4'd7: case (cpos[4:0])
                                5'd0: ch_w="U"; 5'd1: ch_w="I"; 5'd2: ch_w=" "; 5'd3: ch_w="T"; 5'd4: ch_w="H";
                                5'd5: ch_w="E"; 5'd6: ch_w="M"; 5'd7: ch_w="E"; 5'd8: ch_w=" "; 5'd9: ch_w="(";
                                5'd10: ch_w="S"; 5'd11: ch_w="W"; 5'd12: ch_w="1"; 5'd13: ch_w="5"; 5'd14: ch_w=")";
                                default: ch_w=" ";
                            endcase
                            4'd8: case (cpos[4:0]) // "AUDIO MODE"
                                5'd0: ch_w="A"; 5'd1: ch_w="U"; 5'd2: ch_w="D"; 5'd3: ch_w="I"; 5'd4: ch_w="O";
                                5'd5: ch_w=" "; 5'd6: ch_w="M"; 5'd7: ch_w="O"; 5'd8: ch_w="D"; 5'd9: ch_w="E";
                                default: ch_w=" ";
                            endcase
                            4'd9: case (cpos[4:0]) // "LANGUAGE (SW14)"
                                5'd0: ch_w="L"; 5'd1: ch_w="A"; 5'd2: ch_w="N"; 5'd3: ch_w="G"; 5'd4: ch_w="U";
                                5'd5: ch_w="A"; 5'd6: ch_w="G"; 5'd7: ch_w="E"; 5'd8: ch_w=" "; 5'd9: ch_w="(";
                                5'd10: ch_w="S"; 5'd11: ch_w="W"; 5'd12: ch_w="1"; 5'd13: ch_w="4"; 5'd14: ch_w=")";
                                default: ch_w=" ";
                            endcase
                            default: case (cpos[4:0]) // "TEST MODE (SW13)"
                                5'd0: ch_w="T"; 5'd1: ch_w="E"; 5'd2: ch_w="S"; 5'd3: ch_w="T"; 5'd4: ch_w=" ";
                                5'd5: ch_w="M"; 5'd6: ch_w="O"; 5'd7: ch_w="D"; 5'd8: ch_w="E"; 5'd9: ch_w=" ";
                                5'd10: ch_w="("; 5'd11: ch_w="S"; 5'd12: ch_w="W"; 5'd13: ch_w="1"; 5'd14: ch_w="3";
                                5'd15: ch_w=")"; default: ch_w=" ";
                            endcase
                        endcase
                    end
                    // 右侧状态值徽标 (x=486..629, dy=9..40)
                    else if ((x >= 11'd486) && (x < 11'd630) && (dy >= 10'd9) && (dy < 10'd41)) begin
                        dx = x - 11'd486;
                        if ((dx == 11'd0) || (dx == 11'd143) || (dy == 10'd9) || (dy == 10'd40)) begin
                            bg_w = v_col;
                        end else begin
                            bg_w = c_badge_bg;
                            if (lang_zh && !fan_direction_badge && (dy >= 10'd17) && (dy < 10'd33) && (dx >= 11'd40) && (dx < 11'd104)) begin
                                fcol_w    = (dx - 11'd40) & 4'd15;
                                zh_row_w  = dy - 10'd17;
                                txt_en_w  = 1'b1;
                                txt_zh_w  = 1'b1;
                                txt_rgb_w = v_col;
                                cpos      = (dx - 11'd40) >> 4;
                                case (row_idx)
                                    4'd0: case (cpos[1:0]) 2'd1: zh_w=auto_react_master?ZH_KAI:ZH_SHOU2; 2'd2: zh_w=auto_react_master?ZH_QI:ZH_DONG; default: zh_w=ZH_NONE; endcase
                                    4'd1, 4'd2, 4'd3: begin
                                        mode_sel = (row_idx == 4'd1) ? led_mode : (row_idx == 4'd2) ? fan_mode : humid_mode;
                                        case (cpos[1:0])
                                            2'd1: zh_w = (mode_sel==2'd0) ? ZH_ZI   : (mode_sel==2'd1) ? ZH_KAI  : ZH_GUAN;
                                            2'd2: zh_w = (mode_sel==2'd0) ? ZH_DONG : (mode_sel==2'd1) ? ZH_QI   : ZH_BI;
                                            default: zh_w = ZH_NONE;
                                        endcase
                                    end
                                    4'd4: case (cpos[1:0]) 2'd1: zh_w=buzz_en?ZH_YUN:ZH_JIN2; 2'd2: zh_w=buzz_en?ZH_XU:ZH_ZHI3; default: zh_w=ZH_NONE; endcase
                                    4'd5: case (cpos[1:0]) 2'd1: zh_w=global_mute?ZH_JING:ZH_ZHENG; 2'd2: zh_w=global_mute?ZH_YIN:ZH_CHANG; default: zh_w=ZH_NONE; endcase
                                    4'd6: case (cpos[1:0]) 2'd0: zh_w=home_box_id?ZH_ZHI2:ZH_HAI; 2'd1: zh_w=home_box_id?ZH_WU:ZH_DAO2; 2'd2: zh_w=ZH_XIANG; default: zh_w=ZH_NONE; endcase
                                    4'd7: case (cpos[1:0]) 2'd1: zh_w=theme_light?ZH_QIAN:ZH_SHEN; 2'd2: zh_w=ZH_SE; default: zh_w=ZH_NONE; endcase
                                    4'd8: case (cpos[1:0])
                                        2'd0: zh_w = (audio_mode==2'd0) ? ZH_SHUANG : ZH_JIN3;
                                        2'd1: zh_w = (audio_mode==2'd0) ? ZH_MO     : (audio_mode==2'd1) ? ZH_FENG2 : ZH_YU;
                                        2'd2: zh_w = (audio_mode==2'd0) ? ZH_XIE    : (audio_mode==2'd1) ? ZH_MING  : ZH_YIN;
                                        2'd3: zh_w = (audio_mode==2'd0) ? ZH_TONG2  : ZH_NONE;
                                    endcase
                                    4'd9: case (cpos[1:0]) 2'd1: zh_w=lang_zh?ZH_ZHONG:ZH_YING2; 2'd2: zh_w=ZH_WEN; default: zh_w=ZH_NONE; endcase
                                    default: case (cpos[1:0]) 2'd1: zh_w=test_mode?ZH_KAI:ZH_GUAN; 2'd2: zh_w=test_mode?ZH_QI:ZH_BI; default: zh_w=ZH_NONE; endcase
                                endcase
                            end else if ((!lang_zh || fan_direction_badge) && (dy >= 10'd19) && (dy < 10'd31) && (dx >= 11'd44) && (dx < 11'd100)) begin
                                cpos      = (dx - 11'd44) >> 3;
                                fcol_w    = {1'b0, ((dx - 11'd44) & 3'd7)};
                                frow_w    = dy - 10'd19;
                                txt_en_w  = 1'b1;
                                txt_rgb_w = v_col;
                                case (row_idx)
                                    4'd0: if (auto_react_master) begin
                                        case (cpos[2:0]) 3'd0: ch_w="E"; 3'd1: ch_w="N"; 3'd2: ch_w="A"; 3'd3: ch_w="B"; 3'd4: ch_w="L"; 3'd5: ch_w="E"; 3'd6: ch_w="D"; default: ch_w=" "; endcase
                                    end else begin
                                        case (cpos[2:0]) 3'd0: ch_w=" "; 3'd1: ch_w="M"; 3'd2: ch_w="A"; 3'd3: ch_w="N"; 3'd4: ch_w="U"; 3'd5: ch_w="A"; 3'd6: ch_w="L"; default: ch_w=" "; endcase
                                    end
                                    4'd1, 4'd2, 4'd3: begin
                                        mode_sel = (row_idx == 4'd1) ? led_mode : (row_idx == 4'd2) ? fan_mode : humid_mode;
                                        if (fan_direction_badge) begin
                                            case (cpos[2:0])
                                                3'd2: ch_w = fan_mode[1] ? "R" : "F";
                                                3'd3: ch_w = fan_mode[1] ? "E" : "W";
                                                3'd4: ch_w = fan_mode[1] ? "V" : "D";
                                                default: ch_w = " ";
                                            endcase
                                        end else if (mode_sel == 2'd0) begin
                                            case (cpos[2:0]) 3'd1: ch_w="A"; 3'd2: ch_w="U"; 3'd3: ch_w="T"; 3'd4: ch_w="O"; default: ch_w=" "; endcase
                                        end else if (mode_sel == 2'd1) begin
                                            case (cpos[2:0]) 3'd2: ch_w="O"; 3'd3: ch_w="N"; default: ch_w=" "; endcase
                                        end else begin
                                            case (cpos[2:0]) 3'd2: ch_w="O"; 3'd3: ch_w="F"; 3'd4: ch_w="F"; default: ch_w=" "; endcase
                                        end
                                    end
                                    4'd4: if (buzz_en) begin
                                        case (cpos[2:0]) 3'd2: ch_w="O"; 3'd3: ch_w="N"; default: ch_w=" "; endcase
                                    end else begin
                                        case (cpos[2:0]) 3'd2: ch_w="O"; 3'd3: ch_w="F"; 3'd4: ch_w="F"; default: ch_w=" "; endcase
                                    end
                                    4'd5: if (global_mute) begin
                                        case (cpos[2:0]) 3'd1: ch_w="M"; 3'd2: ch_w="U"; 3'd3: ch_w="T"; 3'd4: ch_w="E"; 3'd5: ch_w="D"; default: ch_w=" "; endcase
                                    end else begin
                                        case (cpos[2:0]) 3'd2: ch_w="O"; 3'd3: ch_w="F"; 3'd4: ch_w="F"; default: ch_w=" "; endcase
                                    end
                                    4'd6: if (!home_box_id) begin
                                        case (cpos[2:0]) 3'd0: ch_w="B"; 3'd1: ch_w="O"; 3'd2: ch_w="X"; 3'd3: ch_w="-"; 3'd4: ch_w="0"; 3'd5: ch_w="1"; default: ch_w=" "; endcase
                                    end else begin
                                        case (cpos[2:0]) 3'd0: ch_w="B"; 3'd1: ch_w="O"; 3'd2: ch_w="X"; 3'd3: ch_w="-"; 3'd4: ch_w="0"; 3'd5: ch_w="2"; default: ch_w=" "; endcase
                                    end
                                    4'd7: if (theme_light) begin
                                        case (cpos[2:0]) 3'd1: ch_w="L"; 3'd2: ch_w="I"; 3'd3: ch_w="G"; 3'd4: ch_w="H"; 3'd5: ch_w="T"; default: ch_w=" "; endcase
                                    end else begin
                                        case (cpos[2:0]) 3'd1: ch_w="D"; 3'd2: ch_w="A"; 3'd3: ch_w="R"; 3'd4: ch_w="K"; default: ch_w=" "; endcase
                                    end
                                    4'd8: if (audio_mode == 2'd0) begin
                                        case (cpos[2:0]) 3'd1: ch_w="D"; 3'd2: ch_w="U"; 3'd3: ch_w="A"; 3'd4: ch_w="L"; default: ch_w=" "; endcase
                                    end else if (audio_mode == 2'd1) begin
                                        case (cpos[2:0]) 3'd1: ch_w="B"; 3'd2: ch_w="U"; 3'd3: ch_w="Z"; 3'd4: ch_w="Z"; default: ch_w=" "; endcase
                                    end else begin
                                        case (cpos[2:0]) 3'd1: ch_w="V"; 3'd2: ch_w="O"; 3'd3: ch_w="I"; 3'd4: ch_w="C"; 3'd5: ch_w="E"; default: ch_w=" "; endcase
                                    end
                                    4'd9: if (lang_zh) begin
                                        case (cpos[2:0]) 3'd2: ch_w="Z"; 3'd3: ch_w="H"; default: ch_w=" "; endcase
                                    end else begin
                                        case (cpos[2:0]) 3'd2: ch_w="E"; 3'd3: ch_w="N"; default: ch_w=" "; endcase
                                    end
                                    default: if (test_mode) begin
                                        case (cpos[2:0]) 3'd2: ch_w="O"; 3'd3: ch_w="N"; default: ch_w=" "; endcase
                                    end else begin
                                        case (cpos[2:0]) 3'd2: ch_w="O"; 3'd3: ch_w="F"; 3'd4: ch_w="F"; default: ch_w=" "; endcase
                                    end
                                endcase
                            end
                        end
                    end
                end
            end
        end

        // --------------------------------------------------------------------
        // 3) 右上 3 张执行器动态卡片 (y = 96..353, w = 188)
        // --------------------------------------------------------------------
        else if ((y >= 10'd96) && (y < 10'd354) && (x >= 11'd664) && (x < 11'd1256)) begin
            dy = y - 10'd96;

            // --- 卡 1: LED LIGHT (x=664..851, cx=758, cy=210) ---
            if ((x >= 11'd664) && (x < 11'd852)) begin
                dx = x - 11'd664;
                if ((dx <= 11'd1) || (dx >= 11'd186) || (dy <= 10'd1) || (dy >= 10'd256)) begin
                    bg_w = led_on ? c_ch_lux : c_row_border;
                end else begin
                    bg_w = led_on ? c_act_led_bg : c_row_bg;
                    // 3x3 LED 灯阵 (dx=58..129, dy=78..149)
                    if ((dx >= 11'd58) && (dx < 11'd130) && (dy >= 10'd78) && (dy < 10'd150)) begin
                        if ((dx <= 11'd59) || (dx >= 11'd128) || (dy <= 10'd79) || (dy >= 10'd148))
                            bg_w = led_on ? c_ch_lux : c_row_border;
                        else begin
                            bg_w = c_mat_bg;
                            if (((dx >= 11'd68 && dx < 11'd80) || (dx >= 11'd88 && dx < 11'd100) || (dx >= 11'd108 && dx < 11'd120)) &&
                                ((dy >= 10'd88 && dy < 10'd100) || (dy >= 10'd108 && dy < 10'd120) || (dy >= 10'd128 && dy < 10'd140)))
                                bg_w = led_on ? (theme_light ? 12'hEA0 : 12'hFF8) : c_mat_off;
                        end
                    end
                    // 标题 "补光灯" / "LED LIGHT"
                    if (lang_zh && (dy >= 10'd12) && (dy < 10'd28) && (dx >= 11'd70) && (dx < 11'd118)) begin
                        cpos = (dx - 11'd70) >> 4; fcol_w = (dx - 11'd70) & 4'd15; zh_row_w = dy - 10'd12;
                        txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_ch_lux;
                        case (cpos[1:0]) 2'd0: zh_w=ZH_BU; 2'd1: zh_w=ZH_GUANG; 2'd2: zh_w=ZH_DENG; default: zh_w=ZH_NONE; endcase
                    end else if (!lang_zh && (dy >= 10'd14) && (dy < 10'd26) && (dx >= 11'd58) && (dx < 11'd130)) begin
                        cpos = (dx - 11'd58) >> 3; fcol_w = {1'b0, ((dx - 11'd58) & 3'd7)}; frow_w = dy - 10'd14;
                        txt_en_w = 1'b1; txt_rgb_w = c_ch_lux;
                        case (cpos[3:0]) 4'd0: ch_w="L"; 4'd1: ch_w="E"; 4'd2: ch_w="D"; 4'd3: ch_w=" "; 4'd4: ch_w="L"; 4'd5: ch_w="I"; 4'd6: ch_w="G"; 4'd7: ch_w="H"; 4'd8: ch_w="T"; default: ch_w=" "; endcase
                    end
                    // 状态: 中文 "开启 XXX%" / "已关闭"; 英文 "ON 100%" / "OFF"
                    else if (lang_zh && led_on && (dy >= 10'd194) && (dy < 10'd210) && (dx >= 11'd50) && (dx < 11'd82)) begin
                        fcol_w = (dx - 11'd50) & 4'd15; zh_row_w = dy - 10'd194;
                        txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_ch_lux;
                        zh_w = ((dx - 11'd50) >= 11'd16) ? ZH_QI : ZH_KAI;
                    end else if (lang_zh && led_on && (dy >= 10'd192) && (dy < 10'd212) && (dx >= 11'd88) && (dx < 11'd136)) begin
                        dm12 = divmod12(dx - 11'd88); cpos = {2'd0, dm12[7:4]}; fcol_w = dm12[3:0]; frow_w = dy - 10'd192;
                        txt_lg_w = 1'b1; txt_en_w = 1'b1; txt_rgb_w = c_ch_lux;
                        case (cpos[1:0]) 2'd0: ch_w=(led_d2!=0)?dig(led_d2):" "; 2'd1: ch_w=dig(led_d1); 2'd2: ch_w=dig(led_d0); default: ch_w="%"; endcase
                    end else if (lang_zh && !led_on && (dy >= 10'd194) && (dy < 10'd210) && (dx >= 11'd70) && (dx < 11'd118)) begin
                        cpos = (dx - 11'd70) >> 4; fcol_w = (dx - 11'd70) & 4'd15; zh_row_w = dy - 10'd194;
                        txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_dim_txt;
                        case (cpos[1:0]) 2'd0: zh_w=ZH_YI2; 2'd1: zh_w=ZH_GUAN; 2'd2: zh_w=ZH_BI; default: zh_w=ZH_NONE; endcase
                    end else if (!lang_zh && (dy >= 10'd192) && (dy < 10'd212) && (dx >= 11'd52) && (dx < 11'd136)) begin
                        dm12 = divmod12(dx - 11'd52); cpos = {2'd0, dm12[7:4]}; fcol_w = dm12[3:0]; frow_w = dy - 10'd192;
                        txt_lg_w = 1'b1; txt_en_w = 1'b1; txt_rgb_w = led_on ? c_ch_lux : c_dim_txt;
                        if (led_on) begin
                            case (cpos[2:0]) 3'd0: ch_w="O"; 3'd1: ch_w="N"; 3'd2: ch_w=" "; 3'd3: ch_w=(led_d2!=0)?dig(led_d2):" "; 3'd4: ch_w=dig(led_d1); 3'd5: ch_w=dig(led_d0); 3'd6: ch_w="%"; default: ch_w=" "; endcase
                        end else begin
                            case (cpos[2:0]) 3'd2: ch_w="O"; 3'd3: ch_w="F"; 3'd4: ch_w="F"; default: ch_w=" "; endcase
                        end
                    end
                    // 原因行
                    else if (lang_zh && (dy >= 10'd224) && (dy < 10'd240) &&
                             (((led_reason != 3'd0 && led_reason != 3'd4 && led_reason != 3'd7) && (dx >= 11'd46) && (dx < 11'd142)) ||
                              ((led_reason == 3'd4) && (dx >= 11'd54) && (dx < 11'd134)) ||
                              ((led_reason == 3'd0 || led_reason == 3'd7) && (dx >= 11'd70) && (dx < 11'd118)))) begin
                        if (led_reason == 3'd4) begin
                            cpos = (dx - 11'd54) >> 4; fcol_w = (dx - 11'd54) & 4'd15;
                        end else if (led_reason == 3'd0 || led_reason == 3'd7) begin
                            cpos = (dx - 11'd70) >> 4; fcol_w = (dx - 11'd70) & 4'd15;
                        end else begin
                            cpos = (dx - 11'd46) >> 4; fcol_w = (dx - 11'd46) & 4'd15;
                        end
                        zh_row_w = dy - 10'd224; txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_sub_txt;
                        case (led_reason)
                            3'd1: case (cpos[2:0]) 3'd0: zh_w=ZH_SHOU2; 3'd1: zh_w=ZH_DONG; 3'd2: zh_w=ZH_QIANG; 3'd3: zh_w=ZH_ZHI7; 3'd4: zh_w=ZH_KAI; 3'd5: zh_w=ZH_QI; default: zh_w=ZH_NONE; endcase
                            3'd2: case (cpos[2:0]) 3'd0: zh_w=ZH_DI; 3'd1: zh_w=ZH_GUANG; 3'd2: zh_w=ZH_ZI; 3'd3: zh_w=ZH_DONG; 3'd4: zh_w=ZH_BU; 3'd5: zh_w=ZH_GUANG; default: zh_w=ZH_NONE; endcase
                            3'd3: case (cpos[2:0]) 3'd0: zh_w=ZH_GUO; 3'd1: zh_w=ZH_LIANG; 3'd2: zh_w=ZH_ZI; 3'd3: zh_w=ZH_DONG; 3'd4: zh_w=ZH_GUAN; 3'd5: zh_w=ZH_BI; default: zh_w=ZH_NONE; endcase
                            3'd4: case (cpos[2:0]) 3'd0: zh_w=ZH_GONG; 3'd1: zh_w=ZH_NENG; 3'd2: zh_w=ZH_YI2; 3'd3: zh_w=ZH_JIN2; 3'd4: zh_w=ZH_YONG; default: zh_w=ZH_NONE; endcase
                            3'd5: case (cpos[2:0]) 3'd0: zh_w=ZH_ZHENG; 3'd1: zh_w=ZH_CHANG; 3'd2: zh_w=ZH_ZI; 3'd3: zh_w=ZH_DONG; 3'd4: zh_w=ZH_BU; 3'd5: zh_w=ZH_GUANG; default: zh_w=ZH_NONE; endcase
                            3'd6: case (cpos[2:0]) 3'd0: zh_w=ZH_WEN2; 3'd1: zh_w=ZH_SHI3; 3'd2: zh_w=ZH_YUE; 3'd3: zh_w=ZH_XIAN2; 3'd4: zh_w=ZH_BAO; 3'd5: zh_w=ZH_JING3; default: zh_w=ZH_NONE; endcase
                            default: case (cpos[2:0]) 3'd0: zh_w=ZH_DENG3; 3'd1: zh_w=ZH_JI4; 3'd2: zh_w=ZH_ZHONG; default: zh_w=ZH_NONE; endcase
                        endcase
                    end else if (!lang_zh && (dy >= 10'd226) && (dy < 10'd238) && (dx >= 11'd26) && (dx < 11'd162)) begin
                        cpos = (dx - 11'd26) >> 3; fcol_w = {1'b0, ((dx - 11'd26) & 3'd7)}; frow_w = dy - 10'd226;
                        txt_en_w = 1'b1; txt_rgb_w = c_sub_txt;
                        case (led_reason)
                            3'd1: case (cpos[3:0]) 4'd2: ch_w="M"; 4'd3: ch_w="A"; 4'd4: ch_w="N"; 4'd5: ch_w="U"; 4'd6: ch_w="A"; 4'd7: ch_w="L"; 4'd8: ch_w=" "; 4'd9: ch_w="F"; 4'd10: ch_w="O"; 4'd11: ch_w="R"; 4'd12: ch_w="C"; 4'd13: ch_w="E"; default: ch_w=" "; endcase
                            3'd2: case (cpos[3:0]) 4'd2: ch_w="A"; 4'd3: ch_w="U"; 4'd4: ch_w="T"; 4'd5: ch_w="O"; 4'd6: ch_w=" "; 4'd7: ch_w="L"; 4'd8: ch_w="O"; 4'd9: ch_w="W"; 4'd10: ch_w=" "; 4'd11: ch_w="L"; 4'd12: ch_w="U"; 4'd13: ch_w="X"; default: ch_w=" "; endcase
                            3'd3: case (cpos[3:0]) 4'd2: ch_w="O"; 4'd3: ch_w="V"; 4'd4: ch_w="E"; 4'd5: ch_w="R"; 4'd6: ch_w="-"; 4'd7: ch_w="L"; 4'd8: ch_w="U"; 4'd9: ch_w="X"; 4'd10: ch_w=" "; 4'd11: ch_w="O"; 4'd12: ch_w="F"; 4'd13: ch_w="F"; default: ch_w=" "; endcase
                            3'd4: case (cpos[3:0]) 4'd4: ch_w="D"; 4'd5: ch_w="I"; 4'd6: ch_w="S"; 4'd7: ch_w="A"; 4'd8: ch_w="B"; 4'd9: ch_w="L"; 4'd10: ch_w="E"; 4'd11: ch_w="D"; default: ch_w=" "; endcase
                            3'd5: case (cpos[3:0]) 4'd2: ch_w="N"; 4'd3: ch_w="O"; 4'd4: ch_w="R"; 4'd5: ch_w="M"; 4'd6: ch_w="A"; 4'd7: ch_w="L"; 4'd9: ch_w="L"; 4'd10: ch_w="I"; 4'd11: ch_w="G"; 4'd12: ch_w="H"; 4'd13: ch_w="T"; default: ch_w=" "; endcase
                            3'd6: case (cpos[3:0]) 4'd1: ch_w="T"; 4'd2: ch_w="E"; 4'd3: ch_w="M"; 4'd4: ch_w="P"; 4'd5: ch_w="/"; 4'd6: ch_w="H"; 4'd7: ch_w="U"; 4'd8: ch_w="M"; 4'd10: ch_w="A"; 4'd11: ch_w="L"; 4'd12: ch_w="A"; 4'd13: ch_w="R"; 4'd14: ch_w="M"; default: ch_w=" "; endcase
                            default: case (cpos[3:0]) 4'd5: ch_w="S"; 4'd6: ch_w="T"; 4'd7: ch_w="A"; 4'd8: ch_w="N"; 4'd9: ch_w="D"; 4'd10: ch_w="B"; 4'd11: ch_w="Y"; default: ch_w=" "; endcase
                        endcase
                    end
                end
            end

            // --- 卡 2: COOLING FAN (x=866..1053, cx=960 -> dx=94, cy=210 -> dy=114) ---
            else if ((x >= 11'd866) && (x < 11'd1054)) begin
                dx = x - 11'd866;
                if ((dx <= 11'd1) || (dx >= 11'd186) || (dy <= 10'd1) || (dy >= 10'd256)) begin
                    bg_w = fan_on ? c_lo : c_row_border;
                end else begin
                    bg_w = fan_on ? c_act_fan_bg : c_row_bg;
                    // 风扇方框 + 圆形风道 + 4 相旋转扇叶 (dx=44..143, dy=64..163)
                    if ((dx >= 11'd44) && (dx < 11'd144) && (dy >= 10'd64) && (dy < 10'd164)) begin
                        if ((dx <= 11'd45) || (dx >= 11'd142) || (dy <= 10'd65) || (dy >= 10'd162)) begin
                            bg_w = fan_on ? c_lo : c_row_border;
                        end else begin
                            bg_w = c_fan_frame;
                            fdx   = $signed({1'b0, dx[7:0]}) - 9'sd94;
                            fdy   = $signed({1'b0, dy[7:0]}) - 9'sd114;
                            // 零乘法八分圆半径近似 r_oct = max + 0.375*min (r=44 -> 45, r=42 -> 43, r=10 -> 10)
                            fax   = fdx[8] ? (8'd0 - fdx[7:0]) : fdx[7:0];
                            fay   = fdy[8] ? (8'd0 - fdy[7:0]) : fdy[7:0];
                            fmax  = (fax >= fay) ? fax : fay;
                            fmin  = (fax >= fay) ? fay : fax;
                            r_oct = fmax + {2'd0, fmin[7:2]} + {3'd0, fmin[7:3]};
                            if (r_oct <= 8'd45) begin
                                if (r_oct > 8'd43) begin
                                    bg_w = fan_on ? c_lo : c_row_border;
                                end else begin
                                    bg_w = c_fan_bore;
                                    case (fan_phase)
                                        2'd0: hit_blade = ((fdx >= -9'sd5 && fdx <= 9'sd5) || (fdy >= -9'sd5 && fdy <= 9'sd5));
                                        2'd1: hit_blade = (((fdx - (fdy >>> 1)) >= -9'sd5 && (fdx - (fdy >>> 1)) <= 9'sd5) ||
                                                           ((fdy + (fdx >>> 1)) >= -9'sd5 && (fdy + (fdx >>> 1)) <= 9'sd5));
                                        2'd2: hit_blade = (((fdx - fdy) >= -9'sd6 && (fdx - fdy) <= 9'sd6) ||
                                                           ((fdx + fdy) >= -9'sd6 && (fdx + fdy) <= 9'sd6));
                                        default: hit_blade = (((fdx + (fdy >>> 1)) >= -9'sd5 && (fdx + (fdy >>> 1)) <= 9'sd5) ||
                                                              ((fdy - (fdx >>> 1)) >= -9'sd5 && (fdy - (fdx >>> 1)) <= 9'sd5));
                                    endcase
                                    if (hit_blade)
                                        bg_w = fan_on ? c_fan_blade : c_fan_idle;
                                    if (r_oct <= 8'd10)
                                        bg_w = fan_on ? c_ok : c_dim_txt;
                                end
                            end
                        end
                    end
                    // 标题 "散热风扇" / "COOLING FAN"
                    if (lang_zh && (dy >= 10'd12) && (dy < 10'd28) && (dx >= 11'd62) && (dx < 11'd126)) begin
                        cpos = (dx - 11'd62) >> 4; fcol_w = (dx - 11'd62) & 4'd15; zh_row_w = dy - 10'd12;
                        txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_lo;
                        case (cpos[1:0]) 2'd0: zh_w=ZH_SAN; 2'd1: zh_w=ZH_RE; 2'd2: zh_w=ZH_FENG; 2'd3: zh_w=ZH_SHAN; endcase
                    end else if (!lang_zh && (dy >= 10'd14) && (dy < 10'd26) && (dx >= 11'd50) && (dx < 11'd138)) begin
                        cpos = (dx - 11'd50) >> 3; fcol_w = {1'b0, ((dx - 11'd50) & 3'd7)}; frow_w = dy - 10'd14;
                        txt_en_w = 1'b1; txt_rgb_w = c_lo;
                        case (cpos[3:0]) 4'd0: ch_w="C"; 4'd1: ch_w="O"; 4'd2: ch_w="O"; 4'd3: ch_w="L"; 4'd4: ch_w="I"; 4'd5: ch_w="N"; 4'd6: ch_w="G"; 4'd7: ch_w=" "; 4'd8: ch_w="F"; 4'd9: ch_w="A"; 4'd10: ch_w="N"; default: ch_w=" "; endcase
                    end
                    // 状态: fan_on 保留大号 "XXXX RPM"; 关: 中文 "已停转" / 英文 "STOPPED"
                    else if (lang_zh && !fan_on && (dy >= 10'd194) && (dy < 10'd210) && (dx >= 11'd70) && (dx < 11'd118)) begin
                        cpos = (dx - 11'd70) >> 4; fcol_w = (dx - 11'd70) & 4'd15; zh_row_w = dy - 10'd194;
                        txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_dim_txt;
                        case (cpos[1:0]) 2'd0: zh_w=ZH_YI2; 2'd1: zh_w=ZH_TING; 2'd2: zh_w=ZH_ZHUAN; default: zh_w=ZH_NONE; endcase
                    end else if ((fan_on || !lang_zh) && (dy >= 10'd192) && (dy < 10'd212) && (dx >= 11'd46) && (dx < 11'd142)) begin
                        dm12 = divmod12(dx - 11'd46); cpos = {2'd0, dm12[7:4]}; fcol_w = dm12[3:0]; frow_w = dy - 10'd192;
                        txt_lg_w = 1'b1; txt_en_w = 1'b1; txt_rgb_w = fan_on ? c_lo : c_dim_txt;
                        if (fan_on) begin
                            case (cpos[2:0]) 3'd0: ch_w=dig(fan_d3); 3'd1: ch_w=dig(fan_d2); 3'd2: ch_w=dig(fan_d1); 3'd3: ch_w=dig(fan_d0); 3'd4: ch_w=" "; 3'd5: ch_w="R"; 3'd6: ch_w="P"; 3'd7: ch_w="M"; endcase
                        end else begin
                            case (cpos[2:0]) 3'd0: ch_w="S"; 3'd1: ch_w="T"; 3'd2: ch_w="O"; 3'd3: ch_w="P"; 3'd4: ch_w="P"; 3'd5: ch_w="E"; 3'd6: ch_w="D"; default: ch_w=" "; endcase
                        end
                    end
                    // 原因行
                    else if (lang_zh && (dy >= 10'd224) && (dy < 10'd240) &&
                             (((fan_reason >= 3'd1 && fan_reason <= 3'd4) && (dx >= 11'd46) && (dx < 11'd142)) ||
                              ((fan_reason == 3'd5) && (dx >= 11'd54) && (dx < 11'd134)) ||
                              ((fan_reason == 3'd0 || fan_reason >= 3'd6) && (dx >= 11'd70) && (dx < 11'd118)))) begin
                        if (fan_reason == 3'd5) begin
                            cpos = (dx - 11'd54) >> 4; fcol_w = (dx - 11'd54) & 4'd15;
                        end else if (fan_reason == 3'd0 || fan_reason >= 3'd6) begin
                            cpos = (dx - 11'd70) >> 4; fcol_w = (dx - 11'd70) & 4'd15;
                        end else begin
                            cpos = (dx - 11'd46) >> 4; fcol_w = (dx - 11'd46) & 4'd15;
                        end
                        zh_row_w = dy - 10'd224; txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_sub_txt;
                        case (fan_reason)
                            3'd1: case (cpos[2:0]) 3'd0: zh_w=ZH_SHOU2; 3'd1: zh_w=ZH_DONG; 3'd2: zh_w=ZH_QIANG; 3'd3: zh_w=ZH_ZHI7; 3'd4: zh_w=ZH_KAI; 3'd5: zh_w=ZH_QI; default: zh_w=ZH_NONE; endcase
                            3'd2: case (cpos[2:0]) 3'd0: zh_w=ZH_GAO2; 3'd1: zh_w=ZH_WEN2; 3'd2: zh_w=ZH_GAO2; 3'd3: zh_w=ZH_SHI3; 3'd4: zh_w=ZH_QIANG; 3'd5: zh_w=ZH_PAI2; default: zh_w=ZH_NONE; endcase
                            3'd3: case (cpos[2:0]) 3'd0: zh_w=ZH_GAO2; 3'd1: zh_w=ZH_WEN2; 3'd2: zh_w=ZH_ZI; 3'd3: zh_w=ZH_DONG; 3'd4: zh_w=ZH_SAN; 3'd5: zh_w=ZH_RE; default: zh_w=ZH_NONE; endcase
                            3'd4: case (cpos[2:0]) 3'd0: zh_w=ZH_GAO2; 3'd1: zh_w=ZH_SHI3; 3'd2: zh_w=ZH_ZI; 3'd3: zh_w=ZH_DONG; 3'd4: zh_w=ZH_PAI2; 3'd5: zh_w=ZH_FENG; default: zh_w=ZH_NONE; endcase
                            3'd5: case (cpos[2:0]) 3'd0: zh_w=ZH_GONG; 3'd1: zh_w=ZH_NENG; 3'd2: zh_w=ZH_YI2; 3'd3: zh_w=ZH_JIN2; 3'd4: zh_w=ZH_YONG; default: zh_w=ZH_NONE; endcase
                            default: case (cpos[2:0]) 3'd0: zh_w=ZH_DENG3; 3'd1: zh_w=ZH_JI4; 3'd2: zh_w=ZH_ZHONG; default: zh_w=ZH_NONE; endcase
                        endcase
                    end else if (!lang_zh && (dy >= 10'd226) && (dy < 10'd238) && (dx >= 11'd26) && (dx < 11'd162)) begin
                        cpos = (dx - 11'd26) >> 3; fcol_w = {1'b0, ((dx - 11'd26) & 3'd7)}; frow_w = dy - 10'd226;
                        txt_en_w = 1'b1; txt_rgb_w = c_sub_txt;
                        case (fan_reason)
                            3'd1: case (cpos[3:0]) 4'd2: ch_w="M"; 4'd3: ch_w="A"; 4'd4: ch_w="N"; 4'd5: ch_w="U"; 4'd6: ch_w="A"; 4'd7: ch_w="L"; 4'd8: ch_w=" "; 4'd9: ch_w="F"; 4'd10: ch_w="O"; 4'd11: ch_w="R"; 4'd12: ch_w="C"; 4'd13: ch_w="E"; default: ch_w=" "; endcase
                            3'd2: case (cpos[3:0]) 4'd2: ch_w="A"; 4'd3: ch_w="U"; 4'd4: ch_w="T"; 4'd5: ch_w="O"; 4'd6: ch_w=" "; 4'd7: ch_w="H"; 4'd8: ch_w="O"; 4'd9: ch_w="T"; 4'd10: ch_w="+"; 4'd11: ch_w="W"; 4'd12: ch_w="E"; 4'd13: ch_w="T"; default: ch_w=" "; endcase
                            3'd3: case (cpos[3:0]) 4'd2: ch_w="A"; 4'd3: ch_w="U"; 4'd4: ch_w="T"; 4'd5: ch_w="O"; 4'd6: ch_w=" "; 4'd7: ch_w="C"; 4'd8: ch_w="O"; 4'd9: ch_w="O"; 4'd10: ch_w="L"; 4'd11: ch_w="I"; 4'd12: ch_w="N"; 4'd13: ch_w="G"; default: ch_w=" "; endcase
                            3'd4: case (cpos[3:0]) 4'd2: ch_w="A"; 4'd3: ch_w="U"; 4'd4: ch_w="T"; 4'd5: ch_w="O"; 4'd6: ch_w=" "; 4'd7: ch_w="V"; 4'd8: ch_w="E"; 4'd9: ch_w="N"; 4'd10: ch_w="T"; 4'd11: ch_w="I"; 4'd12: ch_w="N"; 4'd13: ch_w="G"; default: ch_w=" "; endcase
                            3'd5: case (cpos[3:0]) 4'd4: ch_w="D"; 4'd5: ch_w="I"; 4'd6: ch_w="S"; 4'd7: ch_w="A"; 4'd8: ch_w="B"; 4'd9: ch_w="L"; 4'd10: ch_w="E"; 4'd11: ch_w="D"; default: ch_w=" "; endcase
                            default: case (cpos[3:0]) 4'd5: ch_w="S"; 4'd6: ch_w="T"; 4'd7: ch_w="A"; 4'd8: ch_w="N"; 4'd9: ch_w="D"; 4'd10: ch_w="B"; 4'd11: ch_w="Y"; default: ch_w=" "; endcase
                        endcase
                    end
                end
            end

            // --- 卡 3: HUMIDIFIER (x=1068..1255, cx=1162 -> dx=94) ---
            else if ((x >= 11'd1068) && (x < 11'd1256)) begin
                dx = x - 11'd1068;
                if ((dx <= 11'd1) || (dx >= 11'd186) || (dy <= 10'd1) || (dy >= 10'd256)) begin
                    bg_w = humid_on ? c_ok : c_row_border;
                end else begin
                    bg_w = humid_on ? c_act_hum_bg : c_row_bg;
                    // 上升雾气粒子 (humid_on 时在 dy=40..95 处飘升)
                    if (humid_on && (dy >= 10'd40) && (dy < 10'd96) && (dx >= 11'd70) && (dx < 11'd118)) begin
                        mp_y = (frame_cnt + 6'd0);
                        if (((dy >= 10'd90 - {4'd0, mp_y[5:0]}) && (dy < 10'd96 - {4'd0, mp_y[5:0]}) && (dx >= 11'd90 && dx < 11'd98)) ||
                            ((dy >= 10'd90 - {4'd0, (mp_y + 6'd21)}) && (dy < 10'd96 - {4'd0, (mp_y + 6'd21)}) && (dx >= 11'd78 && dx < 11'd86)) ||
                            ((dy >= 10'd90 - {4'd0, (mp_y + 6'd42)}) && (dy < 10'd96 - {4'd0, (mp_y + 6'd42)}) && (dx >= 11'd102 && dx < 11'd110)))
                            bg_w = theme_light ? c_ok : 12'h7FE;
                    end
                    // 喷嘴 (dx=82..105, dy=96..109) + 机身水箱 (dx=62..125, dy=110..173)
                    if ((dx >= 11'd82) && (dx < 11'd106) && (dy >= 10'd96) && (dy < 10'd110)) begin
                        bg_w = c_hum_head;
                    end else if ((dx >= 11'd62) && (dx < 11'd126) && (dy >= 10'd110) && (dy < 10'd174)) begin
                        if ((dx <= 11'd63) || (dx >= 11'd124) || (dy <= 10'd111) || (dy >= 10'd172))
                            bg_w = humid_on ? c_ok : c_row_border;
                        else if ((dx >= 11'd72) && (dx < 11'd116) && (dy >= 10'd128) && (dy < 10'd162))
                            bg_w = humid_on ? c_ok : c_lo;
                        else
                            bg_w = c_hum_body;
                    end
                    // 标题 "加湿器" / "HUMIDIFIER"
                    if (lang_zh && (dy >= 10'd12) && (dy < 10'd28) && (dx >= 11'd70) && (dx < 11'd118)) begin
                        cpos = (dx - 11'd70) >> 4; fcol_w = (dx - 11'd70) & 4'd15; zh_row_w = dy - 10'd12;
                        txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_ok;
                        case (cpos[1:0]) 2'd0: zh_w=ZH_JIA; 2'd1: zh_w=ZH_SHI3; 2'd2: zh_w=ZH_QI2; default: zh_w=ZH_NONE; endcase
                    end else if (!lang_zh && (dy >= 10'd14) && (dy < 10'd26) && (dx >= 11'd54) && (dx < 11'd134)) begin
                        cpos = (dx - 11'd54) >> 3; fcol_w = {1'b0, ((dx - 11'd54) & 3'd7)}; frow_w = dy - 10'd14;
                        txt_en_w = 1'b1; txt_rgb_w = c_ok;
                        case (cpos[3:0]) 4'd0: ch_w="H"; 4'd1: ch_w="U"; 4'd2: ch_w="M"; 4'd3: ch_w="I"; 4'd4: ch_w="D"; 4'd5: ch_w="I"; 4'd6: ch_w="F"; 4'd7: ch_w="I"; 4'd8: ch_w="E"; 4'd9: ch_w="R"; default: ch_w=" "; endcase
                    end
                    // 状态: 中文 "加湿 XXX%" / "待机中"; 英文 "MIST 100%" / "IDLE"
                    else if (lang_zh && humid_on && (dy >= 10'd194) && (dy < 10'd210) && (dx >= 11'd50) && (dx < 11'd82)) begin
                        fcol_w = (dx - 11'd50) & 4'd15; zh_row_w = dy - 10'd194;
                        txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_ok;
                        zh_w = ((dx - 11'd50) >= 11'd16) ? ZH_SHI3 : ZH_JIA;
                    end else if (lang_zh && humid_on && (dy >= 10'd192) && (dy < 10'd212) && (dx >= 11'd88) && (dx < 11'd136)) begin
                        dm12 = divmod12(dx - 11'd88); cpos = {2'd0, dm12[7:4]}; fcol_w = dm12[3:0]; frow_w = dy - 10'd192;
                        txt_lg_w = 1'b1; txt_en_w = 1'b1; txt_rgb_w = c_ok;
                        case (cpos[1:0]) 2'd0: ch_w=(hum_d2!=0)?dig(hum_d2):" "; 2'd1: ch_w=dig(hum_d1); 2'd2: ch_w=dig(hum_d0); default: ch_w="%"; endcase
                    end else if (lang_zh && !humid_on && (dy >= 10'd194) && (dy < 10'd210) && (dx >= 11'd70) && (dx < 11'd118)) begin
                        cpos = (dx - 11'd70) >> 4; fcol_w = (dx - 11'd70) & 4'd15; zh_row_w = dy - 10'd194;
                        txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_dim_txt;
                        case (cpos[1:0]) 2'd0: zh_w=ZH_DENG3; 2'd1: zh_w=ZH_JI4; 2'd2: zh_w=ZH_ZHONG; default: zh_w=ZH_NONE; endcase
                    end else if (!lang_zh && (dy >= 10'd192) && (dy < 10'd212) && (dx >= 11'd46) && (dx < 11'd142)) begin
                        dm12 = divmod12(dx - 11'd46); cpos = {2'd0, dm12[7:4]}; fcol_w = dm12[3:0]; frow_w = dy - 10'd192;
                        txt_lg_w = 1'b1; txt_en_w = 1'b1; txt_rgb_w = humid_on ? c_ok : c_dim_txt;
                        if (humid_on) begin
                            case (cpos[2:0]) 3'd0: ch_w="M"; 3'd1: ch_w="I"; 3'd2: ch_w="S"; 3'd3: ch_w="T"; 3'd4: ch_w=(hum_d2!=0)?dig(hum_d2):" "; 3'd5: ch_w=dig(hum_d1); 3'd6: ch_w=dig(hum_d0); 3'd7: ch_w="%"; endcase
                        end else begin
                            case (cpos[2:0]) 3'd2: ch_w="I"; 3'd3: ch_w="D"; 3'd4: ch_w="L"; 3'd5: ch_w="E"; default: ch_w=" "; endcase
                        end
                    end
                    // 原因行
                    else if (lang_zh && (dy >= 10'd224) && (dy < 10'd240) &&
                             (((humid_reason == 3'd1 || humid_reason == 3'd2 || humid_reason == 3'd3) && (dx >= 11'd46) && (dx < 11'd142)) ||
                              ((humid_reason == 3'd4) && (dx >= 11'd54) && (dx < 11'd134)) ||
                              ((humid_reason == 3'd0 || humid_reason >= 3'd5) && (dx >= 11'd70) && (dx < 11'd118)))) begin
                        if (humid_reason == 3'd4) begin
                            cpos = (dx - 11'd54) >> 4; fcol_w = (dx - 11'd54) & 4'd15;
                        end else if (humid_reason == 3'd0 || humid_reason >= 3'd5) begin
                            cpos = (dx - 11'd70) >> 4; fcol_w = (dx - 11'd70) & 4'd15;
                        end else begin
                            cpos = (dx - 11'd46) >> 4; fcol_w = (dx - 11'd46) & 4'd15;
                        end
                        zh_row_w = dy - 10'd224; txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_sub_txt;
                        case (humid_reason)
                            3'd1: case (cpos[2:0]) 3'd0: zh_w=ZH_SHOU2; 3'd1: zh_w=ZH_DONG; 3'd2: zh_w=ZH_QIANG; 3'd3: zh_w=ZH_ZHI7; 3'd4: zh_w=ZH_KAI; 3'd5: zh_w=ZH_QI; default: zh_w=ZH_NONE; endcase
                            3'd2: case (cpos[2:0]) 3'd0: zh_w=ZH_GAN2; 3'd1: zh_w=ZH_ZAO; 3'd2: zh_w=ZH_ZI; 3'd3: zh_w=ZH_DONG; 3'd4: zh_w=ZH_JIA; 3'd5: zh_w=ZH_SHI3; default: zh_w=ZH_NONE; endcase
                            3'd3: case (cpos[2:0]) 3'd0: zh_w=ZH_GAO2; 3'd1: zh_w=ZH_SHI3; 3'd2: zh_w=ZH_FANG; 3'd3: zh_w=ZH_WU3; 3'd4: zh_w=ZH_SUO; 3'd5: zh_w=ZH_DING; default: zh_w=ZH_NONE; endcase
                            3'd4: case (cpos[2:0]) 3'd0: zh_w=ZH_GONG; 3'd1: zh_w=ZH_NENG; 3'd2: zh_w=ZH_YI2; 3'd3: zh_w=ZH_JIN2; 3'd4: zh_w=ZH_YONG; default: zh_w=ZH_NONE; endcase
                            default: case (cpos[2:0]) 3'd0: zh_w=ZH_DENG3; 3'd1: zh_w=ZH_JI4; 3'd2: zh_w=ZH_ZHONG; default: zh_w=ZH_NONE; endcase
                        endcase
                    end else if (!lang_zh && (dy >= 10'd226) && (dy < 10'd238) && (dx >= 11'd26) && (dx < 11'd162)) begin
                        cpos = (dx - 11'd26) >> 3; fcol_w = {1'b0, ((dx - 11'd26) & 3'd7)}; frow_w = dy - 10'd226;
                        txt_en_w = 1'b1; txt_rgb_w = c_sub_txt;
                        case (humid_reason)
                            3'd1: case (cpos[3:0]) 4'd2: ch_w="M"; 4'd3: ch_w="A"; 4'd4: ch_w="N"; 4'd5: ch_w="U"; 4'd6: ch_w="A"; 4'd7: ch_w="L"; 4'd8: ch_w=" "; 4'd9: ch_w="F"; 4'd10: ch_w="O"; 4'd11: ch_w="R"; 4'd12: ch_w="C"; 4'd13: ch_w="E"; default: ch_w=" "; endcase
                            3'd2: case (cpos[3:0]) 4'd2: ch_w="A"; 4'd3: ch_w="U"; 4'd4: ch_w="T"; 4'd5: ch_w="O"; 4'd6: ch_w=" "; 4'd7: ch_w="D"; 4'd8: ch_w="R"; 4'd9: ch_w="Y"; 4'd10: ch_w=" "; 4'd11: ch_w="A"; 4'd12: ch_w="I"; 4'd13: ch_w="R"; default: ch_w=" "; endcase
                            3'd3: case (cpos[3:0]) 4'd2: ch_w="A"; 4'd3: ch_w="U"; 4'd4: ch_w="T"; 4'd5: ch_w="O"; 4'd6: ch_w=" "; 4'd7: ch_w="W"; 4'd8: ch_w="E"; 4'd9: ch_w="T"; 4'd10: ch_w=" "; 4'd11: ch_w="L"; 4'd12: ch_w="C"; 4'd13: ch_w="K"; default: ch_w=" "; endcase
                            3'd4: case (cpos[3:0]) 4'd4: ch_w="D"; 4'd5: ch_w="I"; 4'd6: ch_w="S"; 4'd7: ch_w="A"; 4'd8: ch_w="B"; 4'd9: ch_w="L"; 4'd10: ch_w="E"; 4'd11: ch_w="D"; default: ch_w=" "; endcase
                            default: case (cpos[3:0]) 4'd5: ch_w="S"; 4'd6: ch_w="T"; 4'd7: ch_w="A"; 4'd8: ch_w="N"; 4'd9: ch_w="D"; 4'd10: ch_w="B"; 4'd11: ch_w="Y"; default: ch_w=" "; endcase
                        endcase
                    end
                end
            end
        end

        // --------------------------------------------------------------------
        // 4) 右中：蜂鸣声波监控卡 (x=664..1255, y=368..487)
        // --------------------------------------------------------------------
        else if ((x >= 11'd664) && (x < 11'd1256) && (y >= 10'd368) && (y < 10'd488)) begin
            if ((x <= 11'd665) || (x >= 11'd1254) || (y <= 10'd369) || (y >= 10'd486)) begin
                bg_w = buzz_active ? c_err : c_row_border;
            end else begin
                bg_w = buzz_active ? c_act_buz_bg : c_row_bg;
                // 标题 "声学警报与蜂鸣监视" / "ALARM AUDIO & BUZZER MONITOR"
                if (lang_zh && (y >= 10'd378) && (y < 10'd394) && (x >= 11'd682) && (x < 11'd826)) begin
                    dx = x - 11'd682; fcol_w = dx[3:0]; zh_row_w = y - 10'd378;
                    txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_heading;
                    case (dx[7:4])
                        4'd0: zh_w=ZH_SHENG2; 4'd1: zh_w=ZH_XUE; 4'd2: zh_w=ZH_JING3; 4'd3: zh_w=ZH_BAO;
                        4'd4: zh_w=ZH_YU2; 4'd5: zh_w=ZH_FENG2; 4'd6: zh_w=ZH_MING; 4'd7: zh_w=ZH_JIAN3;
                        4'd8: zh_w=ZH_SHI7; default: zh_w=ZH_NONE;
                    endcase
                end else if (!lang_zh && (y >= 10'd380) && (y < 10'd392) && (x >= 11'd682) && (x < 11'd906)) begin
                    dx = x - 11'd682; cpos = dx[7:3]; fcol_w = {1'b0, dx[2:0]}; frow_w = y - 10'd380;
                    txt_en_w = 1'b1; txt_rgb_w = c_heading;
                    case (cpos[4:0])
                        5'd0: ch_w="A"; 5'd1: ch_w="L"; 5'd2: ch_w="A"; 5'd3: ch_w="R"; 5'd4: ch_w="M";
                        5'd5: ch_w=" "; 5'd6: ch_w="A"; 5'd7: ch_w="U"; 5'd8: ch_w="D"; 5'd9: ch_w="I";
                        5'd10: ch_w="O"; 5'd11: ch_w=" "; 5'd12: ch_w="+"; 5'd13: ch_w=" "; 5'd14: ch_w="B";
                        5'd15: ch_w="U"; 5'd16: ch_w="Z"; 5'd17: ch_w="Z"; 5'd18: ch_w="E"; 5'd19: ch_w="R";
                        5'd20: ch_w=" "; 5'd21: ch_w="M"; 5'd22: ch_w="O"; 5'd23: ch_w="N"; 5'd24: ch_w="I";
                        5'd25: ch_w="T"; 5'd26: ch_w="O"; 5'd27: ch_w="R"; default: ch_w=" ";
                    endcase
                end
                // 状态主行: 中文 (y=412..427) / 英文 12x20 AA (y=410..429)
                else if (lang_zh && (y >= 10'd412) && (y < 10'd428) && (x >= 11'd682) && (x < 11'd794)) begin
                    txt_rgb_w = global_mute ? c_warn : (!buzz_en) ? c_dim_txt : buzz_active ? c_err : c_ok;
                    if ((global_mute || !buzz_en) && (x >= 11'd730) && (x < 11'd786) && (y >= 10'd414) && (y < 10'd426)) begin
                        dx = x - 11'd730; fcol_w = {1'b0, dx[2:0]}; frow_w = y - 10'd414;
                        txt_en_w = 1'b1;
                        case (dx[5:3])
                            3'd0: ch_w=" "; 3'd1: ch_w="("; 3'd2: ch_w="S"; 3'd3: ch_w="W";
                            3'd4: ch_w="1"; 3'd5: ch_w=global_mute ? "1" : "0"; 3'd6: ch_w=")"; default: ch_w=" ";
                        endcase
                    end else if (x < 11'd778) begin
                        dx = x - 11'd682; fcol_w = dx[3:0]; zh_row_w = y - 10'd412;
                        txt_en_w = 1'b1; txt_zh_w = 1'b1;
                        if (global_mute) begin
                            case (dx[6:4]) 3'd0: zh_w=ZH_YI2; 3'd1: zh_w=ZH_JING; 3'd2: zh_w=ZH_YIN; default: zh_w=ZH_NONE; endcase
                        end else if (!buzz_en) begin
                            case (dx[6:4]) 3'd0: zh_w=ZH_YI2; 3'd1: zh_w=ZH_JIN2; 3'd2: zh_w=ZH_YONG; default: zh_w=ZH_NONE; endcase
                        end else if (buzz_active) begin
                            case (dx[6:4]) 3'd0: zh_w=ZH_JING3; 3'd1: zh_w=ZH_BAO; 3'd2: zh_w=ZH_FA; 3'd3: zh_w=ZH_SHENG2; 3'd4: zh_w=ZH_ZHONG; 3'd5: zh_w=ZH_TAN; default: zh_w=ZH_NONE; endcase
                        end else begin
                            case (dx[6:4]) 3'd0: zh_w=ZH_BU3; 3'd1: zh_w=ZH_FANG; 3'd2: zh_w=ZH_DENG3; 3'd3: zh_w=ZH_JI4; 3'd4: zh_w=ZH_ZHONG; default: zh_w=ZH_NONE; endcase
                        end
                    end
                end else if (!lang_zh && (y >= 10'd410) && (y < 10'd430) && (x >= 11'd682) && (x < 11'd862)) begin
                    dx = x - 11'd682; dm12 = divmod12(dx[7:0]); cpos = {2'd0, dm12[7:4]}; fcol_w = dm12[3:0]; frow_w = y - 10'd410;
                    txt_lg_w  = 1'b1;
                    txt_en_w  = 1'b1;
                    txt_rgb_w = global_mute ? c_warn : (!buzz_en) ? c_dim_txt : buzz_active ? c_err : c_ok;
                    if (global_mute) begin // "SILENCED (SW11)"
                        case (cpos[4:0]) 5'd0: ch_w="S"; 5'd1: ch_w="I"; 5'd2: ch_w="L"; 5'd3: ch_w="E"; 5'd4: ch_w="N"; 5'd5: ch_w="C"; 5'd6: ch_w="E"; 5'd7: ch_w="D"; 5'd8: ch_w=" "; 5'd9: ch_w="("; 5'd10: ch_w="S"; 5'd11: ch_w="W"; 5'd12: ch_w="1"; 5'd13: ch_w="1"; 5'd14: ch_w=")"; default: ch_w=" "; endcase
                    end else if (!buzz_en) begin // "DISABLED (SW10)"
                        case (cpos[4:0]) 5'd0: ch_w="D"; 5'd1: ch_w="I"; 5'd2: ch_w="S"; 5'd3: ch_w="A"; 5'd4: ch_w="B"; 5'd5: ch_w="L"; 5'd6: ch_w="E"; 5'd7: ch_w="D"; 5'd8: ch_w=" "; 5'd9: ch_w="("; 5'd10: ch_w="S"; 5'd11: ch_w="W"; 5'd12: ch_w="1"; 5'd13: ch_w="0"; 5'd14: ch_w=")"; default: ch_w=" "; endcase
                    end else if (buzz_active) begin // "ALARM RINGING!"
                        case (cpos[4:0]) 5'd0: ch_w="A"; 5'd1: ch_w="L"; 5'd2: ch_w="A"; 5'd3: ch_w="R"; 5'd4: ch_w="M"; 5'd5: ch_w=" "; 5'd6: ch_w="R"; 5'd7: ch_w="I"; 5'd8: ch_w="N"; 5'd9: ch_w="G"; 5'd10: ch_w="I"; 5'd11: ch_w="N"; 5'd12: ch_w="G"; 5'd13: ch_w="!"; default: ch_w=" "; endcase
                    end else begin // "ARMED STANDBY"
                        case (cpos[4:0]) 5'd0: ch_w="A"; 5'd1: ch_w="R"; 5'd2: ch_w="M"; 5'd3: ch_w="E"; 5'd4: ch_w="D"; 5'd5: ch_w=" "; 5'd6: ch_w="S"; 5'd7: ch_w="T"; 5'd8: ch_w="A"; 5'd9: ch_w="N"; 5'd10: ch_w="D"; 5'd11: ch_w="B"; 5'd12: ch_w="Y"; default: ch_w=" "; endcase
                    end
                end
                // 副标题说明: 中文 (y=448..463) / 英文 (y=450..461)
                else if (lang_zh && (y >= 10'd448) && (y < 10'd464) && (x >= 11'd682) && (x < 11'd890)) begin
                    dx = x - 11'd682; fcol_w = dx[3:0]; zh_row_w = y - 10'd448;
                    txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_sub_txt;
                    if (any_fault) begin // "存在传感器离线，请检查连接"
                        case (dx[7:4])
                            4'd0: zh_w=ZH_CUN; 4'd1: zh_w=ZH_ZAI2; 4'd2: zh_w=ZH_CHUAN; 4'd3: zh_w=ZH_GAN;
                            4'd4: zh_w=ZH_QI2; 4'd5: zh_w=ZH_LI; 4'd6: zh_w=ZH_XIAN; 4'd7: zh_w=ZH_DOU_H;
                            4'd8: zh_w=ZH_QING2; 4'd9: zh_w=ZH_JIAN5; 4'd10: zh_w=ZH_CHA; 4'd11: zh_w=ZH_LIAN2;
                            4'd12: zh_w=ZH_JIE5; default: zh_w=ZH_NONE;
                        endcase
                    end else if (any_alarm) begin // "参数越限：自动联控已激活"
                        case (dx[7:4])
                            4'd0: zh_w=ZH_CAN; 4'd1: zh_w=ZH_SHU; 4'd2: zh_w=ZH_YUE; 4'd3: zh_w=ZH_XIAN2;
                            4'd4: zh_w=ZH_MAO_H; 4'd5: zh_w=ZH_ZI; 4'd6: zh_w=ZH_DONG; 4'd7: zh_w=ZH_LIAN;
                            4'd8: zh_w=ZH_KONG; 4'd9: zh_w=ZH_YI2; 4'd10: zh_w=ZH_JI5; 4'd11: zh_w=ZH_HUO;
                            default: zh_w=ZH_NONE;
                        endcase
                    end else begin // "全部传感器处于安全区间"
                        case (dx[7:4])
                            4'd0: zh_w=ZH_QUAN; 4'd1: zh_w=ZH_BU4; 4'd2: zh_w=ZH_CHUAN; 4'd3: zh_w=ZH_GAN;
                            4'd4: zh_w=ZH_QI2; 4'd5: zh_w=ZH_CHU2; 4'd6: zh_w=ZH_YU4; 4'd7: zh_w=ZH_AN;
                            4'd8: zh_w=ZH_QUAN; 4'd9: zh_w=ZH_QU2; 4'd10: zh_w=ZH_JIAN6; default: zh_w=ZH_NONE;
                        endcase
                    end
                end else if (!lang_zh && (y >= 10'd450) && (y < 10'd462) && (x >= 11'd682) && (x < 11'd994)) begin
                    dx = x - 11'd682; cpos = dx[8:3]; fcol_w = {1'b0, dx[2:0]}; frow_w = y - 10'd450;
                    txt_en_w = 1'b1; txt_rgb_w = c_sub_txt;
                    if (any_alarm) begin // "OUT OF RANGE: AUTO ACTUATORS ENGAGED"
                        case (cpos)
                            6'd0: ch_w="O"; 6'd1: ch_w="U"; 6'd2: ch_w="T"; 6'd3: ch_w=" "; 6'd4: ch_w="O";
                            6'd5: ch_w="F"; 6'd6: ch_w=" "; 6'd7: ch_w="R"; 6'd8: ch_w="A"; 6'd9: ch_w="N";
                            6'd10: ch_w="G"; 6'd11: ch_w="E"; 6'd12: ch_w=":"; 6'd13: ch_w=" "; 6'd14: ch_w="A";
                            6'd15: ch_w="U"; 6'd16: ch_w="T"; 6'd17: ch_w="O"; 6'd18: ch_w=" "; 6'd19: ch_w="R";
                            6'd20: ch_w="E"; 6'd21: ch_w="A"; 6'd22: ch_w="C"; 6'd23: ch_w="T"; 6'd24: ch_w=" ";
                            6'd25: ch_w="A"; 6'd26: ch_w="C"; 6'd27: ch_w="T"; 6'd28: ch_w="I"; 6'd29: ch_w="V";
                            6'd30: ch_w="E"; default: ch_w=" ";
                        endcase
                    end else begin // "ALL SENSORS WITHIN SAFETY INTERVALS"
                        case (cpos)
                            6'd0: ch_w="A"; 6'd1: ch_w="L"; 6'd2: ch_w="L"; 6'd3: ch_w=" "; 6'd4: ch_w="S";
                            6'd5: ch_w="E"; 6'd6: ch_w="N"; 6'd7: ch_w="S"; 6'd8: ch_w="O"; 6'd9: ch_w="R";
                            6'd10: ch_w="S"; 6'd11: ch_w=" "; 6'd12: ch_w="I"; 6'd13: ch_w="N"; 6'd14: ch_w=" ";
                            6'd15: ch_w="S"; 6'd16: ch_w="A"; 6'd17: ch_w="F"; 6'd18: ch_w="E"; 6'd19: ch_w="T";
                            6'd20: ch_w="Y"; 6'd21: ch_w=" "; 6'd22: ch_w="R"; 6'd23: ch_w="A"; 6'd24: ch_w="N";
                            6'd25: ch_w="G"; 6'd26: ch_w="E"; default: ch_w=" ";
                        endcase
                    end
                end
                // 12 柱动态音频条 (x=1044..1235, 步进 16px, 柱宽 10px, 底边 y=472)
                else if ((x >= 11'd1044) && (x < 11'd1236) && (y >= 10'd410) && (y < 10'd473)) begin
                    dx    = x - 11'd1044;
                    bar_i = dx[7:4];
                    if ((bar_i < 4'd12) && (dx[3:0] < 4'd10)) begin
                        bar_h = buzz_active ? eq_height(bar_i, frame_cnt) : 6'd6;
                        if (y >= (10'd473 - {4'd0, bar_h}))
                            bg_w = buzz_active ? ((bar_h > 6'd38) ? c_err : c_warn) : c_bar_off;
                    end
                end
            end
        end

        // --------------------------------------------------------------------
        // 5) 右下：三路安全区间速览卡 (x=664..1255, y=502..695)
        // --------------------------------------------------------------------
        else if ((x >= 11'd664) && (x < 11'd1256) && (y >= 10'd502) && (y < 10'd696)) begin
            if ((x == 11'd664) || (x == 11'd1255) || (y == 10'd502) || (y == 10'd695)) begin
                bg_w = c_row_border;
            end else begin
                bg_w = c_row_bg;
                // 标题 "当前安全区间总览" / "ACTIVE SAFETY INTERVALS SUMMARY"
                if (lang_zh && (y >= 10'd512) && (y < 10'd528) && (x >= 11'd682) && (x < 11'd810)) begin
                    dx = x - 11'd682; fcol_w = dx[3:0]; zh_row_w = y - 10'd512;
                    txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_heading;
                    case (dx[6:4])
                        3'd0: zh_w=ZH_DANG; 3'd1: zh_w=ZH_QIAN2; 3'd2: zh_w=ZH_AN; 3'd3: zh_w=ZH_QUAN;
                        3'd4: zh_w=ZH_QU2;  3'd5: zh_w=ZH_JIAN6; 3'd6: zh_w=ZH_ZONG; 3'd7: zh_w=ZH_LAN;
                    endcase
                end else if (!lang_zh && (y >= 10'd514) && (y < 10'd526) && (x >= 11'd682) && (x < 11'd930)) begin
                    dx = x - 11'd682; cpos = dx[7:3]; fcol_w = {1'b0, dx[2:0]}; frow_w = y - 10'd514;
                    txt_en_w = 1'b1; txt_rgb_w = c_heading;
                    case (cpos[4:0])
                        5'd0: ch_w="A"; 5'd1: ch_w="C"; 5'd2: ch_w="T"; 5'd3: ch_w="I"; 5'd4: ch_w="V";
                        5'd5: ch_w="E"; 5'd6: ch_w=" "; 5'd7: ch_w="S"; 5'd8: ch_w="A"; 5'd9: ch_w="F";
                        5'd10: ch_w="E"; 5'd11: ch_w="T"; 5'd12: ch_w="Y"; 5'd13: ch_w=" "; 5'd14: ch_w="I";
                        5'd15: ch_w="N"; 5'd16: ch_w="T"; 5'd17: ch_w="E"; 5'd18: ch_w="R"; 5'd19: ch_w="V";
                        5'd20: ch_w="A"; 5'd21: ch_w="L"; 5'd22: ch_w="S"; 5'd23: ch_w=" "; 5'd24: ch_w="S";
                        5'd25: ch_w="U"; 5'd26: ch_w="M"; 5'd27: ch_w="M"; 5'd28: ch_w="A"; 5'd29: ch_w="R";
                        5'd30: ch_w="Y"; default: ch_w=" ";
                    endcase
                end
                // 3 行区间速览 (ry = 552, 598, 644, 高 20px)
                else if (((y >= 10'd550) && (y < 10'd570)) ||
                         ((y >= 10'd596) && (y < 10'd616)) ||
                         ((y >= 10'd642) && (y < 10'd662))) begin
                    if (y < 10'd570) begin
                        sum_i = 2'd0; ry = 10'd552; s_lo = bt_lo; s_hi = bt_hi; s_cu = bt_cu; s_bad = t_bad; s_fault = t_fault; v_col = c_ch_temp;
                    end else if (y < 10'd616) begin
                        sum_i = 2'd1; ry = 10'd598; s_lo = bh_lo; s_hi = bh_hi; s_cu = bh_cu; s_bad = h_bad; s_fault = h_fault; v_col = c_ch_humi;
                    end else begin
                        sum_i = 2'd2; ry = 10'd644; s_lo = bl_lo; s_hi = bl_hi; s_cu = bl_cu; s_bad = l_bad; s_fault = l_fault; v_col = c_ch_lux;
                    end

                    // 中文通道名 (16x16, x=682..713, y=ry..ry+15)
                    if (lang_zh && (y >= ry) && (y < ry + 10'd16) && (x >= 11'd682) && (x < 11'd714)) begin
                        dx = x - 11'd682; fcol_w = dx[3:0]; zh_row_w = y - ry;
                        txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = v_col;
                        if (sum_i == 2'd0)      zh_w = dx[4] ? ZH_DU   : ZH_WEN2;
                        else if (sum_i == 2'd1) zh_w = dx[4] ? ZH_DU   : ZH_SHI3;
                        else                    zh_w = dx[4] ? ZH_ZHAO : ZH_GUANG;
                    end
                    // 文字区 (8x12 AA, 英文 x=682..977, 中文数值段 x=730..977, y=ry+2..ry+13)
                    else if ((y >= ry + 10'd2) && (y < ry + 10'd14) && (x >= (lang_zh ? 11'd730 : 11'd682)) && (x < 11'd978)) begin
                        dx       = x - 11'd682;
                        cpos     = dx[8:3];
                        fcol_w   = {1'b0, dx[2:0]};
                        frow_w   = y - (ry + 10'd2);
                        txt_en_w = 1'b1;
                        if (cpos < 6'd5)       txt_rgb_w = v_col;
                        else if (cpos < 6'd14) txt_rgb_w = s_bad ? c_hi : c_val_txt;
                        else                   txt_rgb_w = c_sub_txt;

                        if (sum_i == 2'd0) begin // "TEMP  +25.3C  [18.0~30.0C]"
                            case (cpos)
                                6'd0: ch_w="T"; 6'd1: ch_w="E"; 6'd2: ch_w="M"; 6'd3: ch_w="P";
                                6'd6: ch_w=s_fault?"-":(t_neg?"-":"+");
                                6'd7: ch_w=s_fault?"-":dig(t_d2);
                                6'd8: ch_w=s_fault?"-":dig(t_d1);
                                6'd9: ch_w=".";
                                6'd10: ch_w=s_fault?"-":dig(t_d0);
                                6'd11: ch_w="C";
                                6'd14: ch_w="["; 6'd15: ch_w=tmin_neg?"-":" ";
                                6'd16: ch_w=dig(tmin_d2); 6'd17: ch_w=dig(tmin_d1); 6'd18: ch_w="."; 6'd19: ch_w=dig(tmin_d0);
                                6'd20: ch_w="~"; 6'd21: ch_w=dig(tmax_d2); 6'd22: ch_w=dig(tmax_d1); 6'd23: ch_w="."; 6'd24: ch_w=dig(tmax_d0);
                                6'd25: ch_w="C"; 6'd26: ch_w="]"; default: ch_w=" ";
                            endcase
                        end else if (sum_i == 2'd1) begin // "HUMI   55.0%  [35.0~75.0%]"
                            case (cpos)
                                6'd0: ch_w="H"; 6'd1: ch_w="U"; 6'd2: ch_w="M"; 6'd3: ch_w="I";
                                6'd6: ch_w=s_fault?"-":((h_d3!=0)?dig(h_d3):" ");
                                6'd7: ch_w=s_fault?"-":dig(h_d2);
                                6'd8: ch_w=s_fault?"-":dig(h_d1);
                                6'd9: ch_w=".";
                                6'd10: ch_w=s_fault?"-":dig(h_d0);
                                6'd11: ch_w="%";
                                6'd14: ch_w="[";
                                6'd15: ch_w=dig(hmin_d2); 6'd16: ch_w=dig(hmin_d1); 6'd17: ch_w="."; 6'd18: ch_w=dig(hmin_d0);
                                6'd19: ch_w="~"; 6'd20: ch_w=dig(hmax_d2); 6'd21: ch_w=dig(hmax_d1); 6'd22: ch_w="."; 6'd23: ch_w=dig(hmax_d0);
                                6'd24: ch_w="%"; 6'd25: ch_w="]"; default: ch_w=" ";
                            endcase
                        end else begin // "LUX   0320lx  [080~650lx]"
                            case (cpos)
                                6'd0: ch_w="L"; 6'd1: ch_w="U"; 6'd2: ch_w="X";
                                6'd6: ch_w=s_fault?"-":dig(l_d3);
                                6'd7: ch_w=s_fault?"-":dig(l_d2);
                                6'd8: ch_w=s_fault?"-":dig(l_d1);
                                6'd9: ch_w=s_fault?"-":dig(l_d0);
                                6'd10: ch_w="l"; 6'd11: ch_w="x";
                                6'd14: ch_w="[";
                                6'd15: ch_w=dig(lmin_d2); 6'd16: ch_w=dig(lmin_d1); 6'd17: ch_w=dig(lmin_d0);
                                6'd18: ch_w="~"; 6'd19: ch_w=dig(lmax_d2); 6'd20: ch_w=dig(lmax_d1); 6'd21: ch_w=dig(lmax_d0);
                                6'd22: ch_w="l"; 6'd23: ch_w="x"; 6'd24: ch_w="]"; default: ch_w=" ";
                            endcase
                        end
                    end
                    // 246px 范围进度条 (x=988..1233)
                    else if ((x >= 11'd988) && (x < 11'd1234)) begin
                        gx_off = x - 11'd988;
                        if ((y >= ry + 10'd3) && (y < ry + 10'd13)) begin
                            bg_w = c_sum_track;
                            if ((gx_off >= s_lo) && (gx_off <= s_hi))
                                bg_w = c_ok;
                        end
                        if ((y >= ry) && (y < ry + 10'd16)) begin
                            if ((gx_off == s_lo) || (gx_off == (s_lo + 8'd1)))
                                bg_w = c_lo;
                            if ((gx_off == s_hi) || (gx_off == (s_hi + 8'd1)))
                                bg_w = c_err;
                        end
                        if (!s_fault && (y >= ry - 10'd1) && (y < ry + 10'd17)) begin
                            if ((gx_off + 8'd2 >= s_cu) && (gx_off <= s_cu + 8'd2))
                                bg_w = s_bad ? c_err : c_val_txt;
                        end
                    end
                end
            end
        end
    end

    // ========================================================================
    // Stage 1 -> Stage 2 (共享 2-bit AA + 中文字库同步读) -> Stage 3 (合成输出)
    // ========================================================================
    reg [11:0] bg_s1, bg_s2;
    reg        txt_en_s1, txt_en_s2;
    reg        txt_lg_s1, txt_lg_s2;
    reg        txt_zh_s1, txt_zh_s2;
    reg [7:0]  ch_s1;
    reg [8:0]  zh_s1;
    reg [4:0]  frow_s1;
    reg [3:0]  zh_row_s1_r;
    reg [3:0]  fcol_s1, fcol_s2;
    reg [11:0] txt_rgb_s1, txt_rgb_s2;

    assign font_ch_s1  = ch_s1;
    assign font_row_s1 = frow_s1;
    assign zh_id_s1    = zh_s1;
    assign zh_row_s1   = zh_row_s1_r;

    wire [1:0] aa_sm_s2 = font_sm_s2 >> {~fcol_s2[2:0], 1'b0};
    wire [3:0] lg_sh_s2 = (fcol_s2 < 4'd12) ? (4'd11 - fcol_s2) : 4'd0;
    wire [1:0] aa_lg_s2 = font_lg_s2 >> {lg_sh_s2, 1'b0};
    wire [1:0] aa_zh_s2 = font_zh_s2[4'd15 - fcol_s2] ? 2'd3 : 2'd0;
    wire [1:0] aa_s2    = txt_en_s2 ? (txt_zh_s2 ? aa_zh_s2 : (txt_lg_s2 ? aa_lg_s2 : aa_sm_s2)) : 2'd0;

    always @(posedge pix_clk) begin
        if (pix_rst) begin
            bg_s1 <= 12'h000; txt_en_s1 <= 1'b0; txt_lg_s1 <= 1'b0; txt_zh_s1 <= 1'b0;
            ch_s1 <= 8'h20; zh_s1 <= 9'd0;
            frow_s1 <= 5'd0; zh_row_s1_r <= 4'd0; fcol_s1 <= 4'd0; txt_rgb_s1 <= 12'h000;
            bg_s2 <= 12'h000; txt_en_s2 <= 1'b0; txt_lg_s2 <= 1'b0; txt_zh_s2 <= 1'b0;
            fcol_s2 <= 4'd0; txt_rgb_s2 <= 12'h000;
            config_rgb <= 12'h000;
        end else begin
            bg_s1 <= bg_w; txt_en_s1 <= txt_en_w; txt_lg_s1 <= txt_lg_w; txt_zh_s1 <= txt_zh_w;
            ch_s1 <= ch_w; zh_s1 <= zh_w;
            frow_s1 <= frow_w; zh_row_s1_r <= zh_row_w; fcol_s1 <= fcol_w; txt_rgb_s1 <= txt_rgb_w;
            bg_s2 <= bg_s1; txt_en_s2 <= txt_en_s1; txt_lg_s2 <= txt_lg_s1; txt_zh_s2 <= txt_zh_s1;
            fcol_s2 <= fcol_s1; txt_rgb_s2 <= txt_rgb_s1;
            config_rgb <= blend_aa(bg_s2, txt_rgb_s2, aa_s2);
        end
    end

endmodule

`default_nettype wire
