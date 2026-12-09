// ============================================================================
//  modules/m_sensor_th/sim/tb_th_sensor.v —— HDC1080 I2C 温湿度驱动单元仿真
// ============================================================================
`timescale 1ns / 1ps

module tb_th_sensor;

    reg clk = 1'b0;
    always #5 clk = ~clk;

    reg        rst         = 1'b1;
    reg        sample_tick = 1'b0;
    reg [15:0] temp_raw    = 16'd25937; // ((25937*1650+32768)>>16)-400 = +253 (+25.3 C)
    reg [15:0] humi_raw    = 16'd36045; // (36045*1000+32768)>>16 = 550 (55.0 %)
    reg        nack_wr     = 1'b0;
    reg        nack_hr     = 1'b0;

    wire               scl;
    wire               sda;
    pullup(scl);
    pullup(sda);

    wire signed [15:0] temp_x10;
    wire        [15:0] humi_x10;
    wire        [7:0]  status;
    wire               valid;

    th_sensor #(
        .QUARTER_CYCLES       (2),
        .POWERUP_QUARTERS     (20),
        .CONVERSION_QUARTERS  (20),
        .BUS_TIMEOUT_QUARTERS (20)
    ) dut (
        .clk         (clk),
        .rst         (rst),
        .sample_tick (sample_tick),
        .scl         (scl),
        .sda         (sda),
        .temp_x10    (temp_x10),
        .humi_x10    (humi_x10),
        .status      (status),
        .valid       (valid)
    );

    hdc1080_model #(
        .BIT_NS        (80),
        .POWER_NS      (400),
        .CONVERSION_NS (400)
    ) u_model (
        .scl                (scl),
        .sda                (sda),
        .temp_raw           (temp_raw),
        .humi_raw           (humi_raw),
        .nack_write_address (nack_wr),
        .nack_humidity_read (nack_hr)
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

    task wait_valid;
        input integer expected_cnt;
        integer guard;
        begin
            guard = 0;
            while ((valid_cnt < expected_cnt) && (guard < 20000)) begin
                @(posedge clk);
                guard = guard + 1;
            end
        end
    endtask

    initial begin
        $display("=====================================================");
        $display(" tb_th_sensor : HDC1080 I2C driver verification");
        $display("=====================================================");

        repeat (5) @(posedge clk);
        check("reset status ST_BUSY", status == 8'h08);
        rst = 1'b0;

        // Wait for power-up + initial config write
        repeat (500) @(posedge clk);
        check("config cleared ST_BUSY", status[3] == 1'b0);

        // 1) Normal read: +25.3 C / 55.0 %RH
        pulse_sample;
        wait_valid(1);
        repeat (4) @(posedge clk);
        check("valid pulse #1",       valid_cnt == 1);
        check("temp = +25.3 C",       temp_x10 == 16'sd253);
        check("humi = 55.0 %RH",      humi_x10 == 16'd550);
        check("status == 0x01",       status == 8'h01);

        // 2) Negative temp: -5.2 C (raw=13825) / 80.0 %RH (raw=52429)
        temp_raw = 16'd13825;
        humi_raw = 16'd52429;
        pulse_sample;
        wait_valid(2);
        repeat (4) @(posedge clk);
        check("valid pulse #2",       valid_cnt == 2);
        check("temp = -5.2 C",        temp_x10 == -16'sd52);
        check("humi = 80.0 %RH",      humi_x10 == 16'd800);
        check("status == 0x01",       status == 8'h01);

        // 3) NACK fault preserves previous reading and sets ST_NACK
        nack_wr = 1'b1;
        pulse_sample;
        repeat (1500) @(posedge clk);
        check("NACK sets status[1]",  status[1] == 1'b1);
        check("NACK keeps temp",      temp_x10 == -16'sd52);
        check("NACK no valid pulse",  valid_cnt == 2);

        // 4) Recovery after NACK clears
        nack_wr  = 1'b0;
        temp_raw = 16'd25937;
        humi_raw = 16'd36045;
        pulse_sample;
        wait_valid(3);
        repeat (4) @(posedge clk);
        check("recovered valid #3",   valid_cnt == 3);
        check("recovered temp 25.3C", temp_x10 == 16'sd253);
        check("recovered status 01",  status == 8'h01);

        $display("=====================================================");
        if (errors == 0)
            $display("==== TH TEST PASSED ====");
        else
            $display("==== TH TEST FAILED : %0d error(s) ====", errors);
        $display("=====================================================");
        $finish;
    end

    initial begin
        #5_000_000;
        $display("==== TH TEST TIMEOUT ====");
        $finish;
    end

endmodule
