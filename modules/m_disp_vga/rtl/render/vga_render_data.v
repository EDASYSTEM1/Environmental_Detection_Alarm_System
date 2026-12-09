// ============================================================================
//  modules/m_disp_vga/rtl/render/vga_render_data.v
//  界面 2 (02 DATA · 全高 720px 四视图区间示波器与警戒线编辑高亮)
//
//  3 级像素流水线（S0 几何/文字/读地址 -> S1 与 history_buf 同拍对齐
//  -> S2 共享波形判定 + font_rom 查表 -> S3 合成输出 data_rgb）。
//  零组合除法、零乘法器：ALL 视图 768px=256*3 用像素模 3 计数器，
//  DETAIL 视图 1024px=256*4 用纯位移，4x 主读数用纯位移。
// ============================================================================
`default_nettype none

module vga_render_data (
    input  wire        pix_clk,
    input  wire        pix_rst,
    input  wire [10:0] x,
    input  wire [9:0]  y,
    input  wire [1:0]  data_view,       // 0=ALL, 1=TEMP, 2=HUMI, 3=LUX
    input  wire        edit_mode,
    input  wire [2:0]  edit_slot,       // 0..5, 6=STEP
    input  wire [2:0]  edit_step_idx,   // 0=10, 1=5, 2=1, 3=0.5, 4=0.1
    input  wire [2:0]  fault_detail,    // {lux_fault, humi_fault, temp_fault}
    input  wire [5:0]  alarm_detail,    // {l_low, l_high, h_low, h_high, t_low, t_high}
    input  wire [5:0]  frame_cnt,
    input  wire        theme_light,
    input  wire        lang_zh,

    // 来自 vga_history_buf（Stage 1 同步到达）
    output wire [7:0]  scope_rd_idx,
    input  wire [7:0]  t_cur_q, t_prev_q,
    input  wire [7:0]  h_cur_q, h_prev_q,
    input  wire [7:0]  l_cur_q, l_prev_q,
    input  wire [7:0]  q_t_min, q_t_max,
    input  wire [7:0]  q_h_min, q_h_max,
    input  wire [7:0]  q_l_min, q_l_max,

    // 来自 vga_bcd_conv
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
    input  wire        smin_neg,
    input  wire [3:0]  smin_d3, smin_d2, smin_d1, smin_d0,
    input  wire        smax_neg,
    input  wire [3:0]  smax_d3, smax_d2, smax_d1, smax_d0,

    // 调色板
    input  wire [11:0] c_page_bg, c_card_bg, c_card_bad, c_card_border,
    input  wire [11:0] c_grid, c_val_txt, c_sub_txt, c_dim_txt,
    input  wire [11:0] c_ok, c_hi, c_lo, c_warn, c_err,
    input  wire [11:0] c_ch_temp, c_ch_humi, c_ch_lux,
    input  wire [11:0] c_tab_act_border, c_tab_edit_border, c_tab_txt, c_tab_act_txt,
    input  wire [11:0] c_scope_bg, c_scope_safe, c_scope_hi, c_scope_lo, c_scope_dot,
    input  wire [11:0] c_lim_bg, c_lim_edit_bg, c_lim_hi_bg, c_lim_lo_bg,
    input  wire [11:0] c_lim_hi_txt, c_lim_lo_txt, c_lim_edit_txt,
    input  wire [11:0] c_subtab_bg, c_subtab_act_bg, c_edit_ban_bg, c_edit_ban_act,
    input  wire [11:0] c_hint_txt, c_hint_edit,
    // 共享 2-bit 抗锯齿字库 + 16x16 中文字库接口
    output wire [7:0]  font_ch_s1,
    output wire [4:0]  font_row_s1,
    output wire [8:0]  zh_id_s1,
    output wire [3:0]  zh_row_s1,
    input  wire [15:0] font_sm_s2,
    input  wire [23:0] font_lg_s2,
    input  wire [15:0] font_zh_s2,

    output reg  [11:0] data_rgb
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

    // ALL 视图 768px = 256 * 3：用像素同步模 3 计数器消除除法
    reg [1:0] all_div3;
    reg [7:0] all_idx;

    always @(posedge pix_clk) begin
        if (pix_rst) begin
            all_div3 <= 2'd0;
            all_idx  <= 8'd0;
        end else if (x == 11'd399) begin
            all_div3 <= 2'd0;
            all_idx  <= 8'd0;
        end else if ((x >= 11'd400) && (x < 11'd1168)) begin
            if (all_div3 == 2'd2) begin
                all_div3 <= 2'd0;
                all_idx  <= all_idx + 8'd1;
            end else begin
                all_div3 <= all_div3 + 2'd1;
            end
        end
    end

    wire [10:0] det_dx = x - 11'd80;
    assign scope_rd_idx = (data_view == 2'd0)
                        ? ((x >= 11'd400 && x < 11'd1168) ? all_idx : 8'd0)
                        : ((x >= 11'd80  && x < 11'd1104) ? det_dx[9:2] : 8'd0);

    wire t_fault = fault_detail[0];
    wire h_fault = fault_detail[1];
    wire l_fault = fault_detail[2];
    wire t_high  = !t_fault && alarm_detail[0];
    wire t_low   = !t_fault && alarm_detail[1];
    wire h_high  = !h_fault && alarm_detail[2];
    wire h_low   = !h_fault && alarm_detail[3];
    wire l_high  = !l_fault && alarm_detail[4];
    wire l_low   = !l_fault && alarm_detail[5];
    wire blink   = (frame_cnt[3:0] < 4'd10);

    // ========================================================================
    // Stage 0：几何、文字与示波区预译码
    // ========================================================================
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

    reg        in_plot_w;
    reg        is_detail_w;
    reg [1:0]  plot_ch_w;
    reg        plot_ed_hi_w;
    reg        plot_ed_lo_w;
    reg [11:0] plot_col_w;
    reg [9:0]  plot_hpix_w;
    reg [3:0]  plot_xmod_w;
    reg        plot_dot_w;
    reg        plot_grid_w;
    reg        plot_fill_ok_w;

    reg [1:0]  ch_id;
    reg [9:0]  cy;
    reg [9:0]  dy;
    reg [10:0] dx;
    reg [5:0]  cpos;
    reg        ch_hi, ch_lo, ch_fault, ch_bad, ed_hi, ed_lo;
    reg [11:0] ch_col;
    reg [1:0]  st_idx;
    reg        st_act;
    reg        step_ed;
    reg [2:0]  step_pill;
    reg        step_pill_act;

    always @(*) begin
        bg_w           = c_page_bg;
        txt_en_w       = 1'b0;
        txt_hd_w       = 1'b0;
        txt_zh_w       = 1'b0;
        ch_w           = 8'h20;
        zh_w           = ZH_NONE;
        frow_w         = 5'd0;
        zh_row_w       = 4'd0;
        fcol_w         = 4'd0;
        dm12           = 8'd0;
        txt_rgb_w      = c_val_txt;

        in_plot_w      = 1'b0;
        is_detail_w    = 1'b0;
        plot_ch_w      = 2'd0;
        plot_ed_hi_w   = 1'b0;
        plot_ed_lo_w   = 1'b0;
        plot_col_w     = c_ch_temp;
        plot_hpix_w    = 10'd0;
        plot_xmod_w    = 4'd0;
        plot_dot_w     = 1'b0;
        plot_grid_w    = 1'b0;
        plot_fill_ok_w = 1'b0;

        ch_id  = 2'd0; cy = 10'd116; dy = 10'd0; dx = 11'd0; cpos = 6'd0;
        ch_hi  = 1'b0; ch_lo = 1'b0; ch_fault = 1'b0; ch_bad = 1'b0; ed_hi = 1'b0; ed_lo = 1'b0;
        ch_col = c_ch_temp; st_idx = 2'd0; st_act = 1'b0;
        step_ed = 1'b0; step_pill = 3'd7; step_pill_act = 1'b0;

        // --------------------------------------------------------------------
        // 1) 子视图选择条 (x=24..693) + 常驻 STEP 刻度卡 (x=708..919) + 编辑横幅 (x=932..1255)
        // --------------------------------------------------------------------
        if ((y >= 10'd64) && (y < 10'd100)) begin
            if (((x >= 11'd24)  && (x < 11'd184)) ||
                ((x >= 11'd194) && (x < 11'd354)) ||
                ((x >= 11'd364) && (x < 11'd524)) ||
                ((x >= 11'd534) && (x < 11'd694))) begin
                if (x < 11'd184)      begin st_idx = 2'd0; dx = x - 11'd24;  end
                else if (x < 11'd354) begin st_idx = 2'd1; dx = x - 11'd194; end
                else if (x < 11'd524) begin st_idx = 2'd2; dx = x - 11'd364; end
                else                  begin st_idx = 2'd3; dx = x - 11'd534; end
                st_act = (data_view == st_idx);
                if ((dx == 11'd0) || (dx == 11'd159) || (y == 10'd64) || (y == 10'd99) ||
                    (st_act && ((dx == 11'd1) || (dx == 11'd158) || (y == 10'd65) || (y == 10'd98)))) begin
                    bg_w = st_act ? c_tab_act_border : c_card_border;
                end else begin
                    bg_w = st_act ? c_subtab_act_bg : c_subtab_bg;
                    if (lang_zh && (y >= 10'd74) && (y < 10'd90) && (dx >= 11'd48) && (dx < 11'd112)) begin
                        fcol_w    = (dx - 11'd48) & 4'd15;
                        zh_row_w  = y - 10'd74;
                        txt_en_w  = 1'b1;
                        txt_zh_w  = 1'b1;
                        txt_rgb_w = st_act ? c_tab_act_txt : c_tab_txt;
                        cpos      = (dx - 11'd48) >> 4;
                        case ({st_idx, cpos[1:0]})
                            {2'd0, 2'd0}: zh_w = ZH_SHU;   {2'd0, 2'd1}: zh_w = ZH_JU;   {2'd0, 2'd2}: zh_w = ZH_ZONG; {2'd0, 2'd3}: zh_w = ZH_LAN;
                            {2'd1, 2'd0}: zh_w = ZH_WEN2;  {2'd1, 2'd1}: zh_w = ZH_DU;   {2'd1, 2'd2}: zh_w = ZH_QU;   {2'd1, 2'd3}: zh_w = ZH_XIAN;
                            {2'd2, 2'd0}: zh_w = ZH_SHI3;  {2'd2, 2'd1}: zh_w = ZH_DU;   {2'd2, 2'd2}: zh_w = ZH_QU;   {2'd2, 2'd3}: zh_w = ZH_XIAN;
                            {2'd3, 2'd0}: zh_w = ZH_GUANG; {2'd3, 2'd1}: zh_w = ZH_ZHAO; {2'd3, 2'd2}: zh_w = ZH_QU;   {2'd3, 2'd3}: zh_w = ZH_XIAN;
                            default: zh_w = ZH_NONE;
                        endcase
                    end else if (!lang_zh && (y >= 10'd76) && (y < 10'd88) && (dx >= 11'd32) && (dx < 11'd128)) begin
                        cpos      = (dx - 11'd32) >> 3;
                        fcol_w    = {1'b0, dx[2:0]};
                        frow_w    = y - 10'd76;
                        txt_en_w  = 1'b1;
                        txt_rgb_w = st_act ? c_tab_act_txt : c_tab_txt;
                        case (st_idx)
                            2'd0: case (cpos[3:0]) // "ALL OVERVIEW"
                                4'd0: ch_w="A"; 4'd1: ch_w="L"; 4'd2: ch_w="L"; 4'd3: ch_w=" ";
                                4'd4: ch_w="O"; 4'd5: ch_w="V"; 4'd6: ch_w="E"; 4'd7: ch_w="R";
                                4'd8: ch_w="V"; 4'd9: ch_w="I"; 4'd10: ch_w="E"; 4'd11: ch_w="W";
                                default: ch_w=" ";
                            endcase
                            2'd1: case (cpos[3:0]) // "TEMP DETAIL "
                                4'd0: ch_w="T"; 4'd1: ch_w="E"; 4'd2: ch_w="M"; 4'd3: ch_w="P";
                                4'd4: ch_w=" "; 4'd5: ch_w="D"; 4'd6: ch_w="E"; 4'd7: ch_w="T";
                                4'd8: ch_w="A"; 4'd9: ch_w="I"; 4'd10: ch_w="L"; default: ch_w=" ";
                            endcase
                            2'd2: case (cpos[3:0]) // "HUMI DETAIL "
                                4'd0: ch_w="H"; 4'd1: ch_w="U"; 4'd2: ch_w="M"; 4'd3: ch_w="I";
                                4'd4: ch_w=" "; 4'd5: ch_w="D"; 4'd6: ch_w="E"; 4'd7: ch_w="T";
                                4'd8: ch_w="A"; 4'd9: ch_w="I"; 4'd10: ch_w="L"; default: ch_w=" ";
                            endcase
                            default: case (cpos[3:0]) // " LUX DETAIL "
                                4'd1: ch_w="L"; 4'd2: ch_w="U"; 4'd3: ch_w="X"; 4'd4: ch_w=" ";
                                4'd5: ch_w="D"; 4'd6: ch_w="E"; 4'd7: ch_w="T"; 4'd8: ch_w="A";
                                4'd9: ch_w="I"; 4'd10: ch_w="L"; default: ch_w=" ";
                            endcase
                        endcase
                    end
                end
            end else if ((x >= 11'd708) && (x < 11'd920)) begin
                // 常驻 STEP 5 档刻度卡片 (宽 212 px: STEP: [10] [5] [1] [.5] [.1])
                dx      = x - 11'd708;
                step_ed = edit_mode && (edit_slot == 3'd6);
                if ((dx == 11'd0) || (dx == 11'd211) || (y == 10'd64) || (y == 10'd99) ||
                    (step_ed && ((dx == 11'd1) || (dx == 11'd210) || (y == 10'd65) || (y == 10'd98)))) begin
                    bg_w = step_ed ? c_tab_edit_border : c_card_border;
                end else begin
                    bg_w = step_ed ? c_lim_edit_bg : c_subtab_bg;
                    // 识别 5 个刻度胶囊区域
                    if ((y >= 10'd69) && (y < 10'd95)) begin
                        if      ((dx >= 11'd52)  && (dx < 11'd78))  step_pill = 3'd0; // 10
                        else if ((dx >= 11'd81)  && (dx < 11'd103)) step_pill = 3'd1; // 5
                        else if ((dx >= 11'd106) && (dx < 11'd128)) step_pill = 3'd2; // 1
                        else if ((dx >= 11'd131) && (dx < 11'd163)) step_pill = 3'd3; // .5
                        else if ((dx >= 11'd166) && (dx < 11'd198)) step_pill = 3'd4; // .1
                        step_pill_act = (step_pill == edit_step_idx);
                        if (step_pill_act)
                            bg_w = step_ed ? c_tab_edit_border : c_subtab_act_bg;
                    end
                    // 聚焦 SLOT_STEP 时右侧绘制上下微调指示三角 (dx = 201..207)
                    if (step_ed && (dx >= 11'd201) && (dx <= 11'd207)) begin
                        if (((y == 10'd73) && (dx == 11'd204)) ||
                            ((y == 10'd74) && (dx >= 11'd203) && (dx <= 11'd205)) ||
                            ((y == 10'd75) && (dx >= 11'd202) && (dx <= 11'd206)) ||
                            ((y == 10'd88) && (dx >= 11'd202) && (dx <= 11'd206)) ||
                            ((y == 10'd89) && (dx >= 11'd203) && (dx <= 11'd205)) ||
                            ((y == 10'd90) && (dx == 11'd204))) begin
                            bg_w = c_tab_edit_border;
                        end
                    end
                    // 中文 "步进:" 标签 (dx=8..39 为 "步进" y=74..89, dx=40..47 为 ":" y=76..87)
                    if (lang_zh && (dx >= 11'd8) && (dx < 11'd40) && (y >= 10'd74) && (y < 10'd90)) begin
                        fcol_w    = (dx - 11'd8) & 4'd15;
                        zh_row_w  = y - 10'd74;
                        txt_en_w  = 1'b1;
                        txt_zh_w  = 1'b1;
                        txt_rgb_w = step_ed ? c_lim_edit_txt : c_sub_txt;
                        zh_w      = ((dx - 11'd8) >= 11'd16) ? ZH_JIN : ZH_BU2;
                    end
                    // 文字层 (y = 76..87, 8x12 零模糊点阵)
                    else if ((y >= 10'd76) && (y < 10'd88)) begin
                        frow_w = y - 10'd76;
                        if (lang_zh && (dx >= 11'd40) && (dx < 11'd48)) begin // ":"
                            fcol_w    = {1'b0, dx[2:0]};
                            txt_en_w  = 1'b1;
                            txt_rgb_w = step_ed ? c_lim_edit_txt : c_sub_txt;
                            ch_w      = ":";
                        end else if (!lang_zh && (dx >= 11'd8) && (dx < 11'd48)) begin // "STEP:"
                            cpos      = (dx - 11'd8) >> 3;
                            fcol_w    = {1'b0, dx[2:0]};
                            txt_en_w  = 1'b1;
                            txt_rgb_w = step_ed ? c_lim_edit_txt : c_sub_txt;
                            case (cpos[2:0])
                                3'd0: ch_w="S"; 3'd1: ch_w="T"; 3'd2: ch_w="E";
                                3'd3: ch_w="P"; 3'd4: ch_w=":"; default: ch_w=" ";
                            endcase
                        end else if ((dx >= 11'd57) && (dx < 11'd73)) begin // "10"
                            fcol_w    = {1'b0, ((dx - 11'd57) & 3'd7)};
                            txt_en_w  = 1'b1;
                            txt_rgb_w = (edit_step_idx == 3'd0) ? (step_ed ? c_card_bg : c_tab_act_txt) : c_dim_txt;
                            ch_w      = (dx < 11'd65) ? "1" : "0";
                        end else if ((dx >= 11'd88) && (dx < 11'd96)) begin // "5"
                            fcol_w    = {1'b0, dx[2:0]};
                            txt_en_w  = 1'b1;
                            txt_rgb_w = (edit_step_idx == 3'd1) ? (step_ed ? c_card_bg : c_tab_act_txt) : c_dim_txt;
                            ch_w      = "5";
                        end else if ((dx >= 11'd113) && (dx < 11'd121)) begin // "1"
                            fcol_w    = {1'b0, ((dx - 11'd113) & 3'd7)};
                            txt_en_w  = 1'b1;
                            txt_rgb_w = (edit_step_idx == 3'd2) ? (step_ed ? c_card_bg : c_tab_act_txt) : c_dim_txt;
                            ch_w      = "1";
                        end else if ((dx >= 11'd139) && (dx < 11'd155)) begin // ".5"
                            fcol_w    = {1'b0, ((dx - 11'd139) & 3'd7)};
                            txt_en_w  = 1'b1;
                            txt_rgb_w = (edit_step_idx == 3'd3) ? (step_ed ? c_card_bg : c_tab_act_txt) : c_dim_txt;
                            ch_w      = (dx < 11'd147) ? "." : "5";
                        end else if ((dx >= 11'd174) && (dx < 11'd190)) begin // ".1"
                            fcol_w    = {1'b0, ((dx - 11'd174) & 3'd7)};
                            txt_en_w  = 1'b1;
                            txt_rgb_w = (edit_step_idx == 3'd4) ? (step_ed ? c_card_bg : c_tab_act_txt) : c_dim_txt;
                            ch_w      = (dx < 11'd182) ? "." : "1";
                        end
                    end
                end
            end else if ((x >= 11'd932) && (x < 11'd1256)) begin
                dx = x - 11'd932;
                if ((dx <= 11'd1) || (dx >= 11'd322) || (y <= 10'd65) || (y >= 10'd98)) begin
                    bg_w = edit_mode ? c_tab_edit_border : c_card_border;
                end else begin
                    bg_w = edit_mode ? c_edit_ban_act : c_edit_ban_bg;
                    if (lang_zh && (y >= 10'd74) && (y < 10'd90)) begin
                        txt_rgb_w = edit_mode ? c_hint_edit : c_hint_txt;
                        if (edit_mode) begin
                            // "编辑:温上限 上下调 左右切 确认" (240px, dx = 42..281)
                            if ((dx >= 11'd42) && (dx < 11'd74)) begin // "编辑"
                                fcol_w = (dx - 11'd42) & 4'd15; zh_row_w = y - 10'd74;
                                txt_en_w = 1'b1; txt_zh_w = 1'b1;
                                zh_w = ((dx - 11'd42) >= 11'd16) ? ZH_JI : ZH_BIAN;
                            end else if ((dx >= 11'd74) && (dx < 11'd82) && (y >= 10'd76) && (y < 10'd88)) begin // ":"
                                fcol_w = {1'b0, ((dx - 11'd74) & 3'd7)}; frow_w = y - 10'd76;
                                txt_en_w = 1'b1; ch_w = ":";
                            end else if ((dx >= 11'd82) && (dx < 11'd130)) begin // 3 字槽位短名
                                cpos = (dx - 11'd82) >> 4; fcol_w = (dx - 11'd82) & 4'd15; zh_row_w = y - 10'd74;
                                txt_en_w = 1'b1; txt_zh_w = 1'b1;
                                case (edit_slot)
                                    3'd0: case (cpos[1:0]) 2'd0: zh_w=ZH_WEN2;  2'd1: zh_w=ZH_SHANG; 2'd2: zh_w=ZH_XIAN2; default: zh_w=ZH_NONE; endcase
                                    3'd1: case (cpos[1:0]) 2'd0: zh_w=ZH_WEN2;  2'd1: zh_w=ZH_XIA;   2'd2: zh_w=ZH_XIAN2; default: zh_w=ZH_NONE; endcase
                                    3'd2: case (cpos[1:0]) 2'd0: zh_w=ZH_SHI3;  2'd1: zh_w=ZH_SHANG; 2'd2: zh_w=ZH_XIAN2; default: zh_w=ZH_NONE; endcase
                                    3'd3: case (cpos[1:0]) 2'd0: zh_w=ZH_SHI3;  2'd1: zh_w=ZH_XIA;   2'd2: zh_w=ZH_XIAN2; default: zh_w=ZH_NONE; endcase
                                    3'd4: case (cpos[1:0]) 2'd0: zh_w=ZH_GUANG; 2'd1: zh_w=ZH_SHANG; 2'd2: zh_w=ZH_XIAN2; default: zh_w=ZH_NONE; endcase
                                    3'd5: case (cpos[1:0]) 2'd0: zh_w=ZH_GUANG; 2'd1: zh_w=ZH_XIA;   2'd2: zh_w=ZH_XIAN2; default: zh_w=ZH_NONE; endcase
                                    default: case (cpos[1:0]) 2'd0: zh_w=ZH_BU2; 2'd1: zh_w=ZH_JIN; 2'd2: zh_w=ZH_DANG2; default: zh_w=ZH_NONE; endcase
                                endcase
                            end else if ((dx >= 11'd138) && (dx < 11'd186)) begin // "上下调"
                                cpos = (dx - 11'd138) >> 4; fcol_w = (dx - 11'd138) & 4'd15; zh_row_w = y - 10'd74;
                                txt_en_w = 1'b1; txt_zh_w = 1'b1;
                                case (cpos[1:0]) 2'd0: zh_w=ZH_SHANG; 2'd1: zh_w=ZH_XIA; 2'd2: zh_w=ZH_TIAO; default: zh_w=ZH_NONE; endcase
                            end else if ((dx >= 11'd194) && (dx < 11'd242)) begin // "左右切"
                                cpos = (dx - 11'd194) >> 4; fcol_w = (dx - 11'd194) & 4'd15; zh_row_w = y - 10'd74;
                                txt_en_w = 1'b1; txt_zh_w = 1'b1;
                                case (cpos[1:0]) 2'd0: zh_w=ZH_ZUO; 2'd1: zh_w=ZH_YOU2; 2'd2: zh_w=ZH_QIE; default: zh_w=ZH_NONE; endcase
                            end else if ((dx >= 11'd250) && (dx < 11'd282)) begin // "确认"
                                fcol_w = (dx - 11'd250) & 4'd15; zh_row_w = y - 10'd74;
                                txt_en_w = 1'b1; txt_zh_w = 1'b1;
                                zh_w = ((dx - 11'd250) >= 11'd16) ? ZH_REN : ZH_QUE;
                            end
                        end else begin
                            // "按 [BTNC] 键编辑安全阈值" (192px, dx = 66..257)
                            if ((dx >= 11'd66) && (dx < 11'd82)) begin // "按"
                                fcol_w = (dx - 11'd66) & 4'd15; zh_row_w = y - 10'd74;
                                txt_en_w = 1'b1; txt_zh_w = 1'b1; zh_w = ZH_AN3;
                            end else if ((dx >= 11'd82) && (dx < 11'd146) && (y >= 10'd76) && (y < 10'd88)) begin // " [BTNC] "
                                cpos = (dx - 11'd82) >> 3; fcol_w = {1'b0, ((dx - 11'd82) & 3'd7)}; frow_w = y - 10'd76;
                                txt_en_w = 1'b1;
                                case (cpos[2:0]) 3'd1: ch_w="["; 3'd2: ch_w="B"; 3'd3: ch_w="T"; 3'd4: ch_w="N"; 3'd5: ch_w="C"; 3'd6: ch_w="]"; default: ch_w=" "; endcase
                            end else if ((dx >= 11'd146) && (dx < 11'd258)) begin // "键编辑安全阈值"
                                cpos = (dx - 11'd146) >> 4; fcol_w = (dx - 11'd146) & 4'd15; zh_row_w = y - 10'd74;
                                txt_en_w = 1'b1; txt_zh_w = 1'b1;
                                case (cpos[2:0])
                                    3'd0: zh_w=ZH_JIAN2; 3'd1: zh_w=ZH_BIAN; 3'd2: zh_w=ZH_JI; 3'd3: zh_w=ZH_AN;
                                    3'd4: zh_w=ZH_QUAN;  3'd5: zh_w=ZH_YU3;  3'd6: zh_w=ZH_ZHI5; default: zh_w=ZH_NONE;
                                endcase
                            end
                        end
                    end else if (!lang_zh && (y >= 10'd76) && (y < 10'd88) && (dx >= 11'd26) && (dx < 11'd298)) begin
                        cpos      = (dx - 11'd26) >> 3;
                        fcol_w    = {1'b0, ((dx - 11'd26) & 3'd7)};
                        frow_w    = y - 10'd76;
                        txt_en_w  = 1'b1;
                        txt_rgb_w = edit_mode ? c_hint_edit : c_hint_txt;
                        if (edit_mode) begin // "EDIT: X_XXX (U/D ADJ L/R SLT C:OK)" or "EDIT: STEP  ..."
                            case (cpos)
                                6'd0: ch_w="E"; 6'd1: ch_w="D"; 6'd2: ch_w="I"; 6'd3: ch_w="T";
                                6'd4: ch_w=":"; 6'd5: ch_w=" ";
                                6'd6: ch_w = (edit_slot == 3'd6) ? "S" :
                                             (edit_slot < 3'd2)  ? "T" : (edit_slot < 3'd4) ? "H" : "L";
                                6'd7: ch_w = (edit_slot == 3'd6) ? "T" : "_";
                                6'd8: ch_w = (edit_slot == 3'd6) ? "E" : "M";
                                6'd9: ch_w = (edit_slot == 3'd6) ? "P" : (edit_slot[0] ? "I" : "A");
                                6'd10: ch_w = (edit_slot == 3'd6) ? " " : (edit_slot[0] ? "N" : "X");
                                6'd11: ch_w=" "; 6'd12: ch_w="("; 6'd13: ch_w="U"; 6'd14: ch_w="/";
                                6'd15: ch_w="D"; 6'd16: ch_w=" "; 6'd17: ch_w="A"; 6'd18: ch_w="D";
                                6'd19: ch_w="J"; 6'd20: ch_w=" "; 6'd21: ch_w="L"; 6'd22: ch_w="/";
                                6'd23: ch_w="R"; 6'd24: ch_w=" "; 6'd25: ch_w="S"; 6'd26: ch_w="L";
                                6'd27: ch_w="T"; 6'd28: ch_w=" "; 6'd29: ch_w="C"; 6'd30: ch_w=":";
                                6'd31: ch_w="O"; 6'd32: ch_w="K"; 6'd33: ch_w=")";
                                default: ch_w=" ";
                            endcase
                        end else begin // "PRESS [BTNC] TO EDIT SAFETY LIMITS"
                            case (cpos)
                                6'd0: ch_w="P"; 6'd1: ch_w="R"; 6'd2: ch_w="E"; 6'd3: ch_w="S";
                                6'd4: ch_w="S"; 6'd5: ch_w=" "; 6'd6: ch_w="["; 6'd7: ch_w="B";
                                6'd8: ch_w="T"; 6'd9: ch_w="N"; 6'd10: ch_w="C"; 6'd11: ch_w="]";
                                6'd12: ch_w=" "; 6'd13: ch_w="T"; 6'd14: ch_w="O"; 6'd15: ch_w=" ";
                                6'd16: ch_w="E"; 6'd17: ch_w="D"; 6'd18: ch_w="I"; 6'd19: ch_w="T";
                                6'd20: ch_w=" "; 6'd21: ch_w="S"; 6'd22: ch_w="A"; 6'd23: ch_w="F";
                                6'd24: ch_w="E"; 6'd25: ch_w="T"; 6'd26: ch_w="Y"; 6'd27: ch_w=" ";
                                6'd28: ch_w="L"; 6'd29: ch_w="I"; 6'd30: ch_w="M"; 6'd31: ch_w="I";
                                6'd32: ch_w="T"; 6'd33: ch_w="S";
                                default: ch_w=" ";
                            endcase
                        end
                    end
                end
            end
        end

        // --------------------------------------------------------------------
        // 2) VIEW 0: ALL 三路总览 (cy = 116 / 314 / 512, bh = 186)
        // --------------------------------------------------------------------
        else if (data_view == 2'd0) begin
            if ((x >= 11'd24) && (x < 11'd1256) &&
                (((y >= 10'd116) && (y < 10'd302)) ||
                 ((y >= 10'd314) && (y < 10'd500)) ||
                 ((y >= 10'd512) && (y < 10'd698)))) begin
                if (y < 10'd302) begin
                    ch_id = 2'd0; cy = 10'd116; ch_col = c_ch_temp;
                    ch_hi = t_high; ch_lo = t_low; ch_fault = t_fault;
                    ed_hi = edit_mode && (edit_slot == 3'd0);
                    ed_lo = edit_mode && (edit_slot == 3'd1);
                end else if (y < 10'd500) begin
                    ch_id = 2'd1; cy = 10'd314; ch_col = c_ch_humi;
                    ch_hi = h_high; ch_lo = h_low; ch_fault = h_fault;
                    ed_hi = edit_mode && (edit_slot == 3'd2);
                    ed_lo = edit_mode && (edit_slot == 3'd3);
                end else begin
                    ch_id = 2'd2; cy = 10'd512; ch_col = c_ch_lux;
                    ch_hi = l_high; ch_lo = l_low; ch_fault = l_fault;
                    ed_hi = edit_mode && (edit_slot == 3'd4);
                    ed_lo = edit_mode && (edit_slot == 3'd5);
                end
                ch_bad = ch_hi || ch_lo || ch_fault;
                dy     = y - cy;

                bg_w = ch_bad ? c_card_bad : c_card_bg;
                if ((x < 11'd30)) begin
                    bg_w = ch_bad ? c_err : ch_col;
                end else if ((x == 11'd1255) || (dy == 10'd0) || (dy == 10'd185) ||
                             ((ed_hi || ed_lo) && ((x == 11'd1254) || (dy == 10'd1) || (dy == 10'd184)))) begin
                    bg_w = (ed_hi || ed_lo) ? c_tab_edit_border : (ch_bad ? c_err : c_card_border);
                end else begin
                    // 图标 (紧致 12x20 2-bit AA, x=42..53, dy=12..31)
                    if ((x >= 11'd42) && (x < 11'd54) && (dy >= 10'd12) && (dy < 10'd32)) begin
                        dx        = x - 11'd42;
                        frow_w    = dy - 10'd12;
                        fcol_w    = dx[3:0];
                        txt_hd_w  = 1'b1;
                        txt_en_w  = 1'b1;
                        txt_rgb_w = ch_col;
                        ch_w      = (ch_id == 2'd0) ? 8'h01 : (ch_id == 2'd1) ? 8'h02 : 8'h03;
                    end
                    // 通道名: 中文 "温度"/"湿度"/"光照" (x=62..93, dy=14..29) / 英文 TEMP/HUMI/LUX
                    else if (lang_zh && (x >= 11'd62) && (x < 11'd94) && (dy >= 10'd14) && (dy < 10'd30)) begin
                        dx        = x - 11'd62;
                        fcol_w    = dx[3:0];
                        zh_row_w  = dy - 10'd14;
                        txt_en_w  = 1'b1;
                        txt_zh_w  = 1'b1;
                        txt_rgb_w = ch_col;
                        if (ch_id == 2'd0)      zh_w = dx[4] ? ZH_DU   : ZH_WEN2;
                        else if (ch_id == 2'd1) zh_w = dx[4] ? ZH_DU   : ZH_SHI3;
                        else                    zh_w = dx[4] ? ZH_ZHAO : ZH_GUANG;
                    end else if (!lang_zh && (x >= 11'd62) && (x < 11'd110) && (dy >= 10'd12) && (dy < 10'd32)) begin
                        dx        = x - 11'd62;
                        dm12      = divmod12(dx[7:0]);
                        cpos      = {2'd0, dm12[7:4]};
                        fcol_w    = dm12[3:0];
                        frow_w    = dy - 10'd12;
                        txt_hd_w  = 1'b1;
                        txt_en_w  = 1'b1;
                        txt_rgb_w = ch_col;
                        case (ch_id)
                            2'd0: case (cpos[1:0]) 2'd0: ch_w="T"; 2'd1: ch_w="E"; 2'd2: ch_w="M"; 2'd3: ch_w="P"; endcase
                            2'd1: case (cpos[1:0]) 2'd0: ch_w="H"; 2'd1: ch_w="U"; 2'd2: ch_w="M"; 2'd3: ch_w="I"; endcase
                            default: case (cpos[1:0]) 2'd0: ch_w="L"; 2'd1: ch_w="U"; 2'd2: ch_w="X"; default: ch_w=" "; endcase
                        endcase
                    end
                    // 状态标签: 中文 "传感离线"/"数值偏高"/"数值偏低"/"区间正常" (x=244..307, dy=14..29)
                    else if (lang_zh && (x >= 11'd244) && (x < 11'd308) && (dy >= 10'd14) && (dy < 10'd30)) begin
                        dx        = x - 11'd244;
                        fcol_w    = dx[3:0];
                        zh_row_w  = dy - 10'd14;
                        txt_en_w  = 1'b1;
                        txt_zh_w  = 1'b1;
                        txt_rgb_w = ch_fault ? c_err : ch_hi ? c_hi : ch_lo ? c_lo : c_ok;
                        if (ch_fault) begin
                            case (dx[5:4]) 2'd0: zh_w=ZH_CHUAN; 2'd1: zh_w=ZH_GAN; 2'd2: zh_w=ZH_LI; 2'd3: zh_w=ZH_XIAN; endcase
                        end else if (ch_hi) begin
                            case (dx[5:4]) 2'd0: zh_w=ZH_SHU; 2'd1: zh_w=ZH_ZHI5; 2'd2: zh_w=ZH_PIAN; 2'd3: zh_w=ZH_GAO2; endcase
                        end else if (ch_lo) begin
                            case (dx[5:4]) 2'd0: zh_w=ZH_SHU; 2'd1: zh_w=ZH_ZHI5; 2'd2: zh_w=ZH_PIAN; 2'd3: zh_w=ZH_DI; endcase
                        end else begin
                            case (dx[5:4]) 2'd0: zh_w=ZH_QU2; 2'd1: zh_w=ZH_JIAN6; 2'd2: zh_w=ZH_ZHENG; 2'd3: zh_w=ZH_CHANG; endcase
                        end
                    end else if (!lang_zh && (x >= 11'd244) && (x < 11'd316) && (dy >= 10'd16) && (dy < 10'd28)) begin
                        dx        = x - 11'd244;
                        cpos      = dx[6:3];
                        frow_w    = dy - 10'd16;
                        fcol_w    = {1'b0, dx[2:0]};
                        txt_en_w  = 1'b1;
                        txt_rgb_w = ch_fault ? c_err : ch_hi ? c_hi : ch_lo ? c_lo : c_ok;
                        if (ch_fault) begin
                            case (cpos[3:0]) 4'd0: ch_w="F"; 4'd1: ch_w="A"; 4'd2: ch_w="U"; 4'd3: ch_w="L"; 4'd4: ch_w="T"; default: ch_w=" "; endcase
                        end else if (ch_hi) begin
                            case (cpos[3:0]) 4'd0: ch_w="T"; 4'd1: ch_w="O"; 4'd2: ch_w="O"; 4'd3: ch_w=" "; 4'd4: ch_w="H"; 4'd5: ch_w="I"; 4'd6: ch_w="G"; 4'd7: ch_w="H"; 4'd8: ch_w="!"; default: ch_w=" "; endcase
                        end else if (ch_lo) begin
                            case (cpos[3:0]) 4'd0: ch_w="T"; 4'd1: ch_w="O"; 4'd2: ch_w="O"; 4'd3: ch_w=" "; 4'd4: ch_w="L"; 4'd5: ch_w="O"; 4'd6: ch_w="W"; 4'd7: ch_w="!"; default: ch_w=" "; endcase
                        end else begin
                            case (cpos[3:0]) 4'd0: ch_w="I"; 4'd1: ch_w="N"; 4'd2: ch_w=" "; 4'd3: ch_w="R"; 4'd4: ch_w="A"; 4'd5: ch_w="N"; 4'd6: ch_w="G"; 4'd7: ch_w="E"; default: ch_w=" "; endcase
                        end
                    end
                    // 24x40 超大主数值 (2x of 12x20 AA 字库, 7x24=168px -> x=42..209, dy=48..87)
                    else if ((x >= 11'd42) && (x < 11'd210) && (dy >= 10'd48) && (dy < 10'd88)) begin
                        dx        = x - 11'd42;
                        dm12      = divmod12(dx[8:1]);
                        cpos      = {2'd0, dm12[7:4]};
                        fcol_w    = dm12[3:0];
                        frow_w    = (dy - 10'd48) >> 1;
                        txt_hd_w  = 1'b1;
                        txt_en_w  = 1'b1;
                        txt_rgb_w = ch_bad ? c_hi : c_val_txt;
                        if (ch_fault) begin
                            case (cpos[2:0]) 3'd0: ch_w="-"; 3'd1: ch_w="-"; 3'd2: ch_w="-"; 3'd3: ch_w="."; 3'd4: ch_w="-"; default: ch_w=" "; endcase
                        end else if (ch_id == 2'd0) begin // "+25.3 C"
                            case (cpos[2:0])
                                3'd0: ch_w = t_neg ? "-" : "+";
                                3'd1: ch_w = dig(t_d2);
                                3'd2: ch_w = dig(t_d1);
                                3'd3: ch_w = ".";
                                3'd4: ch_w = dig(t_d0);
                                3'd5: ch_w = " ";
                                3'd6: ch_w = "C";
                                default: ch_w = " ";
                            endcase
                        end else if (ch_id == 2'd1) begin // " 55.0 %" or "100.0%"
                            case (cpos[2:0])
                                3'd0: ch_w = (h_d3 != 4'd0) ? dig(h_d3) : " ";
                                3'd1: ch_w = dig(h_d2);
                                3'd2: ch_w = dig(h_d1);
                                3'd3: ch_w = ".";
                                3'd4: ch_w = dig(h_d0);
                                3'd5: ch_w = " ";
                                3'd6: ch_w = "%";
                                default: ch_w = " ";
                            endcase
                        end else begin // "0320 lx"
                            case (cpos[2:0])
                                3'd0: ch_w = dig(l_d3);
                                3'd1: ch_w = dig(l_d2);
                                3'd2: ch_w = dig(l_d1);
                                3'd3: ch_w = dig(l_d0);
                                3'd4: ch_w = " ";
                                3'd5: ch_w = "l";
                                3'd6: ch_w = "x";
                                default: ch_w = " ";
                            endcase
                        end
                    end
                    // 左下 MAX 限值框 (x=42..183, dy=118..165)
                    else if ((x >= 11'd42) && (x < 11'd184) && (dy >= 10'd118) && (dy < 10'd166)) begin
                        dx = x - 11'd42;
                        if ((dx == 11'd0) || (dx == 11'd141) || (dy == 10'd118) || (dy == 10'd165) ||
                            (ed_hi && ((dx == 11'd1) || (dx == 11'd140) || (dy == 10'd119) || (dy == 10'd164)))) begin
                            bg_w = ed_hi ? c_tab_edit_border : c_hi;
                        end else begin
                            bg_w = ed_hi ? c_lim_edit_bg : c_lim_bg;
                            if (lang_zh && (dy >= 10'd120) && (dy < 10'd136) && (dx >= 11'd10) && (dx < 11'd74)) begin
                                txt_rgb_w = ed_hi ? c_lim_edit_txt : c_sub_txt;
                                if (ed_hi) begin
                                    if ((dx < 11'd26) && (dy >= 10'd122) && (dy < 10'd134)) begin
                                        fcol_w = {1'b0, ((dx - 11'd10) & 3'd7)}; frow_w = dy - 10'd122;
                                        txt_en_w = 1'b1; ch_w = (dx < 11'd18) ? 8'h10 : 8'h11;
                                    end else if ((dx >= 11'd30) && (dx < 11'd62)) begin
                                        fcol_w = (dx - 11'd30) & 4'd15; zh_row_w = dy - 10'd120;
                                        txt_en_w = 1'b1; txt_zh_w = 1'b1;
                                        zh_w = ((dx - 11'd30) >= 11'd16) ? ZH_XIAN2 : ZH_SHANG;
                                    end
                                end else begin // "安全上限"
                                    cpos = (dx - 11'd10) >> 4; fcol_w = (dx - 11'd10) & 4'd15; zh_row_w = dy - 10'd120;
                                    txt_en_w = 1'b1; txt_zh_w = 1'b1;
                                    case (cpos[1:0]) 2'd0: zh_w=ZH_AN; 2'd1: zh_w=ZH_QUAN; 2'd2: zh_w=ZH_SHANG; 2'd3: zh_w=ZH_XIAN2; endcase
                                end
                            end else if (!lang_zh && (dy >= 10'd122) && (dy < 10'd134) && (dx >= 11'd10) && (dx < 11'd98)) begin
                                cpos      = (dx - 11'd10) >> 3;
                                fcol_w    = {1'b0, ((dx - 11'd10) & 3'd7)};
                                frow_w    = dy - 10'd122;
                                txt_en_w  = 1'b1;
                                txt_rgb_w = ed_hi ? c_lim_edit_txt : c_sub_txt;
                                case (cpos[3:0])
                                    4'd0: ch_w = ed_hi ? 8'h10 : "U";
                                    4'd1: ch_w = ed_hi ? 8'h11 : "P";
                                    4'd2: ch_w = ed_hi ? " "   : "P";
                                    4'd3: ch_w = ed_hi ? "M"   : "E";
                                    4'd4: ch_w = ed_hi ? "A"   : "R";
                                    4'd5: ch_w = ed_hi ? "X"   : " ";
                                    4'd6: ch_w = ed_hi ? " "   : "M";
                                    4'd7: ch_w = ed_hi ? " "   : "A";
                                    4'd8: ch_w = ed_hi ? " "   : "X";
                                    default: ch_w = " ";
                                endcase
                            end else if ((dy >= 10'd139) && (dy < 10'd159) && (dx >= 11'd12) && (dx < 11'd84)) begin
                                dm12      = divmod12(dx - 11'd12);
                                cpos      = {2'd0, dm12[7:4]};
                                fcol_w    = dm12[3:0];
                                frow_w    = dy - 10'd139;
                                txt_hd_w  = 1'b1;
                                txt_en_w  = 1'b1;
                                txt_rgb_w = ed_hi ? c_val_txt : c_hi;
                                case (ch_id)
                                    2'd0: case (cpos[2:0]) 3'd0: ch_w=tmax_neg?"-":" "; 3'd1: ch_w=dig(tmax_d2); 3'd2: ch_w=dig(tmax_d1); 3'd3: ch_w="."; 3'd4: ch_w=dig(tmax_d0); 3'd5: ch_w="C"; default: ch_w=" "; endcase
                                    2'd1: case (cpos[2:0]) 3'd0: ch_w=dig(hmax_d2); 3'd1: ch_w=dig(hmax_d1); 3'd2: ch_w="."; 3'd3: ch_w=dig(hmax_d0); 3'd4: ch_w="%"; default: ch_w=" "; endcase
                                    default: case (cpos[2:0]) 3'd0: ch_w=dig(lmax_d2); 3'd1: ch_w=dig(lmax_d1); 3'd2: ch_w=dig(lmax_d0); 3'd3: ch_w="l"; 3'd4: ch_w="x"; default: ch_w=" "; endcase
                                endcase
                            end
                        end
                    end
                    // 左下 MIN 限值框 (x=194..335, dy=118..165)
                    else if ((x >= 11'd194) && (x < 11'd336) && (dy >= 10'd118) && (dy < 10'd166)) begin
                        dx = x - 11'd194;
                        if ((dx == 11'd0) || (dx == 11'd141) || (dy == 10'd118) || (dy == 10'd165) ||
                            (ed_lo && ((dx == 11'd1) || (dx == 11'd140) || (dy == 10'd119) || (dy == 10'd164)))) begin
                            bg_w = ed_lo ? c_tab_edit_border : c_lo;
                        end else begin
                            bg_w = ed_lo ? c_lim_edit_bg : c_lim_bg;
                            if (lang_zh && (dy >= 10'd120) && (dy < 10'd136) && (dx >= 11'd10) && (dx < 11'd74)) begin
                                txt_rgb_w = ed_lo ? c_lim_edit_txt : c_sub_txt;
                                if (ed_lo) begin
                                    if ((dx < 11'd26) && (dy >= 10'd122) && (dy < 10'd134)) begin
                                        fcol_w = {1'b0, ((dx - 11'd10) & 3'd7)}; frow_w = dy - 10'd122;
                                        txt_en_w = 1'b1; ch_w = (dx < 11'd18) ? 8'h10 : 8'h11;
                                    end else if ((dx >= 11'd30) && (dx < 11'd62)) begin
                                        fcol_w = (dx - 11'd30) & 4'd15; zh_row_w = dy - 10'd120;
                                        txt_en_w = 1'b1; txt_zh_w = 1'b1;
                                        zh_w = ((dx - 11'd30) >= 11'd16) ? ZH_XIAN2 : ZH_XIA;
                                    end
                                end else begin // "安全下限"
                                    cpos = (dx - 11'd10) >> 4; fcol_w = (dx - 11'd10) & 4'd15; zh_row_w = dy - 10'd120;
                                    txt_en_w = 1'b1; txt_zh_w = 1'b1;
                                    case (cpos[1:0]) 2'd0: zh_w=ZH_AN; 2'd1: zh_w=ZH_QUAN; 2'd2: zh_w=ZH_XIA; 2'd3: zh_w=ZH_XIAN2; endcase
                                end
                            end else if (!lang_zh && (dy >= 10'd122) && (dy < 10'd134) && (dx >= 11'd10) && (dx < 11'd98)) begin
                                cpos      = (dx - 11'd10) >> 3;
                                fcol_w    = {1'b0, ((dx - 11'd10) & 3'd7)};
                                frow_w    = dy - 10'd122;
                                txt_en_w  = 1'b1;
                                txt_rgb_w = ed_lo ? c_lim_edit_txt : c_sub_txt;
                                case (cpos[3:0])
                                    4'd0: ch_w = ed_lo ? 8'h10 : "L";
                                    4'd1: ch_w = ed_lo ? 8'h11 : "O";
                                    4'd2: ch_w = ed_lo ? " "   : "W";
                                    4'd3: ch_w = ed_lo ? "M"   : "E";
                                    4'd4: ch_w = ed_lo ? "I"   : "R";
                                    4'd5: ch_w = ed_lo ? "N"   : " ";
                                    4'd6: ch_w = ed_lo ? " "   : "M";
                                    4'd7: ch_w = ed_lo ? " "   : "I";
                                    4'd8: ch_w = ed_lo ? " "   : "N";
                                    default: ch_w = " ";
                                endcase
                            end else if ((dy >= 10'd139) && (dy < 10'd159) && (dx >= 11'd12) && (dx < 11'd84)) begin
                                dm12      = divmod12(dx - 11'd12);
                                cpos      = {2'd0, dm12[7:4]};
                                fcol_w    = dm12[3:0];
                                frow_w    = dy - 10'd139;
                                txt_hd_w  = 1'b1;
                                txt_en_w  = 1'b1;
                                txt_rgb_w = ed_lo ? c_val_txt : c_lo;
                                case (ch_id)
                                    2'd0: case (cpos[2:0]) 3'd0: ch_w=tmin_neg?"-":" "; 3'd1: ch_w=dig(tmin_d2); 3'd2: ch_w=dig(tmin_d1); 3'd3: ch_w="."; 3'd4: ch_w=dig(tmin_d0); 3'd5: ch_w="C"; default: ch_w=" "; endcase
                                    2'd1: case (cpos[2:0]) 3'd0: ch_w=dig(hmin_d2); 3'd1: ch_w=dig(hmin_d1); 3'd2: ch_w="."; 3'd3: ch_w=dig(hmin_d0); 3'd4: ch_w="%"; default: ch_w=" "; endcase
                                    default: case (cpos[2:0]) 3'd0: ch_w=dig(lmin_d2); 3'd1: ch_w=dig(lmin_d1); 3'd2: ch_w=dig(lmin_d0); 3'd3: ch_w="l"; 3'd4: ch_w="x"; default: ch_w=" "; endcase
                                endcase
                            end
                        end
                    end
                    // 右侧示波器框 (x=356..1239, dy=14..171)
                    else if ((x >= 11'd356) && (x < 11'd1240) && (dy >= 10'd14) && (dy < 10'd172)) begin
                        if ((x == 11'd356) || (x == 11'd1239) || (dy == 10'd14) || (dy == 10'd171)) begin
                            bg_w = (ed_hi || ed_lo) ? c_tab_edit_border : c_card_border;
                        end else begin
                            bg_w = c_scope_bg;
                            // 左侧 Y 轴刻度 (8x12 AA, x=362..393)
                            if ((x >= 11'd362) && (x < 11'd394) &&
                                (((dy >= 10'd20) && (dy < 10'd32)) ||
                                 ((dy >= 10'd86) && (dy < 10'd98)) ||
                                 ((dy >= 10'd152) && (dy < 10'd164)))) begin
                                cpos      = (x - 11'd362) >> 3;
                                fcol_w    = {1'b0, ((x - 11'd362) & 3'd7)};
                                frow_w    = (dy < 10'd40) ? (dy - 10'd20) : (dy < 10'd110) ? (dy - 10'd86) : (dy - 10'd152);
                                txt_en_w  = 1'b1;
                                txt_rgb_w = c_dim_txt;
                                if (dy < 10'd40) begin
                                    case (ch_id)
                                        2'd0: case (cpos[1:0]) 2'd0: ch_w=" "; 2'd1: ch_w="5"; 2'd2: ch_w="5"; default: ch_w=" "; endcase
                                        2'd1: case (cpos[1:0]) 2'd0: ch_w="1"; 2'd1: ch_w="0"; 2'd2: ch_w="0"; default: ch_w=" "; endcase
                                        default: case (cpos[1:0]) 2'd0: ch_w=" "; 2'd1: ch_w="1"; 2'd2: ch_w="K"; default: ch_w=" "; endcase
                                    endcase
                                end else if (dy < 10'd110) begin
                                    case (ch_id)
                                        2'd0: case (cpos[1:0]) 2'd0: ch_w=" "; 2'd1: ch_w="2"; 2'd2: ch_w="5"; default: ch_w=" "; endcase
                                        2'd1: case (cpos[1:0]) 2'd0: ch_w=" "; 2'd1: ch_w="5"; 2'd2: ch_w="0"; default: ch_w=" "; endcase
                                        default: case (cpos[1:0]) 2'd0: ch_w="5"; 2'd1: ch_w="0"; 2'd2: ch_w="0"; default: ch_w=" "; endcase
                                    endcase
                                end else begin
                                    case (ch_id)
                                        2'd0: case (cpos[1:0]) 2'd0: ch_w="-"; 2'd1: ch_w="1"; 2'd2: ch_w="0"; default: ch_w=" "; endcase
                                        default: case (cpos[1:0]) 2'd0: ch_w=" "; 2'd1: ch_w=" "; 2'd2: ch_w="0"; default: ch_w=" "; endcase
                                    endcase
                                end
                            end
                            // 波形绘制区 (x=400..1167, dy=24..161, gh=138)
                            else if ((x >= 11'd400) && (x < 11'd1168) && (dy >= 10'd24) && (dy < 10'd162)) begin
                                in_plot_w    = 1'b1;
                                is_detail_w  = 1'b0;
                                plot_ch_w    = ch_id;
                                plot_ed_hi_w = ed_hi;
                                plot_ed_lo_w = ed_lo;
                                plot_col_w   = ch_col;
                                plot_hpix_w  = 10'd161 - dy;
                                plot_xmod_w  = x[3:0];
                                plot_grid_w  = (((dy == 10'd24 || dy == 10'd70 || dy == 10'd116 || dy == 10'd161) && (x[2:0] < 3'd4)) ||
                                                ((x == 11'd592 || x == 11'd784 || x == 11'd976) && (dy[2:0] < 3'd4)));
                                // 离线提示居中: 中文 "传感器已离线" (6 字 = 96px, x=736..831, dy=85..100) / 英文 "SENSOR OFFLINE"
                                if (ch_fault && lang_zh && (dy >= 10'd85) && (dy < 10'd101) && (x >= 11'd736) && (x < 11'd832)) begin
                                    dx        = x - 11'd736;
                                    fcol_w    = dx[3:0];
                                    zh_row_w  = dy - 10'd85;
                                    txt_en_w  = 1'b1;
                                    txt_zh_w  = 1'b1;
                                    txt_rgb_w = c_err;
                                    case (dx[6:4])
                                        3'd0: zh_w=ZH_CHUAN; 3'd1: zh_w=ZH_GAN; 3'd2: zh_w=ZH_QI2;
                                        3'd3: zh_w=ZH_YI2;   3'd4: zh_w=ZH_LI;  3'd5: zh_w=ZH_XIAN;
                                        default: zh_w=ZH_NONE;
                                    endcase
                                end else if (ch_fault && !lang_zh && (dy >= 10'd87) && (dy < 10'd99) && (x >= 11'd728) && (x < 11'd840)) begin
                                    cpos      = (x - 11'd728) >> 3;
                                    fcol_w    = {1'b0, ((x - 11'd728) & 3'd7)};
                                    frow_w    = dy - 10'd87;
                                    txt_en_w  = 1'b1;
                                    txt_rgb_w = c_err;
                                    case (cpos[3:0]) // "SENSOR OFFLINE"
                                        4'd0: ch_w="S"; 4'd1: ch_w="E"; 4'd2: ch_w="N"; 4'd3: ch_w="S";
                                        4'd4: ch_w="O"; 4'd5: ch_w="R"; 4'd6: ch_w=" "; 4'd7: ch_w="O";
                                        4'd8: ch_w="F"; 4'd9: ch_w="F"; 4'd10: ch_w="L"; 4'd11: ch_w="I";
                                        4'd12: ch_w="N"; 4'd13: ch_w="E"; default: ch_w=" ";
                                    endcase
                                end
                            end
                            // 右侧 H / L 徽标 (x=1172..1234)
                            else if ((x >= 11'd1172) && (x < 11'd1235) && (dy >= 10'd24) && (dy < 10'd44)) begin
                                if ((x == 11'd1172) || (x == 11'd1234) || (dy == 10'd24) || (dy == 10'd43))
                                    bg_w = ed_hi ? c_tab_edit_border : c_err;
                                else begin
                                    bg_w = ed_hi ? c_lim_edit_bg : c_lim_hi_bg;
                                    if ((dy >= 10'd28) && (dy < 10'd40) && (x >= 11'd1178) && (x < 11'd1226)) begin
                                        cpos      = (x - 11'd1178) >> 3;
                                        fcol_w    = {1'b0, ((x - 11'd1178) & 3'd7)};
                                        frow_w    = dy - 10'd28;
                                        txt_en_w  = 1'b1;
                                        txt_rgb_w = ed_hi ? c_lim_edit_txt : c_lim_hi_txt;
                                        case (ch_id)
                                            2'd0: case (cpos[2:0]) 3'd0: ch_w=ed_hi?8'h10:"H"; 3'd1: ch_w=" "; 3'd2: ch_w=dig(tmax_d2); 3'd3: ch_w=dig(tmax_d1); 3'd4: ch_w="."; 3'd5: ch_w=dig(tmax_d0); default: ch_w=" "; endcase
                                            2'd1: case (cpos[2:0]) 3'd0: ch_w=ed_hi?8'h10:"H"; 3'd1: ch_w=" "; 3'd2: ch_w=dig(hmax_d2); 3'd3: ch_w=dig(hmax_d1); 3'd4: ch_w="."; 3'd5: ch_w=dig(hmax_d0); default: ch_w=" "; endcase
                                            default: case (cpos[2:0]) 3'd0: ch_w=ed_hi?8'h10:"H"; 3'd1: ch_w=" "; 3'd2: ch_w=dig(lmax_d2); 3'd3: ch_w=dig(lmax_d1); 3'd4: ch_w=dig(lmax_d0); default: ch_w=" "; endcase
                                        endcase
                                    end
                                end
                            end else if ((x >= 11'd1172) && (x < 11'd1235) && (dy >= 10'd142) && (dy < 10'd162)) begin
                                if ((x == 11'd1172) || (x == 11'd1234) || (dy == 10'd142) || (dy == 10'd161))
                                    bg_w = ed_lo ? c_tab_edit_border : c_lo;
                                else begin
                                    bg_w = ed_lo ? c_lim_edit_bg : c_lim_lo_bg;
                                    if ((dy >= 10'd146) && (dy < 10'd158) && (x >= 11'd1178) && (x < 11'd1226)) begin
                                        cpos      = (x - 11'd1178) >> 3;
                                        fcol_w    = {1'b0, ((x - 11'd1178) & 3'd7)};
                                        frow_w    = dy - 10'd146;
                                        txt_en_w  = 1'b1;
                                        txt_rgb_w = ed_lo ? c_lim_edit_txt : c_lim_lo_txt;
                                        case (ch_id)
                                            2'd0: case (cpos[2:0]) 3'd0: ch_w=ed_lo?8'h11:"L"; 3'd1: ch_w=tmin_neg?"-":" "; 3'd2: ch_w=dig(tmin_d2); 3'd3: ch_w=dig(tmin_d1); 3'd4: ch_w="."; 3'd5: ch_w=dig(tmin_d0); default: ch_w=" "; endcase
                                            2'd1: case (cpos[2:0]) 3'd0: ch_w=ed_lo?8'h11:"L"; 3'd1: ch_w=" "; 3'd2: ch_w=dig(hmin_d2); 3'd3: ch_w=dig(hmin_d1); 3'd4: ch_w="."; 3'd5: ch_w=dig(hmin_d0); default: ch_w=" "; endcase
                                            default: case (cpos[2:0]) 3'd0: ch_w=ed_lo?8'h11:"L"; 3'd1: ch_w=" "; 3'd2: ch_w=dig(lmin_d2); 3'd3: ch_w=dig(lmin_d1); 3'd4: ch_w=dig(lmin_d0); default: ch_w=" "; endcase
                                        endcase
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end

        // --------------------------------------------------------------------
        // 3) VIEWS 1..3: 单通道精确详图 (TEMP / HUMI / LUX)
        // --------------------------------------------------------------------
        else begin
            ch_id    = data_view - 2'd1;
            ch_col   = (ch_id == 2'd0) ? c_ch_temp : (ch_id == 2'd1) ? c_ch_humi : c_ch_lux;
            ch_hi    = (ch_id == 2'd0) ? t_high    : (ch_id == 2'd1) ? h_high    : l_high;
            ch_lo    = (ch_id == 2'd0) ? t_low     : (ch_id == 2'd1) ? h_low     : l_low;
            ch_fault = (ch_id == 2'd0) ? t_fault   : (ch_id == 2'd1) ? h_fault   : l_fault;
            ch_bad   = ch_hi || ch_lo || ch_fault;
            ed_hi    = edit_mode && (edit_slot == {ch_id, 1'b0});
            ed_lo    = edit_mode && (edit_slot == {ch_id, 1'b1});

            // 顶部统计与限值大卡 (x=24..1255, y=114..205)
            if ((x >= 11'd24) && (x < 11'd1256) && (y >= 10'd114) && (y < 10'd206)) begin
                if ((x <= 11'd25) || (x >= 11'd1254) || (y <= 10'd115) || (y >= 10'd204)) begin
                    bg_w = (ed_hi || ed_lo) ? c_tab_edit_border : (ch_bad ? c_err : ch_col);
                end else begin
                    bg_w = ch_bad ? c_card_bad : c_card_bg;
                    // 图标 (紧致 12x20 2-bit AA, x=42..53, y=122..141)
                    if ((x >= 11'd42) && (x < 11'd54) && (y >= 10'd122) && (y < 10'd142)) begin
                        dx        = x - 11'd42;
                        frow_w    = y - 10'd122;
                        fcol_w    = dx[3:0];
                        txt_hd_w  = 1'b1;
                        txt_en_w  = 1'b1;
                        txt_rgb_w = ch_col;
                        ch_w      = (ch_id == 2'd0) ? 8'h01 : (ch_id == 2'd1) ? 8'h02 : 8'h03;
                    end
                    // 标题: 中文 "温度实时监测"/"湿度实时监测"/"环境光照监测" (x=64..159, y=124..139) / 英文
                    else if (lang_zh && (x >= 11'd64) && (x < 11'd160) && (y >= 10'd124) && (y < 10'd140)) begin
                        dx        = x - 11'd64;
                        fcol_w    = dx[3:0];
                        zh_row_w  = y - 10'd124;
                        txt_en_w  = 1'b1;
                        txt_zh_w  = 1'b1;
                        txt_rgb_w = ch_col;
                        case (ch_id)
                            2'd0: case (dx[6:4]) 3'd0: zh_w=ZH_WEN2; 3'd1: zh_w=ZH_DU;   3'd2: zh_w=ZH_SHI4; 3'd3: zh_w=ZH_SHI5; 3'd4: zh_w=ZH_JIAN3; 3'd5: zh_w=ZH_CE; default: zh_w=ZH_NONE; endcase
                            2'd1: case (dx[6:4]) 3'd0: zh_w=ZH_SHI3; 3'd1: zh_w=ZH_DU;   3'd2: zh_w=ZH_SHI4; 3'd3: zh_w=ZH_SHI5; 3'd4: zh_w=ZH_JIAN3; 3'd5: zh_w=ZH_CE; default: zh_w=ZH_NONE; endcase
                            default: case (dx[6:4]) 3'd0: zh_w=ZH_HUAN; 3'd1: zh_w=ZH_JING2; 3'd2: zh_w=ZH_GUANG; 3'd3: zh_w=ZH_ZHAO; 3'd4: zh_w=ZH_JIAN3; 3'd5: zh_w=ZH_CE; default: zh_w=ZH_NONE; endcase
                        endcase
                    end else if (!lang_zh && (x >= 11'd64) && (x < 11'd224) && (y >= 10'd126) && (y < 10'd138)) begin
                        dx        = x - 11'd64;
                        cpos      = dx[7:3];
                        fcol_w    = {1'b0, dx[2:0]};
                        frow_w    = y - 10'd126;
                        txt_en_w  = 1'b1;
                        txt_rgb_w = ch_col;
                        case (ch_id)
                            2'd0: case (cpos[4:0]) // "TEMPERATURE MONITOR"
                                5'd0: ch_w="T"; 5'd1: ch_w="E"; 5'd2: ch_w="M"; 5'd3: ch_w="P"; 5'd4: ch_w="E";
                                5'd5: ch_w="R"; 5'd6: ch_w="A"; 5'd7: ch_w="T"; 5'd8: ch_w="U"; 5'd9: ch_w="R";
                                5'd10: ch_w="E"; 5'd11: ch_w=" "; 5'd12: ch_w="M"; 5'd13: ch_w="O"; 5'd14: ch_w="N";
                                5'd15: ch_w="I"; 5'd16: ch_w="T"; 5'd17: ch_w="O"; 5'd18: ch_w="R"; default: ch_w=" ";
                            endcase
                            2'd1: case (cpos[4:0]) // "HUMIDITY MONITOR"
                                5'd0: ch_w="H"; 5'd1: ch_w="U"; 5'd2: ch_w="M"; 5'd3: ch_w="I"; 5'd4: ch_w="D";
                                5'd5: ch_w="I"; 5'd6: ch_w="T"; 5'd7: ch_w="Y"; 5'd8: ch_w=" "; 5'd9: ch_w="M";
                                5'd10: ch_w="O"; 5'd11: ch_w="N"; 5'd12: ch_w="I"; 5'd13: ch_w="T"; 5'd14: ch_w="O";
                                5'd15: ch_w="R"; default: ch_w=" ";
                            endcase
                            default: case (cpos[4:0]) // "AMBIENT LUX MONITOR"
                                5'd0: ch_w="A"; 5'd1: ch_w="M"; 5'd2: ch_w="B"; 5'd3: ch_w="I"; 5'd4: ch_w="E";
                                5'd5: ch_w="N"; 5'd6: ch_w="T"; 5'd7: ch_w=" "; 5'd8: ch_w="L"; 5'd9: ch_w="U";
                                5'd10: ch_w="X"; 5'd11: ch_w=" "; 5'd12: ch_w="M"; 5'd13: ch_w="O"; 5'd14: ch_w="N";
                                5'd15: ch_w="I"; 5'd16: ch_w="T"; 5'd17: ch_w="O"; 5'd18: ch_w="R"; default: ch_w=" ";
                            endcase
                        endcase
                    end
                    // 24x40 大读数 (2x of 12x20 AA 字库, 7x24=168px -> x=42..209, y=152..191)
                    else if ((x >= 11'd42) && (x < 11'd210) && (y >= 10'd152) && (y < 10'd192)) begin
                        dx        = x - 11'd42;
                        dm12      = divmod12(dx[8:1]);
                        cpos      = {2'd0, dm12[7:4]};
                        fcol_w    = dm12[3:0];
                        frow_w    = (y - 10'd152) >> 1;
                        txt_hd_w  = 1'b1;
                        txt_en_w  = 1'b1;
                        txt_rgb_w = ch_bad ? c_hi : c_val_txt;
                        if (ch_fault) begin
                            case (cpos[2:0]) 3'd0: ch_w="-"; 3'd1: ch_w="-"; 3'd2: ch_w="-"; 3'd3: ch_w="."; 3'd4: ch_w="-"; default: ch_w=" "; endcase
                        end else if (ch_id == 2'd0) begin
                            case (cpos[2:0]) 3'd0: ch_w=t_neg?"-":"+"; 3'd1: ch_w=dig(t_d2); 3'd2: ch_w=dig(t_d1); 3'd3: ch_w="."; 3'd4: ch_w=dig(t_d0); 3'd5: ch_w=" "; 3'd6: ch_w="C"; default: ch_w=" "; endcase
                        end else if (ch_id == 2'd1) begin
                            case (cpos[2:0]) 3'd0: ch_w=(h_d3!=0)?dig(h_d3):" "; 3'd1: ch_w=dig(h_d2); 3'd2: ch_w=dig(h_d1); 3'd3: ch_w="."; 3'd4: ch_w=dig(h_d0); 3'd5: ch_w=" "; 3'd6: ch_w="%"; default: ch_w=" "; endcase
                        end else begin
                            case (cpos[2:0]) 3'd0: ch_w=dig(l_d3); 3'd1: ch_w=dig(l_d2); 3'd2: ch_w=dig(l_d1); 3'd3: ch_w=dig(l_d0); 3'd4: ch_w=" "; 3'd5: ch_w="l"; 3'd6: ch_w="x"; default: ch_w=" "; endcase
                        end
                    end
                    // MIN / MAX 统计行: 中文 "最低 xxx  最高 xxx" (y=132..147) / 英文 (y=134..145)
                    else if (lang_zh && (x >= 11'd336) && (x < 11'd544) && (y >= 10'd132) && (y < 10'd148)) begin
                        txt_rgb_w = c_sub_txt;
                        if (x < 11'd368) begin // "最低"
                            dx = x - 11'd336; fcol_w = dx[3:0]; zh_row_w = y - 10'd132;
                            txt_en_w = 1'b1; txt_zh_w = 1'b1; zh_w = dx[4] ? ZH_DI : ZH_ZUI;
                        end else if ((x >= 11'd372) && (x < 11'd420) && (y >= 10'd134) && (y < 10'd146)) begin
                            dx = x - 11'd372; cpos = dx[7:3]; fcol_w = {1'b0, dx[2:0]}; frow_w = y - 10'd134;
                            txt_en_w = 1'b1;
                            if (ch_id == 2'd0) begin
                                case (cpos[2:0]) 3'd0: ch_w=smin_neg?"-":"+"; 3'd1: ch_w=dig(smin_d2); 3'd2: ch_w=dig(smin_d1); 3'd3: ch_w="."; 3'd4: ch_w=dig(smin_d0); 3'd5: ch_w="C"; default: ch_w=" "; endcase
                            end else if (ch_id == 2'd1) begin
                                case (cpos[2:0]) 3'd0: ch_w=dig(smin_d2); 3'd1: ch_w=dig(smin_d1); 3'd2: ch_w="."; 3'd3: ch_w=dig(smin_d0); 3'd4: ch_w="%"; default: ch_w=" "; endcase
                            end else begin
                                case (cpos[2:0]) 3'd0: ch_w=dig(smin_d3); 3'd1: ch_w=dig(smin_d2); 3'd2: ch_w=dig(smin_d1); 3'd3: ch_w=dig(smin_d0); 3'd4: ch_w="l"; 3'd5: ch_w="x"; default: ch_w=" "; endcase
                            end
                        end else if ((x >= 11'd440) && (x < 11'd472)) begin // "最高"
                            dx = x - 11'd440; fcol_w = dx[3:0]; zh_row_w = y - 10'd132;
                            txt_en_w = 1'b1; txt_zh_w = 1'b1; zh_w = dx[4] ? ZH_GAO2 : ZH_ZUI;
                        end else if ((x >= 11'd476) && (x < 11'd524) && (y >= 10'd134) && (y < 10'd146)) begin
                            dx = x - 11'd476; cpos = dx[7:3]; fcol_w = {1'b0, dx[2:0]}; frow_w = y - 10'd134;
                            txt_en_w = 1'b1;
                            if (ch_id == 2'd0) begin
                                case (cpos[2:0]) 3'd0: ch_w=smax_neg?"-":"+"; 3'd1: ch_w=dig(smax_d2); 3'd2: ch_w=dig(smax_d1); 3'd3: ch_w="."; 3'd4: ch_w=dig(smax_d0); 3'd5: ch_w="C"; default: ch_w=" "; endcase
                            end else if (ch_id == 2'd1) begin
                                case (cpos[2:0]) 3'd0: ch_w=dig(smax_d2); 3'd1: ch_w=dig(smax_d1); 3'd2: ch_w="."; 3'd3: ch_w=dig(smax_d0); 3'd4: ch_w="%"; default: ch_w=" "; endcase
                            end else begin
                                case (cpos[2:0]) 3'd0: ch_w=dig(smax_d3); 3'd1: ch_w=dig(smax_d2); 3'd2: ch_w=dig(smax_d1); 3'd3: ch_w=dig(smax_d0); 3'd4: ch_w="l"; 3'd5: ch_w="x"; default: ch_w=" "; endcase
                            end
                        end
                    end else if (!lang_zh && (x >= 11'd336) && (x < 11'd592) && (y >= 10'd134) && (y < 10'd146)) begin
                        dx        = x - 11'd336;
                        cpos      = dx[7:3];
                        fcol_w    = {1'b0, dx[2:0]};
                        frow_w    = y - 10'd134;
                        txt_en_w  = 1'b1;
                        txt_rgb_w = c_sub_txt;
                        if (ch_id == 2'd0) begin // "MIN +24.8C   MAX +25.8C"
                            case (cpos[4:0])
                                5'd0: ch_w="M"; 5'd1: ch_w="I"; 5'd2: ch_w="N"; 5'd3: ch_w=" ";
                                5'd4: ch_w=smin_neg?"-":"+"; 5'd5: ch_w=dig(smin_d2); 5'd6: ch_w=dig(smin_d1); 5'd7: ch_w="."; 5'd8: ch_w=dig(smin_d0); 5'd9: ch_w="C";
                                5'd13: ch_w="M"; 5'd14: ch_w="A"; 5'd15: ch_w="X"; 5'd16: ch_w=" ";
                                5'd17: ch_w=smax_neg?"-":"+"; 5'd18: ch_w=dig(smax_d2); 5'd19: ch_w=dig(smax_d1); 5'd20: ch_w="."; 5'd21: ch_w=dig(smax_d0); 5'd22: ch_w="C";
                                default: ch_w=" ";
                            endcase
                        end else if (ch_id == 2'd1) begin
                            case (cpos[4:0])
                                5'd0: ch_w="M"; 5'd1: ch_w="I"; 5'd2: ch_w="N"; 5'd3: ch_w=" ";
                                5'd4: ch_w=dig(smin_d2); 5'd5: ch_w=dig(smin_d1); 5'd6: ch_w="."; 5'd7: ch_w=dig(smin_d0); 5'd8: ch_w="%";
                                5'd12: ch_w="M"; 5'd13: ch_w="A"; 5'd14: ch_w="X"; 5'd15: ch_w=" ";
                                5'd16: ch_w=dig(smax_d2); 5'd17: ch_w=dig(smax_d1); 5'd18: ch_w="."; 5'd19: ch_w=dig(smax_d0); 5'd20: ch_w="%";
                                default: ch_w=" ";
                            endcase
                        end else begin
                            case (cpos[4:0])
                                5'd0: ch_w="M"; 5'd1: ch_w="I"; 5'd2: ch_w="N"; 5'd3: ch_w=" ";
                                5'd4: ch_w=dig(smin_d3); 5'd5: ch_w=dig(smin_d2); 5'd6: ch_w=dig(smin_d1); 5'd7: ch_w=dig(smin_d0); 5'd8: ch_w="l"; 5'd9: ch_w="x";
                                5'd13: ch_w="M"; 5'd14: ch_w="A"; 5'd15: ch_w="X"; 5'd16: ch_w=" ";
                                5'd17: ch_w=dig(smax_d3); 5'd18: ch_w=dig(smax_d2); 5'd19: ch_w=dig(smax_d1); 5'd20: ch_w=dig(smax_d0); 5'd21: ch_w="l"; 5'd22: ch_w="x";
                                default: ch_w=" ";
                            endcase
                        end
                    end
                    // 联动提示行: 中文 (y=162..177, x=336..615) / 英文 (y=164..175)
                    else if (lang_zh && (x >= 11'd336) && (x < 11'd616) && (y >= 10'd162) && (y < 10'd178)) begin
                        txt_rgb_w = c_ok;
                        if (x < 11'd384) begin // "超上限"
                            dx = x - 11'd336; fcol_w = dx[3:0]; zh_row_w = y - 10'd162;
                            txt_en_w = 1'b1; txt_zh_w = 1'b1;
                            case (dx[5:4]) 2'd0: zh_w=ZH_CHAO; 2'd1: zh_w=ZH_SHANG; 2'd2: zh_w=ZH_XIAN2; default: zh_w=ZH_NONE; endcase
                        end else if ((x < 11'd392) && (y >= 10'd164) && (y < 10'd176)) begin // ":"
                            fcol_w = {1'b0, ((x - 11'd384) & 3'd7)}; frow_w = y - 10'd164;
                            txt_en_w = 1'b1; ch_w = ":";
                        end else if ((x >= 11'd392) && (x < 11'd456)) begin // 风扇散热 / 风扇排风 / 关闭补光
                            dx = x - 11'd392; fcol_w = dx[3:0]; zh_row_w = y - 10'd162;
                            txt_en_w = 1'b1; txt_zh_w = 1'b1;
                            case (ch_id)
                                2'd0: case (dx[5:4]) 2'd0: zh_w=ZH_FENG; 2'd1: zh_w=ZH_SHAN; 2'd2: zh_w=ZH_SAN;  2'd3: zh_w=ZH_RE; endcase
                                2'd1: case (dx[5:4]) 2'd0: zh_w=ZH_FENG; 2'd1: zh_w=ZH_SHAN; 2'd2: zh_w=ZH_PAI2; 2'd3: zh_w=ZH_FENG; endcase
                                default: case (dx[5:4]) 2'd0: zh_w=ZH_GUAN; 2'd1: zh_w=ZH_BI; 2'd2: zh_w=ZH_BU;  2'd3: zh_w=ZH_GUANG; endcase
                            endcase
                        end else if ((x >= 11'd456) && (x < 11'd480) && (y >= 10'd164) && (y < 10'd176)) begin // " | "
                            dx = x - 11'd456; fcol_w = {1'b0, dx[2:0]}; frow_w = y - 10'd164;
                            txt_en_w = 1'b1; ch_w = (dx[4:3] == 2'd1) ? "|" : " ";
                        end else if ((x >= 11'd480) && (x < 11'd544)) begin // "低于下限"
                            dx = x - 11'd480; fcol_w = dx[3:0]; zh_row_w = y - 10'd162;
                            txt_en_w = 1'b1; txt_zh_w = 1'b1;
                            case (dx[5:4]) 2'd0: zh_w=ZH_DI; 2'd1: zh_w=ZH_YU4; 2'd2: zh_w=ZH_XIA; 2'd3: zh_w=ZH_XIAN2; endcase
                        end else if ((x >= 11'd544) && (x < 11'd552) && (y >= 10'd164) && (y < 10'd176)) begin // ":"
                            fcol_w = {1'b0, ((x - 11'd544) & 3'd7)}; frow_w = y - 10'd164;
                            txt_en_w = 1'b1; ch_w = ":";
                        end else if (x >= 11'd552) begin // 低温告警 / 自动加湿 / 自动补光
                            dx = x - 11'd552; fcol_w = dx[3:0]; zh_row_w = y - 10'd162;
                            txt_en_w = 1'b1; txt_zh_w = 1'b1;
                            case (ch_id)
                                2'd0: case (dx[5:4]) 2'd0: zh_w=ZH_DI; 2'd1: zh_w=ZH_WEN2; 2'd2: zh_w=ZH_GAO; 2'd3: zh_w=ZH_JING3; endcase
                                2'd1: case (dx[5:4]) 2'd0: zh_w=ZH_ZI; 2'd1: zh_w=ZH_DONG; 2'd2: zh_w=ZH_JIA; 2'd3: zh_w=ZH_SHI3; endcase
                                default: case (dx[5:4]) 2'd0: zh_w=ZH_ZI; 2'd1: zh_w=ZH_DONG; 2'd2: zh_w=ZH_BU; 2'd3: zh_w=ZH_GUANG; endcase
                            endcase
                        end
                    end else if (!lang_zh && (x >= 11'd336) && (x < 11'd688) && (y >= 10'd164) && (y < 10'd176)) begin
                        dx        = x - 11'd336;
                        cpos      = dx[8:3];
                        fcol_w    = {1'b0, dx[2:0]};
                        frow_w    = y - 10'd164;
                        txt_en_w  = 1'b1;
                        txt_rgb_w = c_ok;
                        case (ch_id)
                            2'd0: case (cpos) // ">MAX FAN COOLING | <MIN FROST ALERT"
                                6'd0: ch_w=">"; 6'd1: ch_w="M"; 6'd2: ch_w="A"; 6'd3: ch_w="X"; 6'd4: ch_w=" ";
                                6'd5: ch_w="F"; 6'd6: ch_w="A"; 6'd7: ch_w="N"; 6'd8: ch_w=" "; 6'd9: ch_w="C";
                                6'd10: ch_w="O"; 6'd11: ch_w="O"; 6'd12: ch_w="L"; 6'd13: ch_w="I"; 6'd14: ch_w="N";
                                6'd15: ch_w="G"; 6'd16: ch_w=" "; 6'd17: ch_w="|"; 6'd18: ch_w=" "; 6'd19: ch_w="<";
                                6'd20: ch_w="M"; 6'd21: ch_w="I"; 6'd22: ch_w="N"; 6'd23: ch_w=" "; 6'd24: ch_w="F";
                                6'd25: ch_w="R"; 6'd26: ch_w="O"; 6'd27: ch_w="S"; 6'd28: ch_w="T"; 6'd29: ch_w=" ";
                                6'd30: ch_w="A"; 6'd31: ch_w="L"; 6'd32: ch_w="E"; 6'd33: ch_w="R"; 6'd34: ch_w="T";
                                default: ch_w=" ";
                            endcase
                            2'd1: case (cpos) // ">MAX FAN VENTING | <MIN HUMIDIFIER"
                                6'd0: ch_w=">"; 6'd1: ch_w="M"; 6'd2: ch_w="A"; 6'd3: ch_w="X"; 6'd4: ch_w=" ";
                                6'd5: ch_w="F"; 6'd6: ch_w="A"; 6'd7: ch_w="N"; 6'd8: ch_w=" "; 6'd9: ch_w="V";
                                6'd10: ch_w="E"; 6'd11: ch_w="N"; 6'd12: ch_w="T"; 6'd13: ch_w="I"; 6'd14: ch_w="N";
                                6'd15: ch_w="G"; 6'd16: ch_w=" "; 6'd17: ch_w="|"; 6'd18: ch_w=" "; 6'd19: ch_w="<";
                                6'd20: ch_w="M"; 6'd21: ch_w="I"; 6'd22: ch_w="N"; 6'd23: ch_w=" "; 6'd24: ch_w="H";
                                6'd25: ch_w="U"; 6'd26: ch_w="M"; 6'd27: ch_w="I"; 6'd28: ch_w="D"; 6'd29: ch_w="I";
                                6'd30: ch_w="F"; 6'd31: ch_w="I"; 6'd32: ch_w="E"; 6'd33: ch_w="R";
                                default: ch_w=" ";
                            endcase
                            default: case (cpos) // ">MAX TOP LED OFF | <MIN LED ASSIST"
                                6'd0: ch_w=">"; 6'd1: ch_w="M"; 6'd2: ch_w="A"; 6'd3: ch_w="X"; 6'd4: ch_w=" ";
                                6'd5: ch_w="T"; 6'd6: ch_w="O"; 6'd7: ch_w="P"; 6'd8: ch_w=" "; 6'd9: ch_w="L";
                                6'd10: ch_w="E"; 6'd11: ch_w="D"; 6'd12: ch_w=" "; 6'd13: ch_w="O"; 6'd14: ch_w="F";
                                6'd15: ch_w="F"; 6'd16: ch_w=" "; 6'd17: ch_w="|"; 6'd18: ch_w=" "; 6'd19: ch_w="<";
                                6'd20: ch_w="M"; 6'd21: ch_w="I"; 6'd22: ch_w="N"; 6'd23: ch_w=" "; 6'd24: ch_w="L";
                                6'd25: ch_w="E"; 6'd26: ch_w="D"; 6'd27: ch_w=" "; 6'd28: ch_w="A"; 6'd29: ch_w="S";
                                6'd30: ch_w="S"; 6'd31: ch_w="I"; 6'd32: ch_w="S"; 6'd33: ch_w="T";
                                default: ch_w=" ";
                            endcase
                        endcase
                    end
                    // UPPER MAX 大编辑槽 (x=798..1007, y=126..193)
                    else if ((x >= 11'd798) && (x < 11'd1008) && (y >= 10'd126) && (y < 10'd194)) begin
                        dx = x - 11'd798;
                        if ((dx <= 11'd1) || (dx >= 11'd208) || (y <= 10'd127) || (y >= 10'd192)) begin
                            bg_w = ed_hi ? c_tab_edit_border : c_hi;
                        end else begin
                            bg_w = ed_hi ? c_lim_edit_bg : c_lim_bg;
                            if (lang_zh && (y >= 10'd132) && (y < 10'd148) && (dx >= 11'd14) && (dx < 11'd134)) begin
                                txt_rgb_w = ed_hi ? c_lim_edit_txt : c_sub_txt;
                                if (dx < 11'd78) begin // "安全上限"
                                    cpos = (dx - 11'd14) >> 4; fcol_w = (dx - 11'd14) & 4'd15; zh_row_w = y - 10'd132;
                                    txt_en_w = 1'b1; txt_zh_w = 1'b1;
                                    case (cpos[1:0]) 2'd0: zh_w=ZH_AN; 2'd1: zh_w=ZH_QUAN; 2'd2: zh_w=ZH_SHANG; 2'd3: zh_w=ZH_XIAN2; endcase
                                end else if (ed_hi) begin
                                    if ((dx < 11'd94) && (y >= 10'd134) && (y < 10'd146)) begin // " ["
                                        fcol_w = {1'b0, ((dx - 11'd78) & 3'd7)}; frow_w = y - 10'd134;
                                        txt_en_w = 1'b1; ch_w = (dx < 11'd86) ? " " : "[";
                                    end else if ((dx >= 11'd94) && (dx < 11'd126)) begin // "编辑"
                                        fcol_w = (dx - 11'd94) & 4'd15; zh_row_w = y - 10'd132;
                                        txt_en_w = 1'b1; txt_zh_w = 1'b1;
                                        zh_w = ((dx - 11'd94) >= 11'd16) ? ZH_JI : ZH_BIAN;
                                    end else if ((dx >= 11'd126) && (y >= 10'd134) && (y < 10'd146)) begin // "]"
                                        fcol_w = {1'b0, ((dx - 11'd126) & 3'd7)}; frow_w = y - 10'd134;
                                        txt_en_w = 1'b1; ch_w = "]";
                                    end
                                end
                            end else if (!lang_zh && (y >= 10'd134) && (y < 10'd146) && (dx >= 11'd14) && (dx < 11'd174)) begin
                                cpos      = (dx - 11'd14) >> 3;
                                fcol_w    = {1'b0, ((dx - 11'd14) & 3'd7)};
                                frow_w    = y - 10'd134;
                                txt_en_w  = 1'b1;
                                txt_rgb_w = ed_hi ? c_lim_edit_txt : c_sub_txt;
                                case (cpos[4:0])
                                    5'd0: ch_w="U"; 5'd1: ch_w="P"; 5'd2: ch_w="P"; 5'd3: ch_w="E"; 5'd4: ch_w="R";
                                    5'd5: ch_w=" "; 5'd6: ch_w="M"; 5'd7: ch_w="A"; 5'd8: ch_w="X";
                                    5'd10: ch_w=ed_hi?"[":" "; 5'd11: ch_w=ed_hi?"E":" "; 5'd12: ch_w=ed_hi?"D":" ";
                                    5'd13: ch_w=ed_hi?"I":" "; 5'd14: ch_w=ed_hi?"T":" "; 5'd15: ch_w=ed_hi?"]":" ";
                                    default: ch_w=" ";
                                endcase
                            end else if ((y >= 10'd156) && (y < 10'd176) && (dx >= 11'd14) && (dx < 11'd98)) begin
                                dm12      = divmod12(dx - 11'd14);
                                cpos      = {2'd0, dm12[7:4]};
                                fcol_w    = dm12[3:0];
                                frow_w    = y - 10'd156;
                                txt_hd_w  = 1'b1;
                                txt_en_w  = 1'b1;
                                txt_rgb_w = ed_hi ? c_val_txt : c_hi;
                                case (ch_id)
                                    2'd0: case (cpos[2:0]) 3'd0: ch_w=tmax_neg?"-":"+"; 3'd1: ch_w=dig(tmax_d2); 3'd2: ch_w=dig(tmax_d1); 3'd3: ch_w="."; 3'd4: ch_w=dig(tmax_d0); 3'd5: ch_w=" "; 3'd6: ch_w="C"; default: ch_w=" "; endcase
                                    2'd1: case (cpos[2:0]) 3'd0: ch_w=dig(hmax_d2); 3'd1: ch_w=dig(hmax_d1); 3'd2: ch_w="."; 3'd3: ch_w=dig(hmax_d0); 3'd4: ch_w=" "; 3'd5: ch_w="%"; default: ch_w=" "; endcase
                                    default: case (cpos[2:0]) 3'd0: ch_w=dig(lmax_d2); 3'd1: ch_w=dig(lmax_d1); 3'd2: ch_w=dig(lmax_d0); 3'd3: ch_w=" "; 3'd4: ch_w="l"; 3'd5: ch_w="x"; default: ch_w=" "; endcase
                                endcase
                            end
                        end
                    end
                    // LOWER MIN 大编辑槽 (x=1026..1235, y=126..193)
                    else if ((x >= 11'd1026) && (x < 11'd1236) && (y >= 10'd126) && (y < 10'd194)) begin
                        dx = x - 11'd1026;
                        if ((dx <= 11'd1) || (dx >= 11'd208) || (y <= 10'd127) || (y >= 10'd192)) begin
                            bg_w = ed_lo ? c_tab_edit_border : c_lo;
                        end else begin
                            bg_w = ed_lo ? c_lim_edit_bg : c_lim_bg;
                            if (lang_zh && (y >= 10'd132) && (y < 10'd148) && (dx >= 11'd14) && (dx < 11'd134)) begin
                                txt_rgb_w = ed_lo ? c_lim_edit_txt : c_sub_txt;
                                if (dx < 11'd78) begin // "安全下限"
                                    cpos = (dx - 11'd14) >> 4; fcol_w = (dx - 11'd14) & 4'd15; zh_row_w = y - 10'd132;
                                    txt_en_w = 1'b1; txt_zh_w = 1'b1;
                                    case (cpos[1:0]) 2'd0: zh_w=ZH_AN; 2'd1: zh_w=ZH_QUAN; 2'd2: zh_w=ZH_XIA; 2'd3: zh_w=ZH_XIAN2; endcase
                                end else if (ed_lo) begin
                                    if ((dx < 11'd94) && (y >= 10'd134) && (y < 10'd146)) begin // " ["
                                        fcol_w = {1'b0, ((dx - 11'd78) & 3'd7)}; frow_w = y - 10'd134;
                                        txt_en_w = 1'b1; ch_w = (dx < 11'd86) ? " " : "[";
                                    end else if ((dx >= 11'd94) && (dx < 11'd126)) begin // "编辑"
                                        fcol_w = (dx - 11'd94) & 4'd15; zh_row_w = y - 10'd132;
                                        txt_en_w = 1'b1; txt_zh_w = 1'b1;
                                        zh_w = ((dx - 11'd94) >= 11'd16) ? ZH_JI : ZH_BIAN;
                                    end else if ((dx >= 11'd126) && (y >= 10'd134) && (y < 10'd146)) begin // "]"
                                        fcol_w = {1'b0, ((dx - 11'd126) & 3'd7)}; frow_w = y - 10'd134;
                                        txt_en_w = 1'b1; ch_w = "]";
                                    end
                                end
                            end else if (!lang_zh && (y >= 10'd134) && (y < 10'd146) && (dx >= 11'd14) && (dx < 11'd174)) begin
                                cpos      = (dx - 11'd14) >> 3;
                                fcol_w    = {1'b0, ((dx - 11'd14) & 3'd7)};
                                frow_w    = y - 10'd134;
                                txt_en_w  = 1'b1;
                                txt_rgb_w = ed_lo ? c_lim_edit_txt : c_sub_txt;
                                case (cpos[4:0])
                                    5'd0: ch_w="L"; 5'd1: ch_w="O"; 5'd2: ch_w="W"; 5'd3: ch_w="E"; 5'd4: ch_w="R";
                                    5'd5: ch_w=" "; 5'd6: ch_w="M"; 5'd7: ch_w="I"; 5'd8: ch_w="N";
                                    5'd10: ch_w=ed_lo?"[":" "; 5'd11: ch_w=ed_lo?"E":" "; 5'd12: ch_w=ed_lo?"D":" ";
                                    5'd13: ch_w=ed_lo?"I":" "; 5'd14: ch_w=ed_lo?"T":" "; 5'd15: ch_w=ed_lo?"]":" ";
                                    default: ch_w=" ";
                                endcase
                            end else if ((y >= 10'd156) && (y < 10'd176) && (dx >= 11'd14) && (dx < 11'd98)) begin
                                dm12      = divmod12(dx - 11'd14);
                                cpos      = {2'd0, dm12[7:4]};
                                fcol_w    = dm12[3:0];
                                frow_w    = y - 10'd156;
                                txt_hd_w  = 1'b1;
                                txt_en_w  = 1'b1;
                                txt_rgb_w = ed_lo ? c_val_txt : c_lo;
                                case (ch_id)
                                    2'd0: case (cpos[2:0]) 3'd0: ch_w=tmin_neg?"-":"+"; 3'd1: ch_w=dig(tmin_d2); 3'd2: ch_w=dig(tmin_d1); 3'd3: ch_w="."; 3'd4: ch_w=dig(tmin_d0); 3'd5: ch_w=" "; 3'd6: ch_w="C"; default: ch_w=" "; endcase
                                    2'd1: case (cpos[2:0]) 3'd0: ch_w=dig(hmin_d2); 3'd1: ch_w=dig(hmin_d1); 3'd2: ch_w="."; 3'd3: ch_w=dig(hmin_d0); 3'd4: ch_w=" "; 3'd5: ch_w="%"; default: ch_w=" "; endcase
                                    default: case (cpos[2:0]) 3'd0: ch_w=dig(lmin_d2); 3'd1: ch_w=dig(lmin_d1); 3'd2: ch_w=dig(lmin_d0); 3'd3: ch_w=" "; 3'd4: ch_w="l"; 3'd5: ch_w="x"; default: ch_w=" "; endcase
                                endcase
                            end
                        end
                    end
                end
            end
            // 大示波器主卡 (x=24..1255, y=220..701)
            else if ((x >= 11'd24) && (x < 11'd1256) && (y >= 10'd220) && (y < 10'd702)) begin
                if ((x == 11'd24) || (x == 11'd1255) || (y == 10'd220) || (y == 10'd701)) begin
                    bg_w = (ed_hi || ed_lo) ? c_tab_edit_border : c_card_border;
                end else begin
                    bg_w = c_scope_bg;
                    // 左 Y 轴刻度 (8x12 AA, x=32..71, 6 行)
                    if ((x >= 11'd32) && (x < 11'd72) &&
                        (((y >= 10'd227) && (y < 10'd239)) ||
                         ((y >= 10'd318) && (y < 10'd330)) ||
                         ((y >= 10'd409) && (y < 10'd421)) ||
                         ((y >= 10'd500) && (y < 10'd512)) ||
                         ((y >= 10'd591) && (y < 10'd603)) ||
                         ((y >= 10'd682) && (y < 10'd694)))) begin
                        cpos      = (x - 11'd32) >> 3;
                        fcol_w    = {1'b0, ((x - 11'd32) & 3'd7)};
                        txt_en_w  = 1'b1;
                        txt_rgb_w = c_dim_txt;
                        if (y < 10'd260) begin
                            frow_w = y - 10'd227;
                            case (ch_id)
                                2'd0: case (cpos[2:0]) 3'd0: ch_w=" "; 3'd1: ch_w="5"; 3'd2: ch_w="5"; 3'd3: ch_w="C"; default: ch_w=" "; endcase
                                2'd1: case (cpos[2:0]) 3'd0: ch_w="1"; 3'd1: ch_w="0"; 3'd2: ch_w="0"; 3'd3: ch_w="%"; default: ch_w=" "; endcase
                                default: case (cpos[2:0]) 3'd0: ch_w="1"; 3'd1: ch_w="0"; 3'd2: ch_w="0"; 3'd3: ch_w="0"; default: ch_w=" "; endcase
                            endcase
                        end else if (y < 10'd360) begin
                            frow_w = y - 10'd318;
                            case (ch_id)
                                2'd0: case (cpos[2:0]) 3'd0: ch_w=" "; 3'd1: ch_w="4"; 3'd2: ch_w="2"; 3'd3: ch_w="C"; default: ch_w=" "; endcase
                                2'd1: case (cpos[2:0]) 3'd0: ch_w=" "; 3'd1: ch_w="8"; 3'd2: ch_w="0"; 3'd3: ch_w="%"; default: ch_w=" "; endcase
                                default: case (cpos[2:0]) 3'd0: ch_w=" "; 3'd1: ch_w="8"; 3'd2: ch_w="0"; 3'd3: ch_w="0"; default: ch_w=" "; endcase
                            endcase
                        end else if (y < 10'd450) begin
                            frow_w = y - 10'd409;
                            case (ch_id)
                                2'd0: case (cpos[2:0]) 3'd0: ch_w=" "; 3'd1: ch_w="2"; 3'd2: ch_w="9"; 3'd3: ch_w="C"; default: ch_w=" "; endcase
                                2'd1: case (cpos[2:0]) 3'd0: ch_w=" "; 3'd1: ch_w="6"; 3'd2: ch_w="0"; 3'd3: ch_w="%"; default: ch_w=" "; endcase
                                default: case (cpos[2:0]) 3'd0: ch_w=" "; 3'd1: ch_w="6"; 3'd2: ch_w="0"; 3'd3: ch_w="0"; default: ch_w=" "; endcase
                            endcase
                        end else if (y < 10'd540) begin
                            frow_w = y - 10'd500;
                            case (ch_id)
                                2'd0: case (cpos[2:0]) 3'd0: ch_w=" "; 3'd1: ch_w="1"; 3'd2: ch_w="6"; 3'd3: ch_w="C"; default: ch_w=" "; endcase
                                2'd1: case (cpos[2:0]) 3'd0: ch_w=" "; 3'd1: ch_w="4"; 3'd2: ch_w="0"; 3'd3: ch_w="%"; default: ch_w=" "; endcase
                                default: case (cpos[2:0]) 3'd0: ch_w=" "; 3'd1: ch_w="4"; 3'd2: ch_w="0"; 3'd3: ch_w="0"; default: ch_w=" "; endcase
                            endcase
                        end else if (y < 10'd630) begin
                            frow_w = y - 10'd591;
                            case (ch_id)
                                2'd0: case (cpos[2:0]) 3'd0: ch_w=" "; 3'd1: ch_w=" "; 3'd2: ch_w="3"; 3'd3: ch_w="C"; default: ch_w=" "; endcase
                                2'd1: case (cpos[2:0]) 3'd0: ch_w=" "; 3'd1: ch_w="2"; 3'd2: ch_w="0"; 3'd3: ch_w="%"; default: ch_w=" "; endcase
                                default: case (cpos[2:0]) 3'd0: ch_w=" "; 3'd1: ch_w="2"; 3'd2: ch_w="0"; 3'd3: ch_w="0"; default: ch_w=" "; endcase
                            endcase
                        end else begin
                            frow_w = y - 10'd682;
                            case (ch_id)
                                2'd0: case (cpos[2:0]) 3'd0: ch_w="-"; 3'd1: ch_w="1"; 3'd2: ch_w="0"; 3'd3: ch_w="C"; default: ch_w=" "; endcase
                                2'd1: case (cpos[2:0]) 3'd0: ch_w=" "; 3'd1: ch_w=" "; 3'd2: ch_w="0"; 3'd3: ch_w="%"; default: ch_w=" "; endcase
                                default: case (cpos[2:0]) 3'd0: ch_w=" "; 3'd1: ch_w=" "; 3'd2: ch_w=" "; 3'd3: ch_w="0"; default: ch_w=" "; endcase
                            endcase
                        end
                    end
                    // 大图波形区 (x=80..1103, y=232..687, gw=1024, gh=456)
                    else if ((x >= 11'd80) && (x < 11'd1104) && (y >= 10'd232) && (y < 10'd688)) begin
                        in_plot_w      = 1'b1;
                        is_detail_w    = 1'b1;
                        plot_ch_w      = ch_id;
                        plot_ed_hi_w   = ed_hi;
                        plot_ed_lo_w   = ed_lo;
                        plot_col_w     = ch_col;
                        plot_hpix_w    = 10'd687 - y;
                        plot_xmod_w    = det_dx[3:0];
                        plot_dot_w     = (x >= 11'd1098);
                        plot_fill_ok_w = (x[1:0] == 2'd0) && (y[1:0] == 2'd0);
                        plot_grid_w    = (((y == 10'd232 || y == 10'd323 || y == 10'd414 || y == 10'd505 || y == 10'd596 || y == 10'd687) && (x[2:0] < 3'd4)) ||
                                          ((x == 11'd336 || x == 11'd592 || x == 11'd848) && (y[2:0] < 3'd4)));
                        if (ch_fault && lang_zh && (y >= 10'd444) && (y < 10'd476) && (x >= 11'd496) && (x < 11'd688)) begin
                            // 2x 放大中文 "传感器已离线" (6 字 x 32 = 192px, x=496..687, y=444..475)
                            dx        = x - 11'd496;
                            fcol_w    = dx[4:1];
                            zh_row_w  = (y - 10'd444) >> 1;
                            txt_en_w  = 1'b1;
                            txt_zh_w  = 1'b1;
                            txt_rgb_w = c_err;
                            case (dx[7:5])
                                3'd0: zh_w=ZH_CHUAN; 3'd1: zh_w=ZH_GAN; 3'd2: zh_w=ZH_QI2;
                                3'd3: zh_w=ZH_YI2;   3'd4: zh_w=ZH_LI;  3'd5: zh_w=ZH_XIAN;
                                default: zh_w=ZH_NONE;
                            endcase
                        end else if (ch_fault && !lang_zh && (y >= 10'd450) && (y < 10'd470) && (x >= 11'd508) && (x < 11'd676)) begin
                            dm12      = divmod12(x - 11'd508);
                            cpos      = {2'd0, dm12[7:4]};
                            fcol_w    = dm12[3:0];
                            frow_w    = y - 10'd450;
                            txt_hd_w  = 1'b1;
                            txt_en_w  = 1'b1;
                            txt_rgb_w = c_err;
                            case (cpos[3:0])
                                4'd0: ch_w="S"; 4'd1: ch_w="E"; 4'd2: ch_w="N"; 4'd3: ch_w="S";
                                4'd4: ch_w="O"; 4'd5: ch_w="R"; 4'd6: ch_w=" "; 4'd7: ch_w="O";
                                4'd8: ch_w="F"; 4'd9: ch_w="F"; 4'd10: ch_w="L"; 4'd11: ch_w="I";
                                4'd12: ch_w="N"; 4'd13: ch_w="E"; default: ch_w=" ";
                            endcase
                        end
                    end
                    // 右侧大图 H / L 徽标 (12x20 AA, 7x12=84px 居中于 1112..1245 -> x=1136..1219)
                    else if ((x >= 11'd1112) && (x < 11'd1246) && (y >= 10'd236) && (y < 10'd276)) begin
                        if ((x == 11'd1112) || (x == 11'd1245) || (y == 10'd236) || (y == 10'd275))
                            bg_w = ed_hi ? c_tab_edit_border : c_err;
                        else begin
                            bg_w = ed_hi ? c_lim_edit_bg : c_lim_hi_bg;
                            if ((y >= 10'd246) && (y < 10'd266) && (x >= 11'd1136) && (x < 11'd1220)) begin
                                dm12      = divmod12(x - 11'd1136);
                                cpos      = {2'd0, dm12[7:4]};
                                fcol_w    = dm12[3:0];
                                frow_w    = y - 10'd246;
                                txt_hd_w  = 1'b1;
                                txt_en_w  = 1'b1;
                                txt_rgb_w = ed_hi ? c_lim_edit_txt : c_lim_hi_txt;
                                case (ch_id)
                                    2'd0: case (cpos[2:0]) 3'd0: ch_w="H"; 3'd1: ch_w=" "; 3'd2: ch_w=dig(tmax_d2); 3'd3: ch_w=dig(tmax_d1); 3'd4: ch_w="."; 3'd5: ch_w=dig(tmax_d0); 3'd6: ch_w="C"; default: ch_w=" "; endcase
                                    2'd1: case (cpos[2:0]) 3'd0: ch_w="H"; 3'd1: ch_w=" "; 3'd2: ch_w=dig(hmax_d2); 3'd3: ch_w=dig(hmax_d1); 3'd4: ch_w="."; 3'd5: ch_w=dig(hmax_d0); 3'd6: ch_w="%"; default: ch_w=" "; endcase
                                    default: case (cpos[2:0]) 3'd0: ch_w="H"; 3'd1: ch_w=" "; 3'd2: ch_w=dig(lmax_d2); 3'd3: ch_w=dig(lmax_d1); 3'd4: ch_w=dig(lmax_d0); 3'd5: ch_w="l"; 3'd6: ch_w="x"; default: ch_w=" "; endcase
                                endcase
                            end
                        end
                    end else if ((x >= 11'd1112) && (x < 11'd1246) && (y >= 10'd644) && (y < 10'd684)) begin
                        if ((x == 11'd1112) || (x == 11'd1245) || (y == 10'd644) || (y == 10'd683))
                            bg_w = ed_lo ? c_tab_edit_border : c_lo;
                        else begin
                            bg_w = ed_lo ? c_lim_edit_bg : c_lim_lo_bg;
                            if ((y >= 10'd654) && (y < 10'd674) && (x >= 11'd1136) && (x < 11'd1220)) begin
                                dm12      = divmod12(x - 11'd1136);
                                cpos      = {2'd0, dm12[7:4]};
                                fcol_w    = dm12[3:0];
                                frow_w    = y - 10'd654;
                                txt_hd_w  = 1'b1;
                                txt_en_w  = 1'b1;
                                txt_rgb_w = ed_lo ? c_lim_edit_txt : c_lim_lo_txt;
                                case (ch_id)
                                    2'd0: case (cpos[2:0]) 3'd0: ch_w="L"; 3'd1: ch_w=tmin_neg?"-":" "; 3'd2: ch_w=dig(tmin_d2); 3'd3: ch_w=dig(tmin_d1); 3'd4: ch_w="."; 3'd5: ch_w=dig(tmin_d0); 3'd6: ch_w="C"; default: ch_w=" "; endcase
                                    2'd1: case (cpos[2:0]) 3'd0: ch_w="L"; 3'd1: ch_w=" "; 3'd2: ch_w=dig(hmin_d2); 3'd3: ch_w=dig(hmin_d1); 3'd4: ch_w="."; 3'd5: ch_w=dig(hmin_d0); 3'd6: ch_w="%"; default: ch_w=" "; endcase
                                    default: case (cpos[2:0]) 3'd0: ch_w="L"; 3'd1: ch_w=" "; 3'd2: ch_w=dig(lmin_d2); 3'd3: ch_w=dig(lmin_d1); 3'd4: ch_w=dig(lmin_d0); 3'd5: ch_w="l"; 3'd6: ch_w="x"; default: ch_w=" "; endcase
                                endcase
                            end
                        end
                    end
                end
            end
        end
    end

    // ========================================================================
    // Stage 1 寄存（与 vga_history_buf 和共享 2-bit AA 字库同步对齐）
    // ========================================================================
    reg [11:0] bg_s1;
    reg        txt_en_s1;
    reg        txt_hd_s1;
    reg        txt_zh_s1;
    reg [7:0]  ch_s1;
    reg [8:0]  zh_s1;
    reg [4:0]  frow_s1;
    reg [3:0]  zh_row_s1_r;
    reg [3:0]  fcol_s1;
    reg [11:0] txt_rgb_s1;

    reg        in_plot_s1, is_detail_s1;
    reg [1:0]  plot_ch_s1;
    reg        plot_ed_hi_s1, plot_ed_lo_s1;
    reg [11:0] plot_col_s1;
    reg [9:0]  plot_hpix_s1;
    reg [3:0]  plot_xmod_s1;
    reg        plot_dot_s1, plot_grid_s1, plot_fill_ok_s1;

    always @(posedge pix_clk) begin
        if (pix_rst) begin
            bg_s1 <= 12'h000; txt_en_s1 <= 1'b0; txt_hd_s1 <= 1'b0; txt_zh_s1 <= 1'b0;
            ch_s1 <= 8'h20; zh_s1 <= 9'd0;
            frow_s1 <= 5'd0; zh_row_s1_r <= 4'd0; fcol_s1 <= 4'd0; txt_rgb_s1 <= 12'h000;
            in_plot_s1 <= 1'b0; is_detail_s1 <= 1'b0; plot_ch_s1 <= 2'd0;
            plot_ed_hi_s1 <= 1'b0; plot_ed_lo_s1 <= 1'b0; plot_col_s1 <= 12'h000;
            plot_hpix_s1 <= 10'd0; plot_xmod_s1 <= 4'd0;
            plot_dot_s1 <= 1'b0; plot_grid_s1 <= 1'b0; plot_fill_ok_s1 <= 1'b0;
        end else begin
            bg_s1 <= bg_w; txt_en_s1 <= txt_en_w; txt_hd_s1 <= txt_hd_w; txt_zh_s1 <= txt_zh_w;
            ch_s1 <= ch_w; zh_s1 <= zh_w;
            frow_s1 <= frow_w; zh_row_s1_r <= zh_row_w; fcol_s1 <= fcol_w; txt_rgb_s1 <= txt_rgb_w;
            in_plot_s1 <= in_plot_w; is_detail_s1 <= is_detail_w; plot_ch_s1 <= plot_ch_w;
            plot_ed_hi_s1 <= plot_ed_hi_w; plot_ed_lo_s1 <= plot_ed_lo_w; plot_col_s1 <= plot_col_w;
            plot_hpix_s1 <= plot_hpix_w; plot_xmod_s1 <= plot_xmod_w;
            plot_dot_s1 <= plot_dot_w; plot_grid_s1 <= plot_grid_w; plot_fill_ok_s1 <= plot_fill_ok_w;
        end
    end

    assign font_ch_s1  = ch_s1;
    assign font_row_s1 = frow_s1;
    assign zh_id_s1    = zh_s1;
    assign zh_row_s1   = zh_row_s1_r;

    // 零乘法器像素高度映射：ALL gh=138 (128+8+2), DETAIL gh=456 (256+128+64+8)
    function [9:0] scale_q;
        input [7:0] q;
        input       is_det;
        reg [17:0] p_det;
        reg [15:0] p_all;
        begin
            p_det = {2'b0, q, 8'b0} + {3'b0, q, 7'b0} + {4'b0, q, 6'b0} + {7'b0, q, 3'b0};
            p_all = {1'b0, q, 7'b0} + {5'b0, q, 3'b0} + {7'b0, q, 1'b0};
            scale_q = is_det ? p_det[17:8] : {2'b0, p_all[15:8]};
        end
    endfunction

    reg [7:0] qc_s1, qp_s1, qhi_s1, qlo_s1;
    always @(*) begin
        case (plot_ch_s1)
            2'd0:    begin qc_s1 = t_cur_q; qp_s1 = t_prev_q; qhi_s1 = q_t_max; qlo_s1 = q_t_min; end
            2'd1:    begin qc_s1 = h_cur_q; qp_s1 = h_prev_q; qhi_s1 = q_h_max; qlo_s1 = q_h_min; end
            default: begin qc_s1 = l_cur_q; qp_s1 = l_prev_q; qhi_s1 = q_l_max; qlo_s1 = q_l_min; end
        endcase
    end

    wire [9:0] s_cur_s1  = scale_q(qc_s1,  is_detail_s1);
    wire [9:0] s_prev_s1 = scale_q(qp_s1,  is_detail_s1);
    wire [9:0] s_hi_s1   = scale_q(qhi_s1, is_detail_s1);
    wire [9:0] s_lo_s1   = scale_q(qlo_s1, is_detail_s1);

    wire [9:0] hp  = plot_hpix_s1;
    wire [9:0] hp1 = plot_hpix_s1 + 10'd1;

    wire hit_span = ((hp <= s_cur_s1) || (hp <= s_prev_s1)) &&
                    ((hp1 >= s_cur_s1) || (hp1 >= s_prev_s1));
    wire hit_cur  = (hp <= s_cur_s1) && (hp1 >= s_cur_s1);
    wire hit_hi   = (hp == s_hi_s1) || (plot_ed_hi_s1 && (hp1 == s_hi_s1 || hp == (s_hi_s1 + 10'd1)));
    wire hit_lo   = (hp == s_lo_s1) || (plot_ed_lo_s1 && (hp1 == s_lo_s1 || hp == (s_lo_s1 + 10'd1)));
    wire hit_dot  = plot_dot_s1 && (hp + 10'd3 >= s_cur_s1) && (hp <= s_cur_s1 + 10'd3);
    wire dash_on  = (plot_xmod_s1 < 4'd10);

    wire [11:0] trace_col_s1 = (qc_s1 > qhi_s1) ? c_err :
                               (qc_s1 < qlo_s1) ? c_lo  : plot_col_s1;

    wire plot_fault_s1 = (plot_ch_s1 == 2'd0) ? t_fault :
                         (plot_ch_s1 == 2'd1) ? h_fault : l_fault;

    reg [11:0] scope_rgb_w;
    always @(*) begin
        if (!in_plot_s1) begin
            scope_rgb_w = bg_s1;
        end else begin
            // 1) 三区底色：红(高) / 绿(安全) / 蓝(低)
            if (hp > s_hi_s1)      scope_rgb_w = c_scope_hi;
            else if (hp < s_lo_s1) scope_rgb_w = c_scope_lo;
            else                   scope_rgb_w = c_scope_safe;

            // 2) 虚线网格
            if (plot_grid_w)
                scope_rgb_w = c_grid;

            // 3) 详图曲线下方点阵填充
            if (is_detail_s1 && !plot_fault_s1 && plot_fill_ok_s1 && (hp < s_cur_s1))
                scope_rgb_w = (qc_s1 > qhi_s1) ? c_lim_hi_bg :
                              (qc_s1 < qlo_s1) ? c_lim_lo_bg : c_grid;

            // 4) 上下警戒虚线（编辑态闪烁琥珀色）
            if (hit_hi && dash_on)
                scope_rgb_w = plot_ed_hi_s1 ? (blink ? c_tab_edit_border : c_ch_temp) : c_err;
            if (hit_lo && dash_on)
                scope_rgb_w = plot_ed_lo_s1 ? (blink ? c_tab_edit_border : c_ch_temp) : c_lo;

            // 5) 实时波形迹线 + 最新点亮块
            if (!plot_fault_s1) begin
                if (hit_span || hit_cur)
                    scope_rgb_w = trace_col_s1;
                if (hit_dot)
                    scope_rgb_w = c_scope_dot;
            end
        end
    end

    reg [11:0] scope_rgb_s2;
    reg        txt_en_s2;
    reg        txt_hd_s2;
    reg        txt_zh_s2;
    reg [3:0]  fcol_s2;
    reg [11:0] txt_rgb_s2;

    wire [1:0] aa_sm_s2 = font_sm_s2[{3'd7 - fcol_s2[2:0], 1'b0} +: 2];
    wire [1:0] aa_lg_s2 = font_lg_s2[{4'd11 - fcol_s2, 1'b0} +: 2];
    wire [1:0] aa_zh_s2 = font_zh_s2[4'd15 - fcol_s2] ? 2'd3 : 2'd0;
    wire [1:0] aa_s2    = txt_en_s2 ? (txt_zh_s2 ? aa_zh_s2 : (txt_hd_s2 ? aa_lg_s2 : aa_sm_s2)) : 2'd0;

    always @(posedge pix_clk) begin
        if (pix_rst) begin
            scope_rgb_s2 <= 12'h000;
            txt_en_s2    <= 1'b0;
            txt_hd_s2    <= 1'b0;
            txt_zh_s2    <= 1'b0;
            fcol_s2      <= 4'd0;
            txt_rgb_s2   <= 12'h000;
            data_rgb     <= 12'h000;
        end else begin
            scope_rgb_s2 <= scope_rgb_w;
            txt_en_s2    <= txt_en_s1;
            txt_hd_s2    <= txt_hd_s1;
            txt_zh_s2    <= txt_zh_s1;
            fcol_s2      <= fcol_s1;
            txt_rgb_s2   <= txt_rgb_s1;

            data_rgb <= blend_aa(scope_rgb_s2, txt_rgb_s2, aa_s2);
        end
    end

endmodule

`default_nettype wire
