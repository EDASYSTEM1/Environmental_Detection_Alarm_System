// ============================================================================
//  modules/m_disp_vga/rtl/render/vga_render_home_chassis.v
//  界面 1 (01 HOME) 一体式生态监视箱金属壳体、侧壁仪表与底部三联 VFD/LCD 底座
//
//  架构（严格 3 级像素流水线，对齐 vga_disp 第 4 级寄存输出）：
//    1) 顶部箱盖 (y=52..103)：铭牌+气候状态灯 / 中央 12 颗顶棚 LED 阵 / 右侧执行器槽
//    2) 左侧箱壁 (x=0..75)：玻璃水银温度柱+[T_MIN,T_MAX]刻度针 + 旋转散热风扇与风道百叶
//    3) 右侧箱壁 (x=1204..1279)：玻璃湿度柱+[H_MIN,H_MAX] + 透明蓝水冒泡储液箱与双铜喷嘴
//    4) 玻璃展窗双层边框与斜角反光
//    5) 底部金属控制底座 (标准 98px: y=622..719 含迷你示波窗; 极简 48px: y=672..719)
// ============================================================================
`default_nettype none

module vga_render_home_chassis (
    input  wire        pix_clk,
    input  wire        pix_rst,
    input  wire [10:0] x,
    input  wire [9:0]  y,
    input  wire        frame_start,
    input  wire [5:0]  frame_cnt,
    input  wire        home_box_id,
    input  wire        home_hud_compact,
    input  wire        tf_active,
    input  wire        tf_loading,
    input  wire        theme_light,
    input  wire        lang_zh,
    input  wire [2:0]  fault_detail,     // {lux_fault, humi_fault, temp_fault}
    input  wire        any_alarm,
    input  wire [5:0]  alarm_detail,
    input  wire        led_on,
    input  wire [6:0]  led_pct,
    input  wire        fan_on,
    input  wire [11:0] fan_rpm,
    input  wire        humid_on,
    input  wire [6:0]  humid_lvl,
    // 来自 vga_history_buf（Stage 0 读地址 -> Stage 1 同步到达）
    output wire [7:0]  home_scope_rd_idx,
    input  wire [7:0]  t_cur_q,
    input  wire [7:0]  h_cur_q,
    input  wire [7:0]  l_cur_q,
    input  wire [7:0]  q_t_live, q_h_live, q_l_live,
    input  wire [7:0]  q_t_min,  q_t_max,
    input  wire [7:0]  q_h_min,  q_h_max,
    input  wire [7:0]  q_l_min,  q_l_max,
    // 消隐期预计算 BCD 数字
    input  wire        t_neg,
    input  wire [3:0]  t_d2, t_d1, t_d0,
    input  wire [3:0]  h_d3, h_d2, h_d1, h_d0,
    input  wire [3:0]  l_d3, l_d2, l_d1, l_d0,
    input  wire        tmax_neg, tmin_neg,
    input  wire [3:0]  tmax_d2, tmax_d1, tmax_d0,
    input  wire [3:0]  tmin_d2, tmin_d1, tmin_d0,
    input  wire [3:0]  hmax_d2, hmax_d1, hmax_d0,
    input  wire [3:0]  hmin_d2, hmin_d1, hmin_d0,
    input  wire [3:0]  lmax_d2, lmax_d1, lmax_d0,
    input  wire [3:0]  lmin_d2, lmin_d1, lmin_d0,
    input  wire [3:0]  led_d2, led_d1, led_d0,
    input  wire [3:0]  fan_d3, fan_d2,
    input  wire [3:0]  hum_d2, hum_d1, hum_d0,
    // 调色板
    input  wire [11:0] c_hood_0, c_hood_1, c_hood_2, c_hood_edge, c_hood_seal,
    input  wire [11:0] c_side_0, c_side_1, c_side_2,
    input  wire [11:0] c_base_0, c_base_1, c_base_2, c_base_edge,
    input  wire [11:0] c_recess, c_recess_bdr, c_rivet, c_led_bay, c_led_off,
    input  wire [11:0] c_tube_bg, c_tube_bdr, c_tick, c_vent_bg, c_vent_off, c_tank_bg,
    input  wire [11:0] c_panel_bg, c_panel_bad, c_panel_bdr,
    input  wire [11:0] c_mini_scope_bg, c_mini_scope_bdr, c_track_bg,
    input  wire [11:0] c_val_txt, c_sub_txt, c_dim_txt,
    input  wire [11:0] c_ok, c_hi, c_lo, c_warn, c_err,
    input  wire [11:0] c_ch_temp, c_ch_humi, c_ch_lux,
    input  wire [11:0] c_fan_frame, c_fan_bore, c_fan_blade, c_fan_idle,
    // 共享 2-bit AA 字库 + 16x16 中文字库接口
    output wire [7:0]  font_ch_s1,
    output wire [4:0]  font_row_s1,
    output wire [8:0]  zh_id_s1,
    output wire [3:0]  zh_row_s1,
    input  wire [15:0] font_sm_s2,
    input  wire [23:0] font_lg_s2,
    input  wire [15:0] font_zh_s2,
    // Stage 3 输出
    output reg         chassis_opaque_s3,
    output reg  [11:0] chassis_rgb_s3
);

    `include "../data/vga_zh_ids.vh"

    // ------------------------------------------------------------------------
    // 1. 帧首预计算寄存器（零像素级除法与乘法）
    // ------------------------------------------------------------------------
    reg [9:0] g_bot_r, tank_bot_r;
    reg [7:0] t_bar_h_r, h_bar_h_r;
    reg [9:0] y_tmax_r, y_tmin_r, y_hmax_r, y_hmin_r;
    reg [6:0] led_bar_w_r, fan_bar_w_r, hum_bar_w_r;
    reg [7:0] s0_t_r, s1_t_r, cur_t_r;
    reg [7:0] s0_h_r, s1_h_r, cur_h_r;
    reg [7:0] s0_l_r, s1_l_r, cur_l_r;
    reg [5:0] mhi_t_r, mlo_t_r, mhi_h_r, mlo_h_r, mhi_l_r, mlo_l_r;
    reg [1:0] fan_ph_r;

    // 缩放辅助：val(0..255) * 166 >> 8 (166 = 128 + 32 + 4 + 2)
    function [7:0] scale166;
        input [7:0] v;
        reg [15:0] acc;
        begin
            acc = ({1'b0, v, 7'd0}) + ({3'd0, v, 5'd0}) + ({6'd0, v, 2'd0}) + ({7'd0, v, 1'b0});
            scale166 = acc[15:8];
        end
    endfunction

    // 缩放辅助：val(0..255) * 216 >> 8 (216 = 128 + 64 + 16 + 8)
    function [7:0] scale216;
        input [7:0] v;
        reg [15:0] acc;
        begin
            acc = ({1'b0, v, 7'd0}) + ({2'd0, v, 6'd0}) + ({4'd0, v, 4'd0}) + ({5'd0, v, 3'd0});
            scale216 = acc[15:8];
        end
    endfunction

    // 缩放辅助：val(0..255) * 52 >> 8 -> 0..51 (52 = 32 + 16 + 4)
    function [5:0] scale52;
        input [7:0] v;
        reg [13:0] acc;
        begin
            acc = ({1'b0, v, 5'd0}) + ({2'd0, v, 4'd0}) + ({4'd0, v, 2'd0});
            scale52 = (acc[13:8] > 6'd51) ? 6'd51 : acc[13:8];
        end
    endfunction

    // 百分比 0..100 -> 0..86px: pct * 220 >> 8
    function [6:0] pct_to_86;
        input [6:0] p;
        reg [14:0] acc;
        begin
            acc = ({1'b0, p, 7'd0}) + ({2'd0, p, 6'd0}) + ({4'd0, p, 4'd0}) + ({5'd0, p, 3'd0}) + ({6'd0, p, 2'd0});
            pct_to_86 = (acc[14:8] > 7'd86) ? 7'd86 : acc[14:8];
        end
    endfunction

    wire [7:0] t_h_w    = scale166(q_t_live);
    wire [7:0] tmax_h_w = scale166(q_t_max);
    wire [7:0] tmin_h_w = scale166(q_t_min);
    wire [7:0] h_h_w    = scale166(q_h_live);
    wire [7:0] hmax_h_w = scale166(q_h_max);
    wire [7:0] hmin_h_w = scale166(q_h_min);
    wire [6:0] fan_pct_w = (fan_rpm >= 12'd3200) ? 7'd100 : fan_rpm[11:5]; // rpm/32 ≈ 0..100

    always @(posedge pix_clk) begin
        if (pix_rst) begin
            g_bot_r     <= 10'd622; tank_bot_r  <= 10'd598;
            t_bar_h_r   <= 8'd90;   h_bar_h_r   <= 8'd91;
            y_tmax_r    <= 10'd196; y_tmin_r    <= 10'd227;
            y_hmax_r    <= 10'd174; y_hmin_r    <= 10'd240;
            led_bar_w_r <= 7'd0;    fan_bar_w_r <= 7'd0; hum_bar_w_r <= 7'd0;
            s0_t_r <= 8'd93;  s1_t_r <= 8'd133; cur_t_r <= 8'd117;
            s0_h_r <= 8'd76;  s1_h_r <= 8'd162; cur_h_r <= 8'd119;
            s0_l_r <= 8'd17;  s1_l_r <= 8'd140; cur_l_r <= 8'd69;
            mhi_t_r <= 6'd20; mlo_t_r <= 6'd30;
            mhi_h_r <= 6'd13; mlo_h_r <= 6'd34;
            mhi_l_r <= 6'd18; mlo_l_r <= 6'd48;
            fan_ph_r <= 2'd0;
        end else if (frame_start) begin
            g_bot_r     <= home_hud_compact ? 10'd672 : 10'd622;
            tank_bot_r  <= (home_hud_compact ? 10'd672 : 10'd622) - 10'd24;
            t_bar_h_r   <= t_h_w;
            h_bar_h_r   <= h_h_w;
            y_tmax_r    <= 10'd298 - {2'd0, tmax_h_w};
            y_tmin_r    <= 10'd298 - {2'd0, tmin_h_w};
            y_hmax_r    <= 10'd298 - {2'd0, hmax_h_w};
            y_hmin_r    <= 10'd298 - {2'd0, hmin_h_w};
            led_bar_w_r <= led_on   ? pct_to_86(led_pct)   : 7'd0;
            fan_bar_w_r <= fan_on   ? pct_to_86(fan_pct_w) : 7'd0;
            hum_bar_w_r <= humid_on ? pct_to_86(humid_lvl) : 7'd0;
            s0_t_r <= scale216(q_t_min); s1_t_r <= scale216(q_t_max); cur_t_r <= scale216(q_t_live);
            s0_h_r <= scale216(q_h_min); s1_h_r <= scale216(q_h_max); cur_h_r <= scale216(q_h_live);
            s0_l_r <= scale216(q_l_min); s1_l_r <= scale216(q_l_max); cur_l_r <= scale216(q_l_live);
            mhi_t_r <= 6'd54 - scale52(q_t_max); mlo_t_r <= 6'd54 - scale52(q_t_min);
            mhi_h_r <= 6'd54 - scale52(q_h_max); mlo_h_r <= 6'd54 - scale52(q_h_min);
            mhi_l_r <= 6'd54 - scale52(q_l_max); mlo_l_r <= 6'd54 - scale52(q_l_min);
            if (fan_on)
                fan_ph_r <= frame_cnt[2:1];
        end
    end

    // ------------------------------------------------------------------------
    // 2. Stage 0 迷你示波器读地址输出（喂给共享 vga_history_buf）
    //    3 个标准面板迷你示波窗: sx = 298..419, 692..813, 1086..1207 (inner +2..+119)
    // ------------------------------------------------------------------------
    wire in_ms0_x = (x >= 11'd300)  && (x < 11'd418);
    wire in_ms1_x = (x >= 11'd694)  && (x < 11'd812);
    wire in_ms2_x = (x >= 11'd1088) && (x < 11'd1206);
    wire [6:0] ms_px_w = in_ms0_x ? (x - 11'd300) :
                         in_ms1_x ? (x - 11'd694) :
                         in_ms2_x ? (x - 11'd1088) : 7'd0;
    assign home_scope_rd_idx = {ms_px_w, 1'b0}; // 0,2,4..234 覆盖 256 点历史

    // ------------------------------------------------------------------------
    // 3. 通用状态辅助信号
    // ------------------------------------------------------------------------
    wire t_fault   = fault_detail[0];
    wire h_fault   = fault_detail[1];
    wire l_fault   = fault_detail[2];
    wire all_fault = &fault_detail;
    wire any_fault = |fault_detail;

    wire t_high = !t_fault && alarm_detail[0];
    wire t_low  = !t_fault && alarm_detail[1];
    wire h_high = !h_fault && alarm_detail[2];
    wire h_low  = !h_fault && alarm_detail[3];
    wire l_high = !l_fault && alarm_detail[4];
    wire l_low  = !l_fault && alarm_detail[5];

    wire [11:0] mood_col = any_fault ? c_err  :
                           t_high    ? c_hi   :
                           h_low     ? c_warn :
                           (h_high || t_low) ? c_lo :
                           l_low     ? (theme_light ? 12'h73E : 12'hA8F) :
                           l_high    ? c_ch_lux : c_ok;

    wire [11:0] led_glow_col = led_on
                               ? (home_box_id ? (theme_light ? 12'hC2D : 12'hFAF)
                                              : (theme_light ? 12'hEB0 : 12'hFF8))
                               : (l_low ? (frame_cnt[4] ? 12'hF44 : 12'h711) : c_led_off);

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

    // 2-bit AA 零乘法器抗锯齿混合
    function [11:0] blend_aa;
        input [11:0] bg;
        input [11:0] fg;
        input [1:0]  aa;
        reg [5:0] rr, gg, bb;
        begin
            case (aa)
                2'd0: blend_aa = bg;
                2'd1: begin
                    rr = {1'b0, bg[11:8], 1'b0} + {2'd0, bg[11:8]} + {2'd0, fg[11:8]};
                    gg = {1'b0, bg[7:4],  1'b0} + {2'd0, bg[7:4]}  + {2'd0, fg[7:4]};
                    bb = {1'b0, bg[3:0],  1'b0} + {2'd0, bg[3:0]}  + {2'd0, fg[3:0]};
                    blend_aa = {rr[5:2], gg[5:2], bb[5:2]};
                end
                2'd2: begin
                    rr = {2'd0, bg[11:8]} + {1'b0, fg[11:8], 1'b0} + {2'd0, fg[11:8]};
                    gg = {2'd0, bg[7:4]}  + {1'b0, fg[7:4],  1'b0} + {2'd0, fg[7:4]};
                    bb = {2'd0, bg[3:0]}  + {1'b0, fg[3:0],  1'b0} + {2'd0, fg[3:0]};
                    blend_aa = {rr[5:2], gg[5:2], bb[5:2]};
                end
                default: blend_aa = fg;
            endcase
        end
    endfunction

    // ------------------------------------------------------------------------
    // 4. Stage 0 组合逻辑：壳体几何、文字、仪表、风扇、储液箱、三联底座
    // ------------------------------------------------------------------------
    reg        opaque_w;
    reg [11:0] bg_w;
    reg        txt_en_w;
    reg        txt_hd_w;
    reg        txt_zh_w;
    reg [7:0]  ch_w;
    reg [8:0]  zh_w;
    reg [4:0]  frow_w;
    reg [3:0]  zh_row_w;
    reg [3:0]  fcol_w;
    reg [11:0] txt_rgb_w;
    reg [7:0]  dm12;
    reg        in_mscope_w;
    reg [1:0]  mscope_ch_w;
    reg [5:0]  mscope_dy_w;
    reg [11:0] mscope_col_w;

    reg [10:0] dx;
    reg [9:0]  dy;
    reg [5:0]  cpos;
    reg [1:0]  act_i, pan_i;
    reg [10:0] ax, bx;
    reg [9:0]  by;
    reg [6:0]  bar_w;
    reg [11:0] col_a, p_col, tag_col;
    reg        p_bad, p_hi, p_lo, p_fault_ch;
    reg [7:0]  ps0, ps1, pcur;
    reg [5:0]  pmhi, pmlo;
    reg signed [8:0] fdx, fdy;
    reg [7:0]  fax, fay, fmax, fmin, r_oct;
    reg        hit_blade;
    reg [9:0]  tank_h, res_fill, res_top;
    reg [5:0]  led_mod;

    always @(*) begin
        opaque_w     = 1'b0;
        bg_w         = 12'h000;
        txt_en_w     = 1'b0;
        txt_hd_w     = 1'b0;
        txt_zh_w     = 1'b0;
        ch_w         = 8'h20;
        zh_w         = ZH_NONE;
        frow_w       = 5'd0;
        zh_row_w     = 4'd0;
        fcol_w       = 4'd0;
        dm12         = 8'd0;
        txt_rgb_w    = c_val_txt;
        in_mscope_w  = 1'b0;
        mscope_ch_w  = 2'd0;
        mscope_dy_w  = 6'd0;
        mscope_col_w = c_ch_temp;

        dx = 11'd0; dy = 10'd0; cpos = 6'd0;
        act_i = 2'd0; pan_i = 2'd0; ax = 11'd0; bx = 11'd0; by = 10'd0;
        bar_w = 7'd0; col_a = c_dim_txt; p_col = c_ch_temp; tag_col = c_ok;
        p_bad = 1'b0; p_hi = 1'b0; p_lo = 1'b0; p_fault_ch = 1'b0;
        ps0 = 8'd0; ps1 = 8'd0; pcur = 8'd0; pmhi = 6'd0; pmlo = 6'd0;
        fdx = 9'sd0; fdy = 9'sd0; fax = 8'd0; fay = 8'd0; fmax = 8'd0; fmin = 8'd0; r_oct = 8'd0; hit_blade = 1'b0;
        tank_h = tank_bot_r - 10'd332;
        res_fill = humid_on ? (tank_h - (tank_h >> 2)) : (tank_h - (tank_h >> 3));
        res_top  = tank_bot_r - res_fill;
        led_mod  = 6'd0;

        // ====================================================================
        // 1) 顶部金属箱盖 (y = 52..103)
        // ====================================================================
        if ((y >= 10'd52) && (y < 10'd104)) begin
            opaque_w = 1'b1;
            if (y < 10'd54)       bg_w = c_hood_edge;
            else if (y >= 10'd101) bg_w = c_hood_seal;
            else if (y < 10'd70)  bg_w = c_hood_0;
            else if (y < 10'd88)  bg_w = c_hood_1;
            else                  bg_w = c_hood_2;

            // 1a) 左侧蚀刻铭牌 (x = 18..361, y = 60..95)
            if ((x >= 11'd18) && (x < 11'd362) && (y >= 10'd60) && (y < 10'd96)) begin
                if ((x == 11'd18) || (x == 11'd361) || (y == 10'd60) || (y == 10'd95))
                    bg_w = c_recess_bdr;
                else begin
                    bg_w = c_recess;
                    // 四角铆钉
                    if (((x >= 11'd24 && x < 11'd27) || (x >= 11'd354 && x < 11'd357)) &&
                        ((y >= 10'd65 && y < 10'd68) || (y >= 10'd90 && y < 10'd93)))
                        bg_w = c_rivet;
                    // 状态方灯 (中文 y=82..89, 英文 y=81..88)
                    else if ((x >= 11'd34) && (x < 11'd42) && (y >= (lang_zh ? 10'd82 : 10'd81)) && (y < (lang_zh ? 10'd90 : 10'd89)))
                        bg_w = mood_col;
                    // 行 1：中文 "01号·微缩海岛生态箱" / "02号·赛博植物生态箱" (y=61..76)
                    else if (lang_zh && (y >= 10'd61) && (y < 10'd77) && (x >= 11'd34) && (x < 11'd194)) begin
                        txt_rgb_w = c_sub_txt;
                        if ((x < 11'd50) && (y >= 10'd63) && (y < 10'd75)) begin
                            dx = x - 11'd34; fcol_w = {1'b0, dx[2:0]}; frow_w = y - 10'd63;
                            txt_en_w = 1'b1;
                            ch_w = dx[3] ? (home_box_id ? "2" : "1") : "0";
                        end else if (x >= 11'd50) begin
                            dx = x - 11'd50; fcol_w = dx[3:0]; zh_row_w = y - 10'd61;
                            txt_en_w = 1'b1; txt_zh_w = 1'b1;
                            case (dx[7:4])
                                4'd0: zh_w = ZH_HAO;
                                4'd1: zh_w = ZH_DIAN;
                                4'd2: zh_w = home_box_id ? ZH_SAI   : ZH_WEI;
                                4'd3: zh_w = home_box_id ? ZH_BO3   : ZH_SUO2;
                                4'd4: zh_w = home_box_id ? ZH_ZHI2  : ZH_HAI;
                                4'd5: zh_w = home_box_id ? ZH_WU    : ZH_DAO2;
                                4'd6: zh_w = ZH_SHENG;
                                4'd7: zh_w = ZH_TAI;
                                4'd8: zh_w = ZH_XIANG;
                                default: zh_w = ZH_NONE;
                            endcase
                        end
                    end
                    // 行 1：英文 BOX-01 // ISLAND MICRO-BIOME TANK (8x12 AA, x=34..305, y=63..74)
                    else if (!lang_zh && (y >= 10'd63) && (y < 10'd75) && (x >= 11'd34) && (x < 11'd306)) begin
                        dx = x - 11'd34; cpos = dx[8:3]; fcol_w = {1'b0, dx[2:0]}; frow_w = y - 10'd63;
                        txt_en_w = 1'b1; txt_rgb_w = c_sub_txt;
                        if (!home_box_id) begin
                            case (cpos) // "BOX-01 // ISLAND MICRO-BIOME TANK"
                                6'd0: ch_w="B"; 6'd1: ch_w="O"; 6'd2: ch_w="X"; 6'd3: ch_w="-";
                                6'd4: ch_w="0"; 6'd5: ch_w="1"; 6'd6: ch_w=" "; 6'd7: ch_w="/";
                                6'd8: ch_w="/"; 6'd9: ch_w=" "; 6'd10: ch_w="I"; 6'd11: ch_w="S";
                                6'd12: ch_w="L"; 6'd13: ch_w="A"; 6'd14: ch_w="N"; 6'd15: ch_w="D";
                                6'd16: ch_w=" "; 6'd17: ch_w="M"; 6'd18: ch_w="I"; 6'd19: ch_w="C";
                                6'd20: ch_w="R"; 6'd21: ch_w="O"; 6'd22: ch_w="-"; 6'd23: ch_w="B";
                                6'd24: ch_w="I"; 6'd25: ch_w="O"; 6'd26: ch_w="M"; 6'd27: ch_w="E";
                                6'd28: ch_w=" "; 6'd29: ch_w="T"; 6'd30: ch_w="A"; 6'd31: ch_w="N";
                                6'd32: ch_w="K"; default: ch_w=" ";
                            endcase
                        end else begin
                            case (cpos) // "BOX-02 // CYBER BOTANICAL BIO-DOME"
                                6'd0: ch_w="B"; 6'd1: ch_w="O"; 6'd2: ch_w="X"; 6'd3: ch_w="-";
                                6'd4: ch_w="0"; 6'd5: ch_w="2"; 6'd6: ch_w=" "; 6'd7: ch_w="/";
                                6'd8: ch_w="/"; 6'd9: ch_w=" "; 6'd10: ch_w="C"; 6'd11: ch_w="Y";
                                6'd12: ch_w="B"; 6'd13: ch_w="E"; 6'd14: ch_w="R"; 6'd15: ch_w=" ";
                                6'd16: ch_w="B"; 6'd17: ch_w="O"; 6'd18: ch_w="T"; 6'd19: ch_w="A";
                                6'd20: ch_w="N"; 6'd21: ch_w="I"; 6'd22: ch_w="C"; 6'd23: ch_w="A";
                                6'd24: ch_w="L"; 6'd25: ch_w=" "; 6'd26: ch_w="B"; 6'd27: ch_w="I";
                                6'd28: ch_w="O"; 6'd29: ch_w="-"; 6'd30: ch_w="D"; 6'd31: ch_w="O";
                                6'd32: ch_w="M"; 6'd33: ch_w="E"; default: ch_w=" ";
                            endcase
                        end
                    end
                    // 行 2：中文气候状态 (16x16, x=48..207, y=78..93, 严格位于 x=300 来源微标左侧)
                    else if (lang_zh && (y >= 10'd78) && (y < 10'd94) && (x >= 11'd48) && (x < 11'd208)) begin
                        dx = x - 11'd48; fcol_w = dx[3:0]; zh_row_w = y - 10'd78;
                        txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = mood_col;
                        if (all_fault) begin // "传感全离线·请查总线"
                            case (dx[7:4])
                                4'd0: zh_w=ZH_CHUAN; 4'd1: zh_w=ZH_GAN; 4'd2: zh_w=ZH_QUAN; 4'd3: zh_w=ZH_LI;
                                4'd4: zh_w=ZH_XIAN;  4'd5: zh_w=ZH_DIAN; 4'd6: zh_w=ZH_QING2; 4'd7: zh_w=ZH_CHA;
                                4'd8: zh_w=ZH_ZONG;  4'd9: zh_w=ZH_XIAN; default: zh_w=ZH_NONE;
                            endcase
                        end else if (any_fault) begin // "部分传感离线"
                            case (dx[7:4])
                                4'd0: zh_w=ZH_BU4; 4'd1: zh_w=ZH_FEN; 4'd2: zh_w=ZH_CHUAN; 4'd3: zh_w=ZH_GAN;
                                4'd4: zh_w=ZH_LI;  4'd5: zh_w=ZH_XIAN; default: zh_w=ZH_NONE;
                            endcase
                        end else if (t_high) begin // "高温过热·散热中" / "高温过热告警"
                            case (dx[7:4])
                                4'd0: zh_w=ZH_GAO2; 4'd1: zh_w=ZH_WEN2; 4'd2: zh_w=ZH_GUO; 4'd3: zh_w=ZH_RE;
                                4'd4: zh_w=fan_on?ZH_DIAN:ZH_GAO; 4'd5: zh_w=fan_on?ZH_SAN:ZH_JING3;
                                4'd6: zh_w=fan_on?ZH_RE:ZH_NONE;  4'd7: zh_w=fan_on?ZH_ZHONG:ZH_NONE;
                                default: zh_w=ZH_NONE;
                            endcase
                        end else if (h_low) begin // "空气干燥·加湿中" / "湿度偏低·干燥"
                            if (humid_on) begin
                                case (dx[7:4])
                                    4'd0: zh_w=ZH_KONG2; 4'd1: zh_w=ZH_QI3; 4'd2: zh_w=ZH_GAN2; 4'd3: zh_w=ZH_ZAO;
                                    4'd4: zh_w=ZH_DIAN;  4'd5: zh_w=ZH_JIA; 4'd6: zh_w=ZH_SHI3; 4'd7: zh_w=ZH_ZHONG;
                                    default: zh_w=ZH_NONE;
                                endcase
                            end else begin
                                case (dx[7:4])
                                    4'd0: zh_w=ZH_SHI3; 4'd1: zh_w=ZH_DU; 4'd2: zh_w=ZH_PIAN; 4'd3: zh_w=ZH_DI;
                                    4'd4: zh_w=ZH_DIAN; 4'd5: zh_w=ZH_GAN2; 4'd6: zh_w=ZH_ZAO; default: zh_w=ZH_NONE;
                                endcase
                            end
                        end else if (h_high) begin // "湿度过高·排风"
                            case (dx[7:4])
                                4'd0: zh_w=ZH_SHI3; 4'd1: zh_w=ZH_DU; 4'd2: zh_w=ZH_GUO; 4'd3: zh_w=ZH_GAO2;
                                4'd4: zh_w=ZH_DIAN; 4'd5: zh_w=ZH_PAI2; 4'd6: zh_w=ZH_FENG; default: zh_w=ZH_NONE;
                            endcase
                        end else if (t_low) begin // "低温霜冻告警"
                            case (dx[7:4])
                                4'd0: zh_w=ZH_DI; 4'd1: zh_w=ZH_WEN2; 4'd2: zh_w=ZH_SHUANG2; 4'd3: zh_w=ZH_DONG2;
                                4'd4: zh_w=ZH_GAO; 4'd5: zh_w=ZH_JING3; default: zh_w=ZH_NONE;
                            endcase
                        end else if (l_low) begin // "环境过暗·补光中" / "夜间暗光模式"
                            if (led_on) begin
                                case (dx[7:4])
                                    4'd0: zh_w=ZH_HUAN; 4'd1: zh_w=ZH_JING2; 4'd2: zh_w=ZH_GUO; 4'd3: zh_w=ZH_AN2;
                                    4'd4: zh_w=ZH_DIAN; 4'd5: zh_w=ZH_BU; 4'd6: zh_w=ZH_GUANG; 4'd7: zh_w=ZH_ZHONG;
                                    default: zh_w=ZH_NONE;
                                endcase
                            end else begin
                                case (dx[7:4])
                                    4'd0: zh_w=ZH_YE2; 4'd1: zh_w=ZH_JIAN6; 4'd2: zh_w=ZH_AN2; 4'd3: zh_w=ZH_GUANG;
                                    4'd4: zh_w=ZH_MO;  4'd5: zh_w=ZH_SHI2; default: zh_w=ZH_NONE;
                                endcase
                            end
                        end else if (l_high) begin // "光照过强告警"
                            case (dx[7:4])
                                4'd0: zh_w=ZH_GUANG; 4'd1: zh_w=ZH_ZHAO; 4'd2: zh_w=ZH_GUO; 4'd3: zh_w=ZH_QIANG;
                                4'd4: zh_w=ZH_GAO;   4'd5: zh_w=ZH_JING3; default: zh_w=ZH_NONE;
                            endcase
                        end else begin // "生态稳定·状态优良"
                            case (dx[7:4])
                                4'd0: zh_w=ZH_SHENG; 4'd1: zh_w=ZH_TAI; 4'd2: zh_w=ZH_WEN3; 4'd3: zh_w=ZH_DING;
                                4'd4: zh_w=ZH_DIAN;  4'd5: zh_w=ZH_ZHUANG; 4'd6: zh_w=ZH_TAI; 4'd7: zh_w=ZH_YOU;
                                4'd8: zh_w=ZH_LIANG2; default: zh_w=ZH_NONE;
                            endcase
                        end
                    end
                    // 行 2：英文气候状态 (8x12 AA, x=48..223, y=79..90)
                    else if (!lang_zh && (y >= 10'd79) && (y < 10'd91) && (x >= 11'd48) && (x < 11'd224)) begin
                        dx = x - 11'd48; cpos = dx[8:3]; fcol_w = {1'b0, dx[2:0]}; frow_w = y - 10'd79;
                        txt_en_w = 1'b1; txt_rgb_w = mood_col;
                        if (any_fault) begin
                            case (cpos) // "LINK LOST - CHECK BUS"
                                6'd0: ch_w="L"; 6'd1: ch_w="I"; 6'd2: ch_w="N"; 6'd3: ch_w="K";
                                6'd4: ch_w=" "; 6'd5: ch_w="L"; 6'd6: ch_w="O"; 6'd7: ch_w="S";
                                6'd8: ch_w="T"; 6'd9: ch_w=" "; 6'd10: ch_w="-"; 6'd11: ch_w=" ";
                                6'd12: ch_w="C"; 6'd13: ch_w="H"; 6'd14: ch_w="E"; 6'd15: ch_w="C";
                                6'd16: ch_w="K"; 6'd17: ch_w=" "; 6'd18: ch_w="B"; 6'd19: ch_w="U";
                                6'd20: ch_w="S"; default: ch_w=" ";
                            endcase
                        end else if (t_high) begin
                            case (cpos) // "OVERHEAT - COOLING" / "OVERHEAT ALERT"
                                6'd0: ch_w="O"; 6'd1: ch_w="V"; 6'd2: ch_w="E"; 6'd3: ch_w="R";
                                6'd4: ch_w="H"; 6'd5: ch_w="E"; 6'd6: ch_w="A"; 6'd7: ch_w="T";
                                6'd8: ch_w=" "; 6'd9: ch_w=fan_on?"-":"A";
                                6'd10: ch_w=fan_on?" ":"L"; 6'd11: ch_w=fan_on?"C":"E";
                                6'd12: ch_w=fan_on?"O":"R"; 6'd13: ch_w=fan_on?"O":"T";
                                6'd14: ch_w=fan_on?"L":" "; 6'd15: ch_w=fan_on?"I":" ";
                                6'd16: ch_w=fan_on?"N":" "; 6'd17: ch_w=fan_on?"G":" ";
                                default: ch_w=" ";
                            endcase
                        end else if (h_low) begin
                            case (cpos) // "DROUGHT - MISTING" / "LOW HUMIDITY - DRY"
                                6'd0: ch_w="D"; 6'd1: ch_w="R"; 6'd2: ch_w="O"; 6'd3: ch_w="U";
                                6'd4: ch_w="G"; 6'd5: ch_w="H"; 6'd6: ch_w="T"; 6'd7: ch_w=" ";
                                6'd8: ch_w="-"; 6'd9: ch_w=" ";
                                6'd10: ch_w=humid_on?"M":"D"; 6'd11: ch_w=humid_on?"I":"R";
                                6'd12: ch_w=humid_on?"S":"Y"; 6'd13: ch_w=humid_on?"T":" ";
                                6'd14: ch_w=humid_on?"I":" "; 6'd15: ch_w=humid_on?"N":" ";
                                6'd16: ch_w=humid_on?"G":" "; default: ch_w=" ";
                            endcase
                        end else if (h_high) begin
                            case (cpos) // "HIGH HUMIDITY - VENT"
                                6'd0: ch_w="H"; 6'd1: ch_w="I"; 6'd2: ch_w="G"; 6'd3: ch_w="H";
                                6'd4: ch_w=" "; 6'd5: ch_w="H"; 6'd6: ch_w="U"; 6'd7: ch_w="M";
                                6'd8: ch_w="I"; 6'd9: ch_w="D"; 6'd10: ch_w="I"; 6'd11: ch_w="T";
                                6'd12: ch_w="Y"; default: ch_w=" ";
                            endcase
                        end else if (t_low) begin
                            case (cpos) // "FROST - LOW TEMP"
                                6'd0: ch_w="F"; 6'd1: ch_w="R"; 6'd2: ch_w="O"; 6'd3: ch_w="S";
                                6'd4: ch_w="T"; 6'd5: ch_w=" "; 6'd6: ch_w="-"; 6'd7: ch_w=" ";
                                6'd8: ch_w="L"; 6'd9: ch_w="O"; 6'd10: ch_w="W"; 6'd11: ch_w=" ";
                                6'd12: ch_w="T"; 6'd13: ch_w="E"; 6'd14: ch_w="M"; 6'd15: ch_w="P";
                                default: ch_w=" ";
                            endcase
                        end else if (l_low) begin
                            case (cpos) // "DARK - LED ASSIST" / "DARK - BIO-NIGHT"
                                6'd0: ch_w="D"; 6'd1: ch_w="A"; 6'd2: ch_w="R"; 6'd3: ch_w="K";
                                6'd4: ch_w=" "; 6'd5: ch_w="-"; 6'd6: ch_w=" ";
                                6'd7:  ch_w=led_on?"L":"B"; 6'd8:  ch_w=led_on?"E":"I";
                                6'd9:  ch_w=led_on?"D":"O"; 6'd10: ch_w=led_on?" ":"-";
                                6'd11: ch_w=led_on?"A":"N"; 6'd12: ch_w=led_on?"S":"I";
                                6'd13: ch_w=led_on?"S":"G"; 6'd14: ch_w=led_on?"I":"H";
                                6'd15: ch_w=led_on?"S":"T"; 6'd16: ch_w=led_on?"T":" ";
                                default: ch_w=" ";
                            endcase
                        end else if (l_high) begin
                            case (cpos) // "GLARE - OVER-LUX"
                                6'd0: ch_w="G"; 6'd1: ch_w="L"; 6'd2: ch_w="A"; 6'd3: ch_w="R";
                                6'd4: ch_w="E"; 6'd5: ch_w=" "; 6'd6: ch_w="-"; 6'd7: ch_w=" ";
                                6'd8: ch_w="O"; 6'd9: ch_w="V"; 6'd10: ch_w="E"; 6'd11: ch_w="R";
                                6'd12: ch_w="-"; 6'd13: ch_w="L"; 6'd14: ch_w="U"; 6'd15: ch_w="X";
                                default: ch_w=" ";
                            endcase
                        end else begin
                            case (cpos) // "OPTIMAL - STABLE"
                                6'd0: ch_w="O"; 6'd1: ch_w="P"; 6'd2: ch_w="T"; 6'd3: ch_w="I";
                                6'd4: ch_w="M"; 6'd5: ch_w="A"; 6'd6: ch_w="L"; 6'd7: ch_w=" ";
                                6'd8: ch_w="-"; 6'd9: ch_w=" "; 6'd10: ch_w="S"; 6'd11: ch_w="T";
                                6'd12: ch_w="A"; 6'd13: ch_w="B"; 6'd14: ch_w="L"; 6'd15: ch_w="E";
                                default: ch_w=" ";
                            endcase
                        end
                    end
                    // 行 2 右侧来源微标：LOAD / TF / ROM (8x12 AA, x=300..347, y=78..91)
                    else if ((x >= 11'd300) && (x < 11'd348) && (y >= 10'd78) && (y < 10'd92)) begin
                        if ((x == 11'd300) || (x == 11'd347) || (y == 10'd78) || (y == 10'd91)) begin
                            bg_w = tf_loading ? (frame_cnt[4] ? c_warn : c_recess_bdr) :
                                   tf_active  ? c_ok : c_recess_bdr;
                        end else begin
                            bg_w = c_panel_bg;
                            if ((x >= 11'd308) && (x < 11'd340) && (y >= 10'd79) && (y < 10'd91)) begin
                                dx       = x - 11'd308;
                                cpos     = dx[8:3];
                                fcol_w   = {1'b0, dx[2:0]};
                                frow_w   = y - 10'd79;
                                txt_en_w = 1'b1;
                                if (tf_loading) begin
                                    txt_rgb_w = c_warn;
                                    case (cpos[1:0])
                                        2'd0: ch_w="L"; 2'd1: ch_w="O"; 2'd2: ch_w="A"; default: ch_w="D";
                                    endcase
                                end else if (tf_active) begin
                                    txt_rgb_w = c_ok;
                                    case (cpos[1:0])
                                        2'd0: ch_w=" "; 2'd1: ch_w="T"; 2'd2: ch_w="F"; default: ch_w=" ";
                                    endcase
                                end else begin
                                    txt_rgb_w = c_dim_txt;
                                    case (cpos[1:0])
                                        2'd0: ch_w="R"; 2'd1: ch_w="O"; 2'd2: ch_w="M"; default: ch_w=" ";
                                    endcase
                                end
                            end
                        end
                    end
                end
            end
            // 1b) 中央 12 颗顶棚 LED 补光灯槽 (x = 410..869, y = 62..97)
            else if ((x >= 11'd410) && (x < 11'd870) && (y >= 10'd62) && (y < 10'd98)) begin
                if ((x == 11'd410) || (x == 11'd869) || (y == 10'd62) || (y == 10'd97))
                    bg_w = led_on ? c_ch_lux : c_recess_bdr;
                else begin
                    bg_w = c_led_bay;
                    // 标题: 中文 (y=64..79) / 英文 (y=65..76)
                    if (lang_zh && (y >= 10'd64) && (y < 10'd80) && (x >= 11'd564) && (x < 11'd716)) begin
                        txt_rgb_w = led_on ? c_ch_lux : c_dim_txt;
                        if (led_on) begin
                            if (x < 11'd676) begin // "顶部补光灯阵·" (7 字 = 112px, x=564..675)
                                dx = x - 11'd564; fcol_w = dx[3:0]; zh_row_w = y - 10'd64;
                                txt_en_w = 1'b1; txt_zh_w = 1'b1;
                                case (dx[6:4])
                                    3'd0: zh_w=ZH_DING2; 3'd1: zh_w=ZH_BU4;   3'd2: zh_w=ZH_BU;   3'd3: zh_w=ZH_GUANG;
                                    3'd4: zh_w=ZH_DENG;  3'd5: zh_w=ZH_ZHEN;  3'd6: zh_w=ZH_DIAN; default: zh_w=ZH_NONE;
                                endcase
                            end else if ((x >= 11'd680) && (x < 11'd712) && (y >= 10'd66) && (y < 10'd78)) begin // "XXX%"
                                dx = x - 11'd680; fcol_w = {1'b0, dx[2:0]}; frow_w = y - 10'd66;
                                txt_en_w = 1'b1;
                                case (dx[4:3])
                                    2'd0: ch_w=(led_d2==4'd0)?" ":(8'h30+{4'd0,led_d2});
                                    2'd1: ch_w=(led_d2==4'd0 && led_d1==4'd0)?" ":(8'h30+{4'd0,led_d1});
                                    2'd2: ch_w=8'h30+{4'd0,led_d0};
                                    default: ch_w="%";
                                endcase
                            end
                        end else if ((x >= 11'd568) && (x < 11'd712)) begin // "顶部补光灯阵·待机" (9 字 = 144px, x=568..711)
                            dx = x - 11'd568; fcol_w = dx[3:0]; zh_row_w = y - 10'd64;
                            txt_en_w = 1'b1; txt_zh_w = 1'b1;
                            case (dx[7:4])
                                4'd0: zh_w=ZH_DING2; 4'd1: zh_w=ZH_BU4;   4'd2: zh_w=ZH_BU;   4'd3: zh_w=ZH_GUANG;
                                4'd4: zh_w=ZH_DENG;  4'd5: zh_w=ZH_ZHEN;  4'd6: zh_w=ZH_DIAN; 4'd7: zh_w=ZH_DENG3;
                                4'd8: zh_w=ZH_JI4;   default: zh_w=ZH_NONE;
                            endcase
                        end
                    end else if (!lang_zh && (y >= 10'd65) && (y < 10'd77) && (x >= 11'd528) && (x < 11'd752)) begin
                        dx = x - 11'd528; cpos = dx[8:3]; fcol_w = {1'b0, dx[2:0]}; frow_w = y - 10'd65;
                        txt_en_w = 1'b1; txt_rgb_w = led_on ? c_ch_lux : c_dim_txt;
                        if (led_on) begin
                            case (cpos) // "TOP LED ARRAY - XXX% OUTPUT "
                                6'd0: ch_w="T"; 6'd1: ch_w="O"; 6'd2: ch_w="P"; 6'd3: ch_w=" ";
                                6'd4: ch_w="L"; 6'd5: ch_w="E"; 6'd6: ch_w="D"; 6'd7: ch_w=" ";
                                6'd8: ch_w="A"; 6'd9: ch_w="R"; 6'd10: ch_w="R"; 6'd11: ch_w="A";
                                6'd12: ch_w="Y"; 6'd13: ch_w=" "; 6'd14: ch_w="-"; 6'd15: ch_w=" ";
                                6'd16: ch_w=(led_d2==4'd0)?" ":(8'h30+{4'd0,led_d2});
                                6'd17: ch_w=(led_d2==4'd0 && led_d1==4'd0)?" ":(8'h30+{4'd0,led_d1});
                                6'd18: ch_w=8'h30+{4'd0,led_d0}; 6'd19: ch_w="%"; 6'd20: ch_w=" ";
                                6'd21: ch_w="O"; 6'd22: ch_w="U"; 6'd23: ch_w="T"; 6'd24: ch_w="P";
                                6'd25: ch_w="U"; 6'd26: ch_w="T"; default: ch_w=" ";
                            endcase
                        end else begin
                            case (cpos) // "  TOP LED CANOPY - STANDBY  "
                                6'd2: ch_w="T"; 6'd3: ch_w="O"; 6'd4: ch_w="P"; 6'd5: ch_w=" ";
                                6'd6: ch_w="L"; 6'd7: ch_w="E"; 6'd8: ch_w="D"; 6'd9: ch_w=" ";
                                6'd10: ch_w="C"; 6'd11: ch_w="A"; 6'd12: ch_w="N"; 6'd13: ch_w="O";
                                6'd14: ch_w="P"; 6'd15: ch_w="Y"; 6'd16: ch_w=" "; 6'd17: ch_w="-";
                                6'd18: ch_w=" "; 6'd19: ch_w="S"; 6'd20: ch_w="T"; 6'd21: ch_w="A";
                                6'd22: ch_w="N"; 6'd23: ch_w="D"; 6'd24: ch_w="B"; 6'd25: ch_w="Y";
                                default: ch_w=" ";
                            endcase
                        end
                    end
                    // 12 颗实体 LED 灯条 (x = 426 + i*36, w=24, y=82..91)
                    else if ((y >= 10'd82) && (y < 10'd92) && (x >= 11'd426) && (x < 11'd846)) begin
                        dx = x - 11'd426;
                        if      (dx < 11'd36)  led_mod = dx[5:0];
                        else if (dx < 11'd72)  led_mod = dx - 11'd36;
                        else if (dx < 11'd108) led_mod = dx - 11'd72;
                        else if (dx < 11'd144) led_mod = dx - 11'd108;
                        else if (dx < 11'd180) led_mod = dx - 11'd144;
                        else if (dx < 11'd216) led_mod = dx - 11'd180;
                        else if (dx < 11'd252) led_mod = dx - 11'd216;
                        else if (dx < 11'd288) led_mod = dx - 11'd252;
                        else if (dx < 11'd324) led_mod = dx - 11'd288;
                        else if (dx < 11'd360) led_mod = dx - 11'd324;
                        else if (dx < 11'd396) led_mod = dx - 11'd360;
                        else                   led_mod = dx - 11'd396;
                        if (led_mod < 6'd24)
                            bg_w = led_glow_col;
                    end
                end
            end
            // 1c) 右侧嵌入式执行器硬件指示槽 (x = 916..1261, y = 60..95)
            else if ((x >= 11'd916) && (x < 11'd1262) && (y >= 10'd60) && (y < 10'd96)) begin
                if ((x == 11'd916) || (x == 11'd1261) || (y == 10'd60) || (y == 10'd95))
                    bg_w = c_recess_bdr;
                else begin
                    bg_w = c_recess;
                    if (x >= 11'd928 && x < 11'd1256) begin
                        if (x < 11'd1040)      begin act_i = 2'd0; ax = 11'd928;  col_a = led_on   ? c_ch_lux : c_dim_txt; bar_w = led_bar_w_r; end
                        else if (x < 11'd1152) begin act_i = 2'd1; ax = 11'd1040; col_a = fan_on   ? c_lo     : c_dim_txt; bar_w = fan_bar_w_r; end
                        else                   begin act_i = 2'd2; ax = 11'd1152; col_a = humid_on ? c_ok     : c_dim_txt; bar_w = hum_bar_w_r; end
                        dx = x - ax;
                        if ((dx < 11'd6) && (y >= 10'd68) && (y < 10'd88))
                            bg_w = col_a;
                        else if ((dx >= 11'd11) && (dx < 11'd97) && (y >= 10'd82) && (y < 10'd88)) begin
                            bg_w = ((dx - 11'd11) < {4'd0, bar_w}) ? col_a : c_track_bg;
                        end else if (lang_zh && (y >= 10'd64) && (y < 10'd80) && (dx >= 11'd11) && (dx < 11'd96)) begin
                            if (dx < 11'd43) begin // 3 槽标签: 补光 / 风扇 / 加湿 (dx=11..42, 32px)
                                fcol_w = (dx - 11'd11) & 4'd15; zh_row_w = y - 10'd64;
                                txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_sub_txt;
                                if (act_i == 2'd0)      zh_w = ((dx - 11'd11) >= 11'd16) ? ZH_GUANG : ZH_BU;
                                else if (act_i == 2'd1) zh_w = ((dx - 11'd11) >= 11'd16) ? ZH_SHAN  : ZH_FENG;
                                else                    zh_w = ((dx - 11'd11) >= 11'd16) ? ZH_SHI3  : ZH_JIA;
                            end else if (dx >= 11'd48) begin
                                txt_rgb_w = col_a;
                                if ((act_i == 2'd0 && !led_on) || (act_i == 2'd1 && !fan_on) || (act_i == 2'd2 && !humid_on)) begin
                                    if ((dx >= 11'd64) && (dx < 11'd80)) begin // "关"
                                        fcol_w = (dx - 11'd64) & 4'd15; zh_row_w = y - 10'd64;
                                        txt_en_w = 1'b1; txt_zh_w = 1'b1; zh_w = ZH_GUAN;
                                    end
                                end else if ((dx < 11'd80) && (y >= 10'd66) && (y < 10'd78)) begin
                                    cpos = (dx - 11'd48) >> 3;
                                    fcol_w = {1'b0, (dx - 11'd48) & 3'd7};
                                    frow_w = y - 10'd66;
                                    txt_en_w = 1'b1;
                                    if (act_i == 2'd0) begin
                                        case (cpos[1:0])
                                            2'd0: ch_w=(led_d2==4'd0)?" ":(8'h30+{4'd0,led_d2});
                                            2'd1: ch_w=(led_d2==4'd0 && led_d1==4'd0)?" ":(8'h30+{4'd0,led_d1});
                                            2'd2: ch_w=8'h30+{4'd0,led_d0};
                                            default: ch_w="%";
                                        endcase
                                    end else if (act_i == 2'd1) begin
                                        case (cpos[1:0])
                                            2'd0: ch_w=8'h30+{4'd0,fan_d3}; 2'd1: ch_w=".";
                                            2'd2: ch_w=8'h30+{4'd0,fan_d2}; default: ch_w="K";
                                        endcase
                                    end else begin
                                        case (cpos[1:0])
                                            2'd0: ch_w=(hum_d2==4'd0)?" ":(8'h30+{4'd0,hum_d2});
                                            2'd1: ch_w=(hum_d2==4'd0 && hum_d1==4'd0)?" ":(8'h30+{4'd0,hum_d1});
                                            2'd2: ch_w=8'h30+{4'd0,hum_d0};
                                            default: ch_w="%";
                                        endcase
                                    end
                                end
                            end
                        end else if (!lang_zh && (y >= 10'd65) && (y < 10'd77) && (dx >= 11'd11) && (dx < 11'd99)) begin
                            cpos = (dx - 11'd11) >> 3;
                            fcol_w = {1'b0, (dx[2:0] - 3'd3)}; // align to dx-11
                            frow_w = y - 10'd65;
                            txt_en_w = 1'b1;
                            if (cpos < 6'd3) begin
                                txt_rgb_w = c_sub_txt;
                                case ({act_i, cpos[1:0]})
                                    4'b00_00: ch_w="L"; 4'b00_01: ch_w="E"; 4'b00_10: ch_w="D";
                                    4'b01_00: ch_w="F"; 4'b01_01: ch_w="A"; 4'b01_10: ch_w="N";
                                    4'b10_00: ch_w="H"; 4'b10_01: ch_w="U"; 4'b10_10: ch_w="M";
                                    default:  ch_w=" ";
                                endcase
                            end else if (cpos >= 6'd4 && cpos <= 6'd7) begin
                                txt_rgb_w = col_a;
                                if (act_i == 2'd0) begin
                                    if (!led_on) case (cpos) 6'd4: ch_w="O"; 6'd5: ch_w="F"; 6'd6: ch_w="F"; default: ch_w=" "; endcase
                                    else case (cpos)
                                        6'd4: ch_w=(led_d2==4'd0)?" ":(8'h30+{4'd0,led_d2});
                                        6'd5: ch_w=(led_d2==4'd0 && led_d1==4'd0)?" ":(8'h30+{4'd0,led_d1});
                                        6'd6: ch_w=8'h30+{4'd0,led_d0};
                                        6'd7: ch_w="%"; default: ch_w=" ";
                                    endcase
                                end else if (act_i == 2'd1) begin
                                    if (!fan_on) case (cpos) 6'd4: ch_w="O"; 6'd5: ch_w="F"; 6'd6: ch_w="F"; default: ch_w=" "; endcase
                                    else case (cpos)
                                        6'd4: ch_w=8'h30+{4'd0,fan_d3}; 6'd5: ch_w=".";
                                        6'd6: ch_w=8'h30+{4'd0,fan_d2}; 6'd7: ch_w="K"; default: ch_w=" ";
                                    endcase
                                end else begin
                                    if (!humid_on) case (cpos) 6'd4: ch_w="O"; 6'd5: ch_w="F"; 6'd6: ch_w="F"; default: ch_w=" "; endcase
                                    else case (cpos)
                                        6'd4: ch_w=(hum_d2==4'd0)?" ":(8'h30+{4'd0,hum_d2});
                                        6'd5: ch_w=(hum_d2==4'd0 && hum_d1==4'd0)?" ":(8'h30+{4'd0,hum_d1});
                                        6'd6: ch_w=8'h30+{4'd0,hum_d0};
                                        6'd7: ch_w="%"; default: ch_w=" ";
                                    endcase
                                end
                            end else begin
                                txt_en_w = 1'b0;
                            end
                        end
                    end
                end
            end
        end

        // ====================================================================
        // 2) 左箱壁 (x = 0..75, y = 104..g_bot_r-1)：水银温度柱 + 侧装旋转风扇
        // ====================================================================
        else if ((y >= 10'd104) && (y < g_bot_r) && (x < 11'd76)) begin
            opaque_w = 1'b1;
            bg_w = (x < 11'd20) ? c_side_0 : (x < 11'd60) ? c_side_1 : c_side_2;

            // "温度" / "TEMP" 标签 (x=22..53)
            if (lang_zh && (y >= 10'd108) && (y < 10'd124) && (x >= 11'd22) && (x < 11'd54)) begin
                dx = x - 11'd22; fcol_w = dx[3:0]; zh_row_w = y - 10'd108;
                txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_ch_temp;
                zh_w = dx[4] ? ZH_DU : ZH_WEN2;
            end else if (!lang_zh && (y >= 10'd110) && (y < 10'd122) && (x >= 11'd22) && (x < 11'd54)) begin
                dx = x - 11'd22; cpos = dx[8:3]; fcol_w = {1'b0, dx[2:0]}; frow_w = y - 10'd110;
                txt_en_w = 1'b1; txt_rgb_w = c_ch_temp;
                case (cpos) 6'd0: ch_w="T"; 6'd1: ch_w="E"; 6'd2: ch_w="M"; 6'd3: ch_w="P"; default: ch_w=" "; endcase
            end
            // 玻璃水银温度柱 (x=28..47, y=128..301) + [T_MAX/T_MIN] 刻度针 (x=20..55)
            else if ((y >= 10'd128) && (y < 10'd302)) begin
                if ((x >= 11'd20) && (x < 11'd56) && (y >= y_tmax_r) && (y < y_tmax_r + 10'd2))
                    bg_w = c_err;
                else if ((x >= 11'd20) && (x < 11'd56) && (y >= y_tmin_r) && (y < y_tmin_r + 10'd2))
                    bg_w = c_lo;
                else if ((x >= 11'd28) && (x < 11'd48)) begin
                    if ((x == 11'd28) || (x == 11'd47) || (y == 10'd128) || (y == 10'd301))
                        bg_w = c_tube_bdr;
                    else begin
                        bg_w = c_tube_bg;
                        if (!t_fault && (x >= 11'd32) && (x < 11'd44) &&
                            (y >= (10'd298 - {2'd0, t_bar_h_r})) && (y < 10'd298))
                            bg_w = t_high ? c_err : (t_low ? c_lo : c_ch_temp);
                    end
                end else if ((x >= 11'd50) && (x < 11'd58) &&
                             ((y == 10'd132) || (y == 10'd165) || (y == 10'd198) ||
                              (y == 10'd231) || (y == 10'd264) || (y == 10'd297))) begin
                    bg_w = c_tick;
                end
            end
            // 侧装旋转散热风扇 (圆心 38, 446, 半径 24) + 百叶风口 (x=68..75, y=420..471)
            else if ((y >= 10'd416) && (y < 10'd492)) begin
                if ((x >= 11'd68) && (y >= 10'd420) && (y < 10'd472)) begin
                    bg_w = c_vent_bg;
                    if ((x >= 11'd70) && (y[2:0] < 3'd3))
                        bg_w = fan_on ? 12'h3BF : c_vent_off;
                end else if ((x >= 11'd12) && (x < 11'd64) && (y >= 10'd420) && (y < 10'd472)) begin
                    fdx   = $signed({1'b0, x[7:0]}) - 9'sd38;
                    fdy   = $signed({1'b0, y}) - 11'sd446;
                    // 零乘法八分圆半径近似 r_oct = max + 0.375*min (r=24, 22, 5)
                    fax   = fdx[8] ? (8'd0 - fdx[7:0]) : fdx[7:0];
                    fay   = fdy[8] ? (8'd0 - fdy[7:0]) : fdy[7:0];
                    fmax  = (fax >= fay) ? fax : fay;
                    fmin  = (fax >= fay) ? fay : fax;
                    r_oct = fmax + {2'd0, fmin[7:2]} + {3'd0, fmin[7:3]};
                    if (r_oct <= 8'd24) begin
                        if (r_oct > 8'd22)      bg_w = fan_on ? c_lo : c_tube_bdr;
                        else if (r_oct <= 8'd5) bg_w = fan_on ? c_lo : c_fan_idle;
                        else begin
                            bg_w = c_fan_bore;
                            case (fan_ph_r)
                                2'd0: hit_blade = ((fdx >= -9'sd3 && fdx <= 9'sd3) || (fdy >= -9'sd3 && fdy <= 9'sd3));
                                2'd1: hit_blade = (((fdx - fdy) >= -9'sd4 && (fdx - fdy) <= 9'sd4) ||
                                                   ((fdx + fdy) >= -9'sd4 && (fdx + fdy) <= 9'sd4));
                                2'd2: hit_blade = (((fdx - (fdy >>> 1)) >= -9'sd3 && (fdx - (fdy >>> 1)) <= 9'sd3) ||
                                                   ((fdy + (fdx >>> 1)) >= -9'sd3 && (fdy + (fdx >>> 1)) <= 9'sd3));
                                default: hit_blade = (((fdx + (fdy >>> 1)) >= -9'sd3 && (fdx + (fdy >>> 1)) <= 9'sd3) ||
                                                      ((fdy - (fdx >>> 1)) >= -9'sd3 && (fdy - (fdx >>> 1)) <= 9'sd3));
                            endcase
                            if (hit_blade)
                                bg_w = fan_on ? c_fan_blade : c_fan_idle;
                        end
                    end
                end else if (lang_zh && (y >= 10'd476) && (y < 10'd492) && (x >= 11'd22) && (x < 11'd54)) begin
                    dx = x - 11'd22; fcol_w = dx[3:0]; zh_row_w = y - 10'd476;
                    txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = fan_on ? c_lo : c_dim_txt;
                    if (fan_on) zh_w = dx[4] ? ZH_RE   : ZH_SAN;
                    else        zh_w = dx[4] ? ZH_SHAN : ZH_FENG;
                end else if (!lang_zh && (y >= 10'd478) && (y < 10'd490) && (x >= 11'd22) && (x < 11'd54)) begin
                    dx = x - 11'd22; cpos = dx[8:3]; fcol_w = {1'b0, dx[2:0]}; frow_w = y - 10'd478;
                    txt_en_w = 1'b1; txt_rgb_w = fan_on ? c_lo : c_dim_txt;
                    if (fan_on) case (cpos) 6'd0: ch_w="C"; 6'd1: ch_w="O"; 6'd2: ch_w="O"; 6'd3: ch_w="L"; default: ch_w=" "; endcase
                    else        case (cpos) 6'd0: ch_w=" "; 6'd1: ch_w="F"; 6'd2: ch_w="A"; 6'd3: ch_w="N"; default: ch_w=" "; endcase
                end
            end
        end

        // ====================================================================
        // 3) 右箱壁 (x = 1204..1279, y = 104..g_bot_r-1) + 双铜喷嘴 (x=1190..1217)
        // ====================================================================
        else if ((y >= 10'd104) && (y < g_bot_r) && (x >= 11'd1204)) begin
            opaque_w = 1'b1;
            bg_w = (x < 11'd1220) ? c_side_2 : (x < 11'd1260) ? c_side_1 : c_side_0;

            // "湿度" / "HUMI" 标签 (x=1226..1257)
            if (lang_zh && (y >= 10'd108) && (y < 10'd124) && (x >= 11'd1226) && (x < 11'd1258)) begin
                dx = x - 11'd1226; fcol_w = dx[3:0]; zh_row_w = y - 10'd108;
                txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_ch_humi;
                zh_w = dx[4] ? ZH_DU : ZH_SHI3;
            end else if (!lang_zh && (y >= 10'd110) && (y < 10'd122) && (x >= 11'd1226) && (x < 11'd1258)) begin
                dx = x - 11'd1226; cpos = dx[8:3]; fcol_w = {1'b0, dx[2:0]}; frow_w = y - 10'd110;
                txt_en_w = 1'b1; txt_rgb_w = c_ch_humi;
                case (cpos) 6'd0: ch_w="H"; 6'd1: ch_w="U"; 6'd2: ch_w="M"; 6'd3: ch_w="I"; default: ch_w=" "; endcase
            end
            // 玻璃湿度柱 (x=1232..1251, y=128..301)
            else if ((y >= 10'd128) && (y < 10'd302)) begin
                if ((x >= 11'd1224) && (x < 11'd1260) && (y >= y_hmax_r) && (y < y_hmax_r + 10'd2))
                    bg_w = c_err;
                else if ((x >= 11'd1224) && (x < 11'd1260) && (y >= y_hmin_r) && (y < y_hmin_r + 10'd2))
                    bg_w = c_lo;
                else if ((x >= 11'd1232) && (x < 11'd1252)) begin
                    if ((x == 11'd1232) || (x == 11'd1251) || (y == 10'd128) || (y == 10'd301))
                        bg_w = c_tube_bdr;
                    else begin
                        bg_w = c_tube_bg;
                        if (!h_fault && (x >= 11'd1236) && (x < 11'd1248) &&
                            (y >= (10'd298 - {2'd0, h_bar_h_r})) && (y < 10'd298))
                            bg_w = h_high ? c_err : (h_low ? c_warn : c_ch_humi);
                    end
                end
            end
            // "水箱" / "TANK" 标签 (x=1226..1257)
            else if (lang_zh && (y >= 10'd312) && (y < 10'd328) && (x >= 11'd1226) && (x < 11'd1258)) begin
                dx = x - 11'd1226; fcol_w = dx[3:0]; zh_row_w = y - 10'd312;
                txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = humid_on ? c_ok : c_dim_txt;
                zh_w = dx[4] ? ZH_XIANG : ZH_SHUI;
            end else if (!lang_zh && (y >= 10'd314) && (y < 10'd326) && (x >= 11'd1226) && (x < 11'd1258)) begin
                dx = x - 11'd1226; cpos = dx[8:3]; fcol_w = {1'b0, dx[2:0]}; frow_w = y - 10'd314;
                txt_en_w = 1'b1; txt_rgb_w = humid_on ? c_ok : c_dim_txt;
                case (cpos) 6'd0: ch_w="T"; 6'd1: ch_w="A"; 6'd2: ch_w="N"; 6'd3: ch_w="K"; default: ch_w=" "; endcase
            end
            // 透明蓝水冒泡储液箱 (x=1218..1265, y=332..tank_bot_r)
            else if ((x >= 11'd1218) && (x < 11'd1266) && (y >= 10'd332) && (y < tank_bot_r)) begin
                if ((x == 11'd1218) || (x == 11'd1265) || (y == 10'd332) || (y == tank_bot_r - 10'd1))
                    bg_w = humid_on ? c_ok : c_tube_bdr;
                else begin
                    bg_w = c_tank_bg;
                    if (y >= res_top) begin
                        bg_w = humid_on ? ((y < res_top + 10'd48) ? 12'h2DB : 12'h168)
                                        : ((y < res_top + 10'd48) ? 12'h3BF : 12'h147);
                        if (humid_on && (((y[4:0] + frame_cnt[4:0]) & 5'h1F) < 5'd3) &&
                            ((x[3:0] == 4'd6) || (x[3:0] == 4'd13)))
                            bg_w = 12'hCFF;
                    end
                end
            end

            // 双铜喷嘴右半段 (x=1204..1217)
            if ((x < 11'd1218) && (((y >= 10'd352) && (y < 10'd362)) || ((y >= 10'd388) && (y < 10'd398)))) begin
                bg_w = ((y == 10'd354) || (y == 10'd355) || (y == 10'd390) || (y == 10'd391)) ? 12'hEB6 : 12'hB73;
            end
        end

        // ====================================================================
        // 4) 玻璃展窗内侧的喷嘴延伸段 + 3px 外边框 + 斜角反光 (仅边界置 opaque)
        // ====================================================================
        else if ((y >= 10'd104) && (y < g_bot_r) && (x >= 11'd76) && (x < 11'd1204)) begin
            // 伸入展窗的铜喷嘴头 (x=1194..1203) + 雾化发光嘴 (x=1190..1193)
            if (((y >= 10'd352) && (y < 10'd362)) || ((y >= 10'd388) && (y < 10'd398))) begin
                if (x >= 11'd1194) begin
                    opaque_w = 1'b1;
                    bg_w = ((y == 10'd354) || (y == 10'd355) || (y == 10'd390) || (y == 10'd391)) ? 12'hEB6 : 12'hB73;
                end else if (humid_on && (x >= 11'd1190) &&
                             (((y >= 10'd354) && (y < 10'd360)) || ((y >= 10'd390) && (y < 10'd396)))) begin
                    opaque_w = 1'b1;
                    bg_w = 12'h9FE;
                end
            end
            // 3px 玻璃展窗外框
            else if ((x < 11'd79) || (x >= 11'd1201) || (y < 10'd107) || (y >= g_bot_r - 10'd3)) begin
                opaque_w = 1'b1;
                bg_w = any_alarm ? (frame_cnt[3] ? c_err : 12'h921)
                                 : (theme_light ? 12'h678 : 12'h368);
            end
            // 1px 内侧玻璃高光框
            else if ((x == 11'd80) || (x == 11'd1199) || (y == 10'd108) || (y == g_bot_r - 10'd5)) begin
                if (x[0] ^ y[0]) begin
                    opaque_w = 1'b1;
                    bg_w = 12'h9DF;
                end
            end
        end

        // ====================================================================
        // 5) 底部金属控制底座 (y = g_bot_r..719) + 三联嵌入式 VFD/LCD 面板
        // ====================================================================
        else if (y >= g_bot_r) begin
            opaque_w = 1'b1;
            if (y < g_bot_r + 10'd2)       bg_w = c_base_edge;
            else if (y < g_bot_r + 10'd16) bg_w = c_base_0;
            else if (y < g_bot_r + 10'd52) bg_w = c_base_1;
            else                           bg_w = c_base_2;

            // 识别 3 个面板列 (bx = 56, 450, 844, bw = 374)
            if ((x >= 11'd56) && (x < 11'd1218) &&
                ((x < 11'd430) || ((x >= 11'd450) && (x < 11'd824)) || (x >= 11'd844))) begin
                if (x < 11'd430) begin
                    pan_i = 2'd0; bx = 11'd56;  p_col = c_ch_temp; p_hi = t_high; p_lo = t_low; p_fault_ch = t_fault;
                    ps0 = s0_t_r; ps1 = s1_t_r; pcur = cur_t_r; pmhi = mhi_t_r; pmlo = mlo_t_r;
                end else if (x < 11'd824) begin
                    pan_i = 2'd1; bx = 11'd450; p_col = c_ch_humi; p_hi = h_high; p_lo = h_low; p_fault_ch = h_fault;
                    ps0 = s0_h_r; ps1 = s1_h_r; pcur = cur_h_r; pmhi = mhi_h_r; pmlo = mlo_h_r;
                end else begin
                    pan_i = 2'd2; bx = 11'd844; p_col = c_ch_lux;  p_hi = l_high; p_lo = l_low; p_fault_ch = l_fault;
                    ps0 = s0_l_r; ps1 = s1_l_r; pcur = cur_l_r; pmhi = mhi_l_r; pmlo = mlo_l_r;
                end
                p_bad   = p_fault_ch || p_hi || p_lo;
                tag_col = p_fault_ch ? c_err : (p_hi ? c_hi : (p_lo ? c_lo : c_ok));
                dx      = x - bx;

                if (home_hud_compact) begin
                    // ---- 极简底座模式 (by = 680, bh = 32) ----
                    by = g_bot_r + 10'd8;
                    if ((y >= by) && (y < by + 10'd32)) begin
                        dy = y - by;
                        if ((dx < 11'd2) || (dx >= 11'd372) || (dy < 10'd2) || (dy >= 10'd30))
                            bg_w = p_bad ? c_err : c_panel_bdr;
                        else begin
                            bg_w = p_bad ? c_panel_bad : c_panel_bg;
                            // 紧致 12x20 2-bit AA 图标 (dx=12..23, dy=6..25)
                            if ((dx >= 11'd12) && (dx < 11'd24) && (dy >= 10'd6) && (dy < 10'd26)) begin
                                ch_w = (pan_i == 2'd0) ? 8'h01 : (pan_i == 2'd1) ? 8'h02 : 8'h03;
                                fcol_w = dx - 11'd12; frow_w = dy - 10'd6;
                                txt_hd_w = 1'b1; txt_en_w = 1'b1; txt_rgb_w = p_col;
                            end
                            // 通道名 (中文 16x16 或 英文 8x12 AA, dx=30..61)
                            else if (lang_zh && (dx >= 11'd30) && (dx < 11'd62) && (dy >= 10'd8) && (dy < 10'd24)) begin
                                fcol_w = (dx - 11'd30) & 4'd15; zh_row_w = dy - 10'd8;
                                txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = p_col;
                                if (pan_i == 2'd0)      zh_w = ((dx - 11'd30) >= 11'd16) ? ZH_DU   : ZH_WEN2;
                                else if (pan_i == 2'd1) zh_w = ((dx - 11'd30) >= 11'd16) ? ZH_DU   : ZH_SHI3;
                                else                    zh_w = ((dx - 11'd30) >= 11'd16) ? ZH_ZHAO : ZH_GUANG;
                            end else if (!lang_zh && (dx >= 11'd30) && (dx < 11'd62) && (dy >= 10'd10) && (dy < 10'd22)) begin
                                cpos = (dx - 11'd30) >> 3; fcol_w = {1'b0, (dx - 11'd30) & 3'd7}; frow_w = dy - 10'd10;
                                txt_en_w = 1'b1; txt_rgb_w = p_col;
                                case ({pan_i, cpos[1:0]})
                                    4'b00_00: ch_w="T"; 4'b00_01: ch_w="E"; 4'b00_10: ch_w="M"; 4'b00_11: ch_w="P";
                                    4'b01_00: ch_w="H"; 4'b01_01: ch_w="U"; 4'b01_10: ch_w="M"; 4'b01_11: ch_w="I";
                                    4'b10_00: ch_w="L"; 4'b10_01: ch_w="U"; 4'b10_10: ch_w="X"; default: ch_w=" ";
                                endcase
                            end
                            // 紧致 12x20 2-bit AA 实测数值 (dx=74..169, dy=6..25 -> 8 chars x 12 = 96px)
                            else if ((dx >= 11'd74) && (dx < 11'd170) && (dy >= 10'd6) && (dy < 10'd26)) begin
                                dm12   = divmod12(dx - 11'd74);
                                cpos   = {2'd0, dm12[7:4]};
                                fcol_w = dm12[3:0];
                                frow_w = dy - 10'd6;
                                txt_hd_w = 1'b1; txt_en_w = 1'b1; txt_rgb_w = p_bad ? c_hi : c_val_txt;
                                if (p_fault_ch) begin
                                    case (cpos) 6'd0,6'd1,6'd2,6'd4: ch_w="-"; 6'd3: ch_w="."; default: ch_w=" "; endcase
                                end else if (pan_i == 2'd0) begin
                                    case (cpos)
                                        6'd0: ch_w=t_neg?"-":" ";
                                        6'd1: ch_w=(t_d2==4'd0)?" ":(8'h30+{4'd0,t_d2});
                                        6'd2: ch_w=8'h30+{4'd0,t_d1}; 6'd3: ch_w=".";
                                        6'd4: ch_w=8'h30+{4'd0,t_d0}; 6'd5: ch_w=" "; 6'd6: ch_w="C"; default: ch_w=" ";
                                    endcase
                                end else if (pan_i == 2'd1) begin
                                    case (cpos)
                                        6'd0: ch_w=(h_d3==4'd0)?" ":(8'h30+{4'd0,h_d3});
                                        6'd1: ch_w=(h_d3==4'd0 && h_d2==4'd0)?" ":(8'h30+{4'd0,h_d2});
                                        6'd2: ch_w=8'h30+{4'd0,h_d1}; 6'd3: ch_w=".";
                                        6'd4: ch_w=8'h30+{4'd0,h_d0}; 6'd5: ch_w=" "; 6'd6: ch_w="%"; default: ch_w=" ";
                                    endcase
                                end else begin
                                    case (cpos)
                                        6'd0: ch_w=(l_d3==4'd0)?" ":(8'h30+{4'd0,l_d3});
                                        6'd1: ch_w=(l_d3==4'd0 && l_d2==4'd0)?" ":(8'h30+{4'd0,l_d2});
                                        6'd2: ch_w=(l_d3==4'd0 && l_d2==4'd0 && l_d1==4'd0)?" ":(8'h30+{4'd0,l_d1});
                                        6'd3: ch_w=8'h30+{4'd0,l_d0}; 6'd4: ch_w=" "; 6'd5: ch_w="L"; 6'd6: ch_w="X"; default: ch_w=" ";
                                    endcase
                                end
                            end
                            // 安全区间文本 [min-max] (8x12 AA, dx=206..309, dy=10..21)
                            else if ((dx >= 11'd206) && (dx < 11'd310) && (dy >= 10'd10) && (dy < 10'd22)) begin
                                cpos = (dx - 11'd206) >> 3; fcol_w = {1'b0, (dx - 11'd206) & 3'd7}; frow_w = dy - 10'd10;
                                txt_en_w = 1'b1; txt_rgb_w = c_sub_txt;
                                if (pan_i == 2'd0) begin
                                    case (cpos)
                                        6'd0: ch_w="["; 6'd1: ch_w=tmin_neg?"-":((tmin_d2==4'd0)?" ":(8'h30+{4'd0,tmin_d2}));
                                        6'd2: ch_w=8'h30+{4'd0,tmin_d1}; 6'd3: ch_w="."; 6'd4: ch_w=8'h30+{4'd0,tmin_d0};
                                        6'd5: ch_w="-";
                                        6'd6: ch_w=tmax_neg?"-":((tmax_d2==4'd0)?" ":(8'h30+{4'd0,tmax_d2}));
                                        6'd7: ch_w=8'h30+{4'd0,tmax_d1}; 6'd8: ch_w="."; 6'd9: ch_w=8'h30+{4'd0,tmax_d0};
                                        6'd10: ch_w="C"; 6'd11: ch_w="]"; default: ch_w=" ";
                                    endcase
                                end else if (pan_i == 2'd1) begin
                                    case (cpos)
                                        6'd0: ch_w="["; 6'd1: ch_w=(hmin_d2==4'd0)?" ":(8'h30+{4'd0,hmin_d2});
                                        6'd2: ch_w=8'h30+{4'd0,hmin_d1}; 6'd3: ch_w="-";
                                        6'd4: ch_w=(hmax_d2==4'd0)?" ":(8'h30+{4'd0,hmax_d2});
                                        6'd5: ch_w=8'h30+{4'd0,hmax_d1}; 6'd6: ch_w="%"; 6'd7: ch_w="]"; default: ch_w=" ";
                                    endcase
                                end else begin
                                    case (cpos)
                                        6'd0: ch_w="["; 6'd1: ch_w=(lmin_d2==4'd0)?" ":(8'h30+{4'd0,lmin_d2});
                                        6'd2: ch_w=8'h30+{4'd0,lmin_d1}; 6'd3: ch_w=8'h30+{4'd0,lmin_d0}; 6'd4: ch_w="-";
                                        6'd5: ch_w=(lmax_d2==4'd0)?" ":(8'h30+{4'd0,lmax_d2});
                                        6'd6: ch_w=8'h30+{4'd0,lmax_d1}; 6'd7: ch_w=8'h30+{4'd0,lmax_d0}; 6'd8: ch_w="]"; default: ch_w=" ";
                                    endcase
                                end
                            end
                            // 状态短签: 中文 "离线"/"偏高"/"偏低"/"正常" (dx=330..361, dy=8..23); 英文 OK/HI/LO/ERR
                            else if (lang_zh && (dx >= 11'd330) && (dx < 11'd362) && (dy >= 10'd8) && (dy < 10'd24)) begin
                                fcol_w = (dx - 11'd330) & 4'd15; zh_row_w = dy - 10'd8;
                                txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = tag_col;
                                if (p_fault_ch) zh_w = ((dx - 11'd330) >= 11'd16) ? ZH_XIAN  : ZH_LI;
                                else if (p_hi)  zh_w = ((dx - 11'd330) >= 11'd16) ? ZH_GAO2  : ZH_PIAN;
                                else if (p_lo)  zh_w = ((dx - 11'd330) >= 11'd16) ? ZH_DI    : ZH_PIAN;
                                else            zh_w = ((dx - 11'd330) >= 11'd16) ? ZH_CHANG : ZH_ZHENG;
                            end else if (!lang_zh && (dx >= 11'd336) && (dx < 11'd360) && (dy >= 10'd10) && (dy < 10'd22)) begin
                                cpos = (dx - 11'd336) >> 3; fcol_w = {1'b0, dx[2:0]}; frow_w = dy - 10'd10;
                                txt_en_w = 1'b1; txt_rgb_w = tag_col;
                                if (p_fault_ch)        case (cpos) 6'd0: ch_w="E"; 6'd1: ch_w="R"; 6'd2: ch_w="R"; default: ch_w=" "; endcase
                                else if (p_hi)         case (cpos) 6'd0: ch_w="H"; 6'd1: ch_w="I"; default: ch_w=" "; endcase
                                else if (p_lo)         case (cpos) 6'd0: ch_w="L"; 6'd1: ch_w="O"; default: ch_w=" "; endcase
                                else                   case (cpos) 6'd0: ch_w="O"; 6'd1: ch_w="K"; default: ch_w=" "; endcase
                            end
                        end
                    end
                end else begin
                    // ---- 标准底座模式 (by = 632, bh = 78) ----
                    by = g_bot_r + 10'd10;
                    if ((y >= by) && (y < by + 10'd78)) begin
                        dy = y - by;
                        if (dx < 11'd5)
                            bg_w = p_bad ? c_err : p_col;
                        else if ((dx >= 11'd372) || (dy < 10'd2) || (dy >= 10'd76))
                            bg_w = p_bad ? (frame_cnt[3] ? c_err : 12'h821) : c_panel_bdr;
                        else begin
                            bg_w = p_bad ? c_panel_bad : c_panel_bg;

                            // 紧致 12x20 2-bit AA 通道图标 (dx=14..25, dy=6..25)
                            if ((dx >= 11'd14) && (dx < 11'd26) && (dy >= 10'd6) && (dy < 10'd26)) begin
                                ch_w = (pan_i == 2'd0) ? 8'h01 : (pan_i == 2'd1) ? 8'h02 : 8'h03;
                                fcol_w = dx - 11'd14; frow_w = dy - 10'd6;
                                txt_hd_w = 1'b1; txt_en_w = 1'b1; txt_rgb_w = p_col;
                            end
                            // 通道名: 中文 "温度"/"湿度"/"光照" (dx=32..63, dy=8..23) / 英文 TEMP/HUMI/LUX
                            else if (lang_zh && (dx >= 11'd32) && (dx < 11'd64) && (dy >= 10'd8) && (dy < 10'd24)) begin
                                fcol_w = (dx - 11'd32) & 4'd15; zh_row_w = dy - 10'd8;
                                txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = p_col;
                                if (pan_i == 2'd0)      zh_w = ((dx - 11'd32) >= 11'd16) ? ZH_DU   : ZH_WEN2;
                                else if (pan_i == 2'd1) zh_w = ((dx - 11'd32) >= 11'd16) ? ZH_DU   : ZH_SHI3;
                                else                    zh_w = ((dx - 11'd32) >= 11'd16) ? ZH_ZHAO : ZH_GUANG;
                            end else if (!lang_zh && (dx >= 11'd32) && (dx < 11'd64) && (dy >= 10'd10) && (dy < 10'd22)) begin
                                cpos = (dx - 11'd32) >> 3; fcol_w = {1'b0, (dx - 11'd32) & 3'd7}; frow_w = dy - 10'd10;
                                txt_en_w = 1'b1; txt_rgb_w = p_col;
                                case ({pan_i, cpos[1:0]})
                                    4'b00_00: ch_w="T"; 4'b00_01: ch_w="E"; 4'b00_10: ch_w="M"; 4'b00_11: ch_w="P";
                                    4'b01_00: ch_w="H"; 4'b01_01: ch_w="U"; 4'b01_10: ch_w="M"; 4'b01_11: ch_w="I";
                                    4'b10_00: ch_w="L"; 4'b10_01: ch_w="U"; 4'b10_10: ch_w="X"; default: ch_w=" ";
                                endcase
                            end
                            // 状态签: 中文 "离线"/"偏高"/"偏低"/"正常" (dx=184..215, dy=8..23); 英文 SAFE/HIGH!/LOW!/FAULT
                            else if (lang_zh && (dx >= 11'd184) && (dx < 11'd216) && (dy >= 10'd8) && (dy < 10'd24)) begin
                                fcol_w = (dx - 11'd184) & 4'd15; zh_row_w = dy - 10'd8;
                                txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = tag_col;
                                if (p_fault_ch) zh_w = ((dx - 11'd184) >= 11'd16) ? ZH_XIAN  : ZH_LI;
                                else if (p_hi)  zh_w = ((dx - 11'd184) >= 11'd16) ? ZH_GAO2  : ZH_PIAN;
                                else if (p_lo)  zh_w = ((dx - 11'd184) >= 11'd16) ? ZH_DI    : ZH_PIAN;
                                else            zh_w = ((dx - 11'd184) >= 11'd16) ? ZH_CHANG : ZH_ZHENG;
                            end else if (!lang_zh && (dx >= 11'd184) && (dx < 11'd224) && (dy >= 10'd10) && (dy < 10'd22)) begin
                                cpos = (dx - 11'd184) >> 3; fcol_w = {1'b0, dx[2:0]}; frow_w = dy - 10'd10;
                                txt_en_w = 1'b1; txt_rgb_w = tag_col;
                                if (p_fault_ch)   case (cpos) 6'd0: ch_w="F"; 6'd1: ch_w="A"; 6'd2: ch_w="U"; 6'd3: ch_w="L"; 6'd4: ch_w="T"; default: ch_w=" "; endcase
                                else if (p_hi)    case (cpos) 6'd0: ch_w="H"; 6'd1: ch_w="I"; 6'd2: ch_w="G"; 6'd3: ch_w="H"; 6'd4: ch_w="!"; default: ch_w=" "; endcase
                                else if (p_lo)    case (cpos) 6'd0: ch_w="L"; 6'd1: ch_w="O"; 6'd2: ch_w="W"; 6'd3: ch_w="!"; default: ch_w=" "; endcase
                                else              case (cpos) 6'd0: ch_w="S"; 6'd1: ch_w="A"; 6'd2: ch_w="F"; 6'd3: ch_w="E"; default: ch_w=" "; endcase
                            end
                            // 紧致 12x20 2-bit AA 实测大数值 (dx=14..109, dy=31..50 -> 8 chars x 12 = 96px)
                            else if ((dx >= 11'd14) && (dx < 11'd110) && (dy >= 10'd31) && (dy < 10'd51)) begin
                                dm12   = divmod12(dx - 11'd14);
                                cpos   = {2'd0, dm12[7:4]};
                                fcol_w = dm12[3:0];
                                frow_w = dy - 10'd31;
                                txt_hd_w = 1'b1; txt_en_w = 1'b1; txt_rgb_w = p_bad ? c_hi : c_val_txt;
                                if (p_fault_ch) begin
                                    case (cpos) 6'd0,6'd1,6'd2,6'd4: ch_w="-"; 6'd3: ch_w="."; default: ch_w=" "; endcase
                                end else if (pan_i == 2'd0) begin
                                    case (cpos)
                                        6'd0: ch_w=t_neg?"-":" ";
                                        6'd1: ch_w=(t_d2==4'd0)?" ":(8'h30+{4'd0,t_d2});
                                        6'd2: ch_w=8'h30+{4'd0,t_d1}; 6'd3: ch_w=".";
                                        6'd4: ch_w=8'h30+{4'd0,t_d0}; 6'd5: ch_w=" "; 6'd6: ch_w="C"; default: ch_w=" ";
                                    endcase
                                end else if (pan_i == 2'd1) begin
                                    case (cpos)
                                        6'd0: ch_w=(h_d3==4'd0)?" ":(8'h30+{4'd0,h_d3});
                                        6'd1: ch_w=(h_d3==4'd0 && h_d2==4'd0)?" ":(8'h30+{4'd0,h_d2});
                                        6'd2: ch_w=8'h30+{4'd0,h_d1}; 6'd3: ch_w=".";
                                        6'd4: ch_w=8'h30+{4'd0,h_d0}; 6'd5: ch_w=" "; 6'd6: ch_w="%"; default: ch_w=" ";
                                    endcase
                                end else begin
                                    case (cpos)
                                        6'd0: ch_w=(l_d3==4'd0)?" ":(8'h30+{4'd0,l_d3});
                                        6'd1: ch_w=(l_d3==4'd0 && l_d2==4'd0)?" ":(8'h30+{4'd0,l_d2});
                                        6'd2: ch_w=(l_d3==4'd0 && l_d2==4'd0 && l_d1==4'd0)?" ":(8'h30+{4'd0,l_d1});
                                        6'd3: ch_w=8'h30+{4'd0,l_d0}; 6'd4: ch_w=" "; 6'd5: ch_w="L"; 6'd6: ch_w="X"; default: ch_w=" ";
                                    endcase
                                end
                            end
                            // 216px 安全区间标尺 (dx=14..229, dy=60..71)
                            else if ((dx >= 11'd14) && (dx < 11'd230) && (dy >= 10'd60) && (dy < 10'd72)) begin
                                if (!p_fault_ch && (dx - 11'd14 + 11'd2 >= {3'd0, pcur}) && (dx - 11'd14 <= {3'd0, pcur} + 11'd2))
                                    bg_w = p_bad ? c_err : c_val_txt;
                                else if ((dy >= 10'd61) && (dy < 10'd71) && ((dx - 11'd14 == {3'd0, ps0}) || (dx - 11'd14 == {3'd0, ps0} + 11'd1)))
                                    bg_w = c_lo;
                                else if ((dy >= 10'd61) && (dy < 10'd71) && ((dx - 11'd14 == {3'd0, ps1}) || (dx - 11'd14 == {3'd0, ps1} + 11'd1)))
                                    bg_w = c_err;
                                else if ((dy >= 10'd63) && (dy < 10'd69)) begin
                                    if ((dx - 11'd14 >= {3'd0, ps0}) && (dx - 11'd14 <= {3'd0, ps1}))
                                        bg_w = theme_light ? 12'h7DA : 12'h164;
                                    else
                                        bg_w = c_track_bg;
                                end
                            end
                            // 右侧 122x58 迷你示波窗 (dx=242..363, dy=10..67)
                            else if ((dx >= 11'd242) && (dx < 11'd364) && (dy >= 10'd10) && (dy < 10'd68)) begin
                                if ((dx == 11'd242) || (dx == 11'd363) || (dy == 10'd10) || (dy == 10'd67))
                                    bg_w = c_mini_scope_bdr;
                                else begin
                                    bg_w = c_mini_scope_bg;
                                    if ((dy - 10'd10 >= {4'd0, pmhi}) && (dy - 10'd10 <= {4'd0, pmlo}))
                                        bg_w = theme_light ? 12'hDFE : 12'h022;
                                    if ((dy - 10'd10 == {4'd0, pmhi}) && dx[2])
                                        bg_w = c_err;
                                    else if ((dy - 10'd10 == {4'd0, pmlo}) && dx[2])
                                        bg_w = c_lo;
                                    if (!p_fault_ch && (dx >= 11'd244) && (dx < 11'd362)) begin
                                        in_mscope_w  = 1'b1;
                                        mscope_ch_w  = pan_i;
                                        mscope_dy_w  = dy - 10'd10;
                                        mscope_col_w = p_bad ? c_err : p_col;
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    // ------------------------------------------------------------------------
    // 5. Stage 1 寄存 -> 共享 2-bit AA 字库查表 -> Stage 3 合成输出
    // ------------------------------------------------------------------------
    reg        opaque_s1, opaque_s2;
    reg [11:0] bg_s1, bg_s2;
    reg        txt_en_s1, txt_en_s2;
    reg        txt_hd_s1, txt_hd_s2;
    reg        txt_zh_s1, txt_zh_s2;
    reg [7:0]  ch_s1;
    reg [8:0]  zh_s1;
    reg [4:0]  frow_s1;
    reg [3:0]  zh_row_s1_r;
    reg [3:0]  fcol_s1, fcol_s2;
    reg [11:0] txt_rgb_s1, txt_rgb_s2;
    reg        in_mscope_s1;
    reg [1:0]  mscope_ch_s1;
    reg [5:0]  mscope_dy_s1;
    reg [11:0] mscope_col_s1;

    assign font_ch_s1  = ch_s1;
    assign font_row_s1 = frow_s1;
    assign zh_id_s1    = zh_s1;
    assign zh_row_s1   = zh_row_s1_r;

    wire [1:0] aa_sm_s2 = font_sm_s2[{3'd7 - fcol_s2[2:0], 1'b0} +: 2];
    wire [1:0] aa_lg_s2 = font_lg_s2[{4'd11 - fcol_s2, 1'b0} +: 2];
    wire [1:0] aa_zh_s2 = font_zh_s2[4'd15 - fcol_s2] ? 2'd3 : 2'd0;
    wire [1:0] aa_s2    = txt_en_s2 ? (txt_zh_s2 ? aa_zh_s2 : (txt_hd_s2 ? aa_lg_s2 : aa_sm_s2)) : 2'd0;

    // Stage 1 历史波形点命中计算（t_cur_q/h_cur_q/l_cur_q 在 Stage 1 已同步到达）
    wire [7:0] mscope_q_s1 = (mscope_ch_s1 == 2'd0) ? t_cur_q :
                             (mscope_ch_s1 == 2'd1) ? h_cur_q : l_cur_q;
    wire [5:0] mscope_py_s1 = 6'd54 - scale52(mscope_q_s1);
    wire       mscope_hit_s1 = in_mscope_s1 &&
                               ((mscope_dy_s1 == mscope_py_s1) || (mscope_dy_s1 == mscope_py_s1 + 6'd1));

    always @(posedge pix_clk) begin
        if (pix_rst) begin
            opaque_s1     <= 1'b0;  opaque_s2     <= 1'b0;
            bg_s1         <= 12'h0; bg_s2         <= 12'h0;
            txt_en_s1     <= 1'b0;  txt_en_s2     <= 1'b0;
            txt_hd_s1     <= 1'b0;  txt_hd_s2     <= 1'b0;
            txt_zh_s1     <= 1'b0;  txt_zh_s2     <= 1'b0;
            ch_s1         <= 8'h20; zh_s1         <= 9'd0;
            frow_s1       <= 5'd0;  zh_row_s1_r   <= 4'd0;
            fcol_s1       <= 4'd0;  fcol_s2       <= 4'd0;
            txt_rgb_s1    <= 12'h0; txt_rgb_s2    <= 12'h0;
            in_mscope_s1  <= 1'b0;  mscope_ch_s1  <= 2'd0;
            mscope_dy_s1  <= 6'd0;  mscope_col_s1 <= 12'h0;
            chassis_opaque_s3 <= 1'b0;
            chassis_rgb_s3    <= 12'h0;
        end else begin
            // Stage 0 -> Stage 1
            opaque_s1     <= opaque_w;
            bg_s1         <= bg_w;
            txt_en_s1     <= txt_en_w;
            txt_hd_s1     <= txt_hd_w;
            txt_zh_s1     <= txt_zh_w;
            ch_s1         <= ch_w;
            zh_s1         <= zh_w;
            frow_s1       <= frow_w;
            zh_row_s1_r   <= zh_row_w;
            fcol_s1       <= fcol_w;
            txt_rgb_s1    <= txt_rgb_w;
            in_mscope_s1  <= in_mscope_w;
            mscope_ch_s1  <= mscope_ch_w;
            mscope_dy_s1  <= mscope_dy_w;
            mscope_col_s1 <= mscope_col_w;

            // Stage 1 -> Stage 2
            opaque_s2     <= opaque_s1;
            bg_s2         <= mscope_hit_s1 ? mscope_col_s1 : bg_s1;
            txt_en_s2     <= txt_en_s1;
            txt_hd_s2     <= txt_hd_s1;
            txt_zh_s2     <= txt_zh_s1;
            fcol_s2       <= fcol_s1;
            txt_rgb_s2    <= txt_rgb_s1;

            // Stage 2 -> Stage 3
            chassis_opaque_s3 <= opaque_s2;
            chassis_rgb_s3    <= blend_aa(bg_s2, txt_rgb_s2, aa_s2);
        end
    end

endmodule

`default_nettype wire
