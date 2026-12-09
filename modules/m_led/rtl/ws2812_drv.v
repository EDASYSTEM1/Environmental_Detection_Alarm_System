// WS2812B 灯带：每帧使用同一种报警颜色，帧尾锁存后更新界面亮度。
// 实际 100 MHz 时每位 125 拍，高脉冲 40/80 拍，GRB 高位先发。
`default_nettype none

module ws2812_drv #(
    parameter integer CLK_HZ       = 100_000_000,
    parameter integer N_LED        = 25,
    parameter integer BR_MAX       = 96,
    parameter integer DEMO_RAINBOW = 0,
    parameter integer ALT_CYCLES   = CLK_HZ    // 每种报警色的保持时间，默认一秒
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        tick,                  // 周期性刷新，独立于双色计时
    input  wire [5:0]  alarm_detail,          // {光低, 光高, 湿低, 湿高, 温低, 温高}
    input  wire        lux_valid,
    input  wire        enable_light,
    input  wire        force_on,
    output wire [7:0]  applied_level,         // 最近一帧中最高的颜色通道值
    output reg         dout
);
    localparam [7:0] FULL_LEVEL = BR_MAX;
    localparam [7:0] HALF_LEVEL = (BR_MAX + 1) / 2;
    localparam [2:0] BLACK = 0, WHITE_HALF = 1, WHITE_FULL = 2, RED = 3,
                     BLUE  = 4, GREEN      = 5, YELLOW     = 6, DEMO = 7;

    wire temp_alarm = |alarm_detail[1:0];
    wire humi_alarm = |alarm_detail[3:2];
    wire dual_alarm = enable_light && !force_on && temp_alarm && humi_alarm;
    localparam integer ALT_WIDTH = ALT_CYCLES > 1 ? $clog2(ALT_CYCLES) : 1;
    reg [ALT_WIDTH-1:0] alt_count;
    reg show_humidity;

    // 每次进入双报警都从温度色开始，外部刷新节拍不改变停留时间。
    always @(posedge clk) begin
        if (rst || !dual_alarm) begin
            alt_count     <= ALT_CYCLES - 1;
            show_humidity <= 1'b0;
        end else if (alt_count == 0) begin
            alt_count     <= ALT_CYCLES - 1;
            show_humidity <= !show_humidity;
        end else
            alt_count <= alt_count - 1'b1;
    end

    reg [2:0] requested_style;
    always @(posedge clk) begin
        if (rst || !enable_light)                    requested_style <= BLACK;
        else if (DEMO_RAINBOW != 0)                  requested_style <= DEMO;
        else if (force_on)                           requested_style <= WHITE_FULL;
        else if (temp_alarm && !(humi_alarm && show_humidity))
            requested_style <= alarm_detail[0] ? RED : BLUE;
        else if (humi_alarm)                         requested_style <= alarm_detail[2] ? GREEN : YELLOW;
        else if (!lux_valid || alarm_detail[4])      requested_style <= BLACK;
        else if (alarm_detail[5])                    requested_style <= WHITE_FULL;
        else                                         requested_style <= WHITE_HALF;
    end

    localparam integer T0H  = (CLK_HZ / 2_500_000 > 0) ? CLK_HZ / 2_500_000 : 1;
    localparam integer T1H  = (CLK_HZ / 1_250_000 > T0H) ? CLK_HZ / 1_250_000 : T0H + 1;
    localparam integer TBIT = (CLK_HZ / 800_000 > T1H) ? CLK_HZ / 800_000 : T1H + 1;
    localparam integer TRST = ((CLK_HZ / 1_000) * 280 / 1_000 > 0) ?
                               (CLK_HZ / 1_000) * 280 / 1_000 : 1;
    localparam integer MAX_WAIT = (TRST > TBIT) ? TRST : TBIT;
    localparam integer COUNT_WIDTH = (MAX_WAIT > 1) ? $clog2(MAX_WAIT) : 1;
    localparam integer INDEX_WIDTH = (N_LED > 1) ? $clog2(N_LED) : 1;

    // 调试色轮，返回线上 GRB 字节的排列。
    function [23:0] palette_grb;
        input [2:0] index;
        begin
            case (index)
                3'd0: palette_grb = 24'h00ff00; // 红
                3'd1: palette_grb = 24'h80ff00; // 橙
                3'd2: palette_grb = 24'hffff00; // 黄
                3'd3: palette_grb = 24'hff0000; // 绿
                3'd4: palette_grb = 24'hff00ff; // 青
                3'd5: palette_grb = 24'h0000ff; // 蓝
                3'd6: palette_grb = 24'h00ffff; // 紫
                default: palette_grb = 24'hffffff;
            endcase
        end
    endfunction


    function [23:0] color_grb;
        input [2:0] style, phase;
        begin
            case (style)
                WHITE_HALF: color_grb = {3{HALF_LEVEL}};
                WHITE_FULL: color_grb = {3{FULL_LEVEL}};
                RED:        color_grb = {8'd0, FULL_LEVEL, 8'd0};
                BLUE:       color_grb = {16'd0, FULL_LEVEL};
                GREEN:      color_grb = {FULL_LEVEL, 16'd0};
                YELLOW:     color_grb = {FULL_LEVEL, FULL_LEVEL, 8'd0};
                DEMO:       color_grb = (DEMO_RAINBOW == 1) ? palette_grb(phase) : 24'hffffff;
                default:    color_grb = 24'd0;
            endcase
        end
    endfunction

    localparam [1:0] S_IDLE = 2'd0, S_HI = 2'd1, S_LO = 2'd2, S_RST = 2'd3;
    reg [1:0] state;
    reg [4:0] bit_index;
    reg [INDEX_WIDTH-1:0] led_index;
    reg [COUNT_WIDTH-1:0] wait_count;
    reg [2:0] frame_style, frame_phase, demo_phase;
    reg [7:0] latched_level;
    reg startup_clear, refresh_pending, current_bit;

    assign applied_level = latched_level;
    wire [2:0] start_style = startup_clear ? BLACK : requested_style;
    wire [23:0] first_color = color_grb(start_style, demo_phase);
    wire [4:0] next_bit_index = (bit_index == 23) ? 0 : bit_index + 1'b1;
    wire [INDEX_WIDTH-1:0] next_led = (bit_index == 23) ? led_index + 1'b1 : led_index;
    wire [23:0] next_color = color_grb(frame_style, frame_phase + next_led);
    wire next_bit = next_color[23 - next_bit_index];

    always @(posedge clk) begin
        if (rst) begin
            state           <= S_RST;
            wait_count      <= TRST - 1;
            dout            <= 0;
            current_bit     <= 0;
            bit_index       <= 0;
            led_index       <= 0;
            frame_style     <= BLACK;
            frame_phase     <= 0;
            demo_phase      <= 0;
            latched_level   <= 0;
            startup_clear   <= 1;
            refresh_pending <= 0;
        end else begin
            if (tick) begin
                demo_phase      <= demo_phase + 1'b1;
                refresh_pending <= 1;
            end

            case (state)
                S_IDLE: begin
                    if (startup_clear || refresh_pending || (requested_style != frame_style)) begin
                        refresh_pending <= tick;
                        startup_clear <= 0;
                        frame_style   <= start_style;
                        frame_phase   <= demo_phase;
                        bit_index     <= 0;
                        led_index     <= 0;
                        current_bit   <= first_color[23];
                        dout          <= 1;
                        wait_count    <= (first_color[23] ? T1H : T0H) - 1;
                        state         <= S_HI;
                    end
                end
                S_HI: begin
                    if (wait_count == 0) begin
                        dout       <= 0;
                        wait_count <= TBIT - (current_bit ? T1H : T0H) - 1;
                        state      <= S_LO;
                    end else
                        wait_count <= wait_count - 1'b1;
                end
                S_LO: begin
                    if (wait_count == 0) begin
                        if ((led_index == N_LED - 1) && (bit_index == 23)) begin
                            wait_count <= TRST - 1;
                            state      <= S_RST;
                        end else begin
                            bit_index   <= next_bit_index;
                            led_index   <= next_led;
                            current_bit <= next_bit;
                            dout        <= 1;
                            wait_count  <= (next_bit ? T1H : T0H) - 1;
                            state       <= S_HI;
                        end
                    end else
                        wait_count <= wait_count - 1'b1;
                end
                S_RST: begin
                    if (wait_count == 0) begin
                        case (frame_style)
                            BLACK:      latched_level <= 0;
                            WHITE_HALF: latched_level <= HALF_LEVEL;
                            DEMO:       latched_level <= 8'hff;
                            default:    latched_level <= FULL_LEVEL;
                        endcase
                        state <= S_IDLE;
                    end else
                        wait_count <= wait_count - 1'b1;
                end
            endcase
        end
    end
endmodule

`default_nettype wire
