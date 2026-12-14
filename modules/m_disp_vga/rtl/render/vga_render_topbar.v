// ============================================================================
//  modules/m_disp_vga/rtl/render/vga_render_topbar.v
//  1280x52 公共顶栏渲染器（全英文 ASCII，3 级像素流水线对齐 vga_disp 第 4 级输出）
//
//  布局 (y = 0..51)：
//    - 左侧：状态方灯 (x=20..31) + 2x 品牌标题 "ECO-BOX OS" (x=38..197)
//            + 模式徽章 "NAV MODE" / "EDIT LOCK" (x=204..287)
//    - 中部：3 页签 (x=294 / 498 / 702, 宽 194px, y=9..42)
//            "01 HOME: ECO-BOX" | "02 DATA: LIMITS" | "03 CONFIG: CTRL"
//    - 右侧：主题徽章 "DARK"/"LIGHT" (x=908..985)
//            + 音频徽章 "MUTED"/"BZ OFF"/"BUZZ!" (x=996..1073)
//            + 总状态框 "ALL IN RANGE"/"OUT OF RANGE"/"SENSOR FAULT" (x=1086..1259)
// ============================================================================
`default_nettype none

module vga_render_topbar (
    input  wire        pix_clk,
    input  wire        pix_rst,
    input  wire [10:0] x,
    input  wire [9:0]  y,
    input  wire [1:0]  page_id,          // 0=HOME, 1=DATA, 2=CONFIG, 3=TEST
    input  wire        edit_mode,        // 1=EDIT LOCK, 0=NAV MODE
    input  wire        lang_zh,          // 0=EN, 1=ZH
    input  wire        test_mode,        // 1=显示 4 页签 (含 04 TEST)
    input  wire        theme_light,      // 0=DARK, 1=LIGHT
    input  wire        global_mute,      // 1=MUTED
    input  wire        buzz_en,          // 1=ON, 0=BZ OFF
    input  wire        buzz_active,      // 1=报警发声中
    input  wire        any_alarm,        // 1=OUT OF RANGE
    input  wire        sensor_fault,     // 1=SENSOR FAULT
    input  wire [5:0]  frame_cnt,        // 帧计数器（用于 LED/BUZZ! 闪烁）
    // 调色板输入
    input  wire [11:0] c_top_bg,
    input  wire [11:0] c_top_alarm,
    input  wire [11:0] c_top_fault,
    input  wire [11:0] c_top_line,
    input  wire [11:0] c_brand_txt,
    input  wire [11:0] c_mode_bg,
    input  wire [11:0] c_mode_fg,
    input  wire [11:0] c_mode_edit_bg,
    input  wire [11:0] c_mode_edit_fg,
    input  wire [11:0] c_tab_bg,
    input  wire [11:0] c_tab_act_bg,
    input  wire [11:0] c_tab_act_edit,
    input  wire [11:0] c_tab_border,
    input  wire [11:0] c_tab_act_border,
    input  wire [11:0] c_tab_edit_border,
    input  wire [11:0] c_tab_txt,
    input  wire [11:0] c_tab_act_txt,
    input  wire [11:0] c_sw_bg,
    input  wire [11:0] c_sw_border,
    input  wire [11:0] c_sw_txt,
    input  wire [11:0] c_st_ok_bg,
    input  wire [11:0] c_st_al_bg,
    input  wire [11:0] c_st_ft_bg,
    input  wire [11:0] c_mute_bg,
    input  wire [11:0] c_mute_fg,
    input  wire [11:0] c_bzoff_bg,
    input  wire [11:0] c_buzz_hi_bg,
    input  wire [11:0] c_buzz_lo_bg,
    input  wire [11:0] c_dim_txt,
    input  wire [11:0] c_ok,
    input  wire [11:0] c_hi,
    input  wire [11:0] c_warn,
    input  wire [11:0] c_err,
    // 共享 2-bit 抗锯齿字库 + 16x16 中文字库接口（Stage 1 输出地址 -> Stage 2 读回行像素）
    output wire [7:0]  font_ch_s1,
    output wire [4:0]  font_row_s1,
    output wire [8:0]  zh_id_s1,
    output wire [3:0]  zh_row_s1,
    input  wire [15:0] font_sm_s2,
    input  wire [23:0] font_lg_s2,
    input  wire [15:0] font_zh_s2,
    output reg  [11:0] topbar_rgb        // Stage 3 寄存输出
);

    `include "../data/vga_zh_ids.vh"

    wire blink_fast = frame_cnt[3];      // ~3.75 Hz 闪烁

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

    // 2-bit AA 零乘法器抗锯齿混合 (0=bg, 1=25%, 2=75%, 3=fg)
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
    // Stage 0 组合译码：底图、边框与文字坐标
    // ------------------------------------------------------------------------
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

    reg [1:0]  tab_idx;
    reg [10:0] tab_dx;
    reg [10:0] tab_w_cur;
    reg        tab_active;
    reg        in_tab;
    reg [11:0] tab_bdr_col;
    reg [3:0]  cpos;
    reg [10:0] rel_x;
    reg [9:0]  rel_y;
    reg [11:0] st_col;
    reg [11:0] st_bg;

    always @(*) begin
        bg_w       = sensor_fault ? c_top_fault : (any_alarm ? c_top_alarm : c_top_bg);
        txt_en_w   = 1'b0;
        txt_hd_w   = 1'b0;
        txt_zh_w   = 1'b0;
        ch_w       = 8'h20;
        zh_w       = ZH_NONE;
        frow_w     = 5'd0;
        zh_row_w   = 4'd0;
        fcol_w     = 4'd0;
        dm12       = 8'd0;
        txt_rgb_w  = c_brand_txt;
        tab_idx    = 2'd0;
        tab_dx     = 11'd0;
        tab_w_cur  = 11'd194;
        tab_active = 1'b0;
        in_tab     = 1'b0;
        tab_bdr_col = c_tab_border;
        cpos       = 4'd0;
        rel_x      = 11'd0;
        rel_y      = 10'd0;
        st_col     = sensor_fault ? c_err : (any_alarm ? c_hi : c_ok);
        st_bg      = sensor_fault ? c_st_ft_bg : (any_alarm ? c_st_al_bg : c_st_ok_bg);

        // 底部 2px 分隔线 (y = 50..51)
        if (y >= 10'd50) begin
            bg_w = edit_mode ? c_tab_edit_border : (any_alarm ? c_err : c_top_line);
        end
        // 左侧运行状态方灯 (x=20..31, y=19..30)
        else if ((x >= 11'd20) && (x < 11'd32) && (y >= 10'd19) && (y < 10'd31)) begin
            if (sensor_fault)
                bg_w = c_err;
            else if (any_alarm)
                bg_w = blink_fast ? c_err : 12'h600;
            else
                bg_w = c_ok;
        end
        // 品牌标题 "ECO-BOX OS" (紧致 12x20 2-bit AA 字库, 10x12=120px -> x=42..161, y=15..34)
        else if ((x >= 11'd42) && (x < 11'd162) && (y >= 10'd15) && (y < 10'd35)) begin
            rel_x     = x - 11'd42;
            rel_y     = y - 10'd15;
            dm12      = divmod12(rel_x[7:0]);
            cpos      = dm12[7:4];
            fcol_w    = dm12[3:0];
            frow_w    = rel_y[4:0];
            txt_hd_w  = 1'b1;
            txt_en_w  = 1'b1;
            txt_rgb_w = c_brand_txt;
            case (cpos)
                4'd0: ch_w = "E";
                4'd1: ch_w = "C";
                4'd2: ch_w = "O";
                4'd3: ch_w = "-";
                4'd4: ch_w = "B";
                4'd5: ch_w = "O";
                4'd6: ch_w = "X";
                4'd7: ch_w = " ";
                4'd8: ch_w = "O";
                4'd9: ch_w = "S";
                default: ch_w = " ";
            endcase
        end
        // 模式徽章 "NAV MODE" / "EDIT LOCK" / "TEST MODE" 或中文 (x=204..287, y=11..38)
        else if ((x >= 11'd204) && (x < 11'd288) && (y >= 10'd11) && (y < 10'd39)) begin
            if ((x == 11'd204) || (x == 11'd287) || (y == 10'd11) || (y == 10'd38)) begin
                bg_w = edit_mode ? c_mode_edit_fg : (test_mode ? c_warn : c_mode_fg);
            end else begin
                bg_w = edit_mode ? c_mode_edit_bg : c_mode_bg;
                if (lang_zh && (y >= 10'd17) && (y < 10'd33) && (x >= 11'd214) && (x < 11'd278)) begin
                    rel_x     = x - 11'd214;
                    fcol_w    = rel_x[3:0];
                    zh_row_w  = y - 10'd17;
                    txt_en_w  = 1'b1;
                    txt_zh_w  = 1'b1;
                    txt_rgb_w = edit_mode ? c_mode_edit_fg : (test_mode ? c_warn : c_mode_fg);
                    if (edit_mode) begin
                        case (rel_x[5:4]) 2'd0: zh_w=ZH_BIAN; 2'd1: zh_w=ZH_JI; 2'd2: zh_w=ZH_SUO; 2'd3: zh_w=ZH_DING; endcase
                    end else if (test_mode) begin
                        case (rel_x[5:4]) 2'd0: zh_w=ZH_CE; 2'd1: zh_w=ZH_SHI; 2'd2: zh_w=ZH_ZHONG; 2'd3: zh_w=ZH_NONE; endcase
                    end else begin
                        case (rel_x[5:4]) 2'd0: zh_w=ZH_DAO; 2'd1: zh_w=ZH_HANG; 2'd2: zh_w=ZH_MO; 2'd3: zh_w=ZH_SHI2; endcase
                    end
                end else if (!lang_zh && (y >= 10'd19) && (y < 10'd31)) begin
                    frow_w    = y - 10'd19;
                    txt_rgb_w = edit_mode ? c_mode_edit_fg : (test_mode ? c_warn : c_mode_fg);
                    if (edit_mode && (x >= 11'd210) && (x < 11'd282)) begin
                        rel_x    = x - 11'd210;
                        cpos     = rel_x[6:3];
                        fcol_w   = {1'b0, rel_x[2:0]};
                        txt_en_w = 1'b1;
                        case (cpos)
                            4'd0: ch_w = "E"; 4'd1: ch_w = "D"; 4'd2: ch_w = "I"; 4'd3: ch_w = "T";
                            4'd4: ch_w = " "; 4'd5: ch_w = "L"; 4'd6: ch_w = "O"; 4'd7: ch_w = "C";
                            4'd8: ch_w = "K"; default: ch_w = " ";
                        endcase
                    end else if (!edit_mode && test_mode && (x >= 11'd214) && (x < 11'd278)) begin
                        rel_x    = x - 11'd214;
                        cpos     = rel_x[6:3];
                        fcol_w   = {1'b0, rel_x[2:0]};
                        txt_en_w = 1'b1;
                        case (cpos)
                            4'd0: ch_w = "T"; 4'd1: ch_w = "E"; 4'd2: ch_w = "S"; 4'd3: ch_w = "T";
                            4'd4: ch_w = " "; 4'd5: ch_w = "O"; 4'd6: ch_w = "N"; 4'd7: ch_w = " ";
                            default: ch_w = " ";
                        endcase
                    end else if (!edit_mode && !test_mode && (x >= 11'd214) && (x < 11'd278)) begin
                        rel_x    = x - 11'd214;
                        cpos     = rel_x[6:3];
                        fcol_w   = {1'b0, rel_x[2:0]};
                        txt_en_w = 1'b1;
                        case (cpos)
                            4'd0: ch_w = "N"; 4'd1: ch_w = "A"; 4'd2: ch_w = "V"; 4'd3: ch_w = " ";
                            4'd4: ch_w = "M"; 4'd5: ch_w = "O"; 4'd6: ch_w = "D"; 4'd7: ch_w = "E";
                            default: ch_w = " ";
                        endcase
                    end
                end
            end
        end
        // 中部 3 页签 (test_mode=0) 或 4 页签 (test_mode=1) (x=294..895, y=9..42)
        else if ((y >= 10'd9) && (y < 10'd43) && (x >= 11'd294) && (x < 11'd896)) begin
            if (!test_mode) begin
                tab_w_cur = 11'd194;
                if (x < 11'd488) begin
                    in_tab = 1'b1; tab_idx = 2'd0; tab_dx = x - 11'd294;
                end else if ((x >= 11'd498) && (x < 11'd692)) begin
                    in_tab = 1'b1; tab_idx = 2'd1; tab_dx = x - 11'd498;
                end else if (x >= 11'd702) begin
                    in_tab = 1'b1; tab_idx = 2'd2; tab_dx = x - 11'd702;
                end
            end else begin
                tab_w_cur = 11'd144;
                if (x < 11'd438) begin
                    in_tab = 1'b1; tab_idx = 2'd0; tab_dx = x - 11'd294;
                end else if ((x >= 11'd446) && (x < 11'd590)) begin
                    in_tab = 1'b1; tab_idx = 2'd1; tab_dx = x - 11'd446;
                end else if ((x >= 11'd598) && (x < 11'd742)) begin
                    in_tab = 1'b1; tab_idx = 2'd2; tab_dx = x - 11'd598;
                end else if ((x >= 11'd750) && (x < 11'd894)) begin
                    in_tab = 1'b1; tab_idx = 2'd3; tab_dx = x - 11'd750;
                end
            end

            if (in_tab) begin
                tab_active  = (page_id == tab_idx);
                tab_bdr_col = tab_active ? (edit_mode ? c_tab_edit_border : c_tab_act_border) : c_tab_border;

                if (tab_active && (y >= 10'd40)) begin
                    bg_w = edit_mode ? c_tab_edit_border : c_tab_act_border;
                end else if ((tab_dx == 11'd0) || (tab_dx == (tab_w_cur - 11'd1)) || (y == 10'd9) || (y == 10'd42)) begin
                    bg_w = tab_bdr_col;
                end else begin
                    bg_w = tab_active ? (edit_mode ? c_tab_act_edit : c_tab_act_bg) : c_tab_bg;
                    if (lang_zh) begin
                        // 中文 4 字 (64px) 居中：3页签 dx=65..128，4页签 dx=40..103，y=17..32
                        if ((y >= 10'd17) && (y < 10'd33) &&
                            ((!test_mode && tab_dx >= 11'd65 && tab_dx < 11'd129) ||
                             ( test_mode && tab_dx >= 11'd40 && tab_dx < 11'd104))) begin
                            rel_x     = test_mode ? (tab_dx - 11'd40) : (tab_dx - 11'd65);
                            fcol_w    = rel_x[3:0];
                            zh_row_w  = y - 10'd17;
                            txt_en_w  = 1'b1;
                            txt_zh_w  = 1'b1;
                            txt_rgb_w = tab_active ? c_tab_act_txt : c_tab_txt;
                            case ({tab_idx, rel_x[5:4]})
                                {2'd0, 2'd0}: zh_w = ZH_SHENG; {2'd0, 2'd1}: zh_w = ZH_TAI;  {2'd0, 2'd2}: zh_w = ZH_SHOU; {2'd0, 2'd3}: zh_w = ZH_YE;
                                {2'd1, 2'd0}: zh_w = ZH_SHU;   {2'd1, 2'd1}: zh_w = ZH_JU;   {2'd1, 2'd2}: zh_w = ZH_QU;   {2'd1, 2'd3}: zh_w = ZH_XIAN;
                                {2'd2, 2'd0}: zh_w = ZH_XI;    {2'd2, 2'd1}: zh_w = ZH_TONG; {2'd2, 2'd2}: zh_w = ZH_PEI;  {2'd2, 2'd3}: zh_w = ZH_ZHI;
                                {2'd3, 2'd0}: zh_w = ZH_YING;  {2'd3, 2'd1}: zh_w = ZH_JIAN; {2'd3, 2'd2}: zh_w = ZH_CE;   {2'd3, 2'd3}: zh_w = ZH_SHI;
                                default: zh_w = ZH_NONE;
                            endcase
                        end
                    end else if (!test_mode && (y >= 10'd19) && (y < 10'd31) && (tab_dx >= 11'd33) && (tab_dx < 11'd161)) begin
                        rel_x     = tab_dx - 11'd33;
                        cpos      = rel_x[6:3];
                        fcol_w    = {1'b0, rel_x[2:0]};
                        frow_w    = y - 10'd19;
                        txt_en_w  = 1'b1;
                        txt_rgb_w = tab_active ? c_tab_act_txt : c_tab_txt;
                        case (tab_idx)
                            2'd0: begin // "01 HOME: ECO-BOX"
                                case (cpos)
                                    4'd0:  ch_w = "0"; 4'd1:  ch_w = "1"; 4'd2:  ch_w = " ";
                                    4'd3:  ch_w = "H"; 4'd4:  ch_w = "O"; 4'd5:  ch_w = "M";
                                    4'd6:  ch_w = "E"; 4'd7:  ch_w = ":"; 4'd8:  ch_w = " ";
                                    4'd9:  ch_w = "E"; 4'd10: ch_w = "C"; 4'd11: ch_w = "O";
                                    4'd12: ch_w = "-"; 4'd13: ch_w = "B"; 4'd14: ch_w = "O";
                                    4'd15: ch_w = "X";
                                endcase
                            end
                            2'd1: begin // "02 DATA: LIMITS "
                                case (cpos)
                                    4'd0:  ch_w = "0"; 4'd1:  ch_w = "2"; 4'd2:  ch_w = " ";
                                    4'd3:  ch_w = "D"; 4'd4:  ch_w = "A"; 4'd5:  ch_w = "T";
                                    4'd6:  ch_w = "A"; 4'd7:  ch_w = ":"; 4'd8:  ch_w = " ";
                                    4'd9:  ch_w = "L"; 4'd10: ch_w = "I"; 4'd11: ch_w = "M";
                                    4'd12: ch_w = "I"; 4'd13: ch_w = "T"; 4'd14: ch_w = "S";
                                    4'd15: ch_w = " ";
                                endcase
                            end
                            default: begin // "03 CONFIG: CTRL "
                                case (cpos)
                                    4'd0:  ch_w = "0"; 4'd1:  ch_w = "3"; 4'd2:  ch_w = " ";
                                    4'd3:  ch_w = "C"; 4'd4:  ch_w = "O"; 4'd5:  ch_w = "N";
                                    4'd6:  ch_w = "F"; 4'd7:  ch_w = "I"; 4'd8:  ch_w = "G";
                                    4'd9:  ch_w = ":"; 4'd10: ch_w = " "; 4'd11: ch_w = "C";
                                    4'd12: ch_w = "T"; 4'd13: ch_w = "R"; 4'd14: ch_w = "L";
                                    4'd15: ch_w = " ";
                                endcase
                            end
                        endcase
                    end else if (test_mode && (y >= 10'd19) && (y < 10'd31) && (tab_dx >= 11'd36) && (tab_dx < 11'd108)) begin
                        // 4 页签英文短标 (9字=72px): "01 HOME  " / "02 DATA  " / "03 CONFIG" / "04 TEST  "
                        rel_x     = tab_dx - 11'd36;
                        cpos      = rel_x[6:3];
                        fcol_w    = {1'b0, rel_x[2:0]};
                        frow_w    = y - 10'd19;
                        txt_en_w  = 1'b1;
                        txt_rgb_w = tab_active ? c_tab_act_txt : c_tab_txt;
                        case (tab_idx)
                            2'd0: case (cpos) 4'd0: ch_w="0"; 4'd1: ch_w="1"; 4'd2: ch_w=" "; 4'd3: ch_w="H"; 4'd4: ch_w="O"; 4'd5: ch_w="M"; 4'd6: ch_w="E"; default: ch_w=" "; endcase
                            2'd1: case (cpos) 4'd0: ch_w="0"; 4'd1: ch_w="2"; 4'd2: ch_w=" "; 4'd3: ch_w="D"; 4'd4: ch_w="A"; 4'd5: ch_w="T"; 4'd6: ch_w="A"; default: ch_w=" "; endcase
                            2'd2: case (cpos) 4'd0: ch_w="0"; 4'd1: ch_w="3"; 4'd2: ch_w=" "; 4'd3: ch_w="C"; 4'd4: ch_w="O"; 4'd5: ch_w="N"; 4'd6: ch_w="F"; 4'd7: ch_w="I"; 4'd8: ch_w="G"; default: ch_w=" "; endcase
                            default: case (cpos) 4'd0: ch_w="0"; 4'd1: ch_w="4"; 4'd2: ch_w=" "; 4'd3: ch_w="T"; 4'd4: ch_w="E"; 4'd5: ch_w="S"; 4'd6: ch_w="T"; default: ch_w=" "; endcase
                        endcase
                    end
                end
            end
        end
        // 主题徽章 "DARK" / "LIGHT" 或 "深色" / "浅色" (x=908..985, y=11..38)
        else if ((x >= 11'd908) && (x < 11'd986) && (y >= 10'd11) && (y < 10'd39)) begin
            if ((x == 11'd908) || (x == 11'd985) || (y == 10'd11) || (y == 10'd38)) begin
                bg_w = c_sw_border;
            end else begin
                bg_w = c_sw_bg;
                if (lang_zh && (y >= 10'd17) && (y < 10'd33) && (x >= 11'd931) && (x < 11'd963)) begin
                    rel_x     = x - 11'd931;
                    fcol_w    = rel_x[3:0];
                    zh_row_w  = y - 10'd17;
                    txt_en_w  = 1'b1;
                    txt_zh_w  = 1'b1;
                    txt_rgb_w = c_sw_txt;
                    zh_w      = rel_x[4] ? ZH_SE : (theme_light ? ZH_QIAN : ZH_SHEN);
                end else if (!lang_zh && (y >= 10'd19) && (y < 10'd31)) begin
                    frow_w    = y - 10'd19;
                    txt_rgb_w = c_sw_txt;
                    if (theme_light && (x >= 11'd927) && (x < 11'd967)) begin
                        rel_x    = x - 11'd927;
                        cpos     = rel_x[6:3];
                        fcol_w   = {1'b0, rel_x[2:0]};
                        txt_en_w = 1'b1;
                        case (cpos)
                            4'd0: ch_w = "L"; 4'd1: ch_w = "I"; 4'd2: ch_w = "G";
                            4'd3: ch_w = "H"; 4'd4: ch_w = "T"; default: ch_w = " ";
                        endcase
                    end else if (!theme_light && (x >= 11'd931) && (x < 11'd963)) begin
                        rel_x    = x - 11'd931;
                        cpos     = rel_x[6:3];
                        fcol_w   = {1'b0, rel_x[2:0]};
                        txt_en_w = 1'b1;
                        case (cpos)
                            4'd0: ch_w = "D"; 4'd1: ch_w = "A";
                            4'd2: ch_w = "R"; 4'd3: ch_w = "K"; default: ch_w = " ";
                        endcase
                    end
                end
            end
        end
        // 音频状态徽章 "MUTED" / "BZ OFF" / "BUZZ!" 或 "静音"/"闭音"/"发声" (x=996..1073, y=11..38)
        else if ((global_mute || !buzz_en || buzz_active) &&
                 (x >= 11'd996) && (x < 11'd1074) && (y >= 10'd11) && (y < 10'd39)) begin
            if ((x == 11'd996) || (x == 11'd1073) || (y == 10'd11) || (y == 10'd38)) begin
                bg_w = global_mute ? c_warn : (!buzz_en ? c_dim_txt : c_err);
            end else begin
                bg_w = global_mute ? c_mute_bg :
                       (!buzz_en)  ? c_bzoff_bg :
                       blink_fast  ? c_buzz_hi_bg : c_buzz_lo_bg;
                if (lang_zh && (y >= 10'd17) && (y < 10'd33) && (x >= 11'd1019) && (x < 11'd1051)) begin
                    rel_x     = x - 11'd1019;
                    fcol_w    = rel_x[3:0];
                    zh_row_w  = y - 10'd17;
                    txt_en_w  = 1'b1;
                    txt_zh_w  = 1'b1;
                    if (global_mute) begin
                        txt_rgb_w = c_mute_fg;
                        zh_w      = rel_x[4] ? ZH_YIN : ZH_JING;
                    end else if (!buzz_en) begin
                        txt_rgb_w = c_dim_txt;
                        zh_w      = rel_x[4] ? ZH_YIN : ZH_BI;
                    end else begin
                        txt_rgb_w = (blink_fast || !theme_light) ? 12'hFFF : c_err;
                        zh_w      = rel_x[4] ? ZH_SHENG2 : ZH_FA;
                    end
                end else if (!lang_zh && (y >= 10'd19) && (y < 10'd31)) begin
                    frow_w = y - 10'd19;
                    if (global_mute && (x >= 11'd1015) && (x < 11'd1055)) begin
                        rel_x     = x - 11'd1015;
                        cpos      = rel_x[6:3];
                        fcol_w    = {1'b0, rel_x[2:0]};
                        txt_en_w  = 1'b1;
                        txt_rgb_w = c_mute_fg;
                        case (cpos)
                            4'd0: ch_w = "M"; 4'd1: ch_w = "U"; 4'd2: ch_w = "T";
                            4'd3: ch_w = "E"; 4'd4: ch_w = "D"; default: ch_w = " ";
                        endcase
                    end else if (!global_mute && !buzz_en && (x >= 11'd1011) && (x < 11'd1059)) begin
                        rel_x     = x - 11'd1011;
                        cpos      = rel_x[6:3];
                        fcol_w    = {1'b0, rel_x[2:0]};
                        txt_en_w  = 1'b1;
                        txt_rgb_w = c_dim_txt;
                        case (cpos)
                            4'd0: ch_w = "B"; 4'd1: ch_w = "Z"; 4'd2: ch_w = " ";
                            4'd3: ch_w = "O"; 4'd4: ch_w = "F"; 4'd5: ch_w = "F";
                            default: ch_w = " ";
                        endcase
                    end else if (!global_mute && buzz_en && buzz_active && (x >= 11'd1015) && (x < 11'd1055)) begin
                        rel_x     = x - 11'd1015;
                        cpos      = rel_x[6:3];
                        fcol_w    = {1'b0, rel_x[2:0]};
                        txt_en_w  = 1'b1;
                        txt_rgb_w = (blink_fast || !theme_light) ? 12'hFFF : c_err;
                        case (cpos)
                            4'd0: ch_w = "B"; 4'd1: ch_w = "U"; 4'd2: ch_w = "Z";
                            4'd3: ch_w = "Z"; 4'd4: ch_w = "!"; default: ch_w = " ";
                        endcase
                    end
                end
            end
        end
        // 右侧总状态框 (x=1086..1259, y=10..39)
        else if ((x >= 11'd1086) && (x < 11'd1260) && (y >= 10'd10) && (y < 10'd40)) begin
            if ((x <= 11'd1087) || (x >= 11'd1258) || (y <= 10'd11) || (y >= 10'd38)) begin
                bg_w = st_col;
            end else begin
                bg_w = st_bg;
                if (lang_zh && (y >= 10'd17) && (y < 10'd33) && (x >= 11'd1141) && (x < 11'd1205)) begin
                    rel_x     = x - 11'd1141;
                    fcol_w    = rel_x[3:0];
                    zh_row_w  = y - 10'd17;
                    txt_en_w  = 1'b1;
                    txt_zh_w  = 1'b1;
                    txt_rgb_w = st_col;
                    if (sensor_fault) begin
                        case (rel_x[5:4]) 2'd0: zh_w=ZH_CHUAN; 2'd1: zh_w=ZH_GAN; 2'd2: zh_w=ZH_GU; 2'd3: zh_w=ZH_ZHANG; endcase
                    end else if (any_alarm) begin
                        case (rel_x[5:4]) 2'd0: zh_w=ZH_HUAN; 2'd1: zh_w=ZH_JING2; 2'd2: zh_w=ZH_GAO; 2'd3: zh_w=ZH_JING3; endcase
                    end else begin
                        case (rel_x[5:4]) 2'd0: zh_w=ZH_QUAN; 2'd1: zh_w=ZH_LU; 2'd2: zh_w=ZH_ZHENG; 2'd3: zh_w=ZH_CHANG; endcase
                    end
                end else if (!lang_zh && (y >= 10'd19) && (y < 10'd31) && (x >= 11'd1125) && (x < 11'd1221)) begin
                    rel_x     = x - 11'd1125;
                    cpos      = rel_x[6:3];
                    fcol_w    = {1'b0, rel_x[2:0]};
                    frow_w    = y - 10'd19;
                    txt_en_w  = 1'b1;
                    txt_rgb_w = st_col;
                    if (sensor_fault) begin // "SENSOR FAULT"
                        case (cpos)
                            4'd0:  ch_w = "S"; 4'd1:  ch_w = "E"; 4'd2:  ch_w = "N";
                            4'd3:  ch_w = "S"; 4'd4:  ch_w = "O"; 4'd5:  ch_w = "R";
                            4'd6:  ch_w = " "; 4'd7:  ch_w = "F"; 4'd8:  ch_w = "A";
                            4'd9:  ch_w = "U"; 4'd10: ch_w = "L"; 4'd11: ch_w = "T";
                            default: ch_w = " ";
                        endcase
                    end else if (any_alarm) begin // "OUT OF RANGE"
                        case (cpos)
                            4'd0:  ch_w = "O"; 4'd1:  ch_w = "U"; 4'd2:  ch_w = "T";
                            4'd3:  ch_w = " "; 4'd4:  ch_w = "O"; 4'd5:  ch_w = "F";
                            4'd6:  ch_w = " "; 4'd7:  ch_w = "R"; 4'd8:  ch_w = "A";
                            4'd9:  ch_w = "N"; 4'd10: ch_w = "G"; 4'd11: ch_w = "E";
                            default: ch_w = " ";
                        endcase
                    end else begin // "ALL IN RANGE"
                        case (cpos)
                            4'd0:  ch_w = "A"; 4'd1:  ch_w = "L"; 4'd2:  ch_w = "L";
                            4'd3:  ch_w = " "; 4'd4:  ch_w = "I"; 4'd5:  ch_w = "N";
                            4'd6:  ch_w = " "; 4'd7:  ch_w = "R"; 4'd8:  ch_w = "A";
                            4'd9:  ch_w = "N"; 4'd10: ch_w = "G"; 4'd11: ch_w = "E";
                            default: ch_w = " ";
                        endcase
                    end
                end
            end
        end
    end

    // ------------------------------------------------------------------------
    // Stage 1 寄存 -> 共享 AA + 中文字库查表 -> Stage 2 混合 -> Stage 3 输出
    // ------------------------------------------------------------------------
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

    assign font_ch_s1  = ch_s1;
    assign font_row_s1 = frow_s1;
    assign zh_id_s1    = zh_s1;
    assign zh_row_s1   = zh_row_s1_r;

    wire [1:0] aa_sm_s2 = font_sm_s2[{3'd7 - fcol_s2[2:0], 1'b0} +: 2];
    wire [1:0] aa_lg_s2 = font_lg_s2[{4'd11 - fcol_s2, 1'b0} +: 2];
    wire [1:0] aa_zh_s2 = font_zh_s2[4'd15 - fcol_s2] ? 2'd3 : 2'd0;
    wire [1:0] aa_s2    = txt_en_s2 ? (txt_zh_s2 ? aa_zh_s2 : (txt_hd_s2 ? aa_lg_s2 : aa_sm_s2)) : 2'd0;

    always @(posedge pix_clk) begin
        if (pix_rst) begin
            bg_s1       <= 12'h000;
            txt_en_s1   <= 1'b0;
            txt_hd_s1   <= 1'b0;
            txt_zh_s1   <= 1'b0;
            ch_s1       <= 8'h20;
            zh_s1       <= 9'd0;
            frow_s1     <= 5'd0;
            zh_row_s1_r <= 4'd0;
            fcol_s1     <= 4'd0;
            txt_rgb_s1  <= 12'h000;

            bg_s2       <= 12'h000;
            txt_en_s2   <= 1'b0;
            txt_hd_s2   <= 1'b0;
            txt_zh_s2   <= 1'b0;
            fcol_s2     <= 4'd0;
            txt_rgb_s2  <= 12'h000;

            topbar_rgb  <= 12'h000;
        end else begin
            bg_s1       <= bg_w;
            txt_en_s1   <= txt_en_w;
            txt_hd_s1   <= txt_hd_w;
            txt_zh_s1   <= txt_zh_w;
            ch_s1       <= ch_w;
            zh_s1       <= zh_w;
            frow_s1     <= frow_w;
            zh_row_s1_r <= zh_row_w;
            fcol_s1     <= fcol_w;
            txt_rgb_s1  <= txt_rgb_w;

            bg_s2       <= bg_s1;
            txt_en_s2   <= txt_en_s1;
            txt_hd_s2   <= txt_hd_s1;
            txt_zh_s2   <= txt_zh_s1;
            fcol_s2     <= fcol_s1;
            txt_rgb_s2  <= txt_rgb_s1;

            topbar_rgb  <= blend_aa(bg_s2, txt_rgb_s2, aa_s2);
        end
    end

endmodule

`default_nettype wire
