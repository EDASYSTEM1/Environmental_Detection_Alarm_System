// ============================================================================
//  modules/m_sensor_light/rtl/light_sensor.v
//  Pmod ALS rev. A (ADC081S021 8-bit SPI Mode 3), Nexys A7 JC1/JC3/JC4
//
//  单 100 MHz 时钟域，默认 1 MHz SPI SCLK (HALF_PERIOD_LAST = 49)。
//  首帧自动丢弃上电转换；按手册取 bit 3..10 并校验前后导 0。
//  相对 origin/wjl 原版加固：
//    1) lux_table 显式指定 distributed ROM，消除 Vivado RAMB REQP-1840 警告；
//    2) 参数化 HALF_PERIOD_LAST 便于仿真加速，默认严格 1 MHz 硬件时序。
// ============================================================================
`default_nettype none

module light_sensor #(
    parameter integer HALF_PERIOD_LAST = 49,  // 50 * 10 ns = 500 ns -> 1 MHz SCLK
    parameter integer AUTO_INIT_SAMPLE = 0    // 1 = 上电复位释放后自动发起首帧采集
) (
    input  wire        clk,
    input  wire        rst,
    input  wire        sample_tick,
    output wire        als_cs,
    output wire        als_sclk,
    input  wire        als_miso,
    output reg  [11:0] adc_raw,
    output reg  [15:0] lux,
    output reg  [7:0]  status,
    output reg         valid
);

    localparam integer LUX_AT_0   = 0,
                       LUX_AT_64  = 165,
                       LUX_AT_128 = 330,
                       LUX_AT_192 = 495,
                       LUX_AT_255 = 657;

    function integer interpolate;
        input integer offset;
        input integer span;
        input integer low_lux;
        input integer high_lux;
        begin
            interpolate = low_lux + ((high_lux - low_lux) * offset + span / 2) / span;
        end
    endfunction

    (* rom_style = "distributed" *) reg [15:0] lux_table [0:255];
    integer i;
    initial begin
        for (i = 0; i < 256; i = i + 1) begin
            if (i < 64)
                lux_table[i] = interpolate(i,       64, LUX_AT_0,   LUX_AT_64);
            else if (i < 128)
                lux_table[i] = interpolate(i - 64,  64, LUX_AT_64,  LUX_AT_128);
            else if (i < 192)
                lux_table[i] = interpolate(i - 128, 64, LUX_AT_128, LUX_AT_192);
            else
                lux_table[i] = interpolate(i - 192, 63, LUX_AT_192, LUX_AT_255);
        end
    end

    localparam [1:0] IDLE       = 2'd0,
                     TRANSFER   = 2'd1,
                     FINISH     = 2'd2,
                     WARMUP_GAP = 2'd3;

    reg [1:0] state;
    reg [5:0] divider;
    reg [3:0] bit_index;
    reg [7:0] sample_bits;
    reg       bad_padding;
    reg       cs_n;
    reg       sclk;
    reg       init_pending;

    assign als_cs   = cs_n;
    assign als_sclk = sclk;

    always @(posedge clk) begin
        if (rst) begin
            state        <= IDLE;
            divider      <= 6'd0;
            bit_index    <= 4'd0;
            sample_bits  <= 8'd0;
            bad_padding  <= 1'b0;
            cs_n         <= 1'b1;
            sclk         <= 1'b1;
            init_pending <= (AUTO_INIT_SAMPLE != 0) ? 1'b1 : 1'b0;
            adc_raw      <= 12'd0;
            lux          <= 16'd0;
            status       <= 8'h08;   // ST_BUSY until power-up conversion completes
            valid        <= 1'b0;
        end else begin
            valid <= 1'b0;
            case (state)
                IDLE: begin
                    if (sample_tick || init_pending) begin
                        init_pending <= 1'b0;
                        cs_n         <= 1'b0;
                        state        <= TRANSFER;
                    end
                end

                TRANSFER: begin
                    if (divider == HALF_PERIOD_LAST[5:0]) begin
                        divider <= 6'd0;
                        sclk    <= ~sclk;
                        if (!sclk) begin
                            if ((bit_index >= 4'd3) && (bit_index <= 4'd10))
                                sample_bits <= {sample_bits[6:0], als_miso};
                            else if ((bit_index != 4'd15) && als_miso)
                                bad_padding <= 1'b1;

                            bit_index <= bit_index + 4'd1;
                            if (bit_index == 4'd15)
                                state <= FINISH;
                        end
                    end else begin
                        divider <= divider + 6'd1;
                    end
                end

                FINISH: begin
                    cs_n        <= 1'b1;
                    bad_padding <= 1'b0;
                    if (status[3]) begin
                        status[3] <= 1'b0;
                        state     <= WARMUP_GAP;
                    end else begin
                        status[1] <= bad_padding;
                        if (!bad_padding) begin
                            adc_raw   <= {4'b0000, sample_bits};
                            lux       <= lux_table[sample_bits];
                            status[0] <= 1'b1;
                            valid     <= 1'b1;
                        end
                        state <= IDLE;
                    end
                end

                WARMUP_GAP: begin
                    if (divider == HALF_PERIOD_LAST[5:0]) begin
                        divider <= 6'd0;
                        cs_n    <= 1'b0;
                        state   <= TRANSFER;
                    end else begin
                        divider <= divider + 6'd1;
                    end
                end

                default: state <= IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire
