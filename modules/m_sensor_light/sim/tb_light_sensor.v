// ============================================================================
//  modules/m_sensor_light/sim/tb_light_sensor.v —— ADC081S021 SPI 光照驱动仿真
// ============================================================================
`timescale 1ns / 1ps

module tb_light_sensor;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg        rst            = 1'b1;
    reg        sample_tick    = 1'b0;
    reg  [7:0] adc_sample     = 8'd124; // lux_table[124] = 320 lux
    reg        inject_bad_pad = 1'b0;

    wire        als_cs;
    wire        als_sclk;
    wire [11:0] adc_raw;
    wire [15:0] lux;
    wire [7:0]  status;
    wire        valid;

    // ADC081S021 behavioral SPI Mode 3 slave (changes on falling SCLK)
    reg [15:0] shift_out = 16'd0;
    reg        als_miso  = 1'b0;

    always @(negedge als_cs) begin
        shift_out = {inject_bad_pad, 2'b00, adc_sample, 5'b00000};
        als_miso  = shift_out[15];
    end

    always @(negedge als_sclk) begin
        if (!als_cs) begin
            als_miso  <= shift_out[15];
            shift_out <= {shift_out[14:0], 1'b0};
        end
    end

    light_sensor #(
        .HALF_PERIOD_LAST (4)
    ) dut (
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

    task pulse_sample;
        begin
            @(negedge clk); sample_tick = 1'b1;
            @(negedge clk); sample_tick = 1'b0;
        end
    endtask

    initial begin
        $display("=====================================================");
        $display(" tb_light_sensor : ADC081S021 SPI driver verification");
        $display("=====================================================");

        repeat (5) @(posedge clk);
        check("CS idle high",         als_cs == 1'b1);
        check("SCLK idle high (M3)",  als_sclk == 1'b1);
        check("reset status ST_BUSY", status == 8'h08);
        rst = 1'b0;
        repeat (5) @(posedge clk);

        // 1) First sample_tick runs warmup discard + valid conversion
        pulse_sample;
        repeat (600) @(posedge clk);
        check("valid pulse #1",       valid_cnt == 1);
        check("adc_raw == 124",       adc_raw == 12'd124);
        check("lux == 320",           lux == 16'd320);
        check("status == 0x01",       status == 8'h01);

        // 2) Second sample: max code 255 -> 657 lux
        adc_sample = 8'd255;
        pulse_sample;
        repeat (400) @(posedge clk);
        check("valid pulse #2",       valid_cnt == 2);
        check("adc_raw == 255",       adc_raw == 12'd255);
        check("lux == 657",           lux == 16'd657);

        // 3) Bad padding bit -> ST_NACK, keeps old reading
        inject_bad_pad = 1'b1;
        adc_sample     = 8'd64;
        pulse_sample;
        repeat (400) @(posedge clk);
        check("bad pad sets status[1]", status[1] == 1'b1);
        check("bad pad keeps lux 657",  lux == 16'd657);
        check("bad pad no valid",       valid_cnt == 2);

        // 4) Recovery
        inject_bad_pad = 1'b0;
        adc_sample     = 8'd64;
        pulse_sample;
        repeat (400) @(posedge clk);
        check("recovered valid #3",   valid_cnt == 3);
        check("recovered lux == 165", lux == 16'd165);
        check("recovered status 01",  status == 8'h01);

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
