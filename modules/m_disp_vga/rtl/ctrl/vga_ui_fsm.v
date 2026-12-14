// ============================================================================
//  modules/m_disp_vga/rtl/ctrl/vga_ui_fsm.v
//  5 按键三界面交互状态机 + 区间警戒线防交叉编辑 + SW[10/11/15] 最后操作生效
//
//  运行于 100 MHz 系统时钟域。
//  按键映射：btn[4:0] = {BTNR, BTNL, BTND, BTNU, BTNC}（已消抖、高有效）。
//  硬拨码：SW[10]=BUZZ_EN，SW[11]=GLOBAL_MUTE，SW[15]=THEME_LIGHT（上电载入，
//          运行中拨动边沿立即覆盖，界面 3 按 BTNC 也可软切，最后操作生效）。
// ============================================================================
`default_nettype none

module vga_ui_fsm #(
    parameter integer HOLD_DELAY_CYCLES  = 40_000_000, // 400 ms 长按启动延时 @ 100 MHz
    parameter integer REPEAT_SLOW_CYCLES = 12_000_000, // Stage 1: 120 ms/步 (~8.3 步/秒)
    parameter integer REPEAT_MED_CYCLES  =  6_000_000, // Stage 2: 60 ms/步 (~16.7 步/秒)
    parameter integer REPEAT_FAST_CYCLES =  2_500_000, // Stage 3: 25 ms/步 (40 步/秒)
    parameter integer ACCEL1_STEPS       = 8,          // Stage 1 持续步数
    parameter integer ACCEL2_STEPS       = 20          // Stage 2 持续步数
) (
    input  wire               clk,
    input  wire               rst,
    input  wire        [4:0]  btn,
    input  wire        [15:0] sw,

    // 页面与页内状态
    output reg         [1:0]  page_id,           // 0=HOME, 1=DATA, 2=CONFIG, 3=TEST
    output reg                home_box_id,       // 0=BOX-01(Island), 1=BOX-02(Bio-Dome)
    output reg                home_hud_compact,  // 0=标准 98px 底座, 1=极简 48px 底座
    output reg         [1:0]  data_view,         // 0=ALL, 1=TEMP, 2=HUMI, 3=LUX
    output reg                edit_limit_mode,   // 1=界面 2 警戒线编辑锁定态
    output reg         [2:0]  edit_slot,         // 0=T_MAX,1=T_MIN,2=H_MAX,3=H_MIN,4=L_MAX,5=L_MIN,6=STEP
    output reg         [2:0]  edit_step_idx,     // 0=10, 1=5, 2=1(默认), 3=0.5, 4=0.1
    output reg         [3:0]  setting_cursor,    // 界面 3 焦点 0..10（阶段 9C 扩充至 11 项）

    // 三路安全区间 [MIN, MAX]
    output reg  signed [15:0] t_min_x10,
    output reg  signed [15:0] t_max_x10,
    output reg         [15:0] h_min_x10,
    output reg         [15:0] h_max_x10,
    output reg         [15:0] l_min,
    output reg         [15:0] l_max,

    // 系统设置与执行器模式
    output reg                auto_react_master, // 1=ENABLED, 0=MANUAL
    output reg         [1:0]  led_mode,          // 0=AUTO, 1=ON, 2=OFF
    output reg         [1:0]  fan_mode,          // 0=AUTO, 1=FWD, 2=OFF, 3=REV
    output reg         [1:0]  humid_mode,        // 0=AUTO, 1=ON, 2=OFF
    output reg                cfg_buzz_en,       // 对应 SW[10]
    output reg                cfg_global_mute,   // 对应 SW[11]
    output reg                cfg_theme_light,   // 对应 SW[15]
    output reg         [1:0]  cfg_audio_mode,    // 0=DUAL, 1=BUZZ ONLY, 2=VOICE ONLY
    output reg                cfg_lang_zh,       // 对应 SW[14] (0=EN, 1=ZH)
    output reg                cfg_test_mode      // 对应 SW[13] (0=REAL, 1=TEST)
);

    // 区间限幅与最小防交叉间距（三路共享 5 档原始 LSB 步进表：100/50/10/5/1）
    localparam signed [15:0] T_DEF_MIN = 16'sd180, T_DEF_MAX = 16'sd300;
    localparam signed [15:0] T_LIM_LO  = -16'sd50, T_LIM_HI  = 16'sd500;
    localparam signed [15:0] T_GAP     = 16'sd20;

    localparam [15:0] H_DEF_MIN = 16'd350, H_DEF_MAX = 16'd750;
    localparam [15:0] H_LIM_LO  = 16'd100, H_LIM_HI  = 16'd950;
    localparam [15:0] H_GAP     = 16'd60;

    localparam [15:0] L_DEF_MIN = 16'd80,  L_DEF_MAX = 16'd650;
    localparam [15:0] L_LIM_LO  = 16'd20,  L_LIM_HI  = 16'd950;
    localparam [15:0] L_GAP     = 16'd60;

    localparam [2:0]  SLOT_STEP = 3'd6;
    localparam [2:0]  STEP_DEF  = 3'd2; // 默认档位：1 (T/H=1.0, L=10 lx)

    localparam [1:0] MODE_AUTO = 2'd0,
                     MODE_ON   = 2'd1,
                     MODE_OFF  = 2'd2;

    function [1:0] next_tri_mode;
        input [1:0] cur;
        begin
            case (cur)
                MODE_AUTO: next_tri_mode = MODE_ON;
                MODE_ON:   next_tri_mode = MODE_OFF;
                default:   next_tri_mode = MODE_AUTO;
            endcase
        end
    endfunction

    reg [4:0]  btn_d;
    reg        sw_inited;
    reg        sw10_d, sw11_d, sw13_d, sw14_d, sw15_d;
    reg        test_mode_d;
    reg [1:0]  prev_page_id;
    reg [25:0] hold_cnt;
    reg [1:0]  hold_stage;    // 0=起步延时, 1=慢速, 2=中速, 3=高速
    reg [5:0]  hold_steps;    // 当前加速段已触发步数

    wire [4:0] btn_rise = btn & ~btn_d;
    wire       btn_c    = btn_rise[0];
    wire       btn_u    = btn_rise[1];
    wire       btn_dn   = btn_rise[2];
    wire       btn_l    = btn_rise[3];
    wire       btn_r    = btn_rise[4];

    // 5 档原始 LSB 步进表：温湿度 10.0/5.0/1.0/0.5/0.1，光照 100/50/10/5/1 lx
    reg [15:0] step_raw_u;
    always @(*) begin
        case (edit_step_idx)
            3'd0:    step_raw_u = 16'd100;
            3'd1:    step_raw_u = 16'd50;
            3'd2:    step_raw_u = 16'd10;
            3'd3:    step_raw_u = 16'd5;
            3'd4:    step_raw_u = 16'd1;
            default: step_raw_u = 16'd10;
        endcase
    end
    wire signed [15:0] step_raw_s = $signed(step_raw_u);

    // 三段渐进加速连发（仅在界面 2 编辑态且非 SLOT_STEP 时生效）
    reg [25:0] hold_target;
    always @(*) begin
        case (hold_stage)
            2'd0:    hold_target = HOLD_DELAY_CYCLES  - 1;
            2'd1:    hold_target = REPEAT_SLOW_CYCLES - 1;
            2'd2:    hold_target = REPEAT_MED_CYCLES  - 1;
            default: hold_target = REPEAT_FAST_CYCLES - 1;
        endcase
    end

    wire edit_hold_active = (page_id == 2'd1) && edit_limit_mode && (edit_slot != SLOT_STEP) && (btn[1] ^ btn[2]);
    wire repeat_pulse     = edit_hold_active && (hold_cnt == hold_target);
    wire edit_up          = btn_u  || (btn[1] && !btn[2] && repeat_pulse);
    wire edit_dn          = btn_dn || (btn[2] && !btn[1] && repeat_pulse);

    // 编辑态下单通道视图的上限槽位 (data_view=1->0, 2->2, 3->4)
    wire [2:0] view_slot_base = (data_view == 2'd1) ? 3'd0 :
                                (data_view == 2'd2) ? 3'd2 : 3'd4;

    always @(posedge clk) begin
        if (rst) begin
            btn_d             <= 5'd0;
            sw_inited         <= 1'b0;
            sw10_d            <= 1'b0;
            sw11_d            <= 1'b0;
            sw13_d            <= 1'b0;
            sw14_d            <= 1'b0;
            sw15_d            <= 1'b0;
            test_mode_d       <= 1'b0;
            prev_page_id      <= 2'd0;
            hold_cnt          <= 26'd0;
            hold_stage        <= 2'd0;
            hold_steps        <= 6'd0;

            page_id           <= 2'd0;
            home_box_id       <= 1'b0;
            home_hud_compact  <= 1'b0;
            data_view         <= 2'd0;
            edit_limit_mode   <= 1'b0;
            edit_slot         <= 3'd0;
            edit_step_idx     <= STEP_DEF;
            setting_cursor    <= 4'd0;

            t_min_x10         <= T_DEF_MIN;
            t_max_x10         <= T_DEF_MAX;
            h_min_x10         <= H_DEF_MIN;
            h_max_x10         <= H_DEF_MAX;
            l_min             <= L_DEF_MIN;
            l_max             <= L_DEF_MAX;

            auto_react_master <= 1'b1;
            led_mode          <= MODE_AUTO;
            fan_mode          <= MODE_AUTO;
            humid_mode        <= MODE_AUTO;
            cfg_buzz_en       <= 1'b0;
            cfg_global_mute   <= 1'b0;
            cfg_theme_light   <= 1'b0;
            cfg_audio_mode    <= 2'd0;
            cfg_lang_zh       <= 1'b0;
            cfg_test_mode     <= 1'b0;
        end else begin
            btn_d <= btn;

            // 三段渐进长按连发计时器（松键/双键/退编辑/SLOT_STEP 时立即清零）
            if (!edit_hold_active || btn_u || btn_dn) begin
                hold_cnt   <= 26'd0;
                hold_stage <= 2'd0;
                hold_steps <= 6'd0;
            end else if (hold_cnt == hold_target) begin
                hold_cnt <= 26'd0;
                case (hold_stage)
                    2'd0: begin
                        hold_stage <= 2'd1;
                        hold_steps <= 6'd0;
                    end
                    2'd1: begin
                        if ((hold_steps + 6'd1) >= ACCEL1_STEPS[5:0]) begin
                            hold_stage <= 2'd2;
                            hold_steps <= 6'd0;
                        end else begin
                            hold_steps <= hold_steps + 6'd1;
                        end
                    end
                    2'd2: begin
                        if ((hold_steps + 6'd1) >= ACCEL2_STEPS[5:0]) begin
                            hold_stage <= 2'd3;
                            hold_steps <= 6'd0;
                        end else begin
                            hold_steps <= hold_steps + 6'd1;
                        end
                    end
                    default: begin
                        hold_stage <= 2'd3;
                    end
                endcase
            end else begin
                hold_cnt <= hold_cnt + 26'd1;
            end

            // ================================================================
            // 1. 5 按键交互状态机
            // ================================================================
            if ((page_id == 2'd1) && edit_limit_mode) begin
                // ---- EDIT_LIMIT_MODE（界面 2 中键锁定编辑态，支持 5 档刻度与三段加速连发）----
                if (btn_c) begin
                    edit_limit_mode <= 1'b0;
                end else if (edit_up) begin
                    case (edit_slot)
                        3'd0: begin // T_MAX +step
                            if ((t_max_x10 + step_raw_s) <= T_LIM_HI)
                                t_max_x10 <= t_max_x10 + step_raw_s;
                            else
                                t_max_x10 <= T_LIM_HI;
                        end
                        3'd1: begin // T_MIN +step (<= T_MAX - 2.0 C)
                            if ((t_min_x10 + step_raw_s) <= (t_max_x10 - T_GAP))
                                t_min_x10 <= t_min_x10 + step_raw_s;
                            else
                                t_min_x10 <= t_max_x10 - T_GAP;
                        end
                        3'd2: begin // H_MAX +step
                            if ((h_max_x10 + step_raw_u) <= H_LIM_HI)
                                h_max_x10 <= h_max_x10 + step_raw_u;
                            else
                                h_max_x10 <= H_LIM_HI;
                        end
                        3'd3: begin // H_MIN +step (<= H_MAX - 6.0 %)
                            if ((h_min_x10 + step_raw_u + H_GAP) <= h_max_x10)
                                h_min_x10 <= h_min_x10 + step_raw_u;
                            else
                                h_min_x10 <= h_max_x10 - H_GAP;
                        end
                        3'd4: begin // L_MAX +step
                            if ((l_max + step_raw_u) <= L_LIM_HI)
                                l_max <= l_max + step_raw_u;
                            else
                                l_max <= L_LIM_HI;
                        end
                        3'd5: begin // L_MIN +step (<= L_MAX - 60 lx)
                            if ((l_min + step_raw_u + L_GAP) <= l_max)
                                l_min <= l_min + step_raw_u;
                            else
                                l_min <= l_max - L_GAP;
                        end
                        SLOT_STEP: begin // 步进刻度调大 (0.1->0.5->1->5->10 循环)
                            edit_step_idx <= (edit_step_idx == 3'd0) ? 3'd4 : (edit_step_idx - 3'd1);
                        end
                        default: ;
                    endcase
                end else if (edit_dn) begin
                    case (edit_slot)
                        3'd0: begin // T_MAX -step (>= T_MIN + 2.0 C)
                            if ((t_max_x10 - step_raw_s) >= (t_min_x10 + T_GAP))
                                t_max_x10 <= t_max_x10 - step_raw_s;
                            else
                                t_max_x10 <= t_min_x10 + T_GAP;
                        end
                        3'd1: begin // T_MIN -step
                            if ((t_min_x10 - step_raw_s) >= T_LIM_LO)
                                t_min_x10 <= t_min_x10 - step_raw_s;
                            else
                                t_min_x10 <= T_LIM_LO;
                        end
                        3'd2: begin // H_MAX -step (>= H_MIN + 6.0 %，无符号先比再减防下溢)
                            if (h_max_x10 >= (h_min_x10 + H_GAP + step_raw_u))
                                h_max_x10 <= h_max_x10 - step_raw_u;
                            else
                                h_max_x10 <= h_min_x10 + H_GAP;
                        end
                        3'd3: begin // H_MIN -step
                            if (h_min_x10 >= (H_LIM_LO + step_raw_u))
                                h_min_x10 <= h_min_x10 - step_raw_u;
                            else
                                h_min_x10 <= H_LIM_LO;
                        end
                        3'd4: begin // L_MAX -step (>= L_MIN + 60 lx)
                            if (l_max >= (l_min + L_GAP + step_raw_u))
                                l_max <= l_max - step_raw_u;
                            else
                                l_max <= l_min + L_GAP;
                        end
                        3'd5: begin // L_MIN -step
                            if (l_min >= (L_LIM_LO + step_raw_u))
                                l_min <= l_min - step_raw_u;
                            else
                                l_min <= L_LIM_LO;
                        end
                        SLOT_STEP: begin // 步进刻度调小 (10->5->1->0.5->0.1 循环)
                            edit_step_idx <= (edit_step_idx == 3'd4) ? 3'd0 : (edit_step_idx + 3'd1);
                        end
                        default: ;
                    endcase
                end else if (btn_l) begin
                    if (data_view == 2'd0)
                        edit_slot <= (edit_slot == 3'd0) ? SLOT_STEP : (edit_slot - 3'd1);
                    else if (edit_slot == SLOT_STEP)
                        edit_slot <= view_slot_base + 3'd1;
                    else if (edit_slot == view_slot_base)
                        edit_slot <= SLOT_STEP;
                    else
                        edit_slot <= view_slot_base;
                end else if (btn_r) begin
                    if (data_view == 2'd0)
                        edit_slot <= (edit_slot == SLOT_STEP) ? 3'd0 : (edit_slot + 3'd1);
                    else if (edit_slot == SLOT_STEP)
                        edit_slot <= view_slot_base;
                    else if (edit_slot == view_slot_base)
                        edit_slot <= view_slot_base + 3'd1;
                    else
                        edit_slot <= SLOT_STEP;
                end
            end else begin
                // ---- NAV_MODE（全局导航态）----
                if (btn_l) begin
                    if (cfg_test_mode)
                        page_id <= (page_id == 2'd0) ? 2'd3 : (page_id - 2'd1);
                    else
                        page_id <= (page_id == 2'd0) ? 2'd2 : (page_id - 2'd1);
                    edit_limit_mode <= 1'b0;
                end else if (btn_r) begin
                    if (cfg_test_mode)
                        page_id <= (page_id == 2'd3) ? 2'd0 : (page_id + 2'd1);
                    else
                        page_id <= (page_id == 2'd2) ? 2'd0 : (page_id + 2'd1);
                    edit_limit_mode <= 1'b0;
                end else begin
                    case (page_id)
                        2'd0: begin // 01 HOME
                            if (btn_u || btn_dn)
                                home_box_id <= ~home_box_id;
                            else if (btn_c)
                                home_hud_compact <= ~home_hud_compact;
                        end

                        2'd1: begin // 02 DATA
                            if (btn_u)
                                data_view <= data_view - 2'd1;
                            else if (btn_dn)
                                data_view <= data_view + 2'd1;
                            else if (btn_c) begin
                                edit_limit_mode <= 1'b1;
                                edit_slot       <= (data_view == 2'd0) ? 3'd0 : view_slot_base;
                            end
                        end

                        2'd2: begin // 03 CONFIG (11 项设置: 0..10)
                            if (btn_u)
                                setting_cursor <= (setting_cursor == 4'd0) ? 4'd10 : (setting_cursor - 4'd1);
                            else if (btn_dn)
                                setting_cursor <= (setting_cursor == 4'd10) ? 4'd0 : (setting_cursor + 4'd1);
                            else if (btn_c) begin
                                case (setting_cursor)
                                    4'd0:  auto_react_master <= ~auto_react_master;
                                    4'd1:  led_mode          <= next_tri_mode(led_mode);
                                    4'd2:  fan_mode          <= fan_mode + 2'd1; // AUTO -> FWD -> OFF -> REV
                                    4'd3:  humid_mode        <= next_tri_mode(humid_mode);
                                    4'd4:  cfg_buzz_en       <= ~cfg_buzz_en;
                                    4'd5:  cfg_global_mute   <= ~cfg_global_mute;
                                    4'd6:  home_box_id       <= ~home_box_id;
                                    4'd7:  cfg_theme_light   <= ~cfg_theme_light;
                                    4'd8:  cfg_audio_mode    <= next_tri_mode(cfg_audio_mode);
                                    4'd9:  cfg_lang_zh       <= ~cfg_lang_zh;
                                    4'd10: cfg_test_mode     <= ~cfg_test_mode;
                                    default: ;
                                endcase
                            end
                        end

                        2'd3: begin
                            // 04 TEST 纯只读监控页：BTNU/BTND/BTNC 严格无动作
                        end

                        default: page_id <= 2'd0;
                    endcase
                end
            end

            // ================================================================
            // 2. 硬拨码 SW[10/11/13/14/15] 最后操作生效（上电载入 + 边沿覆盖）
            // ================================================================
            sw10_d      <= sw[10];
            sw11_d      <= sw[11];
            sw13_d      <= sw[13];
            sw14_d      <= sw[14];
            sw15_d      <= sw[15];
            test_mode_d <= cfg_test_mode;

            if (!sw_inited) begin
                sw_inited       <= 1'b1;
                cfg_buzz_en     <= sw[10];
                cfg_global_mute <= sw[11];
                cfg_test_mode   <= sw[13];
                cfg_lang_zh     <= sw[14];
                cfg_theme_light <= sw[15];
            end else begin
                if (sw[10] != sw10_d) cfg_buzz_en     <= sw[10];
                if (sw[11] != sw11_d) cfg_global_mute <= sw[11];
                if (sw[13] != sw13_d) cfg_test_mode   <= sw[13];
                if (sw[14] != sw14_d) cfg_lang_zh     <= sw[14];
                if (sw[15] != sw15_d) cfg_theme_light <= sw[15];
            end

            // ================================================================
            // 3. 04 TEST 自动路由：cfg_test_mode 0->1 自动跳入，1->0 自动退回
            // ================================================================
            if (cfg_test_mode && !test_mode_d) begin
                if (page_id != 2'd3)
                    prev_page_id <= page_id;
                page_id         <= 2'd3;
                edit_limit_mode <= 1'b0;
            end else if (!cfg_test_mode && test_mode_d) begin
                if (page_id == 2'd3)
                    page_id <= prev_page_id;
            end
        end
    end

endmodule

`default_nettype wire
