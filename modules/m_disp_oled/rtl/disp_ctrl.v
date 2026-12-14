// ============================================================================
//  modules/m_disp_oled/rtl/disp_ctrl.v —— OLED 仪表盘 + 8 位数码管
//  端口严格保持与 docs/接口协议.md v1.3 一致。
// ============================================================================
`default_nettype none

module disp_ctrl (
    input  wire               clk,
    input  wire               rst,
    input  wire               tick_10hz,     // OLED / 数码管数值刷新节拍 (100 ms)
    input  wire               tick_1khz,     // 数码管动态扫描节拍 (1 ms)
    input  wire signed [15:0] temp_x10,
    input  wire        [15:0] humi_x10,
    input  wire        [15:0] lux,
    input  wire        [3:0]  alarm_level,
    input  wire        [3:0]  alarm_src,
    input  wire        [7:0]  sensor_status,
    output wire               oled_cs,
    output wire               oled_sdin,
    output wire               oled_sclk,
    output wire               oled_dc,
    output wire               oled_res,
    output wire [7:0]         an,
    output wire [7:0]         seg
);

    wire [1:0] page;
    wire [3:0] char_idx;
    wire [2:0] char_col;
    wire [7:0] ch;
    wire [7:0] pix;

    text_engine u_text (
        .clk           (clk),
        .rst           (rst),
        .refresh_tick  (tick_10hz),
        .temp_x10      (temp_x10),
        .humi_x10      (humi_x10),
        .lux           (lux),
        .alarm_level   (alarm_level),
        .alarm_src     (alarm_src),
        .sensor_status (sensor_status),
        .page          (page),
        .idx           (char_idx),
        .ch            (ch)
    );

    font_rom u_font (
        .ch   (ch),
        .col  (char_col),
        .bits (pix)
    );

    oled_spi u_oled (
        .clk       (clk),
        .rst       (rst),
        .frame_req (tick_10hz),
        .pix_byte  (pix),
        .page      (page),
        .char_idx  (char_idx),
        .char_col  (char_col),
        .oled_cs   (oled_cs),
        .oled_sdin (oled_sdin),
        .oled_sclk (oled_sclk),
        .oled_dc   (oled_dc),
        .oled_res  (oled_res)
    );

    seg7_display u_seg7 (
        .clk           (clk),
        .rst           (rst),
        .refresh_tick  (tick_10hz),
        .scan_tick     (tick_1khz),
        .temp_x10      (temp_x10),
        .humi_x10      (humi_x10),
        .sensor_status (sensor_status),
        .an            (an),
        .seg           (seg)
    );

endmodule

`default_nettype wire
