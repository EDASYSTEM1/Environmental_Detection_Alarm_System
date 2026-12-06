// ============================================================================
//  modules/m_disp_vga/rtl/render/vga_render_test.v
//  界面 4 (04 TEST) 硬件测试只读监控页（1280x720，3 级像素流水线，全中英双语）
//
//  布局 (y = 52..719)：
//    1) 顶部横幅 (y = 64..152)：
//       - 同轴冲突 (|test_conflict != 0) 时拉起红底亮黄边框 2x 放大加粗大字冲突告警；
//       - 无冲突时显示测试模式只读运行提示。
//    2) 上半主区 (y = 168..424)：板载 SW[9:0] 虚拟拨片实景矩阵（从左 SW9 到右 SW0）。
//    3) 下半左区 (x = 24..628, y = 440..700)：合成环境实时数值与三路在线/冲突状态。
//    4) 下半右区 (x = 644..1255, y = 440..700)：多并发声学调度实时监视面板。
// ============================================================================
`default_nettype none

module vga_render_test (
    input  wire        pix_clk,
    input  wire        pix_rst,
    input  wire [10:0] x,
    input  wire [9:0]  y,
    input  wire        lang_zh,          // 0=EN, 1=ZH
    input  wire [15:0] sw_sync,          // 板载 16 路拨码实时态
    input  wire [2:0]  fault_detail,     // {ls_fault, humi_fault, temp_fault}
    input  wire [2:0]  test_conflict,    // {l_conflict, h_conflict, t_conflict}
    input  wire [3:0]  alarm_level,
    input  wire [5:0]  alarm_detail,     // {l_low,l_high,h_low,h_high,t_low,t_high}
    input  wire [1:0]  audio_phase,      // 0=IDLE,1=BUZZ,2=VOICE,3=COOL
    input  wire [3:0]  buzz_pattern_id,  // 0..9
    input  wire [1:0]  audio_mode,       // 0=DUAL,1=BUZZ,2=VOICE
    input  wire        ddr_voice_ready,
    input  wire        global_mute,
    input  wire        buzz_en,
    input  wire [5:0]  frame_cnt,
    // 实时 BCD 数值
    input  wire        t_neg,
    input  wire [3:0]  t_d2, t_d1, t_d0,
    input  wire [3:0]  h_d3, h_d2, h_d1, h_d0,
    input  wire [3:0]  l_d3, l_d2, l_d1, l_d0,
    // 调色板
    input  wire [11:0] c_page_bg,
    input  wire [11:0] c_card_bg,
    input  wire [11:0] c_card_border,
    input  wire [11:0] c_val_txt,
    input  wire [11:0] c_sub_txt,
    input  wire [11:0] c_dim_txt,
    input  wire [11:0] c_ok,
    input  wire [11:0] c_hi,
    input  wire [11:0] c_lo,
    input  wire [11:0] c_warn,
    input  wire [11:0] c_err,
    input  wire [11:0] c_ch_temp,
    input  wire [11:0] c_ch_humi,
    input  wire [11:0] c_ch_lux,
    input  wire [11:0] c_tab_act_border,
    // 共享 ASCII + 中文字库接口（Stage 1 输出 -> Stage 2 读回）
    output wire [7:0]  font_ch_s1,
    output wire [4:0]  font_row_s1,
    output wire [8:0]  zh_id_s1,
    output wire [3:0]  zh_row_s1,
    input  wire [15:0] font_sm_s2,
    input  wire [23:0] font_lg_s2,
    input  wire [15:0] font_zh_s2,
    output reg  [11:0] test_rgb
);

    `include "../data/vga_zh_ids.vh"

    wire any_conflict = (test_conflict != 3'b000);
    wire blink_fast   = frame_cnt[3];
    wire full_mask    = sw_sync[0];

    // 无除法 12px 步进译码 (用于大号 12x20 BCD 数值)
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
            else                 begin q = 4'd7;  r = v - 8'd84; end
            divmod12 = {q, r};
        end
    endfunction

    // ------------------------------------------------------------------------
    // Stage 0 组合译码
    // ------------------------------------------------------------------------
    reg [11:0] bg_w;
    reg        txt_en_w;
    reg        txt_zh_w;
    reg        txt_lg_w;
    reg        txt_bold_w;
    reg [7:0]  ch_w;
    reg [8:0]  zh_w;
    reg [4:0]  frow_w;
    reg [3:0]  zh_row_w;
    reg [3:0]  fcol_w;
    reg [11:0] txt_rgb_w;

    // 辅助局部变量
    reg        in_sw_card;
    reg [3:0]  sw_bit;
    reg [7:0]  sw_dx;
    reg [8:0]  sw_dy;
    reg        sw_val;
    reg        sw_is_conf;
    reg        sw_is_off_fault;
    reg        sw_is_act_alarm;
    reg [11:0] sw_bdr_c;
    reg [11:0] sw_lever_c;
    reg [10:0] rx;
    reg [9:0]  ry;
    reg [5:0]  cpos;
    reg [7:0]  dm12;

    always @(*) begin
        bg_w            = c_page_bg;
        txt_en_w        = 1'b0;
        txt_zh_w        = 1'b0;
        txt_lg_w        = 1'b0;
        txt_bold_w      = 1'b0;
        ch_w            = 8'h20;
        zh_w            = ZH_NONE;
        frow_w          = 5'd0;
        zh_row_w        = 4'd0;
        fcol_w          = 4'd0;
        txt_rgb_w       = c_val_txt;

        in_sw_card      = 1'b0;
        sw_bit          = 4'd0;
        sw_dx           = 8'd0;
        sw_dy           = 9'd0;
        sw_val          = 1'b0;
        sw_is_conf      = 1'b0;
        sw_is_off_fault = 1'b0;
        sw_is_act_alarm = 1'b0;
        sw_bdr_c        = c_card_border;
        sw_lever_c      = c_dim_txt;
        rx              = 11'd0;
        ry              = 10'd0;
        cpos            = 6'd0;
        dm12            = 8'd0;

        // ====================================================================
        // 1. 顶部横幅 (x=24..1255, y=64..152) — 冲突 2x 大字加粗告警 / 正常只读提示
        // ====================================================================
        if ((x >= 11'd24) && (x < 11'd1256) && (y >= 10'd64) && (y < 10'd152)) begin
            if (any_conflict) begin
                // 4px 亮黄粗边框 + 红底闪烁
                if ((x < 11'd28) || (x >= 11'd1252) || (y < 10'd68) || (y >= 10'd148)) begin
                    bg_w = blink_fast ? 12'hFE0 : 12'hFA0;
                end else begin
                    bg_w = blink_fast ? 12'hA00 : 12'h800;
                    if (lang_zh) begin
                        // 中文 2x 放大加粗大字 (32x32 px/字, 13 字 = 416 px -> x=432..847, y=92..123)
                        if ((x >= 11'd432) && (x < 11'd848) && (y >= 10'd92) && (y < 10'd124)) begin
                            rx         = x - 11'd432;
                            ry         = y - 10'd92;
                            cpos       = {2'd0, rx[8:5]};
                            fcol_w     = rx[4:1];
                            zh_row_w   = ry[4:1];
                            txt_en_w   = 1'b1;
                            txt_zh_w   = 1'b1;
                            txt_bold_w = 1'b1;
                            txt_rgb_w  = 12'hFF8;
                            case (cpos[3:0])
                                4'd0:  zh_w = ZH_SHU2;  // 输
                                4'd1:  zh_w = ZH_RU;    // 入
                                4'd2:  zh_w = ZH_CHONG; // 冲
                                4'd3:  zh_w = ZH_TU;    // 突
                                4'd4:  zh_w = ZH_TAN;   // ！
                                4'd5:  zh_w = test_conflict[0] ? ZH_WEN2  : ZH_NONE; // 温
                                4'd6:  zh_w = test_conflict[1] ? ZH_SHI3  : ZH_NONE; // 湿
                                4'd7:  zh_w = test_conflict[2] ? ZH_GUANG : ZH_NONE; // 光
                                4'd8:  zh_w = ZH_NONE;
                                4'd9:  zh_w = ZH_GAO2;  // 高
                                4'd10: zh_w = ZH_DI;    // 低
                                4'd11: zh_w = ZH_TONG2; // 同
                                4'd12: zh_w = ZH_KAI;   // 开
                                default: zh_w = ZH_NONE;
                            endcase
                        end
                    end else begin
                        // 英文 2x 放大加粗大字 (16x24 px/字, 24 字 = 384 px -> x=448..831, y=96..119)
                        if ((x >= 11'd448) && (x < 11'd832) && (y >= 10'd96) && (y < 10'd120)) begin
                            rx         = x - 11'd448;
                            ry         = y - 10'd96;
                            cpos       = rx[9:4];
                            fcol_w     = {1'b0, rx[3:1]};
                            frow_w     = {1'b0, ry[4:1]};
                            txt_en_w   = 1'b1;
                            txt_bold_w = 1'b1;
                            txt_rgb_w  = 12'hFF8;
                            case (cpos[4:0])
                                5'd0:  ch_w = "C"; 5'd1:  ch_w = "O"; 5'd2:  ch_w = "N"; 5'd3:  ch_w = "F";
                                5'd4:  ch_w = "L"; 5'd5:  ch_w = "I"; 5'd6:  ch_w = "C"; 5'd7:  ch_w = "T";
                                5'd8:  ch_w = "!"; 5'd9:  ch_w = " ";
                                5'd10: ch_w = test_conflict[0] ? "T" : "-";
                                5'd11: ch_w = "/";
                                5'd12: ch_w = test_conflict[1] ? "H" : "-";
                                5'd13: ch_w = "/";
                                5'd14: ch_w = test_conflict[2] ? "L" : "-";
                                5'd15: ch_w = " ";
                                5'd16: ch_w = "H"; 5'd17: ch_w = "I"; 5'd18: ch_w = "+";
                                5'd19: ch_w = "L"; 5'd20: ch_w = "O";
                                default: ch_w = " ";
                            endcase
                        end
                    end
                end
            end else begin
                // 正常只读测试提示横幅
                if ((x < 11'd26) || (x >= 11'd1254) || (y < 10'd66) || (y >= 10'd150)) begin
                    bg_w = full_mask ? c_ok : c_tab_act_border;
                end else begin
                    bg_w = c_card_bg;
                    if (lang_zh) begin
                        // 22 字 x 16 = 352 px -> x=464..815, y=100..115
                        if ((x >= 11'd464) && (x < 11'd816) && (y >= 10'd100) && (y < 10'd116)) begin
                            rx        = x - 11'd464;
                            ry        = y - 10'd100;
                            cpos      = {1'b0, rx[8:4]};
                            fcol_w    = rx[3:0];
                            zh_row_w  = ry[3:0];
                            txt_en_w  = 1'b1;
                            txt_zh_w  = 1'b1;
                            txt_rgb_w = full_mask ? c_ok : c_val_txt;
                            case (cpos[4:0])
                                5'd0:  zh_w = ZH_CE;    // 测
                                5'd1:  zh_w = ZH_SHI;   // 试
                                5'd2:  zh_w = ZH_MO;    // 模
                                5'd3:  zh_w = ZH_SHI2;  // 式
                                5'd4:  zh_w = ZH_YUN2;  // 运
                                5'd5:  zh_w = ZH_XING;  // 行
                                5'd6:  zh_w = ZH_ZHONG; // 中
                                5'd7:  zh_w = ZH_DIAN;  // ·
                                5'd8:  zh_w = ZH_BO2;   // 拨
                                5'd9:  zh_w = ZH_DONG;  // 动
                                5'd10: zh_w = ZH_BAN;   // 板
                                5'd11: zh_w = ZH_ZAI;   // 载
                                5'd12: zh_w = ZH_KAI;   // 开
                                5'd13: zh_w = ZH_GUAN;  // 关
                                5'd14: zh_w = ZH_KONG;  // 控
                                5'd15: zh_w = ZH_ZHI7;  // 制
                                5'd16: zh_w = ZH_ZUO_K; // （
                                5'd17: zh_w = ZH_BEN;   // 本
                                5'd18: zh_w = ZH_YE;    // 页
                                5'd19: zh_w = ZH_ZHI6;  // 只
                                5'd20: zh_w = ZH_DU2;   // 读
                                5'd21: zh_w = ZH_YOU_K; // ）
                                default: zh_w = ZH_NONE;
                            endcase
                        end
                    end else begin
                        // 54 chars x 8 = 432 px -> x=424..855, y=102..113
                        if ((x >= 11'd424) && (x < 11'd856) && (y >= 10'd102) && (y < 10'd114)) begin
                            rx        = x - 11'd424;
                            ry        = y - 10'd102;
                            cpos      = rx[8:3];
                            fcol_w    = {1'b0, rx[2:0]};
                            frow_w    = {1'b0, ry[3:0]};
                            txt_en_w  = 1'b1;
                            txt_rgb_w = full_mask ? c_ok : c_val_txt;
                            case (cpos)
                                6'd0:  ch_w = "T"; 6'd1:  ch_w = "E"; 6'd2:  ch_w = "S"; 6'd3:  ch_w = "T";
                                6'd4:  ch_w = " "; 6'd5:  ch_w = "M"; 6'd6:  ch_w = "O"; 6'd7:  ch_w = "D";
                                6'd8:  ch_w = "E"; 6'd9:  ch_w = " "; 6'd10: ch_w = "A"; 6'd11: ch_w = "C";
                                6'd12: ch_w = "T"; 6'd13: ch_w = "I"; 6'd14: ch_w = "V"; 6'd15: ch_w = "E";
                                6'd16: ch_w = " "; 6'd17: ch_w = "-"; 6'd18: ch_w = " "; 6'd19: ch_w = "U";
                                6'd20: ch_w = "S"; 6'd21: ch_w = "E"; 6'd22: ch_w = " "; 6'd23: ch_w = "S";
                                6'd24: ch_w = "W"; 6'd25: ch_w = "["; 6'd26: ch_w = "9"; 6'd27: ch_w = ":";
                                6'd28: ch_w = "0"; 6'd29: ch_w = "]"; 6'd30: ch_w = " "; 6'd31: ch_w = "(";
                                6'd32: ch_w = "R"; 6'd33: ch_w = "E"; 6'd34: ch_w = "A"; 6'd35: ch_w = "D";
                                6'd36: ch_w = "-"; 6'd37: ch_w = "O"; 6'd38: ch_w = "N"; 6'd39: ch_w = "L";
                                6'd40: ch_w = "Y"; 6'd41: ch_w = " "; 6'd42: ch_w = "P"; 6'd43: ch_w = "A";
                                6'd44: ch_w = "G"; 6'd45: ch_w = "E"; 6'd46: ch_w = ")";
                                default: ch_w = " ";
                            endcase
                        end
                    end
                end
            end
        end

        // ====================================================================
        // 2. 上半主区：SW[9:0] 虚拟拨片实景矩阵 (x=24..1255, y=168..424)
        // ====================================================================
        else if ((x >= 11'd24) && (x < 11'd1256) && (y >= 10'd168) && (y < 10'd424)) begin
            if ((x == 11'd24) || (x == 11'd1255) || (y == 10'd168) || (y == 10'd423)) begin
                bg_w = c_card_border;
            end else begin
                bg_w = c_card_bg;
                // 区块标题 (y=178..193)
                if (lang_zh && (x >= 11'd40) && (x < 11'd168) && (y >= 10'd178) && (y < 10'd194)) begin
                    rx = x - 11'd40; ry = y - 10'd178;
                    fcol_w = rx[3:0]; zh_row_w = ry[3:0];
                    txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_sub_txt;
                    case (rx[6:4])
                        3'd0: zh_w = ZH_BO2;  // 拨
                        3'd1: zh_w = ZH_MA;   // 码
                        3'd2: zh_w = ZH_KAI;  // 开
                        3'd3: zh_w = ZH_GUAN; // 关
                        3'd4: zh_w = ZH_SHI4; // 实
                        3'd5: zh_w = ZH_JING4;// 景
                        3'd6: zh_w = ZH_JU2;  // 矩
                        3'd7: zh_w = ZH_ZHEN; // 阵
                        default: zh_w = ZH_NONE;
                    endcase
                end else if (!lang_zh && (x >= 11'd40) && (x < 11'd240) && (y >= 10'd180) && (y < 10'd192)) begin
                    rx = x - 11'd40; ry = y - 10'd180;
                    fcol_w = {1'b0, rx[2:0]}; frow_w = {1'b0, ry[3:0]};
                    txt_en_w = 1'b1; txt_rgb_w = c_sub_txt;
                    case (rx[7:3])
                        5'd0:  ch_w = "S"; 5'd1:  ch_w = "W"; 5'd2:  ch_w = "["; 5'd3:  ch_w = "9";
                        5'd4:  ch_w = ":"; 5'd5:  ch_w = "0"; 5'd6:  ch_w = "]"; 5'd7:  ch_w = " ";
                        5'd8:  ch_w = "S"; 5'd9:  ch_w = "W"; 5'd10: ch_w = "I"; 5'd11: ch_w = "T";
                        5'd12: ch_w = "C"; 5'd13: ch_w = "H"; 5'd14: ch_w = " "; 5'd15: ch_w = "M";
                        5'd16: ch_w = "A"; 5'd17: ch_w = "T"; 5'd18: ch_w = "R"; 5'd19: ch_w = "I";
                        5'd20: ch_w = "X";
                        default: ch_w = " ";
                    endcase
                end

                // 10 个虚拟拨码卡片 (y=204..408, 宽 112px, 步距 121px, 从左 SW9 到右 SW0)
                if ((y >= 10'd204) && (y < 10'd408)) begin
                    sw_dy = y - 10'd204;
                    if      (x >= 11'd36   && x < 11'd148)  begin in_sw_card = 1'b1; sw_bit = 4'd9; sw_dx = x - 11'd36;   end
                    else if (x >= 11'd157  && x < 11'd269)  begin in_sw_card = 1'b1; sw_bit = 4'd8; sw_dx = x - 11'd157;  end
                    else if (x >= 11'd278  && x < 11'd390)  begin in_sw_card = 1'b1; sw_bit = 4'd7; sw_dx = x - 11'd278;  end
                    else if (x >= 11'd399  && x < 11'd511)  begin in_sw_card = 1'b1; sw_bit = 4'd6; sw_dx = x - 11'd399;  end
                    else if (x >= 11'd520  && x < 11'd632)  begin in_sw_card = 1'b1; sw_bit = 4'd5; sw_dx = x - 11'd520;  end
                    else if (x >= 11'd641  && x < 11'd753)  begin in_sw_card = 1'b1; sw_bit = 4'd4; sw_dx = x - 11'd641;  end
                    else if (x >= 11'd762  && x < 11'd874)  begin in_sw_card = 1'b1; sw_bit = 4'd3; sw_dx = x - 11'd762;  end
                    else if (x >= 11'd883  && x < 11'd995)  begin in_sw_card = 1'b1; sw_bit = 4'd2; sw_dx = x - 11'd883;  end
                    else if (x >= 11'd1004 && x < 11'd1116) begin in_sw_card = 1'b1; sw_bit = 4'd1; sw_dx = x - 11'd1004; end
                    else if (x >= 11'd1125 && x < 11'd1237) begin in_sw_card = 1'b1; sw_bit = 4'd0; sw_dx = x - 11'd1125; end

                    if (in_sw_card) begin
                        sw_val = sw_sync[sw_bit];
                        sw_is_conf = ((sw_bit == 4'd1 || sw_bit == 4'd2) && test_conflict[0]) ||
                                     ((sw_bit == 4'd3 || sw_bit == 4'd4) && test_conflict[1]) ||
                                     ((sw_bit == 4'd5 || sw_bit == 4'd6) && test_conflict[2]);
                        sw_is_off_fault = !full_mask &&
                                          ((sw_bit == 4'd7 && !sw_sync[7]) ||
                                           (sw_bit == 4'd8 && !sw_sync[8]) ||
                                           (sw_bit == 4'd9 && !sw_sync[9]));
                        sw_is_act_alarm = !full_mask && (sw_bit >= 4'd1) && (sw_bit <= 4'd6) && sw_val;

                        sw_bdr_c = sw_is_conf ? 12'hFE0 :
                                   sw_is_off_fault ? c_err :
                                   (sw_bit == 4'd0 && full_mask) ? c_ok :
                                   sw_is_act_alarm ? c_warn : c_card_border;

                        sw_lever_c = sw_is_conf ? 12'hF30 :
                                     sw_is_off_fault ? c_err :
                                     (sw_bit == 4'd0) ? (full_mask ? c_ok : c_tab_act_border) :
                                     (sw_bit >= 4'd7) ? (sw_val ? c_ok : c_err) :
                                     (sw_val ? (full_mask ? c_dim_txt : c_hi) : c_dim_txt);

                        if ((sw_dx == 8'd0) || (sw_dx == 8'd111) || (sw_dy == 9'd0) || (sw_dy == 9'd203)) begin
                            bg_w = sw_bdr_c;
                        end else begin
                            bg_w = sw_is_conf ? 12'h511 : c_page_bg;

                            // 位号 "SW0..SW9" (dx=44..67, dy=10..21)
                            if ((sw_dx >= 8'd44) && (sw_dx < 8'd68) && (sw_dy >= 9'd10) && (sw_dy < 9'd22)) begin
                                fcol_w    = {1'b0, sw_dx[2:0] - 3'd4}; // 44%8=4
                                frow_w    = sw_dy - 9'd10;
                                txt_en_w  = 1'b1;
                                txt_rgb_w = c_val_txt;
                                if (sw_dx < 8'd52) begin
                                    fcol_w = {1'b0, (sw_dx - 8'd44)}; ch_w = "S";
                                end else if (sw_dx < 8'd60) begin
                                    fcol_w = {1'b0, (sw_dx - 8'd52)}; ch_w = "W";
                                end else begin
                                    fcol_w = {1'b0, (sw_dx - 8'd60)}; ch_w = 8'h30 + {4'd0, sw_bit};
                                end
                            end
                            // 虚拟物理拨片外框与滑块 (dx=36..75, dy=32..108)
                            else if ((sw_dx >= 8'd36) && (sw_dx < 8'd76) && (sw_dy >= 9'd32) && (sw_dy < 9'd108)) begin
                                if ((sw_dx < 8'd38) || (sw_dx >= 8'd74) || (sw_dy < 9'd34) || (sw_dy >= 9'd106))
                                    bg_w = c_card_border;
                                else if (sw_val && (sw_dy >= 9'd38) && (sw_dy < 9'd68) && (sw_dx >= 8'd41) && (sw_dx < 8'd71))
                                    bg_w = sw_lever_c; // 上推 ON
                                else if (!sw_val && (sw_dy >= 9'd72) && (sw_dy < 9'd102) && (sw_dx >= 8'd41) && (sw_dx < 8'd71))
                                    bg_w = sw_lever_c; // 下推 OFF
                                else
                                    bg_w = 12'h112; // 槽底
                            end
                            // 状态胶囊 (dy=120..140)
                            else if ((sw_dx >= 8'd16) && (sw_dx < 8'd96) && (sw_dy >= 9'd120) && (sw_dy < 9'd140)) begin
                                bg_w = sw_is_conf ? 12'hA11 :
                                       sw_is_off_fault ? 12'h711 :
                                       (sw_bit == 4'd0 && full_mask) ? 12'h152 : c_card_bg;
                                // ON / OFF / ERR / MSK 文字 (dx=40..71, dy=124..135)
                                if ((sw_dx >= 8'd40) && (sw_dx < 8'd72) && (sw_dy >= 9'd124) && (sw_dy < 9'd136)) begin
                                    rx = {3'd0, sw_dx - 8'd40};
                                    fcol_w = {1'b0, rx[2:0]};
                                    frow_w = sw_dy - 9'd124;
                                    txt_en_w = 1'b1;
                                    txt_rgb_w = sw_is_conf ? 12'hFF0 :
                                                sw_is_off_fault ? 12'hFFF :
                                                (sw_bit == 4'd0 && full_mask) ? 12'h9F9 : c_val_txt;
                                    if (sw_is_conf) begin
                                        case (rx[4:3])
                                            2'd0: ch_w = "C"; 2'd1: ch_w = "O"; 2'd2: ch_w = "N"; 2'd3: ch_w = "F";
                                        endcase
                                    end else if (sw_is_off_fault) begin
                                        case (rx[4:3])
                                            2'd0: ch_w = "O"; 2'd1: ch_w = "F"; 2'd2: ch_w = "F"; 2'd3: ch_w = "!";
                                        endcase
                                    end else if (sw_bit == 4'd0) begin
                                        case (rx[4:3])
                                            2'd0: ch_w = full_mask ? "M" : "T";
                                            2'd1: ch_w = full_mask ? "A" : "E";
                                            2'd2: ch_w = full_mask ? "S" : "S";
                                            2'd3: ch_w = full_mask ? "K" : "T";
                                        endcase
                                    end else if (full_mask) begin
                                        case (rx[4:3])
                                            2'd0: ch_w = "-"; 2'd1: ch_w = "-"; 2'd2: ch_w = "-"; 2'd3: ch_w = "-";
                                        endcase
                                    end else begin
                                        case (rx[4:3])
                                            2'd0: ch_w = sw_val ? " " : "O";
                                            2'd1: ch_w = sw_val ? "O" : "F";
                                            2'd2: ch_w = sw_val ? "N" : "F";
                                            2'd3: ch_w = " ";
                                        endcase
                                    end
                                end
                            end
                            // 功能标签 (dy=156..172 中文4字 / 英文8字)
                            else if (lang_zh && (sw_dx >= 8'd24) && (sw_dx < 8'd88) && (sw_dy >= 9'd156) && (sw_dy < 9'd172)) begin
                                rx = {3'd0, sw_dx - 8'd24};
                                fcol_w = rx[3:0]; zh_row_w = sw_dy - 9'd156;
                                txt_en_w = 1'b1; txt_zh_w = 1'b1;
                                txt_rgb_w = (full_mask && sw_bit != 4'd0) ? c_dim_txt : c_sub_txt;
                                case ({sw_bit, rx[5:4]})
                                    {4'd9, 2'd0}: zh_w = ZH_GUANG; {4'd9, 2'd1}: zh_w = ZH_ZHAO; {4'd9, 2'd2}: zh_w = ZH_CHUAN; {4'd9, 2'd3}: zh_w = ZH_GAN;
                                    {4'd8, 2'd0}: zh_w = ZH_SHI3;  {4'd8, 2'd1}: zh_w = ZH_DU;   {4'd8, 2'd2}: zh_w = ZH_CHUAN; {4'd8, 2'd3}: zh_w = ZH_GAN;
                                    {4'd7, 2'd0}: zh_w = ZH_WEN2;  {4'd7, 2'd1}: zh_w = ZH_DU;   {4'd7, 2'd2}: zh_w = ZH_CHUAN; {4'd7, 2'd3}: zh_w = ZH_GAN;
                                    {4'd6, 2'd0}: zh_w = ZH_GUANG; {4'd6, 2'd1}: zh_w = ZH_ZHAO; {4'd6, 2'd2}: zh_w = ZH_GUO;   {4'd6, 2'd3}: zh_w = ZH_AN2;
                                    {4'd5, 2'd0}: zh_w = ZH_GUANG; {4'd5, 2'd1}: zh_w = ZH_ZHAO; {4'd5, 2'd2}: zh_w = ZH_GUO;   {4'd5, 2'd3}: zh_w = ZH_QIANG;
                                    {4'd4, 2'd0}: zh_w = ZH_SHI3;  {4'd4, 2'd1}: zh_w = ZH_DU;   {4'd4, 2'd2}: zh_w = ZH_GUO;   {4'd4, 2'd3}: zh_w = ZH_DI;
                                    {4'd3, 2'd0}: zh_w = ZH_SHI3;  {4'd3, 2'd1}: zh_w = ZH_DU;   {4'd3, 2'd2}: zh_w = ZH_GUO;   {4'd3, 2'd3}: zh_w = ZH_GAO2;
                                    {4'd2, 2'd0}: zh_w = ZH_WEN2;  {4'd2, 2'd1}: zh_w = ZH_DU;   {4'd2, 2'd2}: zh_w = ZH_GUO;   {4'd2, 2'd3}: zh_w = ZH_DI;
                                    {4'd1, 2'd0}: zh_w = ZH_WEN2;  {4'd1, 2'd1}: zh_w = ZH_DU;   {4'd1, 2'd2}: zh_w = ZH_GUO;   {4'd1, 2'd3}: zh_w = ZH_GAO2;
                                    {4'd0, 2'd0}: zh_w = ZH_ZHENG; {4'd0, 2'd1}: zh_w = ZH_CHANG;{4'd0, 2'd2}: zh_w = ZH_ZONG;  {4'd0, 2'd3}: zh_w = ZH_ZHA;
                                    default: zh_w = ZH_NONE;
                                endcase
                            end else if (!lang_zh && (sw_dx >= 8'd24) && (sw_dx < 8'd88) && (sw_dy >= 9'd158) && (sw_dy < 9'd170)) begin
                                rx = {3'd0, sw_dx - 8'd24};
                                fcol_w = {1'b0, rx[2:0]}; frow_w = sw_dy - 9'd158;
                                txt_en_w = 1'b1;
                                txt_rgb_w = (full_mask && sw_bit != 4'd0) ? c_dim_txt : c_sub_txt;
                                case ({sw_bit, rx[5:3]})
                                    {4'd9, 3'd0}: ch_w = "L"; {4'd9, 3'd1}: ch_w = "U"; {4'd9, 3'd2}: ch_w = "X"; {4'd9, 3'd3}: ch_w = " ";
                                    {4'd9, 3'd4}: ch_w = "S"; {4'd9, 3'd5}: ch_w = "E"; {4'd9, 3'd6}: ch_w = "N"; {4'd9, 3'd7}: ch_w = "S";
                                    {4'd8, 3'd0}: ch_w = "H"; {4'd8, 3'd1}: ch_w = "U"; {4'd8, 3'd2}: ch_w = "M"; {4'd8, 3'd3}: ch_w = " ";
                                    {4'd8, 3'd4}: ch_w = "S"; {4'd8, 3'd5}: ch_w = "E"; {4'd8, 3'd6}: ch_w = "N"; {4'd8, 3'd7}: ch_w = "S";
                                    {4'd7, 3'd0}: ch_w = "T"; {4'd7, 3'd1}: ch_w = "M"; {4'd7, 3'd2}: ch_w = "P"; {4'd7, 3'd3}: ch_w = " ";
                                    {4'd7, 3'd4}: ch_w = "S"; {4'd7, 3'd5}: ch_w = "E"; {4'd7, 3'd6}: ch_w = "N"; {4'd7, 3'd7}: ch_w = "S";
                                    {4'd6, 3'd0}: ch_w = "L"; {4'd6, 3'd1}: ch_w = "U"; {4'd6, 3'd2}: ch_w = "X"; {4'd6, 3'd3}: ch_w = " ";
                                    {4'd6, 3'd4}: ch_w = " "; {4'd6, 3'd5}: ch_w = "L"; {4'd6, 3'd6}: ch_w = "O"; {4'd6, 3'd7}: ch_w = "W";
                                    {4'd5, 3'd0}: ch_w = "L"; {4'd5, 3'd1}: ch_w = "U"; {4'd5, 3'd2}: ch_w = "X"; {4'd5, 3'd3}: ch_w = " ";
                                    {4'd5, 3'd4}: ch_w = "H"; {4'd5, 3'd5}: ch_w = "I"; {4'd5, 3'd6}: ch_w = "G"; {4'd5, 3'd7}: ch_w = "H";
                                    {4'd4, 3'd0}: ch_w = "H"; {4'd4, 3'd1}: ch_w = "U"; {4'd4, 3'd2}: ch_w = "M"; {4'd4, 3'd3}: ch_w = " ";
                                    {4'd4, 3'd4}: ch_w = " "; {4'd4, 3'd5}: ch_w = "L"; {4'd4, 3'd6}: ch_w = "O"; {4'd4, 3'd7}: ch_w = "W";
                                    {4'd3, 3'd0}: ch_w = "H"; {4'd3, 3'd1}: ch_w = "U"; {4'd3, 3'd2}: ch_w = "M"; {4'd3, 3'd3}: ch_w = " ";
                                    {4'd3, 3'd4}: ch_w = "H"; {4'd3, 3'd5}: ch_w = "I"; {4'd3, 3'd6}: ch_w = "G"; {4'd3, 3'd7}: ch_w = "H";
                                    {4'd2, 3'd0}: ch_w = "T"; {4'd2, 3'd1}: ch_w = "M"; {4'd2, 3'd2}: ch_w = "P"; {4'd2, 3'd3}: ch_w = " ";
                                    {4'd2, 3'd4}: ch_w = " "; {4'd2, 3'd5}: ch_w = "L"; {4'd2, 3'd6}: ch_w = "O"; {4'd2, 3'd7}: ch_w = "W";
                                    {4'd1, 3'd0}: ch_w = "T"; {4'd1, 3'd1}: ch_w = "M"; {4'd1, 3'd2}: ch_w = "P"; {4'd1, 3'd3}: ch_w = " ";
                                    {4'd1, 3'd4}: ch_w = "H"; {4'd1, 3'd5}: ch_w = "I"; {4'd1, 3'd6}: ch_w = "G"; {4'd1, 3'd7}: ch_w = "H";
                                    {4'd0, 3'd0}: ch_w = "A"; {4'd0, 3'd1}: ch_w = "L"; {4'd0, 3'd2}: ch_w = "L"; {4'd0, 3'd3}: ch_w = " ";
                                    {4'd0, 3'd4}: ch_w = "N"; {4'd0, 3'd5}: ch_w = "O"; {4'd0, 3'd6}: ch_w = "R"; {4'd0, 3'd7}: ch_w = "M";
                                    default: ch_w = " ";
                                endcase
                            end
                        end
                    end
                end
            end
        end

        // ====================================================================
        // 3. 下半左区：当前合成环境实时数值卡片 (x=24..628, y=440..700)
        // ====================================================================
        else if ((x >= 11'd24) && (x < 11'd628) && (y >= 10'd440) && (y < 10'd700)) begin
            if ((x == 11'd24) || (x == 11'd627) || (y == 10'd440) || (y == 10'd699)) begin
                bg_w = c_card_border;
            end else begin
                bg_w = c_card_bg;
                // 标题
                if (lang_zh && (x >= 11'd44) && (x < 11'd172) && (y >= 10'd454) && (y < 10'd470)) begin
                    rx = x - 11'd44; fcol_w = rx[3:0]; zh_row_w = y - 10'd454;
                    txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_sub_txt;
                    case (rx[6:4])
                        3'd0: zh_w = ZH_HE;    3'd1: zh_w = ZH_CHENG; 3'd2: zh_w = ZH_HUAN; 3'd3: zh_w = ZH_JING2;
                        3'd4: zh_w = ZH_SHI4;  3'd5: zh_w = ZH_SHI5;  3'd6: zh_w = ZH_SHU;  3'd7: zh_w = ZH_ZHI5;
                        default: zh_w = ZH_NONE;
                    endcase
                end else if (!lang_zh && (x >= 11'd44) && (x < 11'd228) && (y >= 10'd456) && (y < 10'd468)) begin
                    rx = x - 11'd44; fcol_w = {1'b0, rx[2:0]}; frow_w = y - 10'd456;
                    txt_en_w = 1'b1; txt_rgb_w = c_sub_txt;
                    case (rx[7:3])
                        5'd0:  ch_w = "S"; 5'd1:  ch_w = "Y"; 5'd2:  ch_w = "N"; 5'd3:  ch_w = "T";
                        5'd4:  ch_w = "H"; 5'd5:  ch_w = "E"; 5'd6:  ch_w = "S"; 5'd7:  ch_w = "I";
                        5'd8:  ch_w = "Z"; 5'd9:  ch_w = "E"; 5'd10: ch_w = "D"; 5'd11: ch_w = " ";
                        5'd12: ch_w = "L"; 5'd13: ch_w = "I"; 5'd14: ch_w = "V"; 5'd15: ch_w = "E";
                        5'd16: ch_w = " "; 5'd17: ch_w = "V"; 5'd18: ch_w = "A"; 5'd19: ch_w = "L";
                        5'd20: ch_w = "U"; 5'd21: ch_w = "E"; 5'd22: ch_w = "S";
                        default: ch_w = " ";
                    endcase
                end

                // 三行数值卡片：温度(486..546) / 湿度(556..616) / 光照(626..686)
                if ((x >= 11'd44) && (x < 11'd608) &&
                    (((y >= 10'd486) && (y < 10'd546)) ||
                     ((y >= 10'd556) && (y < 10'd616)) ||
                     ((y >= 10'd626) && (y < 10'd686)))) begin
                    bg_w = c_page_bg;
                    if (y < 10'd550) begin
                        // TEMP 行 (y=486..546)
                        if (lang_zh && (x >= 11'd60) && (x < 11'd92) && (y >= 10'd508) && (y < 10'd524)) begin
                            rx = x - 11'd60; fcol_w = rx[3:0]; zh_row_w = y - 10'd508;
                            txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_ch_temp;
                            zh_w = rx[4] ? ZH_DU : ZH_WEN2;
                        end else if (!lang_zh && (x >= 11'd60) && (x < 11'd92) && (y >= 10'd510) && (y < 10'd522)) begin
                            rx = x - 11'd60; fcol_w = {1'b0, rx[2:0]}; frow_w = y - 10'd510;
                            txt_en_w = 1'b1; txt_rgb_w = c_ch_temp;
                            case (rx[4:3]) 2'd0: ch_w = "T"; 2'd1: ch_w = "E"; 2'd2: ch_w = "M"; 2'd3: ch_w = "P"; endcase
                        end else if ((x >= 11'd180) && (x < 11'd264) && (y >= 10'd506) && (y < 10'd526)) begin
                            rx = x - 11'd180; dm12 = divmod12(rx[7:0]);
                            fcol_w = dm12[3:0]; frow_w = y - 10'd506;
                            txt_en_w = 1'b1; txt_lg_w = 1'b1;
                            txt_rgb_w = fault_detail[0] ? c_err : ((alarm_detail[0] || alarm_detail[1]) ? c_hi : c_val_txt);
                            if (fault_detail[0]) begin
                                case (dm12[7:4]) 4'd0: ch_w = "O"; 4'd1: ch_w = "F"; 4'd2: ch_w = "F"; default: ch_w = " "; endcase
                            end else begin
                                case (dm12[7:4])
                                    4'd0: ch_w = t_neg ? "-" : " ";
                                    4'd1: ch_w = 8'h30 + {4'd0, t_d2};
                                    4'd2: ch_w = 8'h30 + {4'd0, t_d1};
                                    4'd3: ch_w = ".";
                                    4'd4: ch_w = 8'h30 + {4'd0, t_d0};
                                    4'd5: ch_w = " ";
                                    4'd6: ch_w = "C";
                                    default: ch_w = " ";
                                endcase
                            end
                        end else if ((x >= 11'd460) && (x < 11'd524) && (y >= 10'd508) && (y < 10'd524)) begin
                            rx = x - 11'd460;
                            txt_en_w = 1'b1;
                            txt_rgb_w = fault_detail[0] ? c_err : (test_conflict[0] ? 12'hFE0 : (alarm_detail[0] ? c_hi : (alarm_detail[1] ? c_lo : c_ok)));
                            if (lang_zh) begin
                                fcol_w = rx[3:0]; zh_row_w = y - 10'd508; txt_zh_w = 1'b1;
                                if (rx < 11'd32) begin
                                    if (fault_detail[0])      zh_w = rx[4] ? ZH_XIAN : ZH_XIA;
                                    else if (test_conflict[0]) zh_w = rx[4] ? ZH_TU   : ZH_CHONG;
                                    else if (alarm_detail[0]) zh_w = rx[4] ? ZH_GAO2 : ZH_PIAN;
                                    else if (alarm_detail[1]) zh_w = rx[4] ? ZH_DI   : ZH_PIAN;
                                    else                      zh_w = rx[4] ? ZH_CHANG: ZH_ZHENG;
                                end else zh_w = ZH_NONE;
                            end else if (y < 10'd520) begin
                                fcol_w = {1'b0, rx[2:0]}; frow_w = y - 10'd508;
                                if (fault_detail[0]) begin
                                    case (rx[5:3]) 3'd0: ch_w="O"; 3'd1: ch_w="F"; 3'd2: ch_w="F"; 3'd3: ch_w="L"; 3'd4: ch_w="I"; 3'd5: ch_w="N"; 3'd6: ch_w="E"; default: ch_w=" "; endcase
                                end else if (test_conflict[0]) begin
                                    case (rx[5:3]) 3'd0: ch_w="C"; 3'd1: ch_w="O"; 3'd2: ch_w="N"; 3'd3: ch_w="F"; 3'd4: ch_w="L"; 3'd5: ch_w="I"; 3'd6: ch_w="C"; 3'd7: ch_w="T"; endcase
                                end else if (alarm_detail[0]) begin
                                    case (rx[5:3]) 3'd0: ch_w="H"; 3'd1: ch_w="I"; 3'd2: ch_w="G"; 3'd3: ch_w="H"; default: ch_w=" "; endcase
                                end else if (alarm_detail[1]) begin
                                    case (rx[5:3]) 3'd0: ch_w="L"; 3'd1: ch_w="O"; 3'd2: ch_w="W"; default: ch_w=" "; endcase
                                end else begin
                                    case (rx[5:3]) 3'd0: ch_w="N"; 3'd1: ch_w="O"; 3'd2: ch_w="R"; 3'd3: ch_w="M"; 3'd4: ch_w="A"; 3'd5: ch_w="L"; default: ch_w=" "; endcase
                                end
                            end
                        end
                    end else if (y < 10'd620) begin
                        // HUMI 行 (y=556..616)
                        if (lang_zh && (x >= 11'd60) && (x < 11'd92) && (y >= 10'd578) && (y < 10'd594)) begin
                            rx = x - 11'd60; fcol_w = rx[3:0]; zh_row_w = y - 10'd578;
                            txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_ch_humi;
                            zh_w = rx[4] ? ZH_DU : ZH_SHI3;
                        end else if (!lang_zh && (x >= 11'd60) && (x < 11'd92) && (y >= 10'd580) && (y < 10'd592)) begin
                            rx = x - 11'd60; fcol_w = {1'b0, rx[2:0]}; frow_w = y - 10'd580;
                            txt_en_w = 1'b1; txt_rgb_w = c_ch_humi;
                            case (rx[4:3]) 2'd0: ch_w = "H"; 2'd1: ch_w = "U"; 2'd2: ch_w = "M"; 2'd3: ch_w = "I"; endcase
                        end else if ((x >= 11'd180) && (x < 11'd264) && (y >= 10'd576) && (y < 10'd596)) begin
                            rx = x - 11'd180; dm12 = divmod12(rx[7:0]);
                            fcol_w = dm12[3:0]; frow_w = y - 10'd576;
                            txt_en_w = 1'b1; txt_lg_w = 1'b1;
                            txt_rgb_w = fault_detail[1] ? c_err : ((alarm_detail[2] || alarm_detail[3]) ? c_hi : c_val_txt);
                            if (fault_detail[1]) begin
                                case (dm12[7:4]) 4'd0: ch_w = "O"; 4'd1: ch_w = "F"; 4'd2: ch_w = "F"; default: ch_w = " "; endcase
                            end else begin
                                case (dm12[7:4])
                                    4'd0: ch_w = (h_d3 != 4'd0) ? (8'h30 + {4'd0, h_d3}) : " ";
                                    4'd1: ch_w = 8'h30 + {4'd0, h_d2};
                                    4'd2: ch_w = 8'h30 + {4'd0, h_d1};
                                    4'd3: ch_w = ".";
                                    4'd4: ch_w = 8'h30 + {4'd0, h_d0};
                                    4'd5: ch_w = " ";
                                    4'd6: ch_w = "%";
                                    default: ch_w = " ";
                                endcase
                            end
                        end else if ((x >= 11'd460) && (x < 11'd524) && (y >= 10'd578) && (y < 10'd594)) begin
                            rx = x - 11'd460;
                            txt_en_w = 1'b1;
                            txt_rgb_w = fault_detail[1] ? c_err : (test_conflict[1] ? 12'hFE0 : (alarm_detail[2] ? c_hi : (alarm_detail[3] ? c_lo : c_ok)));
                            if (lang_zh) begin
                                fcol_w = rx[3:0]; zh_row_w = y - 10'd578; txt_zh_w = 1'b1;
                                if (rx < 11'd32) begin
                                    if (fault_detail[1])      zh_w = rx[4] ? ZH_XIAN : ZH_XIA;
                                    else if (test_conflict[1]) zh_w = rx[4] ? ZH_TU   : ZH_CHONG;
                                    else if (alarm_detail[2]) zh_w = rx[4] ? ZH_GAO2 : ZH_PIAN;
                                    else if (alarm_detail[3]) zh_w = rx[4] ? ZH_DI   : ZH_PIAN;
                                    else                      zh_w = rx[4] ? ZH_CHANG: ZH_ZHENG;
                                end else zh_w = ZH_NONE;
                            end else if (y < 10'd590) begin
                                fcol_w = {1'b0, rx[2:0]}; frow_w = y - 10'd578;
                                if (fault_detail[1]) begin
                                    case (rx[5:3]) 3'd0: ch_w="O"; 3'd1: ch_w="F"; 3'd2: ch_w="F"; 3'd3: ch_w="L"; 3'd4: ch_w="I"; 3'd5: ch_w="N"; 3'd6: ch_w="E"; default: ch_w=" "; endcase
                                end else if (test_conflict[1]) begin
                                    case (rx[5:3]) 3'd0: ch_w="C"; 3'd1: ch_w="O"; 3'd2: ch_w="N"; 3'd3: ch_w="F"; 3'd4: ch_w="L"; 3'd5: ch_w="I"; 3'd6: ch_w="C"; 3'd7: ch_w="T"; endcase
                                end else if (alarm_detail[2]) begin
                                    case (rx[5:3]) 3'd0: ch_w="H"; 3'd1: ch_w="I"; 3'd2: ch_w="G"; 3'd3: ch_w="H"; default: ch_w=" "; endcase
                                end else if (alarm_detail[3]) begin
                                    case (rx[5:3]) 3'd0: ch_w="L"; 3'd1: ch_w="O"; 3'd2: ch_w="W"; default: ch_w=" "; endcase
                                end else begin
                                    case (rx[5:3]) 3'd0: ch_w="N"; 3'd1: ch_w="O"; 3'd2: ch_w="R"; 3'd3: ch_w="M"; 3'd4: ch_w="A"; 3'd5: ch_w="L"; default: ch_w=" "; endcase
                                end
                            end
                        end
                    end else begin
                        // LUX 行 (y=626..686)
                        if (lang_zh && (x >= 11'd60) && (x < 11'd92) && (y >= 10'd648) && (y < 10'd664)) begin
                            rx = x - 11'd60; fcol_w = rx[3:0]; zh_row_w = y - 10'd648;
                            txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_ch_lux;
                            zh_w = rx[4] ? ZH_ZHAO : ZH_GUANG;
                        end else if (!lang_zh && (x >= 11'd60) && (x < 11'd92) && (y >= 10'd650) && (y < 10'd662)) begin
                            rx = x - 11'd60; fcol_w = {1'b0, rx[2:0]}; frow_w = y - 10'd650;
                            txt_en_w = 1'b1; txt_rgb_w = c_ch_lux;
                            case (rx[4:3]) 2'd0: ch_w = "L"; 2'd1: ch_w = "U"; 2'd2: ch_w = "X"; 2'd3: ch_w = " "; endcase
                        end else if ((x >= 11'd180) && (x < 11'd264) && (y >= 10'd646) && (y < 10'd666)) begin
                            rx = x - 11'd180; dm12 = divmod12(rx[7:0]);
                            fcol_w = dm12[3:0]; frow_w = y - 10'd646;
                            txt_en_w = 1'b1; txt_lg_w = 1'b1;
                            txt_rgb_w = fault_detail[2] ? c_err : ((alarm_detail[4] || alarm_detail[5]) ? c_hi : c_val_txt);
                            if (fault_detail[2]) begin
                                case (dm12[7:4]) 4'd0: ch_w = "O"; 4'd1: ch_w = "F"; 4'd2: ch_w = "F"; default: ch_w = " "; endcase
                            end else begin
                                case (dm12[7:4])
                                    4'd0: ch_w = (l_d3 != 4'd0) ? (8'h30 + {4'd0, l_d3}) : " ";
                                    4'd1: ch_w = ((l_d3 != 4'd0) || (l_d2 != 4'd0)) ? (8'h30 + {4'd0, l_d2}) : " ";
                                    4'd2: ch_w = 8'h30 + {4'd0, l_d1};
                                    4'd3: ch_w = 8'h30 + {4'd0, l_d0};
                                    4'd4: ch_w = " ";
                                    4'd5: ch_w = "l";
                                    4'd6: ch_w = "x";
                                    default: ch_w = " ";
                                endcase
                            end
                        end else if ((x >= 11'd460) && (x < 11'd524) && (y >= 10'd648) && (y < 10'd664)) begin
                            rx = x - 11'd460;
                            txt_en_w = 1'b1;
                            txt_rgb_w = fault_detail[2] ? c_err : (test_conflict[2] ? 12'hFE0 : (alarm_detail[4] ? c_hi : (alarm_detail[5] ? c_lo : c_ok)));
                            if (lang_zh) begin
                                fcol_w = rx[3:0]; zh_row_w = y - 10'd648; txt_zh_w = 1'b1;
                                if (rx < 11'd32) begin
                                    if (fault_detail[2])      zh_w = rx[4] ? ZH_XIAN : ZH_XIA;
                                    else if (test_conflict[2]) zh_w = rx[4] ? ZH_TU   : ZH_CHONG;
                                    else if (alarm_detail[4]) zh_w = rx[4] ? ZH_GAO2 : ZH_PIAN;
                                    else if (alarm_detail[5]) zh_w = rx[4] ? ZH_DI   : ZH_PIAN;
                                    else                      zh_w = rx[4] ? ZH_CHANG: ZH_ZHENG;
                                end else zh_w = ZH_NONE;
                            end else if (y < 10'd660) begin
                                fcol_w = {1'b0, rx[2:0]}; frow_w = y - 10'd648;
                                if (fault_detail[2]) begin
                                    case (rx[5:3]) 3'd0: ch_w="O"; 3'd1: ch_w="F"; 3'd2: ch_w="F"; 3'd3: ch_w="L"; 3'd4: ch_w="I"; 3'd5: ch_w="N"; 3'd6: ch_w="E"; default: ch_w=" "; endcase
                                end else if (test_conflict[2]) begin
                                    case (rx[5:3]) 3'd0: ch_w="C"; 3'd1: ch_w="O"; 3'd2: ch_w="N"; 3'd3: ch_w="F"; 3'd4: ch_w="L"; 3'd5: ch_w="I"; 3'd6: ch_w="C"; 3'd7: ch_w="T"; endcase
                                end else if (alarm_detail[4]) begin
                                    case (rx[5:3]) 3'd0: ch_w="H"; 3'd1: ch_w="I"; 3'd2: ch_w="G"; 3'd3: ch_w="H"; default: ch_w=" "; endcase
                                end else if (alarm_detail[5]) begin
                                    case (rx[5:3]) 3'd0: ch_w="L"; 3'd1: ch_w="O"; 3'd2: ch_w="W"; default: ch_w=" "; endcase
                                end else begin
                                    case (rx[5:3]) 3'd0: ch_w="N"; 3'd1: ch_w="O"; 3'd2: ch_w="R"; 3'd3: ch_w="M"; 3'd4: ch_w="A"; 3'd5: ch_w="L"; default: ch_w=" "; endcase
                                end
                            end
                        end
                    end
                end
            end
        end

        // ====================================================================
        // 4. 下半右区：多并发声学调度监视面板 (x=644..1255, y=440..700)
        // ====================================================================
        else if ((x >= 11'd644) && (x < 11'd1256) && (y >= 10'd440) && (y < 10'd700)) begin
            if ((x == 11'd644) || (x == 11'd1255) || (y == 10'd440) || (y == 10'd699)) begin
                bg_w = c_card_border;
            end else begin
                bg_w = c_card_bg;
                // 标题
                if (lang_zh && (x >= 11'd664) && (x < 11'd792) && (y >= 10'd454) && (y < 10'd470)) begin
                    rx = x - 11'd664; fcol_w = rx[3:0]; zh_row_w = y - 10'd454;
                    txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_sub_txt;
                    case (rx[6:4])
                        3'd0: zh_w = ZH_DUO;   3'd1: zh_w = ZH_BING;  3'd2: zh_w = ZH_SHENG2; 3'd3: zh_w = ZH_XUE;
                        3'd4: zh_w = ZH_TIAO;  3'd5: zh_w = ZH_DU;    3'd6: zh_w = ZH_JIAN3;  3'd7: zh_w = ZH_SHI7;
                        default: zh_w = ZH_NONE;
                    endcase
                end else if (!lang_zh && (x >= 11'd664) && (x < 11'd872) && (y >= 10'd456) && (y < 10'd468)) begin
                    rx = x - 11'd664; fcol_w = {1'b0, rx[2:0]}; frow_w = y - 10'd456;
                    txt_en_w = 1'b1; txt_rgb_w = c_sub_txt;
                    case (rx[7:3])
                        5'd0:  ch_w = "A"; 5'd1:  ch_w = "C"; 5'd2:  ch_w = "O"; 5'd3:  ch_w = "U";
                        5'd4:  ch_w = "S"; 5'd5:  ch_w = "T"; 5'd6:  ch_w = "I"; 5'd7:  ch_w = "C";
                        5'd8:  ch_w = " "; 5'd9:  ch_w = "S"; 5'd10: ch_w = "C"; 5'd11: ch_w = "H";
                        5'd12: ch_w = "E"; 5'd13: ch_w = "D"; 5'd14: ch_w = "U"; 5'd15: ch_w = "L";
                        5'd16: ch_w = "E"; 5'd17: ch_w = "R"; 5'd18: ch_w = " "; 5'd19: ch_w = "M";
                        5'd20: ch_w = "O"; 5'd21: ch_w = "N"; 5'd22: ch_w = "I"; 5'd23: ch_w = "T";
                        5'd24: ch_w = "O"; 5'd25: ch_w = "R";
                        default: ch_w = " ";
                    endcase
                end

                // 4 行声学状态条: Row0(486..532), Row1(538..584), Row2(590..636), Row3(642..688)
                if ((x >= 11'd664) && (x < 11'd1236) &&
                    (((y >= 10'd486) && (y < 10'd532)) ||
                     ((y >= 10'd538) && (y < 10'd584)) ||
                     ((y >= 10'd590) && (y < 10'd636)) ||
                     ((y >= 10'd642) && (y < 10'd688)))) begin
                    bg_w = c_page_bg;

                    if (y < 10'd535) begin
                        // Row 0: 报警等级 / ALARM LVL
                        if (lang_zh && (x >= 11'd680) && (x < 11'd744) && (y >= 10'd501) && (y < 10'd517)) begin
                            rx = x - 11'd680; fcol_w = rx[3:0]; zh_row_w = y - 10'd501;
                            txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_sub_txt;
                            case (rx[5:4]) 2'd0: zh_w = ZH_BAO; 2'd1: zh_w = ZH_JING3; 2'd2: zh_w = ZH_DENG2; 2'd3: zh_w = ZH_JI2; endcase
                        end else if (!lang_zh && (x >= 11'd680) && (x < 11'd760) && (y >= 10'd503) && (y < 10'd515)) begin
                            rx = x - 11'd680; fcol_w = {1'b0, rx[2:0]}; frow_w = y - 10'd503;
                            txt_en_w = 1'b1; txt_rgb_w = c_sub_txt;
                            case (rx[6:3]) 4'd0: ch_w="A"; 4'd1: ch_w="L"; 4'd2: ch_w="A"; 4'd3: ch_w="R"; 4'd4: ch_w="M"; 4'd5: ch_w=" "; 4'd6: ch_w="L"; 4'd7: ch_w="V"; 4'd8: ch_w="L"; default: ch_w=" "; endcase
                        end else if (lang_zh && (x >= 11'd840) && (x < 11'd896) && (y >= 10'd501) && (y < 10'd517)) begin
                            txt_rgb_w = (alarm_level == 4'd3) ? c_err : (alarm_level == 4'd2) ? c_hi : (alarm_level == 4'd1) ? c_warn : c_ok;
                            if ((x < 11'd864) && (y >= 10'd503) && (y < 10'd515)) begin
                                rx = x - 11'd840; fcol_w = {1'b0, rx[2:0]}; frow_w = y - 10'd503;
                                txt_en_w = 1'b1;
                                case (rx[4:3])
                                    2'd0: ch_w = "L";
                                    2'd1: ch_w = 8'h30 + {4'd0, alarm_level};
                                    default: ch_w = " ";
                                endcase
                            end else if (x >= 11'd864) begin
                                rx = x - 11'd864; fcol_w = rx[3:0]; zh_row_w = y - 10'd501;
                                txt_en_w = 1'b1; txt_zh_w = 1'b1;
                                case ({alarm_level[1:0], rx[4]})
                                    {2'd0, 1'b0}: zh_w = ZH_ZHENG; {2'd0, 1'b1}: zh_w = ZH_CHANG;
                                    {2'd1, 1'b0}: zh_w = ZH_ZHU2;  {2'd1, 1'b1}: zh_w = ZH_YI;
                                    {2'd2, 1'b0}: zh_w = ZH_YUE;   {2'd2, 1'b1}: zh_w = ZH_XIAN2;
                                    {2'd3, 1'b0}: zh_w = ZH_GU;    {2'd3, 1'b1}: zh_w = ZH_ZHANG;
                                    default: zh_w = ZH_NONE;
                                endcase
                            end
                        end else if (!lang_zh && (x >= 11'd840) && (x < 11'd968) && (y >= 10'd503) && (y < 10'd515)) begin
                            rx = x - 11'd840; fcol_w = {1'b0, rx[2:0]}; frow_w = y - 10'd503;
                            txt_en_w = 1'b1;
                            txt_rgb_w = (alarm_level == 4'd3) ? c_err : (alarm_level == 4'd2) ? c_hi : (alarm_level == 4'd1) ? c_warn : c_ok;
                            case (rx[6:3])
                                4'd0: ch_w = "L";
                                4'd1: ch_w = 8'h30 + {4'd0, alarm_level};
                                4'd2: ch_w = " ";
                                4'd3: ch_w = (alarm_level == 4'd3) ? "F" : (alarm_level == 4'd2) ? "A" : (alarm_level == 4'd1) ? "N" : "O";
                                4'd4: ch_w = (alarm_level == 4'd3) ? "A" : (alarm_level == 4'd2) ? "L" : (alarm_level == 4'd1) ? "E" : "K";
                                4'd5: ch_w = (alarm_level == 4'd3) ? "U" : (alarm_level == 4'd2) ? "A" : (alarm_level == 4'd1) ? "A" : " ";
                                4'd6: ch_w = (alarm_level == 4'd3) ? "L" : (alarm_level == 4'd2) ? "R" : (alarm_level == 4'd1) ? "R" : " ";
                                4'd7: ch_w = (alarm_level == 4'd3) ? "T" : (alarm_level == 4'd2) ? "M" : " ";
                                default: ch_w = " ";
                            endcase
                        end
                    end else if (y < 10'd587) begin
                        // Row 1: 音频阶段 / AUDIO PHASE
                        if (lang_zh && (x >= 11'd680) && (x < 11'd744) && (y >= 10'd553) && (y < 10'd569)) begin
                            rx = x - 11'd680; fcol_w = rx[3:0]; zh_row_w = y - 10'd553;
                            txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_sub_txt;
                            case (rx[5:4]) 2'd0: zh_w = ZH_YIN; 2'd1: zh_w = ZH_PIN; 2'd2: zh_w = ZH_JIE3; 2'd3: zh_w = ZH_DUAN; endcase
                        end else if (!lang_zh && (x >= 11'd680) && (x < 11'd776) && (y >= 10'd555) && (y < 10'd567)) begin
                            rx = x - 11'd680; fcol_w = {1'b0, rx[2:0]}; frow_w = y - 10'd555;
                            txt_en_w = 1'b1; txt_rgb_w = c_sub_txt;
                            case (rx[6:3]) 4'd0: ch_w="A"; 4'd1: ch_w="U"; 4'd2: ch_w="D"; 4'd3: ch_w=" "; 4'd4: ch_w="P"; 4'd5: ch_w="H"; 4'd6: ch_w="A"; 4'd7: ch_w="S"; 4'd8: ch_w="E"; default: ch_w=" "; endcase
                        end else if ((x >= 11'd840) && (x < 11'd968) && (y >= 10'd553) && (y < 10'd569)) begin
                            rx = x - 11'd840;
                            txt_en_w = 1'b1;
                            txt_rgb_w = (audio_phase == 2'd1) ? c_warn : (audio_phase == 2'd2) ? c_ok : (audio_phase == 2'd3) ? c_lo : c_dim_txt;
                            if (lang_zh && rx < 11'd64) begin
                                fcol_w = rx[3:0]; zh_row_w = y - 10'd553; txt_zh_w = 1'b1;
                                case ({audio_phase, rx[5:4]})
                                    {2'd0, 2'd0}: zh_w = ZH_KONG2; {2'd0, 2'd1}: zh_w = ZH_XIAN3; {2'd0, 2'd2}: zh_w = ZH_JING;  {2'd0, 2'd3}: zh_w = ZH_YIN;
                                    {2'd1, 2'd0}: zh_w = ZH_FENG2; {2'd1, 2'd1}: zh_w = ZH_MING;  {2'd1, 2'd2}: zh_w = ZH_QIAN2; {2'd1, 2'd3}: zh_w = ZH_ZOU;
                                    {2'd2, 2'd0}: zh_w = ZH_YU;    {2'd2, 2'd1}: zh_w = ZH_YIN;   {2'd2, 2'd2}: zh_w = ZH_BO;    {2'd2, 2'd3}: zh_w = ZH_BAO;
                                    {2'd3, 2'd0}: zh_w = ZH_LENG;  {2'd3, 2'd1}: zh_w = ZH_QUE2;  {2'd3, 2'd2}: zh_w = ZH_DENG3; {2'd3, 2'd3}: zh_w = ZH_DENG3;
                                    default: zh_w = ZH_NONE;
                                endcase
                            end else if (!lang_zh && y < 10'd565 && rx < 11'd64) begin
                                fcol_w = {1'b0, rx[2:0]}; frow_w = y - 10'd553;
                                case ({audio_phase, rx[5:3]})
                                    {2'd0, 3'd0}: ch_w="I"; {2'd0, 3'd1}: ch_w="D"; {2'd0, 3'd2}: ch_w="L"; {2'd0, 3'd3}: ch_w="E";
                                    {2'd1, 3'd0}: ch_w="B"; {2'd1, 3'd1}: ch_w="U"; {2'd1, 3'd2}: ch_w="Z"; {2'd1, 3'd3}: ch_w="Z";
                                    {2'd2, 3'd0}: ch_w="V"; {2'd2, 3'd1}: ch_w="O"; {2'd2, 3'd2}: ch_w="I"; {2'd2, 3'd3}: ch_w="C"; {2'd2, 3'd4}: ch_w="E";
                                    {2'd3, 3'd0}: ch_w="C"; {2'd3, 3'd1}: ch_w="O"; {2'd3, 3'd2}: ch_w="O"; {2'd3, 3'd3}: ch_w="L";
                                    default: ch_w = " ";
                                endcase
                            end
                        end
                    end else if (y < 10'd639) begin
                        // Row 2: 当前节拍 / PATTERN
                        if (lang_zh && (x >= 11'd680) && (x < 11'd744) && (y >= 10'd605) && (y < 10'd621)) begin
                            rx = x - 11'd680; fcol_w = rx[3:0]; zh_row_w = y - 10'd605;
                            txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_sub_txt;
                            case (rx[5:4]) 2'd0: zh_w = ZH_DANG; 2'd1: zh_w = ZH_QIAN2; 2'd2: zh_w = ZH_JIE; 2'd3: zh_w = ZH_PAI; endcase
                        end else if (!lang_zh && (x >= 11'd680) && (x < 11'd760) && (y >= 10'd607) && (y < 10'd619)) begin
                            rx = x - 11'd680; fcol_w = {1'b0, rx[2:0]}; frow_w = y - 10'd607;
                            txt_en_w = 1'b1; txt_rgb_w = c_sub_txt;
                            case (rx[6:3]) 4'd0: ch_w="P"; 4'd1: ch_w="A"; 4'd2: ch_w="T"; 4'd3: ch_w="T"; 4'd4: ch_w="E"; 4'd5: ch_w="R"; 4'd6: ch_w="N"; default: ch_w=" "; endcase
                        end else if (lang_zh && (x >= 11'd840) && (x < 11'd944) && (y >= 10'd605) && (y < 10'd621)) begin
                            txt_rgb_w = c_val_txt;
                            if (x < 11'd872) begin
                                rx = x - 11'd840; fcol_w = rx[3:0]; zh_row_w = y - 10'd605;
                                txt_en_w = 1'b1; txt_zh_w = 1'b1;
                                zh_w = rx[4] ? ZH_PAI : ZH_JIE;
                            end else if ((x < 11'd896) && (y >= 10'd607) && (y < 10'd619)) begin
                                rx = x - 11'd872; fcol_w = {1'b0, rx[2:0]}; frow_w = y - 10'd607;
                                txt_en_w = 1'b1;
                                case (rx[4:3])
                                    2'd0: ch_w = "#";
                                    2'd1: ch_w = 8'h30 + {4'd0, buzz_pattern_id};
                                    default: ch_w = " ";
                                endcase
                            end else if (x >= 11'd896) begin
                                rx = x - 11'd896; fcol_w = rx[3:0]; zh_row_w = y - 10'd605;
                                txt_en_w = 1'b1; txt_zh_w = 1'b1;
                                case ({buzz_pattern_id, rx[5:4]})
                                    {4'd0, 2'd0}: zh_w = ZH_WU2;
                                    {4'd1, 2'd0}: zh_w = ZH_SAN2; {4'd1, 2'd1}: zh_w = ZH_LIAN2;
                                    {4'd2, 2'd0}: zh_w = ZH_XIN;  {4'd2, 2'd1}: zh_w = ZH_TIAO2;
                                    {4'd3, 2'd0}: zh_w = ZH_TA;   {4'd3, 2'd1}: zh_w = ZH_TAI2;
                                    {4'd4, 2'd0}: zh_w = ZH_SAN2; {4'd4, 2'd1}: zh_w = ZH_LIAN2;
                                    {4'd5, 2'd0}: zh_w = ZH_SI;   {4'd5, 2'd1}: zh_w = ZH_JI3;
                                    {4'd6, 2'd0}: zh_w = ZH_LIU;  {4'd6, 2'd1}: zh_w = ZH_JI3;
                                    {4'd7, 2'd0}: zh_w = ZH_QIU;  {4'd7, 2'd1}: zh_w = ZH_JIU2;
                                    {4'd8, 2'd0}: zh_w = ZH_JIE6; {4'd8, 2'd1}: zh_w = ZH_CHU;
                                    {4'd9, 2'd0}: zh_w = ZH_QING; {4'd9, 2'd1}: zh_w = ZH_TI2; {4'd9, 2'd2}: zh_w = ZH_SHI8;
                                    default: zh_w = ZH_NONE;
                                endcase
                            end
                        end else if (!lang_zh && (x >= 11'd840) && (x < 11'd960) && (y >= 10'd607) && (y < 10'd619)) begin
                            rx = x - 11'd840; fcol_w = {1'b0, rx[2:0]}; frow_w = y - 10'd607;
                            txt_en_w = 1'b1; txt_rgb_w = c_val_txt;
                            case (rx[6:3])
                                4'd0: ch_w = "P"; 4'd1: ch_w = "A"; 4'd2: ch_w = "T"; 4'd3: ch_w = "#";
                                4'd4: ch_w = 8'h30 + {4'd0, buzz_pattern_id};
                                4'd5: ch_w = " ";
                                4'd6: ch_w = (buzz_pattern_id == 4'd0) ? "N" : (buzz_pattern_id == 4'd7) ? "S" : (buzz_pattern_id == 4'd6) ? "6" : (buzz_pattern_id == 4'd5) ? "4" : (buzz_pattern_id == 4'd8) ? "O" : "T";
                                4'd7: ch_w = (buzz_pattern_id == 4'd0) ? "O" : (buzz_pattern_id == 4'd7) ? "O" : (buzz_pattern_id == 4'd6) ? "X" : (buzz_pattern_id == 4'd5) ? "X" : (buzz_pattern_id == 4'd8) ? "K" : "3";
                                4'd8: ch_w = (buzz_pattern_id == 4'd0) ? "N" : (buzz_pattern_id == 4'd7) ? "S" : " ";
                                4'd9: ch_w = (buzz_pattern_id == 4'd0) ? "E" : " ";
                                default: ch_w = " ";
                            endcase
                        end
                    end else begin
                        // Row 3: 语音来源 / VOICE SRC (TF VOICE.BIN READY vs SIREN FALLBACK)
                        if (lang_zh && (x >= 11'd680) && (x < 11'd744) && (y >= 10'd657) && (y < 10'd673)) begin
                            rx = x - 11'd680; fcol_w = rx[3:0]; zh_row_w = y - 10'd657;
                            txt_en_w = 1'b1; txt_zh_w = 1'b1; txt_rgb_w = c_sub_txt;
                            case (rx[5:4]) 2'd0: zh_w = ZH_YU; 2'd1: zh_w = ZH_YIN; 2'd2: zh_w = ZH_LAI; 2'd3: zh_w = ZH_YUAN; endcase
                        end else if (!lang_zh && (x >= 11'd680) && (x < 11'd776) && (y >= 10'd659) && (y < 10'd671)) begin
                            rx = x - 11'd680; fcol_w = {1'b0, rx[2:0]}; frow_w = y - 10'd659;
                            txt_en_w = 1'b1; txt_rgb_w = c_sub_txt;
                            case (rx[6:3]) 4'd0: ch_w="V"; 4'd1: ch_w="O"; 4'd2: ch_w="I"; 4'd3: ch_w="C"; 4'd4: ch_w="E"; 4'd5: ch_w=" "; 4'd6: ch_w="S"; 4'd7: ch_w="R"; 4'd8: ch_w="C"; default: ch_w=" "; endcase
                        end else if ((x >= 11'd840) && (x < 11'd1020) && (y >= 10'd657) && (y < 10'd673)) begin
                            rx = x - 11'd840;
                            txt_en_w = 1'b1;
                            txt_rgb_w = ddr_voice_ready ? c_ok : c_warn;
                            if (lang_zh && rx < 11'd64) begin
                                fcol_w = rx[3:0]; zh_row_w = y - 10'd657; txt_zh_w = 1'b1;
                                if (ddr_voice_ready) begin
                                    case (rx[5:4]) 2'd0: zh_w = ZH_NV; 2'd1: zh_w = ZH_SHENG2; 2'd2: zh_w = ZH_JIU; 2'd3: zh_w = ZH_XU2; endcase
                                end else begin
                                    case (rx[5:4]) 2'd0: zh_w = ZH_JING3; 2'd1: zh_w = ZH_DI2; 2'd2: zh_w = ZH_DOU; 2'd3: zh_w = ZH_DI3; endcase
                                end
                            end else if (!lang_zh && y < 10'd669 && rx < 11'd128) begin
                                fcol_w = {1'b0, rx[2:0]}; frow_w = y - 10'd657;
                                if (ddr_voice_ready) begin
                                    case (rx[6:3])
                                        4'd0: ch_w="V"; 4'd1: ch_w="O"; 4'd2: ch_w="I"; 4'd3: ch_w="C";
                                        4'd4: ch_w="E"; 4'd5: ch_w=" "; 4'd6: ch_w="R"; 4'd7: ch_w="E";
                                        4'd8: ch_w="A"; 4'd9: ch_w="D"; 4'd10: ch_w="Y"; default: ch_w=" ";
                                    endcase
                                end else begin
                                    case (rx[6:3])
                                        4'd0: ch_w="S"; 4'd1: ch_w="I"; 4'd2: ch_w="R"; 4'd3: ch_w="E";
                                        4'd4: ch_w="N"; 4'd5: ch_w=" "; 4'd6: ch_w="F"; 4'd7: ch_w="A";
                                        4'd8: ch_w="L"; 4'd9: ch_w="L"; 4'd10: ch_w="B"; 4'd11: ch_w="A";
                                        4'd12: ch_w="C"; 4'd13: ch_w="K"; default: ch_w=" ";
                                    endcase
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    // ------------------------------------------------------------------------
    // Stage 1 -> Stage 2 -> Stage 3 同步流水线（严格对齐共享字库 1 拍读出）
    // ------------------------------------------------------------------------
    reg [11:0] bg_s1, bg_s2;
    reg        txt_en_s1, txt_en_s2;
    reg        txt_zh_s1, txt_zh_s2;
    reg        txt_lg_s1, txt_lg_s2;
    reg        txt_bold_s1, txt_bold_s2;
    reg [7:0]  ch_s1_r;
    reg [8:0]  zh_s1_r;
    reg [4:0]  frow_s1_r;
    reg [3:0]  zh_row_s1_r;
    reg [3:0]  fcol_s1, fcol_s2;
    reg [11:0] txt_rgb_s1, txt_rgb_s2;

    assign font_ch_s1  = ch_s1_r;
    assign font_row_s1 = frow_s1_r;
    assign zh_id_s1    = zh_s1_r;
    assign zh_row_s1   = zh_row_s1_r;

    // Stage 2 像素命中译码（含 2x 加粗效果）
    wire [3:0] zh_bit_idx0 = 4'd15 - fcol_s2;
    wire [3:0] zh_bit_idx1 = 4'd15 - (fcol_s2 - 4'd1);
    wire zh_bit0 = font_zh_s2[zh_bit_idx0];
    wire zh_bit1 = (fcol_s2 != 4'd0) ? font_zh_s2[zh_bit_idx1] : 1'b0;
    wire zh_hit  = zh_bit0 || (txt_bold_s2 && zh_bit1);

    wire [2:0] sm_col1 = fcol_s2[2:0] - 3'd1;
    wire [1:0] sm_aa0 = font_sm_s2[{3'd7 - fcol_s2[2:0], 1'b0} +: 2];
    wire [1:0] sm_aa1 = (fcol_s2[2:0] != 3'd0) ? font_sm_s2[{3'd7 - sm_col1, 1'b0} +: 2] : 2'd0;
    wire [1:0] lg_aa0 = font_lg_s2[{4'd11 - fcol_s2, 1'b0} +: 2];
    wire       asc_hit = txt_lg_s2 ? (lg_aa0 != 2'd0) : ((sm_aa0 != 2'd0) || (txt_bold_s2 && (sm_aa1 != 2'd0)));

    wire pix_hit_s2 = txt_en_s2 && (txt_zh_s2 ? zh_hit : asc_hit);

    always @(posedge pix_clk) begin
        if (pix_rst) begin
            bg_s1       <= 12'd0; bg_s2       <= 12'd0;
            txt_en_s1   <= 1'b0;  txt_en_s2   <= 1'b0;
            txt_zh_s1   <= 1'b0;  txt_zh_s2   <= 1'b0;
            txt_lg_s1   <= 1'b0;  txt_lg_s2   <= 1'b0;
            txt_bold_s1 <= 1'b0;  txt_bold_s2 <= 1'b0;
            ch_s1_r     <= 8'h20; zh_s1_r     <= 9'd0;
            frow_s1_r   <= 5'd0;  zh_row_s1_r <= 4'd0;
            fcol_s1     <= 4'd0;  fcol_s2     <= 4'd0;
            txt_rgb_s1  <= 12'd0; txt_rgb_s2  <= 12'd0;
            test_rgb    <= 12'd0;
        end else begin
            // Stage 1
            bg_s1       <= bg_w;
            txt_en_s1   <= txt_en_w;
            txt_zh_s1   <= txt_zh_w;
            txt_lg_s1   <= txt_lg_w;
            txt_bold_s1 <= txt_bold_w;
            ch_s1_r     <= ch_w;
            zh_s1_r     <= zh_w;
            frow_s1_r   <= frow_w;
            zh_row_s1_r <= zh_row_w;
            fcol_s1     <= fcol_w;
            txt_rgb_s1  <= txt_rgb_w;

            // Stage 2
            bg_s2       <= bg_s1;
            txt_en_s2   <= txt_en_s1;
            txt_zh_s2   <= txt_zh_s1;
            txt_lg_s2   <= txt_lg_s1;
            txt_bold_s2 <= txt_bold_s1;
            fcol_s2     <= fcol_s1;
            txt_rgb_s2  <= txt_rgb_s1;

            // Stage 3
            test_rgb    <= pix_hit_s2 ? txt_rgb_s2 : bg_s2;
        end
    end

endmodule

`default_nettype wire
