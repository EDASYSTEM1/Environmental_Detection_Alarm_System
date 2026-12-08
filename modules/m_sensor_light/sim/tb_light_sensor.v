// ============================================================================
//  modules/m_sensor_light/sim/tb_light_sensor.v —— 光照模块单元仿真
//
//  真驱动（ADC081S021，16 bit 帧：3 个前导 0 + 8 bit 码值 + 5 个后导 0）：
//    - 复位后 CS/SCLK 都是高电平；
//    - 每次 sample_tick 先丢一帧上电转换（WARMUP_GAP），第二帧才出数；
//    - 本仿真让模型输出码值 64，查 lux_table 正好 = 165 lux。
//
//  注意：check() 的消息用英文（中文压进 reg 向量会变乱码）。
// ============================================================================
`timescale 1ns / 1ps

module tb_light_sensor;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg  rst         = 1'b1;
    reg  sample_tick = 1'b0;

    wire        als_cs;
    wire        als_sclk;
    wire        als_miso;
    wire [11:0] adc_raw;
    wire [15:0] lux;
    wire [7:0]  status;
    wire        valid;

    // ------------------------------------------------------------------
    //  Pmod ALS 行为模型：ADC081S021 16 bit 帧，固定码值 64
    //  时间顺序：bit0..2 = 0，bit3..10 = 码值（MSB 先），bit11..15 = 0。
    //  所以数组下标 3 放 code[7]、下标 10 放 code[0]。
    // ------------------------------------------------------------------
    localparam [7:0] ADC_CODE = 8'd64;
    reg [15:0] adc_frame = {5'b0, ADC_CODE[0], ADC_CODE[1], ADC_CODE[2],
                            ADC_CODE[3], ADC_CODE[4], ADC_CODE[5],
                            ADC_CODE[6], ADC_CODE[7], 3'b0};
    reg [4:0]  adc_idx    = 5'd0;
    reg        als_miso_r = 1'b0;

    assign als_miso = als_miso_r;

    always @(negedge als_cs)
        adc_idx <= 5'd0;

    always @(negedge als_sclk)
        if (!als_cs) begin
            als_miso_r <= adc_frame[adc_idx];
            adc_idx    <= adc_idx + 5'd1;
        end

    light_sensor dut (
        .clk         (clk),
        .rst         (rst),
        .sample_tick (sample_tick),
        .als_cs      (als_cs),
        .als_sclk    (als_sclk),
        .als_miso    (als_miso),
        .adc_raw     (adc_raw),
        .lux         (lux),
        .status      (status),
        .valid       (valid)
    );

    integer errors    = 0;
    integer valid_cnt = 0;

    always @(posedge clk)
        if (valid) valid_cnt = valid_cnt + 1;

    task check;
        input [255:0] name;
        input         cond;
        begin
            if (!cond) begin
                $display("  [FAIL] %0s", name);
                errors = errors + 1;
            end else begin
                $display("  [ ok ] %0s", name);
            end
        end
    endtask

    integer i;

    initial begin
        $display("=====================================================");
        $display(" tb_light_sensor : Pmod ALS (ADC081S021) real driver");
        $display("=====================================================");

        repeat (5) @(posedge clk);
        rst = 1'b0;
        repeat (5) @(posedge clk);

        check("CS idle high",        als_cs == 1'b1);
        check("SCLK idle high",      als_sclk == 1'b1);
        check("status busy after reset", status == 8'h08);

        // 打 3 个采样节拍（间隔 50 µs，够两帧 1 MHz SPI 走完）
        for (i = 0; i < 3; i = i + 1) begin
            @(negedge clk); sample_tick = 1'b1;
            @(negedge clk); sample_tick = 1'b0;
            repeat (5000) @(posedge clk);
        end

        $display("  [info] adc_raw=%0d lux=%0d status=%b", adc_raw, lux, status);
        check("adc_raw = 64",        adc_raw == 12'd64);
        check("lux = 165 (table)",   lux == 16'd165);        check("status ok",           status == 8'b0000_0001);
        check("valid pulse x3",      valid_cnt == 3);
        check("CS/SCLK back high",   als_cs == 1'b1 && als_sclk == 1'b1);

        $display("=====================================================");
        if (errors == 0)
            $display("==== LIGHT TEST PASSED ====");
        else
            $display("==== LIGHT TEST FAILED : %0d error(s) ====", errors);
        $display("=====================================================");
        $finish;
    end

    initial begin
        #1_000_000;
        $display("==== LIGHT TEST TIMEOUT ====");
        $finish;
    end

endmodule
