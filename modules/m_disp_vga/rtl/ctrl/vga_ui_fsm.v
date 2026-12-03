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
    parameter integer HOLD_DELAY_CYCLES    = 40_000_000, // 400 ms 长按启动延时 @ 100 MHz
    parameter integer REPEAT_PERIOD_CYCLES = 12_000_000  // 120 ms 连发步进周期 (~8.3 步/秒)
) (
    input  wire               clk,
    input  wire               rst,
    input  wire        [4:0]  btn,
    input  wire        [15:0] sw,

    // 页面与页内状态
    output reg         [1:0]  page_id,           // 0=HOME, 1=DATA, 2=CONFIG
    output reg                home_box_id,       // 0=BOX-01(Island), 1=BOX-02(Bio-Dome)
    output reg                home_hud_compact,  // 0=标准 98px 底座, 1=极简 48px 底座
    output reg         [1:0]  data_view,         // 0=ALL, 1=TEMP, 2=HUMI, 3=LUX
    output reg                edit_limit_mode,   // 1=界面 2 警戒线编辑锁定态
    output reg         [2:0]  edit_slot,         // 0=T_MAX,1=T_MIN,2=H_MAX,3=H_MIN,4=L_MAX,5=L_MIN
    output reg         [2:0]  setting_cursor,    // 界面 3 焦点 0..7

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
    output reg         [1:0]  fan_mode,          // 0=AUTO, 1=ON, 2=OFF
    output reg         [1:0]  humid_mode,        // 0=AUTO, 1=ON, 2=OFF
    output reg                cfg_buzz_en,       // 对应 SW[10]
    output reg                cfg_global_mute,   // 对应 SW[11]
    output reg                cfg_theme_light    // 对应 SW[15]
);

    // 区间限幅、步进与最小防交叉间距（与定稿 HTML 完全一致）
    localparam signed [15:0] T_DEF_MIN = 16'sd180, T_DEF_MAX = 16'sd300;
    localparam signed [15:0] T_LIM_LO  = -16'sd50, T_LIM_HI  = 16'sd500;
    localparam signed [15:0] T_STEP    = 16'sd10,  T_GAP     = 16'sd20;

    localparam [15:0] H_DEF_MIN = 16'd350, H_DEF_MAX = 16'd750;
    localparam [15:0] H_LIM_LO  = 16'd100, H_LIM_HI  = 16'd950;
    localparam [15:0] H_STEP    = 16'd20,  H_GAP     = 16'd60;

    localparam [15:0] L_DEF_MIN = 16'd80,  L_DEF_MAX = 16'd650;
    localparam [15:0] L_LIM_LO  = 16'd20,  L_LIM_HI  = 16'd950;
    localparam [15:0] L_STEP    = 16'd20,  L_GAP     = 16'd60;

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
    reg        sw10_d, sw11_d, sw15_d;
    reg [25:0] hold_cnt;
    reg        hold_repeating;

    wire [4:0] btn_rise = btn & ~btn_d;
    wire       btn_c    = btn_rise[0];
    wire       btn_u    = btn_rise[1];
    wire       btn_dn   = btn_rise[2];
    wire       btn_l    = btn_rise[3];
    wire       btn_r    = btn_rise[4];

    // 编辑态下 BTNU / BTND 单键长按连发脉冲（短按仅触发 1 次，长按 >400ms 后每 120ms 步进 1 次）
    wire edit_hold_active = (page_id == 2'd1) && edit_limit_mode && (btn[1] ^ btn[2]);
    wire repeat_pulse     = edit_hold_active && (
                            (!hold_repeating && (hold_cnt == (HOLD_DELAY_CYCLES - 1))) ||
                            ( hold_repeating && (hold_cnt == (REPEAT_PERIOD_CYCLES - 1))));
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
            sw15_d            <= 1'b0;
            hold_cnt          <= 26'd0;
            hold_repeating    <= 1'b0;

            page_id           <= 2'd0;
            home_box_id       <= 1'b0;
            home_hud_compact  <= 1'b0;
            data_view         <= 2'd0;
            edit_limit_mode   <= 1'b0;
            edit_slot         <= 3'd0;
            setting_cursor    <= 3'd0;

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
        end else begin
            btn_d <= btn;

            // 长按连发计时器（仅在界面 2 编辑态按住单一方向键时递增）
            if (!edit_hold_active || btn_u || btn_dn) begin
                hold_cnt       <= 26'd0;
                hold_repeating <= 1'b0;
            end else if (!hold_repeating) begin
                if (hold_cnt == (HOLD_DELAY_CYCLES - 1)) begin
                    hold_cnt       <= 26'd0;
                    hold_repeating <= 1'b1;
                end else begin
                    hold_cnt <= hold_cnt + 26'd1;
                end
            end else begin
                if (hold_cnt == (REPEAT_PERIOD_CYCLES - 1))
                    hold_cnt <= 26'd0;
                else
                    hold_cnt <= hold_cnt + 26'd1;
            end

            // ================================================================
            // 1. 5 按键交互状态机
            // ================================================================
            if ((page_id == 2'd1) && edit_limit_mode) begin
                // ---- EDIT_LIMIT_MODE（界面 2 中键锁定编辑态，支持短按与长按连发）----
                if (btn_c) begin
                    edit_limit_mode <= 1'b0;
                end else if (edit_up) begin
                    case (edit_slot)
                        3'd0: begin // T_MAX +1.0 C
                            if ((t_max_x10 + T_STEP) <= T_LIM_HI)
                                t_max_x10 <= t_max_x10 + T_STEP;
                            else
                                t_max_x10 <= T_LIM_HI;
                        end
                        3'd1: begin // T_MIN +1.0 C (<= T_MAX - 2.0 C)
                            if ((t_min_x10 + T_STEP) <= (t_max_x10 - T_GAP))
                                t_min_x10 <= t_min_x10 + T_STEP;
                            else
                                t_min_x10 <= t_max_x10 - T_GAP;
                        end
                        3'd2: begin // H_MAX +2.0 %
                            if ((h_max_x10 + H_STEP) <= H_LIM_HI)
                                h_max_x10 <= h_max_x10 + H_STEP;
                            else
                                h_max_x10 <= H_LIM_HI;
                        end
                        3'd3: begin // H_MIN +2.0 % (<= H_MAX - 6.0 %)
                            if ((h_min_x10 + H_STEP + H_GAP) <= h_max_x10)
                                h_min_x10 <= h_min_x10 + H_STEP;
                            else
                                h_min_x10 <= h_max_x10 - H_GAP;
                        end
                        3'd4: begin // L_MAX +20 lx
                            if ((l_max + L_STEP) <= L_LIM_HI)
                                l_max <= l_max + L_STEP;
                            else
                                l_max <= L_LIM_HI;
                        end
                        3'd5: begin // L_MIN +20 lx (<= L_MAX - 60 lx)
                            if ((l_min + L_STEP + L_GAP) <= l_max)
                                l_min <= l_min + L_STEP;
                            else
                                l_min <= l_max - L_GAP;
                        end
                        default: ;
                    endcase
                end else if (edit_dn) begin
                    case (edit_slot)
                        3'd0: begin // T_MAX -1.0 C (>= T_MIN + 2.0 C)
                            if ((t_max_x10 - T_STEP) >= (t_min_x10 + T_GAP))
                                t_max_x10 <= t_max_x10 - T_STEP;
                            else
                                t_max_x10 <= t_min_x10 + T_GAP;
                        end
                        3'd1: begin // T_MIN -1.0 C
                            if ((t_min_x10 - T_STEP) >= T_LIM_LO)
                                t_min_x10 <= t_min_x10 - T_STEP;
                            else
                                t_min_x10 <= T_LIM_LO;
                        end
                        3'd2: begin // H_MAX -2.0 % (>= H_MIN + 6.0 %)
                            if (h_max_x10 >= (h_min_x10 + H_GAP + H_STEP))
                                h_max_x10 <= h_max_x10 - H_STEP;
                            else
                                h_max_x10 <= h_min_x10 + H_GAP;
                        end
                        3'd3: begin // H_MIN -2.0 %
                            if (h_min_x10 >= (H_LIM_LO + H_STEP))
                                h_min_x10 <= h_min_x10 - H_STEP;
                            else
                                h_min_x10 <= H_LIM_LO;
                        end
                        3'd4: begin // L_MAX -20 lx (>= L_MIN + 60 lx)
                            if (l_max >= (l_min + L_GAP + L_STEP))
                                l_max <= l_max - L_STEP;
                            else
                                l_max <= l_min + L_GAP;
                        end
                        3'd5: begin // L_MIN -20 lx
                            if (l_min >= (L_LIM_LO + L_STEP))
                                l_min <= l_min - L_STEP;
                            else
                                l_min <= L_LIM_LO;
                        end
                        default: ;
                    endcase
                end else if (btn_l) begin
                    if (data_view == 2'd0)
                        edit_slot <= (edit_slot == 3'd0) ? 3'd5 : (edit_slot - 3'd1);
                    else
                        edit_slot <= (edit_slot == view_slot_base) ? (view_slot_base + 3'd1) : view_slot_base;
                end else if (btn_r) begin
                    if (data_view == 2'd0)
                        edit_slot <= (edit_slot == 3'd5) ? 3'd0 : (edit_slot + 3'd1);
                    else
                        edit_slot <= (edit_slot == view_slot_base) ? (view_slot_base + 3'd1) : view_slot_base;
                end
            end else begin
                // ---- NAV_MODE（全局导航态）----
                if (btn_l) begin
                    page_id         <= (page_id == 2'd0) ? 2'd2 : (page_id - 2'd1);
                    edit_limit_mode <= 1'b0;
                end else if (btn_r) begin
                    page_id         <= (page_id == 2'd2) ? 2'd0 : (page_id + 2'd1);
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

                        2'd2: begin // 03 CONFIG (8 项设置)
                            if (btn_u)
                                setting_cursor <= setting_cursor - 3'd1;
                            else if (btn_dn)
                                setting_cursor <= setting_cursor + 3'd1;
                            else if (btn_c) begin
                                case (setting_cursor)
                                    3'd0: auto_react_master <= ~auto_react_master;
                                    3'd1: led_mode          <= next_tri_mode(led_mode);
                                    3'd2: fan_mode          <= next_tri_mode(fan_mode);
                                    3'd3: humid_mode        <= next_tri_mode(humid_mode);
                                    3'd4: cfg_buzz_en       <= ~cfg_buzz_en;
                                    3'd5: cfg_global_mute   <= ~cfg_global_mute;
                                    3'd6: home_box_id       <= ~home_box_id;
                                    3'd7: cfg_theme_light   <= ~cfg_theme_light;
                                    default: ;
                                endcase
                            end
                        end

                        default: page_id <= 2'd0;
                    endcase
                end
            end

            // ================================================================
            // 2. 硬拨码 SW[10]/SW[11]/SW[15] 最后操作生效（上电载入 + 边沿覆盖）
            // ================================================================
            sw10_d <= sw[10];
            sw11_d <= sw[11];
            sw15_d <= sw[15];

            if (!sw_inited) begin
                sw_inited       <= 1'b1;
                cfg_buzz_en     <= sw[10];
                cfg_global_mute <= sw[11];
                cfg_theme_light <= sw[15];
            end else begin
                if (sw[10] != sw10_d) cfg_buzz_en     <= sw[10];
                if (sw[11] != sw11_d) cfg_global_mute <= sw[11];
                if (sw[15] != sw15_d) cfg_theme_light <= sw[15];
            end
        end
    end

endmodule

`default_nettype wire
