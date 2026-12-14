// ============================================================================
//  modules/m_disp_vga/rtl/data/vga_bcd_conv.v
//  场消隐期单通道时分复用串行 Double-Dabble BCD 转换器（零除法、低面积）
//
//  每帧在 start_pulse（场消隐期）顺序转换 14 个显示数值，共耗时 ~240 拍
//  (约 3.2 us << 667 us 场消隐期)，保证进入第 0 行有效扫描前全部 BCD 稳定就绪。
// ============================================================================
`default_nettype none

module vga_bcd_conv (
    input  wire               pix_clk,
    input  wire               pix_rst,
    input  wire               start_pulse,

    input  wire signed [15:0] temp_x10,
    input  wire        [15:0] humi_x10,
    input  wire        [15:0] lux,
    input  wire signed [15:0] t_max_x10,
    input  wire signed [15:0] t_min_x10,
    input  wire        [15:0] h_max_x10,
    input  wire        [15:0] h_min_x10,
    input  wire        [15:0] l_max,
    input  wire        [15:0] l_min,
    input  wire signed [15:0] stat_min_sel,
    input  wire signed [15:0] stat_max_sel,
    input  wire               stat_signed,
    input  wire        [6:0]  led_pct,
    input  wire        [11:0] fan_rpm,
    input  wire        [6:0]  humid_lvl,

    // 实时读数 BCD
    output reg                t_neg,
    output reg         [3:0]  t_d2, t_d1, t_d0,
    output reg         [3:0]  h_d3, h_d2, h_d1, h_d0,
    output reg         [3:0]  l_d3, l_d2, l_d1, l_d0,
    // 6 路警戒线 BCD
    output reg                tmax_neg,
    output reg         [3:0]  tmax_d2, tmax_d1, tmax_d0,
    output reg                tmin_neg,
    output reg         [3:0]  tmin_d2, tmin_d1, tmin_d0,
    output reg         [3:0]  hmax_d2, hmax_d1, hmax_d0,
    output reg         [3:0]  hmin_d2, hmin_d1, hmin_d0,
    output reg         [3:0]  lmax_d2, lmax_d1, lmax_d0,
    output reg         [3:0]  lmin_d2, lmin_d1, lmin_d0,
    // 详情页极值统计 BCD
    output reg                smin_neg,
    output reg         [3:0]  smin_d3, smin_d2, smin_d1, smin_d0,
    output reg                smax_neg,
    output reg         [3:0]  smax_d3, smax_d2, smax_d1, smax_d0,
    // 执行器数值 BCD
    output reg         [3:0]  led_d2, led_d1, led_d0,
    output reg         [3:0]  fan_d3, fan_d2, fan_d1, fan_d0,
    output reg         [3:0]  hum_d2, hum_d1, hum_d0
);

    function [15:0] dd_step;
        input [15:0] bcd;
        input        bit_in;
        reg [15:0] adj;
        integer k;
        begin
            adj = bcd;
            for (k = 0; k < 4; k = k + 1) begin
                if (bcd[k*4 +: 4] >= 4'd5)
                    adj[k*4 +: 4] = bcd[k*4 +: 4] + 4'd3;
            end
            dd_step = {adj[14:0], bit_in};
        end
    endfunction

    function [15:0] abs_signed_clamp;
        input signed [15:0] v;
        input        [15:0] max_abs;
        reg [15:0] mag;
        begin
            mag = v[15] ? (~v + 16'd1) : v[15:0];
            abs_signed_clamp = (mag > max_abs) ? max_abs : mag;
        end
    endfunction

    reg        busy;
    reg [3:0]  slot;        // 0..13
    reg [4:0]  bit_cnt;     // 0=load, 1..16=shift, 17=commit
    reg [15:0] bin_sr;
    reg [15:0] bcd_sr;
    reg        cur_neg;

    // 根据当前 slot 选出待转换无符号幅值与符号位
    reg [15:0] load_mag;
    reg        load_neg;

    always @(*) begin
        load_mag = 16'd0;
        load_neg = 1'b0;
        case (slot)
            4'd0:  begin load_neg = temp_x10[15];  load_mag = abs_signed_clamp(temp_x10, 16'd999); end
            4'd1:  begin load_neg = 1'b0;          load_mag = (humi_x10 > 16'd1000) ? 16'd1000 : humi_x10; end
            4'd2:  begin load_neg = 1'b0;          load_mag = (lux > 16'd4095) ? 16'd4095 : lux; end
            4'd3:  begin load_neg = t_max_x10[15]; load_mag = abs_signed_clamp(t_max_x10, 16'd999); end
            4'd4:  begin load_neg = t_min_x10[15]; load_mag = abs_signed_clamp(t_min_x10, 16'd999); end
            4'd5:  begin load_neg = 1'b0;          load_mag = (h_max_x10 > 16'd999) ? 16'd999 : h_max_x10; end
            4'd6:  begin load_neg = 1'b0;          load_mag = (h_min_x10 > 16'd999) ? 16'd999 : h_min_x10; end
            4'd7:  begin load_neg = 1'b0;          load_mag = (l_max > 16'd999) ? 16'd999 : l_max; end
            4'd8:  begin load_neg = 1'b0;          load_mag = (l_min > 16'd999) ? 16'd999 : l_min; end
            4'd9:  begin
                load_neg = stat_signed ? stat_min_sel[15] : 1'b0;
                load_mag = stat_signed ? abs_signed_clamp(stat_min_sel, 16'd999)
                                       : ((stat_min_sel[15:0] > 16'd4095) ? 16'd4095 : stat_min_sel[15:0]);
            end
            4'd10: begin
                load_neg = stat_signed ? stat_max_sel[15] : 1'b0;
                load_mag = stat_signed ? abs_signed_clamp(stat_max_sel, 16'd999)
                                       : ((stat_max_sel[15:0] > 16'd4095) ? 16'd4095 : stat_max_sel[15:0]);
            end
            4'd11: begin load_neg = 1'b0;          load_mag = {9'd0, led_pct}; end
            4'd12: begin load_neg = 1'b0;          load_mag = {4'd0, fan_rpm}; end
            4'd13: begin load_neg = 1'b0;          load_mag = {9'd0, humid_lvl}; end
            default: ;
        endcase
    end

    always @(posedge pix_clk) begin
        if (pix_rst) begin
            busy     <= 1'b0;
            slot     <= 4'd0;
            bit_cnt  <= 5'd0;
            bin_sr   <= 16'd0;
            bcd_sr   <= 16'd0;
            cur_neg  <= 1'b0;

            t_neg <= 1'b0; {t_d2, t_d1, t_d0} <= 12'h253;
            {h_d3, h_d2, h_d1, h_d0} <= 16'h0550;
            {l_d3, l_d2, l_d1, l_d0} <= 16'h0320;
            tmax_neg <= 1'b0; {tmax_d2, tmax_d1, tmax_d0} <= 12'h300;
            tmin_neg <= 1'b0; {tmin_d2, tmin_d1, tmin_d0} <= 12'h180;
            {hmax_d2, hmax_d1, hmax_d0} <= 12'h750;
            {hmin_d2, hmin_d1, hmin_d0} <= 12'h350;
            {lmax_d2, lmax_d1, lmax_d0} <= 12'h650;
            {lmin_d2, lmin_d1, lmin_d0} <= 12'h080;
            smin_neg <= 1'b0; {smin_d3, smin_d2, smin_d1, smin_d0} <= 16'h0000;
            smax_neg <= 1'b0; {smax_d3, smax_d2, smax_d1, smax_d0} <= 16'h0000;
            {led_d2, led_d1, led_d0} <= 12'h000;
            {fan_d3, fan_d2, fan_d1, fan_d0} <= 16'h0000;
            {hum_d2, hum_d1, hum_d0} <= 12'h000;
        end else if (start_pulse) begin
            busy    <= 1'b1;
            slot    <= 4'd0;
            bit_cnt <= 5'd0;
        end else if (busy) begin
            if (bit_cnt == 5'd0) begin
                bin_sr  <= load_mag;
                bcd_sr  <= 16'd0;
                cur_neg <= load_neg;
                bit_cnt <= 5'd1;
            end else if (bit_cnt <= 5'd16) begin
                bcd_sr  <= dd_step(bcd_sr, bin_sr[15]);
                bin_sr  <= {bin_sr[14:0], 1'b0};
                bit_cnt <= bit_cnt + 5'd1;
            end else begin
                case (slot)
                    4'd0:  begin t_neg    <= cur_neg; {t_d2, t_d1, t_d0} <= bcd_sr[11:0]; end
                    4'd1:  begin {h_d3, h_d2, h_d1, h_d0} <= bcd_sr; end
                    4'd2:  begin {l_d3, l_d2, l_d1, l_d0} <= bcd_sr; end
                    4'd3:  begin tmax_neg <= cur_neg; {tmax_d2, tmax_d1, tmax_d0} <= bcd_sr[11:0]; end
                    4'd4:  begin tmin_neg <= cur_neg; {tmin_d2, tmin_d1, tmin_d0} <= bcd_sr[11:0]; end
                    4'd5:  begin {hmax_d2, hmax_d1, hmax_d0} <= bcd_sr[11:0]; end
                    4'd6:  begin {hmin_d2, hmin_d1, hmin_d0} <= bcd_sr[11:0]; end
                    4'd7:  begin {lmax_d2, lmax_d1, lmax_d0} <= bcd_sr[11:0]; end
                    4'd8:  begin {lmin_d2, lmin_d1, lmin_d0} <= bcd_sr[11:0]; end
                    4'd9:  begin smin_neg <= cur_neg; {smin_d3, smin_d2, smin_d1, smin_d0} <= bcd_sr; end
                    4'd10: begin smax_neg <= cur_neg; {smax_d3, smax_d2, smax_d1, smax_d0} <= bcd_sr; end
                    4'd11: begin {led_d2, led_d1, led_d0} <= bcd_sr[11:0]; end
                    4'd12: begin {fan_d3, fan_d2, fan_d1, fan_d0} <= bcd_sr; end
                    4'd13: begin {hum_d2, hum_d1, hum_d0} <= bcd_sr[11:0]; end
                    default: ;
                endcase

                bit_cnt <= 5'd0;
                if (slot == 4'd13)
                    busy <= 1'b0;
                else
                    slot <= slot + 4'd1;
            end
        end
    end

endmodule

`default_nettype wire
